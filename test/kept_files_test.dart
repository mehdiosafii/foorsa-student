// ignore_for_file: depend_on_referenced_packages
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fake_async/fake_async.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:foorsa_student/src/config.dart';
import 'package:foorsa_student/src/kept_files.dart';
import 'package:foorsa_student/src/shell_page.dart';
import 'package:foorsa_student/src/web_view_touch.dart';
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

const _tag = 'mfk3x9ab-2f1c8d5e-0b7a-4c55-9d5e-1a2b3c4d5e6f';
const _other = 'mfk3y0cd-7a6b5c4d-1111-4222-8333-444455556666';

class _Folders extends Fake with MockPlatformInterfaceMixin implements PathProviderPlatform {
  _Folders(this.root);
  final Directory root;
  @override
  Future<String?> getTemporaryPath() async => (Directory('${root.path}/cache')..createSync(recursive: true)).path;
  @override
  Future<String?> getApplicationSupportPath() async => (Directory('${root.path}/files')..createSync(recursive: true)).path;
}

class _Picker extends Fake with MockPlatformInterfaceMixin implements ImagePickerPlatform {
  /// What the library brings, once the student has chosen.
  Completer<List<XFile>> library = Completer();
  final lost = <LostDataResponse>[];
  int asked = 0;

  @override
  Future<List<XFile>> getMultiImageWithOptions({MultiImagePickerOptions options = const MultiImagePickerOptions()}) => library.future;

  @override
  Future<LostDataResponse> getLostData() async {
    asked++;
    return lost.isEmpty ? LostDataResponse.empty() : lost.removeAt(0);
  }
}

/// The app deletes its copies without holding anybody up; a busy machine takes its time over it.
Future<void> _gone(Iterable<File> files) async {
  for (var i = 0; i < 500 && files.any((file) => file.existsSync()); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  late Directory root;
  late _Picker picker;
  File copy(String name, [String text = '']) => File('${root.path}/cache/$name')
    ..createSync(recursive: true)
    ..writeAsStringSync(text.isEmpty ? name : text);
  KeptFile kept(File file) => (name: file.uri.pathSegments.last, path: file.path);

  setUp(() {
    root = Directory.systemTemp.createTempSync('kept-files');
    PathProviderPlatform.instance = _Folders(root);
    ImagePickerPlatform.instance = picker = _Picker();
  });
  tearDown(() => root.deleteSync(recursive: true));

  test('only a tag the portal makes is one', () {
    expect(keptTag(_tag), _tag);
    for (final odd in [null, 7, '', 'short', '../../etc/passwd', '$_tag\n', 'x' * 81]) {
      expect(keptTag(odd), isNull, reason: '$odd');
    }
  });

  test('what was picked is there for the page that asks by its tag, file by file, until it says so', () async {
    final app = KeptFiles();
    addTearDown(app.dispose);
    final photos = [copy('IMG_1.jpg', 'one'), copy('IMG_2.jpg', 'two')];

    expect(app.look(_tag), {'state': 'none'});
    app.opened(_tag);
    expect(app.look(_tag), {'state': 'open'});
    app.picked(_tag, [for (final photo in photos) kept(photo)]);
    expect(app.look(_tag), {
      'state': 'ready',
      'kept': [{'name': 'IMG_1.jpg', 'mime': 'image/jpeg'}, {'name': 'IMG_2.jpg', 'mime': 'image/jpeg'}],
    });
    expect(app.look(_other), {'state': 'none'}, reason: 'another pick says nothing about this one');
    expect(await app.take(_other, 0), isNull);
    // The bridge may hand a number over either way.
    expect(await app.take(_tag, 0), {'name': 'IMG_1.jpg', 'mime': 'image/jpeg', 'dataUrl': 'data:image/jpeg;base64,${base64Encode(utf8.encode('one'))}'});
    expect((await app.take(_tag, 1.0))?['name'], 'IMG_2.jpg');
    for (final index in [2, -1, null, '0']) {
      expect(await app.take(_tag, index), isNull, reason: '$index');
    }

    app.done(_other);
    expect(app.look(_tag)['state'], 'ready');
    app.done(_tag);
    expect(app.look(_tag), {'state': 'none'});
    await _gone(photos);
    expect(photos.any((photo) => photo.existsSync()), isFalse, reason: 'the app keeps no copy of a paper');
  });

  test('a cancel and a scan are answered as such', () {
    final app = KeptFiles();
    addTearDown(app.dispose);
    app.picked(_tag, const []);
    expect(app.look(_tag), {'state': 'cancelled'});
    final scan = {'files': [{'name': 'scan-page-1.jpg', 'dataUrl': 'data:image/jpeg;base64,AAAA'}], 'engine': 'avfoundation_vision'};
    app.scanned(_tag, scan);
    expect(app.look(_tag), {'state': 'ready'});
    expect(app.scan(_tag), same(scan));
    expect(app.scan(_other), isNull);
    app.scanned(_tag, {'cancelled': true});
    expect(app.look(_tag), {'state': 'cancelled'});
  });

  test('a file that is not a copy of the app’s is never deleted', () async {
    final outside = Directory('/var/tmp').createTempSync('kept-files');
    addTearDown(() => outside.deleteSync(recursive: true));
    final original = File('${outside.path}/passport.pdf')..writeAsStringSync('mine');
    // They go in order, so once the last is gone the two before it have been passed over.
    final last = copy('last.jpg');
    final app = KeptFiles()..picked(_tag, [
      kept(original),
      (name: 'x.pdf', path: '${root.path}/../../../var/tmp/${outside.uri.pathSegments.reversed.elementAt(1)}/passport.pdf'),
      kept(last),
    ]);
    app.done(_tag);
    await _gone([last]);
    expect(last.existsSync(), isFalse);
    expect(original.existsSync(), isTrue);
  });

  test('a new pick lets the one before go, and nothing is kept past fifteen minutes', () {
    fakeAsync((time) {
      final app = KeptFiles()..opened(_other);
      time.elapse(const Duration(hours: 1));
      expect(app.look(_other), {'state': 'open'}, reason: 'the student is still choosing');
      app.picked(_other, [(name: 'a.jpg', path: '/nowhere/a.jpg')]);
      app.opened(_tag);
      expect(app.look(_other), {'state': 'none'});
      app.picked(_tag, [(name: 'b.jpg', path: '/nowhere/b.jpg')]);
      time.elapse(KeptFiles.keepFor - const Duration(seconds: 1));
      expect(app.look(_tag)['state'], 'ready');
      time.elapse(const Duration(seconds: 1));
      expect(app.look(_tag), {'state': 'none'});
    });
  });

  test('a pick open while Android closes the app is found again, for fifteen minutes', () async {
    expect(await OpenPick.read(), isNull);
    final page = Uri.parse('https://student.foorsa.ma/documents?section=file');
    await OpenPick(tag: _tag, mode: 'photo', page: page).write();
    final found = await OpenPick.read();
    expect((found?.tag, found?.mode, found?.page), (_tag, 'photo', page));

    final note = File('${root.path}/files/open-pick.json');
    final said = jsonDecode(note.readAsStringSync()) as Map<String, dynamic>;
    note.writeAsStringSync(jsonEncode({...said, 'at': (said['at'] as int) - const Duration(minutes: 16).inMilliseconds}));
    expect(await OpenPick.read(), isNull);
    note.writeAsStringSync('not a note');
    expect(await OpenPick.read(), isNull);
    await OpenPick.clear();
    expect(note.existsSync(), isFalse);
    await OpenPick.clear();
  });

  test('image_picker is asked until it has copied the photos, and they come in the phone’s order', () {
    fakeAsync((time) {
      picker.lost.addAll([
        LostDataResponse.empty(),
        LostDataResponse.empty(),
        LostDataResponse(file: XFile('/c/IMG_8.jpg'), type: RetrieveType.image, files: [XFile('/c/IMG_9.jpg'), XFile('/c/IMG_8.jpg')]),
      ]);
      List<KeptFile>? found;
      lostPhotos().then((files) => found = files);
      time.elapse(const Duration(milliseconds: 1500));
      expect(found, isNull);
      time.elapse(const Duration(seconds: 1));
      expect(found?.map((file) => file.name), ['IMG_8.jpg', 'IMG_9.jpg']);

      // Cancelled in the library, or nothing came: it does not wait for ever.
      found = null;
      picker.asked = 0;
      lostPhotos().then((files) => found = files);
      time.elapse(const Duration(seconds: 9));
      expect(found, isEmpty);
      expect(picker.asked, 10);

      found = null;
      picker.lost.add(LostDataResponse(exception: PlatformException(code: 'no_valid_image_uri'), type: RetrieveType.image));
      lostPhotos().then((files) => found = files);
      time.flushMicrotasks();
      expect(found, isEmpty);
    });
  });

  test('the app Android closed behind a pick takes it up when it starts again', () async {
    final page = Uri.parse(AppConfig.baseUrl).resolve('/documents');
    OpenPick pick(String mode) => OpenPick(tag: _tag, mode: mode, page: page);
    void left(File file) => picker.lost.add(LostDataResponse(file: XFile(file.path), type: RetrieveType.image, files: [XFile(file.path)]));

    // Photos: the page that asks early is told to wait.
    final app = KeptFiles();
    addTearDown(app.dispose);
    await pick('photo').write();
    left(copy('IMG_1.jpg', 'one'));
    final photos = app.takeUp(pick('photo'));
    expect(app.look(_tag), {'state': 'open'});
    await photos;
    expect(app.look(_tag), {'state': 'ready', 'kept': [{'name': 'IMG_1.jpg', 'mime': 'image/jpeg'}]});
    expect(await OpenPick.read(), isNull, reason: 'once');

    // The phone's own camera app: answered as the scan the page asked for.
    left(copy('IMG_2.jpg', 'two'));
    await app.takeUp(pick('camera'));
    expect(app.look(_tag), {'state': 'ready'});
    expect((app.scan(_tag)?['files'] as List).single['dataUrl'], endsWith(base64Encode(utf8.encode('two'))));

    // The Files app leaves nothing: said at once, image_picker not asked.
    picker.asked = 0;
    await app.takeUp(pick('file'));
    expect(app.look(_tag), {'state': 'none'});
    expect(picker.asked, 0);
  });

  test('what a closed app left never takes the place of a newer pick', () {
    fakeAsync((time) {
      final app = KeptFiles();
      app.takeUp(OpenPick(tag: _other, mode: 'photo', page: Uri.parse(AppConfig.baseUrl)));
      app.opened(_tag);
      time.elapse(const Duration(seconds: 30));
      expect(app.look(_tag), {'state': 'open'});
      expect(app.look(_other), {'state': 'none'});
    });
  });

  // The real shell and the iOS web view plugin, with only the native channels simulated
  // (web_view_process_recovery_test.dart).
  group('in the shell', () {
    final page = Uri.parse(AppConfig.baseUrl).resolve('/documents?section=file');
    late String url;
    final views = <int>[];
    String channel() => 'com.pichillilorenzo/flutter_inappwebview_${views.last}';

    Future<ByteData?> send(WidgetTester tester, String event, Map<String, dynamic> data) {
      final answered = Completer<ByteData?>();
      tester.binding.defaultBinaryMessenger.handlePlatformMessage(
          channel(), const StandardMethodCodec().encodeMethodCall(MethodCall(event, data)), answered.complete);
      return answered.future;
    }

    /// What the page is answered by one of the app's handlers.
    Future<Object?> ask(WidgetTester tester, String handler, List<Object?> args) async {
      final reply = await send(tester, 'onCallJsHandler', {'handlerName': handler, 'args': jsonEncode(args)});
      return jsonDecode(const StandardMethodCodec().decodeEnvelope(reply!) as String);
    }

    Future<void> open(WidgetTester tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      useUnblockedWebViewTouches();
      PackageInfo.setMockInitialValues(appName: 'Test', packageName: 'test', version: '1', buildNumber: '1', buildSignature: '');
      url = '$page';
      views.clear();
      final messenger = tester.binding.defaultBinaryMessenger;
      rootBundle.evict('assets/biometric_session.js');
      messenger.setMockMessageHandler('flutter/assets', (message) async => null);
      messenger.setMockMethodCallHandler(SystemChannels.platform_views, (call) async {
        if (call.method != 'create') return null;
        views.add(call.arguments['id'] as int);
        messenger.setMockMethodCallHandler(MethodChannel(channel()), (call) async => switch (call.method) { 'getUrl' => url, 'loadUrl' => true, _ => null });
        return null;
      });
      await tester.pumpWidget(const MaterialApp(home: ShellPage(webViewDelay: Duration(milliseconds: 1))));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump(const Duration(seconds: 2));
      expect(views, hasLength(1));
      await send(tester, 'onUpdateVisitedHistory', {'url': '$page'});
      await tester.pump();
    }

    Future<void> close(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 30));
      debugDefaultTargetPlatformOverride = null;
    }

    testWidgets('photos chosen for a page the phone closed meanwhile are there for the next one', (tester) async {
      await open(tester);
      picker.library = Completer(); // On the test's own clock.
      final photos = [copy('IMG_1.jpg', 'one'), copy('IMG_2.jpg', 'two')];
      final forTheOldPage = ask(tester, 'FoorsaShellPickFile', ['photo', true, _tag]);
      await tester.pump();
      await send(tester, 'onWebContentProcessDidTerminate', {});
      await tester.pump();

      expect(await ask(tester, 'FoorsaShellKeptFiles', [_tag, 'look']), {'state': 'open'});
      picker.library.complete([for (final photo in photos) XFile(photo.path)]);
      await tester.pump();
      final names = [{'name': 'IMG_1.jpg', 'mime': 'image/jpeg'}, {'name': 'IMG_2.jpg', 'mime': 'image/jpeg'}];
      expect(await forTheOldPage, {'kept': names}, reason: 'names alone: ten photos never cross at once');
      expect(await ask(tester, 'FoorsaShellKeptFiles', [_tag, 'look']), {'state': 'ready', 'kept': names});

      await tester.runAsync(() async {
        for (final (index, text) in ['one', 'two'].indexed) {
          final taken = await ask(tester, 'FoorsaShellKeptFiles', [_tag, 'take', index]) as Map;
          expect(taken['dataUrl'], 'data:image/jpeg;base64,${base64Encode(utf8.encode(text))}');
        }
        // Another site's page, or a tag that is none, is told nothing.
        url = 'https://example.com/';
        expect(await ask(tester, 'FoorsaShellKeptFiles', [_tag, 'look']), isNull);
        url = '$page';
        expect(await ask(tester, 'FoorsaShellKeptFiles', ['1', 'look']), isNull);

        expect(await ask(tester, 'FoorsaShellKeptFiles', [_tag, 'done']), isNull);
        expect(await ask(tester, 'FoorsaShellKeptFiles', [_tag, 'look']), {'state': 'none'});
        await _gone(photos);
      });
      expect(photos.any((photo) => photo.existsSync()), isFalse);
      await close(tester);
    });

    testWidgets('a portal that gives no tag is answered as before', (tester) async {
      await open(tester);
      final photo = copy('IMG_1.jpg', 'one');
      await tester.runAsync(() async {
        picker.library.complete([XFile(photo.path)]);
        expect(await ask(tester, 'FoorsaShellPickFile', ['photo', true]), {
          'files': [{'name': 'IMG_1.jpg', 'mime': 'image/jpeg', 'dataUrl': 'data:image/jpeg;base64,${base64Encode(utf8.encode('one'))}'}],
        });
        picker.library = Completer()..complete(const []);
        expect(await ask(tester, 'FoorsaShellPickFile', ['photo', true]), {'cancelled': true});
        expect(await ask(tester, 'FoorsaShellPickFile', ['photo', true, _tag]), {'cancelled': true});
        expect(await ask(tester, 'FoorsaShellKeptFiles', [_tag, 'look']), {'state': 'cancelled'});
      });
      await close(tester);
    });
  });

  test('a scan is kept before the page that asked for it is looked for', () {
    final shell = File('lib/src/shell_page.dart').readAsStringSync();
    final scan = shell.substring(shell.indexOf('Future<Map<String, dynamic>> _guidedScanForWeb('), shell.indexOf('Future<Map<String, dynamic>> _scan('));
    final keptAt = scan.indexOf('_kept.scanned(tag, scan);');
    expect(keptAt, greaterThan(0));
    expect(keptAt, lessThan(scan.indexOf('callingNonce != _scannerNonce) {\n        return {\'cancelled\': true};')));
  });
}
