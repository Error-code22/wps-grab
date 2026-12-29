// Offline tests for the WPS Grab core (no internet needed: local fake server).
//
// Run with:  flutter test
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wps_grab/wps_core.dart';

typedef Handler = Future<void> Function(HttpRequest req, String base);

Future<HttpServer> serve(Handler handler) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final base = 'http://127.0.0.1:${server.port}';
  server.listen((req) async {
    try {
      await handler(req, base);
    } catch (_) {
      try {
        await req.response.close();
      } catch (_) {}
    }
  });
  return server;
}

Uint8List zipOf(Map<String, String> entries) {
  final archive = Archive();
  entries.forEach((name, content) {
    archive.add(ArchiveFile.string(name, content));
  });
  return ZipEncoder().encodeBytes(archive);
}

void main() {
  group('link parsing', () {
    test('parseKey accepts every WPS/KDocs link shape', () {
      expect(parseKey('https://eu.wps.com/cms/docs/d/cbExampleKey0001?refer=whatsapp'),
          'cbExampleKey0001');
      expect(parseKey('https://ap.wps.com/cms/docs/d/abc12345'), 'abc12345');
      expect(parseKey('https://www.kdocs.cn/l/cbExampleKey0002'), 'cbExampleKey0002');
      expect(parseKey('https://kdocs.cn/view/l/cbExampleKey0003'), 'cbExampleKey0003');
      expect(parseKey('  https://www.kdocs.cn/l/abcdef_1-2  '), 'abcdef_1-2');
      // scheme-less paste and bare key
      expect(parseKey('kdocs.cn/l/abc12345'), 'abc12345');
      expect(parseKey('cbExampleKey0001'), 'cbExampleKey0001');
    });

    test('parseKey rejects non-WPS hosts and garbage', () {
      expect(parseKey('https://example.com/l/abcdefg'), isNull);
      expect(parseKey('https://www.kdocs.cn/l/'), isNull);
      expect(parseKey('https://www.kdocs.cn/l/ab'), isNull);
      expect(parseKey('hello world'), isNull);
      expect(parseKey(''), isNull);
      expect(parseKey('https://eu.wps.com/cms/docs/d/'), isNull);
    });

    test('extractLinks finds links inside shared text and trims punctuation', () {
      final links = extractLinks(
        'Look at this: https://eu.wps.com/cms/docs/d/key12345, thanks! '
        'And (https://www.kdocs.cn/l/abc12345).',
      );
      expect(links, [
        'https://eu.wps.com/cms/docs/d/key12345',
        'https://www.kdocs.cn/l/abc12345',
      ]);
    });

    test('isWpsHost covers wps.com, kdocs.cn and wps.cn', () {
      expect(isWpsHost('eu.wps.com'), isTrue);
      expect(isWpsHost('www.kdocs.cn'), isTrue);
      expect(isWpsHost('kdocs.cn'), isTrue);
      expect(isWpsHost('evilwps.com'), isFalse);
      expect(isWpsHost('kdocs.cn.evil.com'), isFalse);
    });
  });

  group('filenames and mime types', () {
    test('filenameFromDisposition handles quoted and RFC 5987 names', () {
      expect(filenameFromDisposition('attachment; filename="My Report.docx"'), 'My Report.docx');
      expect(
        filenameFromDisposition("attachment; filename*=UTF-8''%E4%B8%AD%E6%96%87.docx"),
        '中文.docx',
      );
      expect(filenameFromDisposition('attachment; filename=plain.pdf'), 'plain.pdf');
      expect(filenameFromDisposition(null), isNull);
      expect(filenameFromDisposition(''), isNull);
    });

    test('sanitizeFilename strips path separators and control characters', () {
      expect(sanitizeFilename('a/b:c?.docx'), 'a_b_c_.docx');
      expect(sanitizeFilename('  ..  '), 'document.bin');
      expect(sanitizeFilename('', 'fallback.bin'), 'fallback.bin');
      expect(sanitizeFilename('Report 2026.pdf'), 'Report 2026.pdf');
    });

    test('mimeFor maps document extensions', () {
      expect(mimeFor('a.docx'), contains('wordprocessingml'));
      expect(mimeFor('a.xlsx'), contains('spreadsheetml'));
      expect(mimeFor('a.pptx'), contains('presentationml'));
      expect(mimeFor('a.pdf'), 'application/pdf');
      expect(mimeFor('a.unknown'), 'application/octet-stream');
    });
  });

  group('in-app preview', () {
    test('docx: paragraphs, runs and XML entities', () {
      final bytes = zipOf({
        'word/document.xml': '<w:document><w:body>'
            '<w:p><w:r><w:t>Hello </w:t></w:r><w:r><w:t>world</w:t></w:r></w:p>'
            '<w:p><w:r><w:t>Second &amp; line</w:t></w:r></w:p>'
            '</w:body></w:document>',
      });
      expect(buildPreview('doc.docx', bytes), 'Hello world\nSecond & line');
    });

    test('xlsx: shared strings and cell values', () {
      final bytes = zipOf({
        'xl/sharedStrings.xml': '<sst><si><t>Name</t></si><si><t>Alice</t></si></sst>',
        'xl/worksheets/sheet1.xml': '<worksheet><sheetData>'
            '<row><c t="s"><v>0</v></c><c t="s"><v>1</v></c></row>'
            '<row><c><v>42</v></c></row>'
            '</sheetData></worksheet>',
      });
      expect(buildPreview('budget.xlsx', bytes), 'Name  |  Alice\n42');
    });

    test('pptx: slides in numeric order', () {
      final bytes = zipOf({
        'ppt/slides/slide2.xml': '<p:sld><a:p><a:r><a:t>Second slide</a:t></a:r></a:p></p:sld>',
        'ppt/slides/slide1.xml': '<p:sld><a:p><a:r><a:t>First slide</a:t></a:r></a:p></p:sld>',
      });
      final preview = buildPreview('deck.pptx', bytes)!;
      expect(preview.indexOf('First slide'), lessThan(preview.indexOf('Second slide')));
      expect(preview, contains('Slide 1'));
      expect(preview, contains('Slide 2'));
    });

    test('preview can be computed in a background isolate (as the UI does)', () async {
      final bytes = Uint8List.fromList(utf8.encode('isolate ok'));
      final text = await Isolate.run(() => buildPreview('a.txt', bytes));
      expect(text, 'isolate ok');
    });

    test('plain text, images, PDF and broken files', () {
      expect(buildPreview('notes.txt', Uint8List.fromList(utf8.encode('hi there'))), 'hi there');
      expect(buildPreview('pic.png', Uint8List.fromList([137, 80, 78, 71])), isNull);
      expect(buildPreview('doc.pdf', Uint8List.fromList(utf8.encode('%PDF-1.4'))), isNull);
      expect(buildPreview('broken.docx', Uint8List.fromList([1, 2, 3, 4])), isNull);
    });
  });

  group('grabFile against fake WPS server', () {
    late HttpServer server;
    tearDown(() async => server.close(force: true));

    test('good link: resolves JSON API, downloads file, reports name/progress', () async {
      final payload = List<int>.generate(20000, (i) => i % 251);
      String? apiReferer;
      String? apiUa;
      await serve((req, base) async {
        if (req.uri.path == '/api/office/file/cbExampleKey0001/download') {
          apiReferer = req.headers.value('referer');
          apiUa = req.headers.value('user-agent');
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode({
            'download_url': '$base/file/cbExampleKey0001?sig=abc',
          }));
          await req.response.close();
        } else if (req.uri.path == '/file/cbExampleKey0001') {
          expect(req.headers.value('referer'), '$base/l/cbExampleKey0001');
          req.response.headers.set(
            'content-disposition',
            "attachment; filename*=UTF-8''My%20Report.docx",
          );
          req.response.headers.contentType = ContentType('application', 'octet-stream');
          req.response.contentLength = payload.length;
          req.response.add(payload);
          await req.response.close();
        } else {
          req.response.statusCode = 404;
          await req.response.close();
        }
      }).then((s) => server = s);
      final base = 'http://127.0.0.1:${server.port}';

      String? started;
      final progress = <double>[];
      final file = await grabFile(
        'cbExampleKey0001',
        apiBase: base,
        onStart: (n) => started = n,
        onProgress: progress.add,
      );

      expect(file.key, 'cbExampleKey0001');
      expect(file.name, 'My Report.docx');
      expect(file.bytes, payload);
      expect(started, 'My Report.docx');
      expect(progress, isNotEmpty);
      expect(progress.last, closeTo(1.0, 0.0001));
      expect(apiReferer, '$base/l/cbExampleKey0001');
      expect(apiUa, contains('Mozilla/5.0'));
    });

    Future<GrabException> grabError(Handler handler, {String key = 'testKey12345'}) async {
      server = await serve(handler);
      final base = 'http://127.0.0.1:${server.port}';
      try {
        await grabFile(key, apiBase: base);
      } on GrabException catch (e) {
        return e;
      }
      fail('expected a GrabException');
    }

    test('view-only link (no download_url) -> no_download', () async {
      final e = await grabError((req, base) async {
        req.response.headers.contentType = ContentType.json;
        req.response.write('{"result":"ok","fileinfo":{"fname":"secret.docx"}}');
        await req.response.close();
      });
      expect(e.kind, 'no_download');
      expect(e.message, contains('view-only'));
    });

    test('403 permissionDenied -> locked with server note', () async {
      final e = await grabError((req, base) async {
        req.response.statusCode = 403;
        req.response.headers.contentType = ContentType.json;
        req.response.write('{"result":"permissionDenied"}');
        await req.response.close();
      });
      expect(e.kind, 'locked');
      expect(e.message, contains('permissionDenied'));
    });

    test('401 userNotLogin -> locked', () async {
      final e = await grabError((req, base) async {
        req.response.statusCode = 401;
        req.response.headers.contentType = ContentType.json;
        req.response.write('{"result":"userNotLogin"}');
        await req.response.close();
      });
      expect(e.kind, 'locked');
    });

    test('404 fileNotFound -> not_found', () async {
      final e = await grabError((req, base) async {
        req.response.statusCode = 404;
        req.response.headers.contentType = ContentType.json;
        req.response.write('{"result":"fileNotFound"}');
        await req.response.close();
      });
      expect(e.kind, 'not_found');
      expect(e.message, contains('dead'));
    });

    test('429 -> rate_limited', () async {
      final e = await grabError((req, base) async {
        req.response.statusCode = 429;
        req.response.write('slow down');
        await req.response.close();
      });
      expect(e.kind, 'rate_limited');
    });

    test('500 -> server', () async {
      final e = await grabError((req, base) async {
        req.response.statusCode = 500;
        req.response.write('<h1>Internal error</h1>');
        await req.response.close();
      });
      expect(e.kind, 'server');
      expect(e.message, contains('HTTP 500'));
    });

    test('HTML 200 at API -> bad_response (login/captcha page)', () async {
      final e = await grabError((req, base) async {
        req.response.headers.contentType = ContentType.html;
        req.response.write('<html><body>Please log in</body></html>');
        await req.response.close();
      });
      expect(e.kind, 'bad_response');
      expect(e.message, contains('captcha'));
    });

    test('signed download URL expired (403) -> locked', () async {
      final e = await grabError((req, base) async {
        if (req.uri.path.startsWith('/api/office/file/')) {
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode({'download_url': '$base/file/expired'}));
        } else {
          req.response.statusCode = 403;
          req.response.write('{"result":"expired"}');
        }
        await req.response.close();
      });
      expect(e.kind, 'locked');
      expect(e.message, contains('expired'));
    });

    test('download URL returning an HTML page -> bad_response', () async {
      final e = await grabError((req, base) async {
        if (req.uri.path.startsWith('/api/office/file/')) {
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode({'download_url': '$base/file/page'}));
        } else {
          req.response.headers.contentType = ContentType.html;
          req.response.write('<html>captcha</html>');
        }
        await req.response.close();
      });
      expect(e.kind, 'bad_response');
      expect(e.message, contains('web page'));
    });

    test('truncated download -> network error, never a silent partial file', () async {
      server = await serve((req, base) async {
        if (req.uri.path.startsWith('/api/office/file/')) {
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode({'download_url': '$base/file/short'}));
          await req.response.close();
        } else {
          req.response.contentLength = 100000;
          req.response.add(List<int>.filled(1000, 7));
          req.response.detachSocket().then((s) => s.destroy());
        }
      });
      final base = 'http://127.0.0.1:${server.port}';
      await expectLater(
        grabFile('testKey12345', apiBase: base),
        throwsA(isA<GrabException>().having((e) => e.kind, 'kind', 'network')),
      );
    });

    test('unreachable server -> network error', () async {
      server = await serve((req, base) async {
        req.response.close();
      });
      final deadBase = 'http://127.0.0.1:${server.port}';
      await server.close(force: true);
      await expectLater(
        grabFile('testKey12345', apiBase: deadBase),
        throwsA(isA<GrabException>().having((e) => e.kind, 'kind', 'network')),
      );
      // tearDown closes again; ignore
      server = await serve((req, base) async {});
    });
  });
}
