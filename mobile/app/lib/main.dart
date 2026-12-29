import 'dart:isolate';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'wps_core.dart';

const MethodChannel _native = MethodChannel('wps_grab/native');

void main() {
  runApp(const WpsGrabApp());
}

class WpsGrabApp extends StatelessWidget {
  const WpsGrabApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'WPS Grab',
      debugShowCheckedModeBanner: false,
      theme: _buildTheme(Brightness.light),
      darkTheme: _buildTheme(Brightness.dark),
      themeMode: ThemeMode.system,
      home: const GrabPage(),
    );
  }
}

ThemeData _buildTheme(Brightness brightness) {
  final dark = brightness == Brightness.dark;
  final scheme = ColorScheme.fromSeed(
    seedColor: const Color(0xFF0EA5E9),
    brightness: brightness,
  ).copyWith(
    surface: dark ? const Color(0xFF0F172A) : const Color(0xFFF8FAFC),
  );
  final border = dark ? const Color(0xFF334155) : const Color(0xFFCBD5E1);
  return ThemeData(
    colorScheme: scheme,
    scaffoldBackgroundColor: scheme.surface,
    appBarTheme: AppBarTheme(
      backgroundColor: scheme.surface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      centerTitle: false,
    ),
    cardTheme: CardThemeData(
      elevation: 0,
      margin: EdgeInsets.zero,
      color: dark ? const Color(0xFF1E293B) : Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: dark ? const Color(0xFF334155) : const Color(0xFFE2E8F0)),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: dark ? const Color(0xFF16213A) : Colors.white,
      hintStyle: TextStyle(color: scheme.onSurface.withValues(alpha: 0.45)),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
      prefixIconColor: scheme.onSurface.withValues(alpha: 0.55),
      suffixIconColor: scheme.onSurface.withValues(alpha: 0.65),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: BorderSide(color: border),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: BorderSide(color: border),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: BorderSide(color: scheme.primary, width: 1.6),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        side: BorderSide(color: border),
        textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
      ),
    ),
  );
}

enum Phase { idle, loading, done, error }

String _ext(String name) =>
    name.contains('.') ? name.split('.').last.toLowerCase() : '';

bool _isImageName(String name) => const ['png', 'jpg', 'jpeg', 'gif', 'webp', 'bmp']
    .contains(_ext(name));

String _fmtBytes(int n) {
  if (n < 1024) return '$n B';
  if (n < 1024 * 1024) return '${(n / 1024).toStringAsFixed(1)} KB';
  return '${(n / (1024 * 1024)).toStringAsFixed(1)} MB';
}

IconData _iconFor(String name) {
  switch (_ext(name)) {
    case 'doc':
    case 'docx':
    case 'rtf':
    case 'odt':
      return Icons.description_rounded;
    case 'xls':
    case 'xlsx':
    case 'csv':
    case 'ods':
      return Icons.table_chart_rounded;
    case 'ppt':
    case 'pptx':
    case 'odp':
      return Icons.slideshow_rounded;
    case 'pdf':
      return Icons.picture_as_pdf_rounded;
    case 'zip':
    case 'rar':
    case '7z':
    case 'tar':
    case 'gz':
      return Icons.folder_zip_rounded;
    case 'png':
    case 'jpg':
    case 'jpeg':
    case 'gif':
    case 'webp':
    case 'bmp':
      return Icons.image_rounded;
    default:
      return Icons.insert_drive_file_rounded;
  }
}

({String title, IconData icon}) _errorInfo(String kind) => switch (kind) {
      'bad_link' => (title: 'Not a share link', icon: Icons.link_off_rounded),
      'no_download' => (title: 'Download disabled (view-only)', icon: Icons.visibility_rounded),
      'locked' => (title: 'Link is locked', icon: Icons.lock_rounded),
      'not_found' => (title: 'Link is dead', icon: Icons.link_off_rounded),
      'rate_limited' => (title: 'Rate limited', icon: Icons.hourglass_bottom_rounded),
      'server' => (title: 'WPS server error', icon: Icons.cloud_off_rounded),
      'network' => (title: 'Network problem', icon: Icons.wifi_off_rounded),
      'bad_response' => (title: 'Unexpected reply from WPS', icon: Icons.report_gmailerrorred_rounded),
      _ => (title: 'Something went wrong', icon: Icons.error_outline_rounded),
    };

typedef GrabFn = Future<GrabbedFile> Function(
  String key, {
  void Function(String name)? onStart,
  void Function(double fraction)? onProgress,
});

class GrabPage extends StatefulWidget {
  const GrabPage({super.key, this.grabber});

  /// Injected in tests; production uses [grabFile].
  final GrabFn? grabber;

  @override
  State<GrabPage> createState() => _GrabPageState();
}

class _GrabPageState extends State<GrabPage> {
  final TextEditingController _linkCtrl = TextEditingController();

  Phase _phase = Phase.idle;
  GrabbedFile? _file;
  String? _preview;
  double? _progress;
  String? _currentName;
  GrabException? _error;
  int _run = 0;
  bool _busyAction = false;

  @override
  void initState() {
    super.initState();
    _native.setMethodCallHandler(_onNativeCall);
    _checkInitialIntent();
  }

  @override
  void dispose() {
    _native.setMethodCallHandler(null);
    _linkCtrl.dispose();
    super.dispose();
  }

  Future<Object?> _onNativeCall(MethodCall call) async {
    if (call.method == 'onIntent' && call.arguments is String) {
      _handleInput(call.arguments as String);
    }
    return null;
  }

  Future<void> _checkInitialIntent() async {
    String? text;
    try {
      text = await _native.invokeMethod<String>('getInitialIntent');
    } catch (_) {
      text = null;
    }
    if (!mounted || text == null || text.trim().isEmpty) return;
    _handleInput(text);
  }

  Future<void> _paste() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text?.trim();
    if (!mounted || text == null || text.isEmpty) return;
    _linkCtrl.text = text;
    _linkCtrl.selection = TextSelection.collapsed(offset: text.length);
    setState(() {});
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(message),
          behavior: SnackBarBehavior.floating,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        ),
      );
  }

  Future<void> _handleInput(String raw) async {
    final text = raw.trim();
    if (text.isEmpty) return;

    String? key;
    String? link;
    for (final l in extractLinks(text)) {
      final k = parseKey(l);
      if (k != null) {
        key = k;
        link = l;
        break;
      }
    }
    key ??= parseKey(text);

    if (key == null) {
      setState(() {
        _phase = Phase.error;
        _file = null;
        _preview = null;
        _error = GrabException(
          'bad_link',
          "That doesn't look like a WPS / KDocs share link. "
              'Paste one like https://eu.wps.com/cms/docs/d/… or https://www.kdocs.cn/l/…',
        );
      });
      return;
    }

    final shown = link ?? text;
    if (_linkCtrl.text.trim() != shown) _linkCtrl.text = shown;
    FocusScope.of(context).unfocus();

    final run = ++_run;
    setState(() {
      _phase = Phase.loading;
      _file = null;
      _preview = null;
      _error = null;
      _progress = null;
      _currentName = null;
    });

    final grab = widget.grabber ?? grabFile;
    try {
      final file = await grab(
        key,
        onStart: (name) {
          if (mounted && run == _run) setState(() => _currentName = name);
        },
        onProgress: (f) {
          if (mounted && run == _run) setState(() => _progress = f.clamp(0.0, 1.0));
        },
      );

      String? preview;
      if (!_isImageName(file.name)) {
        final name = file.name;
        final bytes = file.bytes;
        try {
          preview = await Isolate.run(() => buildPreview(name, bytes));
        } catch (_) {
          preview = null;
        }
      }
      if (!mounted || run != _run) return;
      setState(() {
        _phase = Phase.done;
        _file = file;
        _preview = preview;
        _progress = 1;
      });
    } on GrabException catch (e) {
      if (!mounted || run != _run) return;
      setState(() {
        _phase = Phase.error;
        _error = e;
      });
    } catch (e) {
      if (!mounted || run != _run) return;
      setState(() {
        _phase = Phase.error;
        _error = GrabException('network', 'Download failed: $e');
      });
    }
  }

  Future<void> _openWith(GrabbedFile file) async {
    try {
      final ok = await _native.invokeMethod<bool>('openWith', {
        'bytes': file.bytes,
        'name': file.name,
        'mime': mimeFor(file.name),
      });
      if (ok != true) _toast('No app on this phone can open ${file.name}');
    } on PlatformException catch (e) {
      _toast("Couldn't open the file: ${e.message ?? e.code}");
    } catch (e) {
      _toast("Couldn't open the file: $e");
    }
  }

  Future<void> _save(GrabbedFile file) async {
    setState(() => _busyAction = true);
    try {
      final where = await _native.invokeMethod<String>('saveToDownloads', {
        'bytes': file.bytes,
        'name': file.name,
        'mime': mimeFor(file.name),
      });
      _toast('Saved to $where');
    } on PlatformException catch (e) {
      _toast("Couldn't save: ${e.message ?? e.code}");
    } catch (e) {
      _toast("Couldn't save: $e");
    } finally {
      if (mounted) setState(() => _busyAction = false);
    }
  }

  Future<void> _share(GrabbedFile file) async {
    try {
      final ok = await _native.invokeMethod<bool>('shareFile', {
        'bytes': file.bytes,
        'name': file.name,
        'mime': mimeFor(file.name),
      });
      if (ok != true) _toast('Nothing on this phone can receive the file');
    } on PlatformException catch (e) {
      _toast("Couldn't share: ${e.message ?? e.code}");
    } catch (e) {
      _toast("Couldn't share: $e");
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                color: scheme.primary,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(Icons.file_download_rounded, size: 20, color: scheme.onPrimary),
            ),
            const SizedBox(width: 10),
            const Text('WPS Grab', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 21)),
          ],
        ),
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 28),
          children: [
            _inputCard(),
            const SizedBox(height: 16),
            if (_phase == Phase.idle) _idleCard(),
            if (_phase == Phase.loading) _loadingCard(),
            if (_phase == Phase.error) _errorCard(),
            if (_phase == Phase.done && _file != null) _resultCard(_file!),
          ],
        ),
      ),
    );
  }

  Widget _inputCard() {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final busy = _phase == Phase.loading;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Share link',
              style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 4),
            Text(
              'Paste a WPS / KDocs link — the real document is downloaded, no WPS app or login.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurface.withValues(alpha: 0.65),
                height: 1.35,
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _linkCtrl,
              minLines: 1,
              maxLines: 4,
              keyboardType: TextInputType.url,
              autocorrect: false,
              enableSuggestions: false,
              textInputAction: TextInputAction.go,
              onSubmitted: _handleInput,
              decoration: InputDecoration(
                hintText: 'https://eu.wps.com/cms/docs/d/…',
                prefixIcon: const Icon(Icons.link_rounded),
                suffixIcon: IconButton(
                  tooltip: 'Paste from clipboard',
                  icon: const Icon(Icons.content_paste_rounded),
                  onPressed: busy ? null : _paste,
                ),
              ),
            ),
            const SizedBox(height: 12),
            FilledButton.icon(
              onPressed: busy ? null : () => _handleInput(_linkCtrl.text),
              icon: busy
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2.2),
                    )
                  : const Icon(Icons.download_rounded),
              label: Text(busy ? 'Grabbing…' : 'Grab document'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _idleCard() {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    Widget row(IconData icon, String text) => Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 1),
                child: Icon(icon, size: 19, color: scheme.primary),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  text,
                  style: theme.textTheme.bodyMedium?.copyWith(height: 1.4),
                ),
              ),
            ],
          ),
        );
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'How to use it on your phone',
              style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 12),
            row(
              Icons.open_in_new_rounded,
              "Tap a WPS link anywhere → pick WPS Grab in the 'Open with' chooser. "
              'The file opens and previews right here.',
            ),
            row(
              Icons.ios_share_rounded,
              'Or share a link from WhatsApp / any app to WPS Grab.',
            ),
            row(
              Icons.settings_suggest_rounded,
              "Links opening straight in the browser? Allow 'Open by default' for WPS Grab "
              'in Android Settings → Apps → WPS Grab.',
            ),
          ],
        ),
      ),
    );
  }

  Widget _loadingCard() {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final name = _currentName;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2.5),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    name == null ? 'Resolving link…' : 'Downloading $name',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: LinearProgressIndicator(
                value: name == null ? null : _progress,
                minHeight: 6,
              ),
            ),
            if (_progress != null) ...[
              const SizedBox(height: 8),
              Text(
                '${(_progress! * 100).round()}%',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurface.withValues(alpha: 0.6),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _errorCard() {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final err = _error!;
    final info = _errorInfo(err.kind);
    return Card(
      color: scheme.errorContainer,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: scheme.error.withValues(alpha: 0.35)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(info.icon, color: scheme.onErrorContainer),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    info.title,
                    style: theme.textTheme.titleMedium?.copyWith(
                      color: scheme.onErrorContainer,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: scheme.onErrorContainer.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    err.kind,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: scheme.onErrorContainer.withValues(alpha: 0.8),
                      fontFamily: 'monospace',
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Text(
              err.message,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: scheme.onErrorContainer,
                height: 1.4,
              ),
            ),
            if (err.kind != 'bad_link') ...[
              const SizedBox(height: 14),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: scheme.onErrorContainer,
                  side: BorderSide(color: scheme.onErrorContainer.withValues(alpha: 0.4)),
                ),
                onPressed: () => _handleInput(_linkCtrl.text),
                icon: const Icon(Icons.refresh_rounded),
                label: const Text('Try again'),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _resultCard(GrabbedFile file) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final preview = _preview;
    final ext = _ext(file.name);
    final isImage = _isImageName(file.name);
    final muted = scheme.onSurface.withValues(alpha: 0.62);

    Widget previewBox(Widget child) => Container(
          width: double.infinity,
          constraints: const BoxConstraints(maxHeight: 380),
          decoration: BoxDecoration(
            color: scheme.surfaceContainerHighest.withValues(alpha: 0.45),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.5)),
          ),
          child: child,
        );

    Widget noPreview() {
      final String msg;
      switch (ext) {
        case 'pdf':
          msg = "PDF preview isn't built in. Tap Open with… and pick your PDF viewer, WPS or Chrome.";
        case 'zip':
        case 'rar':
        case '7z':
        case 'tar':
        case 'gz':
          msg = 'This is an archive. Save it to Downloads or open it with a file manager.';
        default:
          msg = 'No in-app preview for .${ext.isEmpty ? 'bin' : ext} files. '
              'Use Open with… to open it in another app.';
      }
      return previewBox(
        Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.info_outline_rounded, size: 20, color: muted),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  msg,
                  style: theme.textTheme.bodyMedium?.copyWith(color: muted, height: 1.4),
                ),
              ),
            ],
          ),
        ),
      );
    }

    final mono = const ['xlsx', 'xls', 'csv', 'tsv', 'ods'].contains(ext);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      width: 48,
                      height: 48,
                      decoration: BoxDecoration(
                        color: scheme.primaryContainer,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Icon(_iconFor(file.name), color: scheme.onPrimaryContainer),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            file.name,
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w700,
                              height: 1.25,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            '${_fmtBytes(file.bytes.length)}  ·  grabbed from ${file.key}',
                            style: theme.textTheme.bodySmall?.copyWith(color: muted),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                if (isImage)
                  ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 360),
                      child: Image.memory(
                        file.bytes,
                        fit: BoxFit.contain,
                        errorBuilder: (_, _, _) => noPreview(),
                      ),
                    ),
                  )
                else if (preview != null) ...[
                  Row(
                    children: [
                      Icon(Icons.article_rounded, size: 18, color: scheme.primary),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'In-app preview (text)',
                          style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  previewBox(
                    SingleChildScrollView(
                      padding: const EdgeInsets.all(14),
                      child: SelectableText(
                        preview,
                        style: TextStyle(
                          fontSize: mono ? 13 : 14.5,
                          height: 1.5,
                          fontFamily: mono ? 'monospace' : null,
                          color: scheme.onSurface,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Plain-text preview — tap Open with… for the full layout, or Save to keep the original file.',
                    style: theme.textTheme.bodySmall?.copyWith(color: muted, height: 1.35),
                  ),
                ] else
                  noPreview(),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            FilledButton.icon(
              onPressed: () => _openWith(file),
              icon: const Icon(Icons.open_in_new_rounded, size: 19),
              label: const Text('Open with…'),
            ),
            OutlinedButton.icon(
              onPressed: _busyAction ? null : () => _save(file),
              icon: const Icon(Icons.download_rounded, size: 19),
              label: const Text('Save to Downloads'),
            ),
            OutlinedButton.icon(
              onPressed: _busyAction ? null : () => _share(file),
              icon: const Icon(Icons.share_rounded, size: 19),
              label: const Text('Share'),
            ),
          ],
        ),
      ],
    );
  }
}
