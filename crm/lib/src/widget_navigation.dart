/// Widget taps survive session restoration and browser sign-in. Tab reports
/// are independent (and absent on some tablets), so never consume a tap there.
class WidgetNavigation {
  static const achievements = '/achievements?widget=mine';
  static const inbox = '/api/conversation-os/open?next=/workspace/~/my-open';
  bool _ready = false;
  String? _pending;

  static bool recognizes(String route) =>
      route == achievements || route == '/achievements' || route == inbox;

  String? tap(String route) {
    _pending = null;
    if (!recognizes(route)) return route;
    _pending = route == inbox ? inbox : achievements;
    return _take();
  }

  void loading() => _ready = false;

  String? session(bool signedIn, {bool expiredAchievements = false}) {
    _ready = signedIn;
    if (!signedIn && expiredAchievements) _pending ??= achievements;
    return _take();
  }

  String? _take() {
    if (!_ready) return null;
    final next = _pending;
    _pending = null;
    return next;
  }
}
