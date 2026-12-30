import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:foorsa_student/src/notification_taps.dart';

void main() {
  test('a cold start must finish the exact lead route, even after another tap', () {
    final page = PendingPage();
    const first = '/contact/chat?client=11111111-1111-4111-8111-111111111111';
    const second = '/contact/chat?client=22222222-2222-4222-8222-222222222222';
    page.ask(first);
    expect(page.pending, first);
    page.seen(Uri.parse('/contact/chat'));
    expect(page.take(), first);
    page.ask(second);
    page.seen(Uri.parse(first));
    expect(page.take(), second);
    page.seen(Uri.parse(second));
    expect(page.take(), isNull);
    expect(matchesPushPage('/contact/chat', Uri.parse(first)), isFalse);
  });

  final messenger = TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const channel = MethodChannel('ma.foorsa.student/push');
  const chat = {'type': 'student_chat', 'route': '/contact/chat'};
  Map<String, String>? kept;
  final opened = <Map<String, dynamic>>[];

  /// The app delegate: hands over the tap it kept, once.
  setUp(() {
    kept = null;
    opened.clear();
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method != 'takeNotificationTap') return null;
      final tap = kept;
      kept = null;
      return tap;
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));
  Future<void> told() => messenger.handlePlatformMessage(channel.name,
      channel.codec.encodeMethodCall(const MethodCall('notificationTapped')), (_) {});

  test('a tap made before the app listened is opened at the start, once', () async {
    kept = chat;
    final taps = NotificationTaps((data) async => opened.add(data));
    await taps.start();
    await told();
    expect(opened, [chat]);
    taps.dispose();
  });

  test('a tap while the app runs is opened when the delegate says so', () async {
    final taps = NotificationTaps((data) async => opened.add(data));
    await taps.start();
    expect(opened, isEmpty);
    kept = chat;
    await told();
    expect(opened, [chat]);
    taps.dispose();
  });

  test('no delegate to ask is no error', () async {
    messenger.setMockMethodCallHandler(channel, null);
    await NotificationTaps((data) async => opened.add(data)).start();
    expect(opened, isEmpty);
  });

  test('a page is asked for until the web view goes there, and never for ever', () {
    final page = PendingPage();
    expect(page.take(), isNull);
    page.ask('/contact/chat');
    expect(page.take(), '/contact/chat');
    page.seen(Uri.parse('https://student.foorsa.ma/'));
    expect(page.take(), '/contact/chat');
    page.seen(Uri.parse('https://student.foorsa.ma/contact/chat'));
    expect(page.take(), isNull);
    page.ask('/notifications?event=1');
    for (var i = 0; i < PendingPage.maxAttempts; i++) {
      expect(page.take(), '/notifications?event=1');
    }
    expect(page.take(), isNull);
    page.ask('/notifications?event=2');
    page.seen(Uri.parse('https://student.foorsa.ma/notifications?event=2'));
    expect(page.take(), isNull);
  });

  test('the app delegate keeps the tap and still hands it to the plugins', () {
    final delegate = File('ios/Runner/AppDelegate.swift').readAsStringSync();
    expect(delegate, contains('call.method == "takeNotificationTap"'));
    expect(delegate, contains('invokeMethod("notificationTapped"'));
    expect(delegate, contains('super.userNotificationCenter(center, didReceive: response, withCompletionHandler: completionHandler)'));
  });
}
