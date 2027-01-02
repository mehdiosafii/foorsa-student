import 'trusted_portal.dart';

/// Chat and the Student Rep tabs draw the same translucent top edge and
/// position their controls using the web view's top safe inset.
const _underStatusBar = {
  '/contact/chat',
  '/sales',
  '/sales/leads',
  '/sales/planning',
  '/sales/leaderboard',
  '/sales/commissions',
  '/sales/profile',
};

bool chatUsesStatusBarArea(Uri? uri, String baseUrl, {required bool isIOS}) {
  if (!isIOS || !isTrustedPortalOrigin(uri, baseUrl)) return false;
  final path = uri!.path.replaceFirst(RegExp(r'/+$'), '');
  return _underStatusBar.contains(
    path.startsWith('/portal/') ? path.substring('/portal'.length) : path,
  );
}
