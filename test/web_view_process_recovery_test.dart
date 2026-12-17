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
  bool rejectLoad = false;
  String channel(int id) => 'com.pichillilorenzo/flutter_inappwebview_$id';

  Future<void> terminate() async {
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

  Future<void> finish({required int expectedViews, int expectedLoads = 1}) async {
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
