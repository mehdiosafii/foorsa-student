import 'trusted_portal.dart';

const _repTabs = {
  '/sales',
  '/sales/leads',
  '/sales/planning',
  '/sales/leaderboard',
  '/sales/commissions',
  '/sales/profile',
};

String? _portalPath(Uri? uri, String baseUrl) {
  if (!isTrustedPortalOrigin(uri, baseUrl)) return null;
  final path = uri!.path.replaceFirst(RegExp(r'/+$'), '');
  return path.startsWith('/portal/') ? path.substring('/portal'.length) : path;
}

/// Keep a pull at either end of a sales tab from dragging the entire
/// WKWebView away from the status bar. Nested lists keep their own scrolling.
bool pinsRepViewport(Uri? uri, String baseUrl) =>
    _repTabs.contains(_portalPath(uri, baseUrl));

/// Chat and the Student Rep tabs draw the same translucent top edge and
/// position their controls using the web view's top safe inset.
bool chatUsesStatusBarArea(Uri? uri, String baseUrl, {required bool isIOS}) {
  if (!isIOS) return false;
  final path = _portalPath(uri, baseUrl);
  return path == '/contact/chat' || _repTabs.contains(path);
}

/// The sales tabs are roots. A lead chat handles the edge drag itself,
/// revealing the live inbox instead of WebKit's blank history snapshot.
/// The student's own chat and other nested screens keep WebKit's gesture.
bool allowsHistorySwipe(Uri? uri, String baseUrl) {
  final path = _portalPath(uri, baseUrl);
  if (_repTabs.contains(path)) return false;
  return path != '/contact/chat' ||
      (uri?.queryParameters['client'] ?? '').isEmpty;
}
