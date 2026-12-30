import 'package:flutter/services.dart';

/// The notification the student tapped on an iPhone, kept by the app delegate
/// until the app takes it (AppDelegate.swift, `takeNotificationTap`).
///
/// A tap that opens a closed app is reported before the app's Dart code
/// listens. firebase_messaging then had nobody to hand it to, and the student
/// landed on Home instead of the chat (22 Dec 2026: 3 of 35 such openings
/// reached the chat; Android, 13 of 19). The delegate hears every tap, so it
/// keeps the last one; it is asked for once at the start, and again each time
/// the delegate says there is a new one.
class NotificationTaps {
  NotificationTaps(this._open, {MethodChannel channel = const MethodChannel('ma.foorsa.student/push')})
      : _channel = channel;

  final MethodChannel _channel;
  final Future<void> Function(Map<String, dynamic> data) _open;

  Future<void> start() async {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'notificationTapped') await _take();
    });
    await _take();
  }

  Future<void> _take() async {
    final Map<String, Object?>? data;
    try {
      data = await _channel.invokeMapMethod<String, Object?>('takeNotificationTap');
    } catch (_) {
      return; // Android, or no app delegate to ask.
    }
    if (data != null) await _open(Map<String, dynamic>.from(data));
  }

  void dispose() => _channel.setMethodCallHandler(null);
}

bool matchesPushPage(String route, Uri? url) {
  final requested = Uri.parse(route);
  if (url == null || url.path != requested.path) return false;
  if (requested.path == '/contact/chat') {
    return url.queryParameters['client'] == requested.queryParameters['client'];
  }
  return requested.queryParameters.entries.every((e) => url.queryParameters[e.key] == e.value);
}

/// A page asked for from outside the web view (a tapped notification), until
/// the web view is seen going there. A load asked for while the web view is
/// starting can be acknowledged and never start: it is asked again when
/// another page finishes instead, [maxAttempts] times in all.
class PendingPage {
  static const maxAttempts = 3;
  String? _route;
  int _attempts = 0;
  String? get pending => _route;

  void ask(String route) {
    _route = route;
    _attempts = 0;
  }

  /// The page to load now, or null when there is none left to ask for.
  String? take() {
    if (_route == null || _attempts >= maxAttempts) return _route = null;
    _attempts++;
    return _route;
  }

  /// A trusted page has finished loading.
  void seen(Uri? url) {
    if (_route != null && matchesPushPage(_route!, url)) _route = null;
  }
}
