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

/// Chat and the Student Rep tabs draw the same translucent top edge and
/// position their controls using the web view's top safe inset.
bool chatUsesStatusBarArea(Uri? uri, String baseUrl, {required bool isIOS}) {
  if (!isIOS) return false;
  final path = _portalPath(uri, baseUrl);
  return path == '/contact/chat' || _repTabs.contains(path);
}

/// A tab is a root even if the web view has older student pages in its
/// history. Chat, Guide and other nested pages retain WebKit's own swipe.
bool allowsHistorySwipe(Uri? uri, String baseUrl) =>
    !_repTabs.contains(_portalPath(uri, baseUrl));
