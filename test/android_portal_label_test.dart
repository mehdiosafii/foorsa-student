import 'dart:ui' show Tristate;

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart' show DebugSemanticsDumpOrder;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
// The app vendors the Android implementation as a dependency override.
// ignore: depend_on_referenced_packages
import 'package:flutter_inappwebview_android/flutter_inappwebview_android.dart';
import 'package:foorsa_student/src/config.dart';
import 'package:foorsa_student/src/web_view_composition.dart';

void main() {
  testWidgets(
      'Android names the focus target and keeps the platform view accessible',
      (tester) async {
    AndroidInAppWebViewPlatform.registerWith();
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform_views,
        (call) async {
      if (call.method == 'create') return 7;
      if (call.method == 'resize') return {'width': 800.0, 'height': 600.0};
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(
        SystemChannels.platform_views, null));
    final handle = tester.ensureSemantics();
    try {
      final view = InAppWebView(
          initialSettings: InAppWebViewSettings(useHybridComposition: false));
      await tester.pumpWidget(MaterialApp(
          home: Scaffold(
              body: SafeArea(
        bottom: false,
        child: CoveredByOnboarding(
            covered: false, child: labelPortalView(android: true, child: view)),
      ))));
      await tester.pump();
      await tester.pump();
      final focus =
          tester.getSemantics(find.bySemanticsLabel(AppConfig.appName));
      expect(focus.getSemanticsData().flagsCollection.isFocused,
          isNot(Tristate.none));
      expect(focus.childrenCount, 1);
      expect(
          focus
              .debugListChildrenInOrder(DebugSemanticsDumpOrder.traversalOrder)
              .single
              .getSemanticsData()
              .platformViewId,
          isNotNull);
    } finally {
      handle.dispose();
    }
  });

  test('iOS keeps its existing view and focus behavior', () {
    const view = SizedBox();
    expect(labelPortalView(android: false, child: view), same(view));
  });
}
