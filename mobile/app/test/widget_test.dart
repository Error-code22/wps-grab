import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:wps_grab/main.dart';
import 'package:wps_grab/wps_core.dart';

void main() {
  testWidgets('rejects text that is not a WPS share link', (tester) async {
    var called = false;
    await tester.pumpWidget(MaterialApp(
      home: GrabPage(grabber: (key, {onStart, onProgress}) async {
        called = true;
        return GrabbedFile(key: key, name: 'x.txt', bytes: Uint8List(0));
      }),
    ));

    await tester.enterText(find.byType(TextField), 'https://example.com/not-a-share-link');
    await tester.tap(find.text('Grab document'));
    await tester.pump();

    expect(called, isFalse);
    expect(find.text('Not a share link'), findsOneWidget);
    expect(find.text('bad_link'), findsOneWidget);
  });

  testWidgets('shows classified errors from the downloader', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: GrabPage(grabber: (key, {onStart, onProgress}) async {
        throw GrabException('no_download', 'WPS gave no download URL: the owner disabled it');
      }),
    ));

    await tester.enterText(find.byType(TextField), 'https://www.kdocs.cn/l/cbExampleKey0001');
    await tester.tap(find.text('Grab document'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('Download disabled (view-only)'), findsOneWidget);
    expect(find.text('WPS gave no download URL: the owner disabled it'), findsOneWidget);
    expect(find.text('Try again'), findsOneWidget);
  });

  testWidgets('grabs a link, shows progress, then the result + actions', (tester) async {
    // 1x1 transparent PNG - image files skip the preview isolate.
    final png = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==');
    final completer = Completer<GrabbedFile>();
    await tester.pumpWidget(MaterialApp(
      home: GrabPage(grabber: (key, {onStart, onProgress}) {
        onStart?.call('photo.png');
        onProgress?.call(0.5);
        return completer.future;
      }),
    ));

    await tester.enterText(
        find.byType(TextField), 'Look https://eu.wps.com/cms/docs/d/cbExampleKey0001?refer=wa thanks');
    await tester.tap(find.text('Grab document'));
    await tester.pump();

    expect(find.text('Downloading photo.png'), findsOneWidget);
    expect(find.text('50%'), findsOneWidget);
    expect(find.text('Grabbing…'), findsOneWidget);

    completer.complete(GrabbedFile(
      key: 'cbExampleKey0001',
      name: 'photo.png',
      bytes: png,
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('photo.png'), findsOneWidget);
    expect(find.textContaining('grabbed from cbExampleKey0001'), findsOneWidget);
    expect(find.text('Open with…'), findsOneWidget);
    expect(find.text('Save to Downloads'), findsOneWidget);
    expect(find.text('Share'), findsOneWidget);
  });
}
