import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:foorsa_student/src/config.dart';
import 'package:foorsa_student/src/shell_page.dart';
import 'package:foorsa_student/src/web_view_recovery.dart';
import 'package:foorsa_student/src/web_view_touch.dart';
import 'package:package_info_plus/package_info_plus.dart';

// Exercise the real shell and iOS plugin, with only the native method channels
// simulated. The iOS delegate answers loadUrl even when WebKit never starts it.
final _page = Uri.parse(AppConfig.baseUrl).resolve('/documents?section=file');

class _WebKit {
  _WebKit(this.tester);

  final WidgetTester tester;
  final views = <int>[];
  final reloads = <String>[];
  final changes = <Map>[];
  bool rejectLoad = false;
  String channel(int id) => 'com.pichillilorenzo/flutter_inappwebview_$id';

  Future<void> start() async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    useUnblockedWebViewTouches();
    PackageInfo.setMockInitialValues(
        appName: 'Test',
        packageName: 'test',
        version: '1',
        buildNumber: '1',
        buildSignature: '');
    final messenger = tester.binding.defaultBinaryMessenger;
    // Start signed out, without reading any biometric session.
    rootBundle.evict('assets/biometric_session.js');
    messenger.setMockMessageHandler('flutter/assets', (message) async => null);
    messenger.setMockMethodCallHandler(SystemChannels.platform_views,
        (call) async {
      if (call.method == 'create') {
        final id = call.arguments['id'] as int;
        views.add(id);
        messenger.setMockMethodCallHandler(MethodChannel(channel(id)),
            (call) async {
          if (call.method == 'setSettings') {
            changes.add(call.arguments['settings'] as Map);
            return true;
          }
          if (call.method == 'loadUrl') {
            reloads.add(call.arguments['urlRequest']['url'] as String);
            if (rejectLoad) throw PlatformException(code: 'disposed');
            return true;
          }
          return null;
        });
      }
      return null;
    });
    await tester.pumpWidget(const MaterialApp(
        home: ShellPage(webViewDelay: Duration(milliseconds: 1))));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(seconds: 2));
    expect(views, hasLength(1));
  }

  Future<void> terminate() async {
    await start();
    await emit('onUpdateVisitedHistory', {'url': '$_page&token=test#test'});
    await emit('onWebContentProcessDidTerminate');
    expect(reloads, ['$_page']);
  }

  Future<void> failOffline() async {
    // Let the offline screen load its logo after the signed-out startup.
    tester.binding.defaultBinaryMessenger
        .setMockMessageHandler('flutter/assets', null);
    await emit('onLoadStart', {'url': '$_page'});
    await emit('onReceivedError', {
      'request': {'url': '$_page', 'isForMainFrame': true},
      'error': {'type': -1009, 'description': 'offline'},
    });
  }

  Future<void> emit(String event, [Map<String, dynamic>? data]) async {
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        channel(views.first),
        const StandardMethodCodec().encodeMethodCall(MethodCall(event, data)),
        (_) {});
    await tester.pump();
  }

  Future<void> finish(
      {required int expectedViews, int expectedLoads = 1}) async {
    await tester.pump();
    expect(views, hasLength(expectedViews));
    expect(reloads, List.filled(expectedLoads, '$_page'));
    if (expectedViews == 2) {
      final view = tester.widget<UiKitView>(find.byType(UiKitView));
      expect(
          (view.creationParams as Map)['initialUrlRequest']['url'], '$_page');
    }
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 30));
    debugDefaultTargetPlatformOverride = null;
  }
}

void main() {
  testWidgets('iOS leaves the lead chat drag to the portal without reloading',
      (tester) async {
    final web = _WebKit(tester);
    await web.start();
    Future<void> visit(String path,
            [String event = 'onUpdateVisitedHistory']) =>
        web.emit(event,
            {'url': Uri.parse(AppConfig.baseUrl).resolve(path).toString()});

    await visit('/sales', 'onLoadStart');
    await visit('/sales');
    await visit('/sales/planning');
    await visit('/sales/leaderboard');
    await visit('/sales/commissions');
    await visit('/sales/profile');
    await visit('/sales/guide');
    await visit('/sales/profile');
    await visit('/sales');
    expect(web.changes.map((s) => s['allowsBackForwardNavigationGestures']),
        [false, true, false]);
    expect(web.changes.map((s) => s['disallowOverScroll']), [true, false, true]);
    await visit('/contact/chat?client=123');
    await visit('/sales');
    await visit('/documents');
    expect(web.changes.map((s) => s['allowsBackForwardNavigationGestures']),
        [false, true, false, false, false, true]);
    expect(web.changes.map((s) => s['disallowOverScroll']),
        [true, false, true, false, true, false]);
    await visit('/portal/contact/chat?client=123', 'onLoadStart');
    await visit('/portal/contact/chat?message=123');
    expect(web.changes.map((s) => s['allowsBackForwardNavigationGestures']),
        [false, true, false, false, false, true, false, true]);
    expect(web.changes.skip(6).map((s) => s['disallowOverScroll']), [false, false]);
    for (final settings in web.changes) {
      expect(settings['allowsInlineMediaPlayback'], isTrue);
      expect(settings['disableInputAccessoryView'], isTrue);
      expect(
          settings['applicationNameForUserAgent'], AppConfig.userAgentProduct);
    }
    await web.finish(expectedViews: 1, expectedLoads: 0);
  });

  testWidgets(
      'an acknowledged reload with no navigation rebuilds the saved page once',
      (tester) async {
    final web = _WebKit(tester);
    await web.terminate();
    await tester.pump(webViewStartLimit - const Duration(milliseconds: 1));
    expect(web.views, hasLength(1));
    await tester.pump(const Duration(milliseconds: 1));
    await tester.pump(webViewStartLimit);
    await web.finish(expectedViews: 2);
  });

  testWidgets('starting to navigate leaves a slow load alone', (tester) async {
    final web = _WebKit(tester);
    await web.terminate();
    await web.emit('onLoadStart', {'url': '$_page'});
    await tester.pump(retryLoadPatience);
    await web.finish(expectedViews: 1);
  });

  testWidgets('a suspended reload gets its time again on resume',
      (tester) async {
    final web = _WebKit(tester);
    await web.terminate();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump(const Duration(minutes: 1));
    expect(web.views, hasLength(1));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump(webViewStartLimit - const Duration(milliseconds: 1));
    expect(web.views, hasLength(1));
    await tester.pump(const Duration(milliseconds: 1));
    await web.finish(expectedViews: 2);
  });

  testWidgets('a rejected reload replaces the view immediately',
      (tester) async {
    final web = _WebKit(tester)..rejectLoad = true;
    await web.terminate();
    await web.finish(expectedViews: 2);
  });

  testWidgets('a rejected offline retry replaces the view on the saved page',
      (tester) async {
    final web = _WebKit(tester);
    await web.terminate();
    await web.failOffline();
    web.rejectLoad = true;
    await tester.pump(const Duration(seconds: 6));
    await web.finish(expectedViews: 2, expectedLoads: 2);
  });

  testWidgets('an offline retry that never navigates gets its full deadline',
      (tester) async {
    final web = _WebKit(tester);
    await web.terminate();
    await web.failOffline();
    await tester.pump(const Duration(seconds: 6));
    await tester.pump(retryLoadPatience - const Duration(milliseconds: 1));
    expect(web.views, hasLength(1));
    await tester.pump(const Duration(milliseconds: 1));
    await web.finish(expectedViews: 2, expectedLoads: 2);
  });

  testWidgets('an offline retry that starts navigating can finish normally',
      (tester) async {
    final web = _WebKit(tester);
    await web.terminate();
    await web.failOffline();
    await tester.pump(const Duration(seconds: 6));
    await web.emit('onLoadStart', {'url': '$_page'});
    await tester.pump(const Duration(seconds: 35));
    await web.emit('onLoadStop', {'url': '$_page'});
    await tester.pump(retryLoadPatience);
    await web.finish(expectedViews: 1, expectedLoads: 2);
  });
}
