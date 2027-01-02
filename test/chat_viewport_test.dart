import 'package:flutter_test/flutter_test.dart';
import 'package:foorsa_student/src/chat_viewport.dart';

void main() {
  const portal = 'https://student.foorsa.ma';
  bool enabled(String? url, {bool isIOS = true}) => chatUsesStatusBarArea(
        url == null ? null : Uri.parse(url),
        portal,
        isIOS: isIOS,
      );

  test('iOS chat extends behind the status bar on direct and nested routes',
      () {
    for (final path in [
      '/contact/chat',
      '/contact/chat/',
      '/contact/chat?message=123#latest',
      '/portal/contact/chat'
    ]) {
      expect(enabled('$portal$path'), isTrue, reason: path);
    }
  });

  test('the Student Rep tabs keep the chat inset on iOS', () {
    for (final prefix in ['', '/portal']) {
      for (final path in [
        '/sales',
        '/sales/leads',
        '/sales/planning',
        '/sales/leaderboard',
        '/sales/commissions',
        '/sales/profile',
      ]) {
        final url = '$portal$prefix$path';
        expect(pinsRepViewport(Uri.parse('$url/?from=push#day'), portal), isTrue);
        expect(enabled(url), isTrue, reason: url);
        expect(enabled('$url/?from=push#day'), isTrue, reason: url);
        expect(enabled(url, isIOS: false), isFalse, reason: url);
      }
    }
    expect(enabled('$portal/contact/chat?client=lead'), isTrue);
  });

  test('only the sales tabs suppress the outer iPhone bounce', () {
    for (final url in [
      '$portal/',
      '$portal/sales/guide',
      '$portal/sales/planning/day',
      '$portal/portal/contact/chat?client=lead',
      '$portal/contact/chat',
      'https://other.example/sales'
    ]) {
      expect(pinsRepViewport(Uri.parse(url), portal), isFalse, reason: url);
    }
    expect(pinsRepViewport(null, portal), isFalse);
  });

  test('Student Rep tabs and live lead chats turn off WebKit history swipes',
      () {
    for (final prefix in ['', '/portal']) {
      for (final path in [
        '/sales',
        '/sales/leads',
        '/sales/planning',
        '/sales/leaderboard',
        '/sales/commissions',
        '/sales/profile',
      ]) {
        final url = '$portal$prefix$path';
        expect(allowsHistorySwipe(Uri.parse(url), portal), isFalse,
            reason: url);
        expect(allowsHistorySwipe(Uri.parse('$url/?day=12#past'), portal),
            isFalse);
      }
      for (final path in [
        '/contact/chat?client=lead',
        '/contact/chat/?message=12&client=lead%201#latest',
      ]) {
        final url = '$portal$prefix$path';
        expect(allowsHistorySwipe(Uri.parse(url), portal), isFalse,
            reason: url);
      }
      for (final path in [
        '/contact/chat',
        '/contact/chat?client=',
        '/contact/chat?message=123',
        '/sales/guide',
        '/sales/planning/day',
        '/sales/profile/details',
        '/sales-other',
        '/',
      ]) {
        final url = '$portal$prefix$path';
        expect(allowsHistorySwipe(Uri.parse(url), portal), isTrue, reason: url);
      }
    }
    expect(allowsHistorySwipe(Uri.parse('https://other.example/sales'), portal),
        isTrue);
    expect(
        allowsHistorySwipe(
            Uri.parse('https://other.example/contact/chat?client=1'), portal),
        isTrue);
  });

  test('the guide and other screens keep the native safe area', () {
    for (final path in [
      '/',
      '/contact',
      '/documents',
      '/sales/guide',
      '/portal/sales/guide',
      '/sales/leaderboard/other',
      '/portal/sales-other',
      '/portal/portal/sales',
      '/other/sales',
      '/contact/chat/search'
    ]) {
      expect(enabled('$portal$path'), isFalse, reason: path);
    }
    expect(enabled(null), isFalse);
  });

  test('Android and other origins retain their existing layout', () {
    expect(enabled('$portal/contact/chat', isIOS: false), isFalse);
    for (final origin in [
      'https://other.example',
      'http://student.foorsa.ma',
      'https://student.foorsa.ma:8443'
    ]) {
      expect(enabled('$origin/contact/chat'), isFalse);
      expect(enabled('$origin/sales'), isFalse);
      expect(enabled('$origin/portal/sales/planning'), isFalse);
    }
  });
}
