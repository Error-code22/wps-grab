/// WPS Grab core for Android: share link -> file bytes, with classified errors.
/// Pure Dart (no Flutter imports) so it can be unit-tested with `flutter test`.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';

const String kUserAgent =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/131.0 Safari/537.36';

const String kApiBase = 'https://www.kdocs.cn';

/// kind: bad_link | not_found | locked | rate_limited | server | network
///       | no_download | bad_response
class GrabException implements Exception {
  GrabException(this.kind, this.message);

  final String kind;
  final String message;

  @override
  String toString() => message;
}

/// Hosts that serve WPS/KDocs share links.
bool isWpsHost(String host) {
  final h = host.toLowerCase();
  bool under(String domain) => h == domain || h.endsWith('.$domain');
  return under('wps.com') || under('kdocs.cn') || under('wps.cn');
}

/// Extract the share key from any WPS/KDocs link format (or a bare key).
String? parseKey(String raw) {
  final text = raw.trim();
  if (text.isEmpty) return null;
  // bare share key pasted on its own
  if (RegExp(r'^[A-Za-z0-9_-]{5,}$').hasMatch(text)) return text;
  try {
    var uri = Uri.parse(text);
    if (!uri.hasScheme) {
      // allow "kdocs.cn/l/<key>" without https://, but not free-form sentences
      if (text.contains(' ') || text.contains('\n')) return null;
      uri = Uri.parse('https://$text');
    }
    if (uri.host.isNotEmpty && !isWpsHost(uri.host)) return null;
    final segs = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    if (segs.isEmpty) return null;
    final key = segs.last.split('?').first;
    return RegExp(r'^[A-Za-z0-9_-]{5,}$').hasMatch(key) ? key : null;
  } catch (_) {
    return null;
  }
}

/// Find http(s) links inside arbitrary shared text (trailing punctuation trimmed).
List<String> extractLinks(String text) {
  final re = RegExp(r'https?://[^\s<>"\]\[()]+');
  final trail = RegExp(r'''[.,;:!?)\]}"']+$''');
  return re
      .allMatches(text)
      .map((m) => m.group(0)!.replaceFirst(trail, ''))
      .where((l) => l.length > 8)
      .toList();
}

String? filenameFromDisposition(String? cd) {
  if (cd == null || cd.isEmpty) return null;
  String decode(String s) {
    try {
      return Uri.decodeComponent(s);
    } catch (_) {
      return s;
    }
  }

  var m = RegExp(r"filename\*\s*=\s*utf-8''([^;]+)", caseSensitive: false)
      .firstMatch(cd);
  if (m != null) return decode(m.group(1)!.trim());
  m = RegExp(r'filename\s*=\s*"?([^";]+)"?', caseSensitive: false).firstMatch(cd);
  return m != null ? decode(m.group(1)!.trim()) : null;
}

/// Filesystem-safe filename (keeps unicode, strips path separators/control chars).
String sanitizeFilename(String name, [String fallback = 'document.bin']) {
  var clean = name
      .replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1f]'), '_')
      .replaceAll(RegExp(r'[. ]+$'), '')
      .trim();
  if (clean.isEmpty || clean == '.' || clean == '..') clean = fallback;
  return clean.length > 150 ? clean.substring(0, 150) : clean;
}

String mimeFor(String name) {
  final ext = name.contains('.') ? name.split('.').last.toLowerCase() : '';
  switch (ext) {
    case 'pdf':
      return 'application/pdf';
    case 'doc':
      return 'application/msword';
    case 'docx':
      return 'application/vnd.openxmlformats-officedocument.wordprocessingml.document';
    case 'xls':
      return 'application/vnd.ms-excel';
    case 'xlsx':
      return 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';
    case 'ppt':
      return 'application/vnd.ms-powerpoint';
    case 'pptx':
      return 'application/vnd.openxmlformats-officedocument.presentationml.presentation';
    case 'txt':
      return 'text/plain';
    case 'csv':
      return 'text/csv';
    case 'zip':
      return 'application/zip';
    default:
      return 'application/octet-stream';
  }
}

String _serverMessage(String body) {
  try {
    final obj = json.decode(body);
    if (obj is Map) {
      for (final k in const ['msg', 'message', 'errmsg', 'error', 'result']) {
        final v = obj[k];
        if (v != null && '$v'.isNotEmpty) {
          final s = '$v';
          return s.length > 200 ? s.substring(0, 200) : s;
        }
      }
    }
  } catch (_) {}
  final flat = body.replaceAll(RegExp(r'\s+'), ' ').trim();
  return flat.length > 200 ? flat.substring(0, 200) : flat;
}

GrabException _classifyHttp(int code, String body) {
  final note = _serverMessage(body);
  final suffix = note.isEmpty ? '' : ' (server said: $note)';
  if (code == 404 || code == 410) {
    return GrabException('not_found',
        'Link is dead: the file was deleted or the share was cancelled$suffix');
  }
  if (code == 401 || code == 403) {
    return GrabException('locked',
        'Link is locked: it needs a login/password, or the owner restricted access or downloading$suffix');
  }
  if (code == 429) {
    return GrabException('rate_limited',
        'WPS is rate-limiting us, wait a minute and retry$suffix');
  }
  if (code >= 500) {
    return GrabException(
        'server', 'WPS server error (HTTP $code), try again later$suffix');
  }
  return GrabException('bad_response', 'Unexpected HTTP $code$suffix');
}

class GrabbedFile {
  GrabbedFile({required this.key, required this.name, required this.bytes});

  final String key;
  final String name;
  final Uint8List bytes;
}

/// Resolve a share key and download the file into memory.
/// Throws [GrabException] with a specific kind on failure.
Future<GrabbedFile> grabFile(
  String key, {
  void Function(String name)? onStart,
  void Function(double fraction)? onProgress,
  HttpClient? clientOverride,
  String apiBase = kApiBase,
}) async {
  final client = clientOverride ?? HttpClient();
  client.connectionTimeout = const Duration(seconds: 30);
  final referer = '$apiBase/l/$key';
  try {
    // 1. public download API (no login, Referer required)
    final req = await client.getUrl(Uri.parse('$apiBase/api/office/file/$key/download'));
    req.headers.set('User-Agent', kUserAgent);
    req.headers.set('Referer', referer);
    final resp = await req.close();
    final body = await resp.transform(utf8.decoder).join();
    if (resp.statusCode != 200) throw _classifyHttp(resp.statusCode, body);

    dynamic data;
    try {
      data = json.decode(body);
    } catch (_) {
      throw GrabException('bad_response',
          'WPS returned a web page instead of data (probably a login or captcha page)');
    }
    final direct = data is Map ? data['download_url'] : null;
    if (direct is! String || direct.isEmpty) {
      final note = _serverMessage(body);
      throw GrabException(
          'no_download',
          'WPS gave no download URL: the owner probably disabled downloading '
          '(view-only) or the link is protected'
          '${note.isEmpty || note.toLowerCase() == 'ok' ? '' : ' (server said: $note)'}');
    }

    // 2. download the actual file
    final dlReq = await client.getUrl(Uri.parse(direct));
    dlReq.headers.set('User-Agent', kUserAgent);
    dlReq.headers.set('Referer', referer);
    final dl = await dlReq.close();
    if (dl.statusCode != 200) {
      final errBody = await dl.transform(utf8.decoder).join();
      throw _classifyHttp(dl.statusCode, errBody);
    }
    final ctype = (dl.headers.contentType?.mimeType ?? '').toLowerCase();
    if (ctype == 'text/html') {
      throw GrabException('bad_response',
          'Download URL returned a web page, not a file (expired link?)');
    }
    final name = sanitizeFilename(
        filenameFromDisposition(dl.headers.value('content-disposition')) ??
            'wps_$key.bin');
    final total = dl.contentLength;
    onStart?.call(name);

    final builder = BytesBuilder(copy: false);
    var got = 0;
    await for (final chunk in dl) {
      builder.add(chunk);
      got += chunk.length;
      if (total > 0) onProgress?.call(got / total);
    }
    if (total > 0 && got != total) {
      throw GrabException(
          'network', 'Download incomplete: got $got of $total bytes');
    }
    return GrabbedFile(key: key, name: name, bytes: builder.takeBytes());
  } on GrabException {
    rethrow;
  } on TimeoutException {
    throw GrabException('network', 'Timed out talking to WPS');
  } on SocketException catch (e) {
    throw GrabException('network',
        "Can't reach WPS, check your internet connection (${e.message})");
  } on HandshakeException catch (e) {
    throw GrabException('network', 'Secure connection failed (${e.message})');
  } on HttpException catch (e) {
    throw GrabException('network', 'Download interrupted (${e.message})');
  } finally {
    if (clientOverride == null) client.close(force: true);
  }
}

// ------------------------------------------------------------------ preview
// Lightweight offline text preview for Office documents (docx/xlsx/pptx).
// Not a full renderer: returns readable text or null if unavailable.

String _unescapeXml(String s) => s
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&quot;', '"')
    .replaceAll('&apos;', "'")
    .replaceAll('&amp;', '&');

Archive? _openZip(Uint8List bytes) {
  try {
    return ZipDecoder().decodeBytes(bytes);
  } catch (_) {
    return null;
  }
}

String? _entryText(Archive zip, String name) {
  try {
    final f = zip.findFile(name);
    if (f == null) return null;
    final data = f.readBytes();
    if (data == null) return null;
    return utf8.decode(data, allowMalformed: true);
  } catch (_) {
    return null;
  }
}

String? _docxText(Uint8List bytes) {
  final zip = _openZip(bytes);
  if (zip == null) return null;
  final xml = _entryText(zip, 'word/document.xml');
  if (xml == null) return null;
  final buf = StringBuffer();
  for (final m in RegExp(r'<w:p[ >][\s\S]*?</w:p>|<w:p/>').allMatches(xml)) {
    final para = m.group(0)!;
    final runs = RegExp(r'<w:t[^>]*>([\s\S]*?)</w:t>')
        .allMatches(para)
        .map((r) => _unescapeXml(r.group(1)!))
        .join();
    buf.writeln(runs);
  }
  final out = buf.toString().trim();
  return out.isEmpty ? null : out;
}

String? _xlsxText(Uint8List bytes) {
  final zip = _openZip(bytes);
  if (zip == null) return null;
  final shared = <String>[];
  final sharedXml = _entryText(zip, 'xl/sharedStrings.xml');
  if (sharedXml != null) {
    for (final m in RegExp(r'<si>([\s\S]*?)</si>').allMatches(sharedXml)) {
      shared.add(RegExp(r'<t[^>]*>([\s\S]*?)</t>')
          .allMatches(m.group(1)!)
          .map((t) => _unescapeXml(t.group(1)!))
          .join());
    }
  }
  final sheet = _entryText(zip, 'xl/worksheets/sheet1.xml');
  if (sheet == null) return null;
  final out = StringBuffer();
  for (final row in RegExp(r'<row[^>]*>([\s\S]*?)</row>').allMatches(sheet)) {
    final cells = <String>[];
    for (final c in RegExp(r'<c\b([^>]*)>([\s\S]*?)</c>').allMatches(row.group(1)!)) {
      final attrs = c.group(1)!;
      final inner = c.group(2)!;
      final t = RegExp(r'\bt="([^"]+)"').firstMatch(attrs)?.group(1);
      final v = RegExp(r'<v>([\s\S]*?)</v>').firstMatch(inner)?.group(1);
      String val;
      if (t == 's' && v != null) {
        final i = int.tryParse(v);
        val = (i != null && i < shared.length) ? shared[i] : '';
      } else if (t == 'inlineStr') {
        val = RegExp(r'<t[^>]*>([\s\S]*?)</t>')
            .allMatches(inner)
            .map((x) => _unescapeXml(x.group(1)!))
            .join();
      } else {
        val = v == null ? '' : _unescapeXml(v);
      }
      cells.add(val.replaceAll('\n', ' '));
    }
    if (cells.isNotEmpty) out.writeln(cells.join('  |  '));
  }
  final text = out.toString().trim();
  return text.isEmpty ? null : text;
}

String? _pptxText(Uint8List bytes) {
  final zip = _openZip(bytes);
  if (zip == null) return null;
  final slides = <int, String>{};
  for (final f in zip.files) {
    final m = RegExp(r'^ppt/slides/slide(\d+)\.xml$').firstMatch(f.name);
    if (m != null) slides[int.parse(m.group(1)!)] = f.name;
  }
  if (slides.isEmpty) return null;
  final keys = slides.keys.toList()..sort();
  final buf = StringBuffer();
  for (final n in keys) {
    final xml = _entryText(zip, slides[n]!);
    if (xml == null) continue;
    buf.writeln('— Slide $n —');
    for (final p in RegExp(r'<a:p>[\s\S]*?</a:p>|<a:p/>').allMatches(xml)) {
      final text = RegExp(r'<a:t>([\s\S]*?)</a:t>')
          .allMatches(p.group(0)!)
          .map((t) => _unescapeXml(t.group(1)!))
          .join();
      if (text.trim().isNotEmpty) buf.writeln(text);
    }
    buf.writeln();
  }
  final out = buf.toString().trim();
  return out.isEmpty ? null : out;
}

/// Best-effort readable preview for a downloaded file, or null.
String? buildPreview(String name, Uint8List bytes) {
  final ext = name.contains('.') ? name.split('.').last.toLowerCase() : '';
  String? text;
  try {
    switch (ext) {
      case 'docx':
        text = _docxText(bytes);
      case 'xlsx':
        text = _xlsxText(bytes);
      case 'pptx':
        text = _pptxText(bytes);
      case 'txt':
      case 'csv':
      case 'md':
      case 'json':
      case 'xml':
      case 'log':
        text = utf8.decode(bytes, allowMalformed: true);
    }
  } catch (_) {
    text = null;
  }
  if (text == null) return null;
  const maxChars = 60000;
  if (text.length > maxChars) {
    text = '${text.substring(0, maxChars)}\n\n… (preview truncated)';
  }
  return text.trim().isEmpty ? null : text;
}
