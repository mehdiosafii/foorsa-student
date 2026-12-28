/// The app: home.foorsa.ma in a web view, with what a phone adds to it.
///
/// - The CRM's own pages stay in the app; a page the CRM opens in a new tab
///   (another Foorsa site) opens over it with a Close button; anything else
///   (WhatsApp, Maps, a phone number, an email) goes to the app it belongs to.
/// - The camera, the microphone (office calls, voice notes) and the location
///   (supervised remote work) are given to the CRM once the phone allows them.
/// - Files the CRM hands over are saved and opened (downloads.dart).
/// - Google and passkey sign-in go through the phone's browser
///   (browser_sign_in.dart).
/// - Notifications open the page they are about (push.dart).
/// - The status bar takes the colour the CRM reports (FoorsaShellTheme): the
///   colour at the top of the page on screen.
/// - The CRM and MFC stay open side by side under the phone's own tab bar
///   (native_tabs.dart), once the CRM has said which tabs there are.
/// - The first launch asks for every permission up front (permissions_setup.dart).
library;

import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:flutter/foundation.dart' show Factory;
import 'package:flutter/gestures.dart' show EagerGestureRecognizer, OneSequenceGestureRecognizer;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:permission_handler/permission_handler.dart' as ph;
import 'package:url_launcher/url_launcher.dart';

import 'browser_sign_in.dart';
import 'config.dart';
import 'downloads.dart';
import 'native_tabs.dart';
import 'permissions_setup.dart';
import 'push.dart';
import 'widget_navigation.dart';

/// A CRM path from a notification, as a full address; anything that is not
/// a path on the CRM is refused.
Uri? crmAddressFor(String route) {
  final trimmed = route.trim();
  if (!trimmed.startsWith('/') || trimmed.startsWith('//') || trimmed.contains('\\')) return null;
  final base = Uri.parse(CrmConfig.baseUrl);
  final target = base.resolve(trimmed);
  return target.host == base.host && target.scheme == base.scheme ? target : null;
}

/// How a navigation the web view did not start itself is handled.
enum LinkRoute { stay, external, block }

/// Foorsa stays, web and app links (tel:, mailto:, WhatsApp) leave, and
/// schemes nobody should be sent to (file:, javascript:) are refused.
LinkRoute routeFor(Uri uri) {
  if (CrmConfig.isFoorsa(uri)) return LinkRoute.stay;
  switch (uri.scheme) {
    case 'about':
    case 'blob':
    case 'data':
      return LinkRoute.stay;
    case 'file':
    case 'javascript':
    case 'content':
      return LinkRoute.block;
    default:
      return LinkRoute.external;
  }
}

/// A CSS colour the CRM reports (#rrggbb or rgb()/rgba()), or null.
Color? parseCssColor(String css) {
  final s = css.trim().toLowerCase();
  if (s.startsWith('#') && s.length == 7) {
    final v = int.tryParse(s.substring(1), radix: 16);
    return v == null ? null : Color(0xFF000000 | v);
  }
  if (s.startsWith('rgb')) {
    final open = s.indexOf('(');
    final close = s.indexOf(')');
    if (open < 0 || close <= open) return null;
    final parts = s.substring(open + 1, close).split(',').map((p) => p.trim()).toList();
    if (parts.length < 3) return null;
    final r = int.tryParse(parts[0]);
    final g = int.tryParse(parts[1]);
    final b = int.tryParse(parts[2]);
    final a = parts.length >= 4 ? (double.tryParse(parts[3]) ?? 1.0) : 1.0;
    if (r == null || g == null || b == null || a < 0.4) return null;
    return Color.fromARGB(255, r, g, b);
  }
  return null;
}

/// The activity already draws with the GPU. In this repository's Android
/// plugin the extra hardware layer copies the full window on each frame.
/// Give the page the touch sequence immediately, including long press/paste.
Set<Factory<OneSequenceGestureRecognizer>> get _webGestures => {
  Factory<OneSequenceGestureRecognizer>(EagerGestureRecognizer.new),
};

/// A cancelled navigation or a download is not a network failure.
bool crmLoadFailed({required bool ios, required int? code, required String description}) =>
    ios ? code != -999 && code != 102 && code != 204 : !description.contains('ERR_ABORTED');

/// The colour at the top of the page: the first solid one under that point.
const topColourScript = '''
(() => {
  for (let e = document.elementFromPoint(innerWidth / 2, 2); e; e = e.parentElement) {
    const c = getComputedStyle(e).backgroundColor;
    if (c && !/^rgba\\(.*, *0(\\.[0-8]\\d*)?\\)\$/.test(c) && c !== 'transparent') return c;
  }
  return null;
})()''';

/// Only restore a staff page. Never replay a callback, a one-time sign-in
/// code, a POST result, or a token from the address after a renderer dies.
Uri? recoverableCrmPage(Uri? url) {
  final base = Uri.parse(CrmConfig.baseUrl);
  if (url == null || url.scheme != base.scheme || url.host != base.host ||
      url.port != base.port || url.userInfo.isNotEmpty) {
    return null;
  }
  final first = url.pathSegments.isEmpty ? '' : url.pathSegments.first;
  if (const {'api', 'auth', 'native-sign-in', 'contract', 'authorization', 'onboarding', 'intake', 'application-form'}.contains(first)) return null;
  return base.replace(path: url.path);
}

/// Whether an address belongs in the other view: MFC's pages in Chats, the
/// CRM's own in the CRM. Files, and anything on another address, stay.
bool belongsInOtherView(Uri uri, {required bool inChats}) {
  if (!CrmConfig.isCrm(uri)) return false;
  if (isChatsPage(uri)) return !inChats;
  return inChats && !uri.path.startsWith('/api/');
}

/// The way into MFC with the CRM's session: straight in, nothing in between.
final Uri chatsAddress = Uri.parse(CrmConfig.baseUrl).resolve('/api/conversation-os/open?to=inbox');

class CrmShell extends StatefulWidget {
  const CrmShell({super.key, this.initialRoute});

  /// The page a tapped notification launched the app on.
  final String? initialRoute;

  @override
  State<CrmShell> createState() => _CrmShellState();
}

/// Two live pages, the CRM and MFC, under one tab bar, as a phone app keeps
/// its tabs: going to Chats and back finds each where it was left.
class _CrmShellState extends State<CrmShell> {
  final _crm = GlobalKey<_WebPaneState>();
  var _chats = GlobalKey<_WebPaneState>();
  PackageInfo? _package;
  List<NativeTab> _tabs = const [];
  String _crmTab = 'home';
  int? _chatsBadge;
  // Chats is made on the first tap, or quietly once the CRM has settled.
  Uri? _chatsStart;
  final _widgets = WidgetNavigation();
  bool _widgetInbox = false;
  Timer? _warm;
  bool _inChats = false;
  bool _crmBar = false, _chatsBar = false;
  bool _crmCompact = false, _chatsCompact = false;
  Color _crmChrome = Colors.white, _chatsChrome = Colors.white;

  Color get _chrome => _inChats ? _chatsChrome : _crmChrome;
  bool get _hasChats => _tabs.any((tab) => tab.key == 'chats');

  @override
  void initState() {
    super.initState();
    PackageInfo.fromPlatform().then((p) {
      if (mounted) setState(() => _package = p);
    }).catchError((_) {});
    final initial = widget.initialRoute;
    if (initial != null && WidgetNavigation.recognizes(initial)) _widgets.tap(initial);
    CrmPush.instance.onOpen = _openRoute;
    unawaited(CrmPush.instance.start().then((route) {
      if (mounted && route != null) _openRoute(route);
    }));
    _applyStatusBar();
    WidgetsBinding.instance.addPostFrameCallback((_) => _askPermissionsOnce());
  }

  @override
  void dispose() {
    _warm?.cancel();
    CrmPush.instance.onOpen = null;
    super.dispose();
  }

  /// The first launch asks for everything the app needs (permissions_setup.dart).
  Future<void> _askPermissionsOnce() async {
    if (await PermissionsSetup.done() || !mounted) return;
    final biometric = await PermissionsSetup.biometricKind();
    final items = PermissionsSetup.items(biometric);
    if (!mounted) return;
    await Navigator.of(context).push(MaterialPageRoute<void>(
      fullscreenDialog: true,
      builder: (_) => PermissionsSetupPage(items: items, biometricName: biometric ?? 'Face ID'),
    ));
    _applyStatusBar();
  }

  void _openRoute(String route) {
    if (!mounted || crmAddressFor(route) == null) return;
    final next = _widgets.tap(route);
    if (next == null) {
      _show(chats: false);
      return;
    }
    _deliver(next);
  }

  void _deliver(String route) {
    final target = crmAddressFor(route)!;
    if (route == WidgetNavigation.inbox) {
      // A fresh document drops the old thread, history and in-memory filters.
      _warm?.cancel();
      setState(() {
        _widgetInbox = true;
        _chats = GlobalKey<_WebPaneState>();
        _chatsStart = target;
        _chatsBar = false;
      });
      _show(chats: true);
      return;
    }
    _open(target);
  }

  /// Opens a Foorsa address in the view it belongs to, and shows that view.
  void _open(Uri target) {
    if (CrmConfig.isCrm(target) && target.path == '/' && target.queryParameters['widget'] == 'inbox') {
      // MFC handoff found an expired CRM cookie. Resume after actual login.
      _widgets.loading();
      _widgets.tap(WidgetNavigation.inbox);
      target = Uri.parse(CrmConfig.baseUrl);
    }
    if (_hasChats && isChatsPage(target)) {
      _openChats(target);
      return;
    }
    _show(chats: false);
    _crm.currentState?.open(target);
  }

  void _openChats([Uri? target]) {
    _warm?.cancel();
    if (_chatsStart == null) {
      setState(() => _chatsStart = target ?? chatsAddress);
    } else if (target != null) {
      _chats.currentState?.open(target);
    } else if (_chats.currentState?.onChatsPage == false) {
      // Signed out, or a page that did not open: in again.
      _chats.currentState?.open(chatsAddress);
    } else if (!_inChats) {
      // Chats is the list, whatever was open in it when it was left.
      _chats.currentState?.tabTapped('list');
    }
    _show(chats: true);
  }

  void _show({required bool chats}) {
    if (_inChats == chats || !mounted) return;
    // The page being left must not keep the keyboard up.
    (chats ? _crm : _chats).currentState?.leave();
    setState(() => _inChats = chats);
    _applyStatusBar();
  }

  void _tapped(String key) {
    if (key == 'chats') {
      if (_inChats && _chats.currentState?.onChatsPage != false) {
        _chats.currentState?.tabTapped(key);
      } else {
        _openChats();
      }
      return;
    }
    if (key != 'more') setState(() => _crmTab = key);
    _show(chats: false);
    _crm.currentState?.tabTapped(key);
  }

  void _setTabs(List<NativeTab> tabs, String active) {
    setState(() {
      _tabs = tabs;
      _crmTab = active;
      if (_hasChats) _widgetInbox = false;
      if (!_hasChats && !_widgetInbox) {
        // Signed out, or no MFC for this person: nobody's chats stay open.
        _chatsStart = null;
        _chatsBadge = null;
        _chatsBar = _inChats = false;
        _chats = GlobalKey<_WebPaneState>();
      }
    });
    _applyStatusBar();
    if (_hasChats && _chatsStart == null && !(_warm?.isActive ?? false)) {
      _warm = Timer(const Duration(seconds: 6), () {
        if (mounted && _hasChats && _chatsStart == null) setState(() => _chatsStart = chatsAddress);
      });
    }
  }

  /// What a page says about the tab bar. Null for anything else.
  Object? _aboutTabs(bool fromChats, Map<String, dynamic> message) {
    switch (message['action']) {
      case 'widgetSession':
        if (fromChats || !mounted) return const {'ok': false};
        final signedIn = message['signedIn'] == true;
        final next = _widgets.session(signedIn, expiredAchievements: message['expiredAchievements'] == true);
        if (!signedIn) {
          _widgetInbox = false;
          _setTabs([], 'home');
        }
        if (next != null) _deliver(next);
        return const {'ok': true};
      case 'tabs':
        if (!fromChats) _setTabs(NativeTab.read(message['tabs']), message['active']?.toString() ?? 'home');
        return const {'ok': true};
      case 'tabBar':
        _setBar(fromChats, message['visible'] == true);
        return const {'ok': true};
      case 'tabBarCompact':
        final compact = message['compact'] == true;
        if (mounted) setState(() => fromChats ? _chatsCompact = compact : _crmCompact = compact);
        return const {'ok': true};
      case 'leaveChats':
        // MFC's back button: the tab the person came from.
        if (fromChats) _show(chats: false);
        return const {'ok': true};
      case 'badge':
        final count = message['count'];
        if (fromChats && message['tab'] == 'chats' && count is num) setState(() => _chatsBadge = count.toInt());
        return const {'ok': true};
      case 'openChats':
        final path = message['path'];
        final target = path is String ? crmAddressFor(path) : null;
        if (!_hasChats) return const {'ok': false};
        _openChats(target != null && isChatsPage(target) ? target : null);
        return const {'ok': true};
    }
    return null;
  }

  void _setBar(bool chats, bool visible) {
    if (!mounted || (chats ? _chatsBar : _crmBar) == visible) return;
    setState(() => chats ? _chatsBar = visible : _crmBar = visible);
  }

  void _setChrome(bool chats, Color color) {
    if (!mounted || (chats ? _chatsChrome : _crmChrome) == color) return;
    setState(() => chats ? _chatsChrome = color : _crmChrome = color);
    _applyStatusBar();
  }

  void _applyStatusBar() {
    final light = _chrome.computeLuminance() > 0.5;
    SystemChrome.setSystemUIOverlayStyle(SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: light ? Brightness.dark : Brightness.light,
      statusBarBrightness: light ? Brightness.light : Brightness.dark,
      systemNavigationBarColor: _chrome,
      systemNavigationBarIconBrightness: light ? Brightness.dark : Brightness.light,
    ));
  }

  Future<void> _back() async {
    final went = await (_inChats ? _chats : _crm).currentState?.back() ?? false;
    if (went || !mounted) return;
    if (_inChats) {
      _show(chats: false);
    } else {
      await SystemNavigator.pop();
    }
  }

  Widget _pane(bool chats, Uri start) => _WebPane(
    key: chats ? _chats : _crm,
    start: start,
    chats: chats,
    package: _package,
    hasOtherView: () => _hasChats || _widgetInbox,
    onChrome: (color) => _setChrome(chats, color),
    // Chats made ready out of sight never moves the page being read.
    onOther: (uri) {
      if (!chats || _inChats) _open(uri);
    },
    onAboutTabs: (message) => _aboutTabs(chats, message),
    onReload: () {
      if (!chats) _widgets.loading();
      _setBar(chats, false);
    },
  );

  @override
  Widget build(BuildContext context) {
    final launch = widget.initialRoute != null && !WidgetNavigation.recognizes(widget.initialRoute!) ? crmAddressFor(widget.initialRoute!) : null;
    final crm = _pane(false, launch ?? Uri.parse(CrmConfig.baseUrl));
    final chats = _chatsStart == null ? null : _pane(true, _chatsStart!);
    final keyboard = MediaQuery.viewInsetsOf(context).bottom > 0;
    final bar = _tabs.isNotEmpty && !keyboard && (_inChats ? _chatsBar : _crmBar);
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) unawaited(_back());
      },
      child: Scaffold(
        backgroundColor: _chrome,
        body: Stack(
          children: [
            // Both stay on screen, one under the other: a call or a page goes
            // on running while the other is looked at.
            if (_inChats) crm,
            if (chats != null) chats,
            if (!_inChats) crm,
            if (_tabs.isNotEmpty)
              Positioned(
                key: const ValueKey('tabs'),
                left: 0,
                right: 0,
                bottom: 0,
                child: Offstage(
                  offstage: !bar,
                  child: NativeTabBar(
                    tabs: [
                      for (final tab in _tabs)
                        tab.key == 'chats' && _chatsBadge != null ? NativeTab(tab.key, tab.label, _chatsBadge!) : tab,
                    ],
                    active: _inChats ? 'chats' : _crmTab,
                    dark: _chrome.computeLuminance() < 0.5,
                    compact: _inChats ? _chatsCompact : _crmCompact,
                    onTap: _tapped,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// One of the app's two pages: a web view, and what keeps it alive.
class _WebPane extends StatefulWidget {
  const _WebPane({
    super.key,
    required this.start,
    required this.chats,
    required this.package,
    required this.hasOtherView,
    required this.onChrome,
    required this.onOther,
    required this.onAboutTabs,
    required this.onReload,
  });

  final Uri start;
  final bool chats;
  final PackageInfo? package;
  final bool Function() hasOtherView;
  final ValueChanged<Color> onChrome;
  final ValueChanged<Uri> onOther;
  final Object? Function(Map<String, dynamic> message) onAboutTabs;
  final VoidCallback onReload;

  @override
  State<_WebPane> createState() => _WebPaneState();
}

class _WebPaneState extends State<_WebPane> with WidgetsBindingObserver {
  InAppWebViewController? _controller;
  bool _firstLoadDone = false;
  bool _offline = false;
  int _generation = 0;
  bool _failedLoad = false;
  Uri? _pendingRoute;
  Uri? _lastPage;
  final _restarts = <DateTime>[];
  bool _recoveryPaused = false;
  Timer? _loaderLimit;
  bool _signingIn = false;

  PackageInfo? get _package => widget.package;
  String get _userAgent => '${CrmConfig.userAgentProduct}/${_package?.version ?? ''}';

  /// Null before the first page: it is on its way. A page that is neither
  /// (the sign-in link that failed) counts as not being in Chats.
  bool? get onChatsPage {
    final page = _lastPage;
    return page != null ? isChatsPage(page) : _firstLoadDone ? false : null;
  }

  Uri get _home => widget.chats ? chatsAddress : Uri.parse(CrmConfig.baseUrl);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _watchStartup();
  }

  void _watchStartup() {
    _loaderLimit?.cancel();
    _loaderLimit = Timer(const Duration(seconds: 15), () {
      // A hung first navigation used to leave a blank web view with no way out.
      if (!mounted || _firstLoadDone) return;
      if (WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) return;
      setState(() => _offline = true);
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _loaderLimit?.cancel();
    super.dispose();
  }

  void open(Uri target) {
    if (!mounted) return;
    final c = _controller;
    if (c == null) {
      _pendingRoute = target;
      return;
    }
    c.loadUrl(urlRequest: URLRequest(url: WebUri(target.toString())));
  }

  /// The page answers the tab bar (NATIVE_TAB_EVENT in both web apps).
  void tabTapped(String key) => _run("window.dispatchEvent(new CustomEvent('foorsa:native-tab', { detail: '$key' }))");

  void leave() => _run('document.activeElement && document.activeElement.blur && document.activeElement.blur()');

  void _run(String source) {
    unawaited(_controller?.evaluateJavascript(source: source).catchError((_) => null) ?? Future<void>.value());
  }

  Future<bool> back() async {
    final c = _controller;
    if (c == null || !await c.canGoBack()) return false;
    await c.goBack();
    return true;
  }

  void _setChrome(Object? css) {
    final color = css == null ? null : parseCssColor(css.toString());
    if (color != null && mounted) widget.onChrome(color);
  }

  /// MFC does not report its colour as the CRM does: it is read off the top
  /// of the page once a screen has settled.
  void _readChrome() {
    if (!widget.chats) return;
    Future<void>.delayed(const Duration(milliseconds: 350), () async {
      final css = await _controller?.evaluateJavascript(source: topColourScript).catchError((_) => null);
      _setChrome(css);
    });
  }

  void _say(String text) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger?.hideCurrentSnackBar();
    messenger?.showSnackBar(SnackBar(content: Text(text), duration: const Duration(seconds: 3)));
  }

  Future<void> _openExternally(Uri uri) async {
    try {
      final opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (!opened) _say('No app on this phone can open that link.');
    } catch (_) {
      _say('No app on this phone can open that link.');
    }
  }

  /// The CRM's calls into the app (nativeBridge.ts, LoginPage.tsx,
  /// downloads.dart). Only the CRM's own pages are answered.
  Future<Object?> _bridge(InAppWebViewController controller, List<dynamic> args) async {
    if (!CrmConfig.isCrm(await controller.getUrl())) return {'error': 'not allowed'};
    final message = args.isNotEmpty && args.first is Map ? Map<String, dynamic>.from(args.first as Map) : <String, dynamic>{};
    switch (message['action']) {
      case 'appInfo':
        return {
          'platform': Platform.isIOS ? 'ios' : 'android',
          'app': 'crm',
          'version': _package?.version,
          'build': _package?.buildNumber,
          'features': ['signInInBrowser', 'saveFile', 'print', 'openExternal', 'haptics', 'nativeTabs', 'attendanceWidget', 'leaveApp'],
        };
      case 'haptic':
        unawaited(playHaptic(message['kind']));
        return {'ok': true};
      case 'getPushToken':
        return {'token': await CrmPush.instance.token()};
      case 'attendanceWidget':
        final day = message['data'];
        return {'ok': await CrmPush.instance.attendanceWidget(day is String && day.isNotEmpty ? day : null)};
      case 'leaveApp':
        // The check-in opened from the widget is over: back to the phone's home screen.
        return {'ok': await CrmPush.instance.leaveApp()};
      case 'getCallToken':
        return {'token': await CrmPush.instance.callToken()};
      case 'callState':
        return await CrmPush.instance.callState();
      case 'signInInBrowser':
        if (_signingIn) return {'ok': false, 'reason': 'busy'};
        _signingIn = true;
        try {
          final result = await signInInBrowser(
            (url) async => controller.loadUrl(urlRequest: URLRequest(url: WebUri(url.toString()))),
            method: message['method']?.toString(),
          );
          if (result == BrowserSignInResult.failed) _say('Sign-in did not finish. Try again.');
          return {'ok': result == BrowserSignInResult.signedIn, 'result': result.name};
        } finally {
          _signingIn = false;
        }
      case 'saveFile':
        final data = message['data']?.toString() ?? '';
        try {
          final file = await saveDataUrl(data, message['name']?.toString(), message['mime']?.toString() ?? '');
          if (file == null) {
            _say('This file could not be saved.');
            return {'ok': false};
          }
          return {'ok': true};
        } catch (_) {
          _say('This file could not be saved.');
          return {'ok': false};
        }
      case 'print':
        try {
          await controller.printCurrentPage();
        } catch (_) {
          _say('Printing is not available on this device.');
        }
        return {'ok': true};
      case 'openExternal':
        final uri = Uri.tryParse(message['url']?.toString() ?? '');
        if (uri == null || routeFor(uri) == LinkRoute.block) return {'ok': false};
        await _openExternally(uri);
        return {'ok': true};
    }
    if (!mounted) return {'ok': false};
    if (message['action'] == 'tabBar') _readChrome();
    return widget.onAboutTabs(message) ?? {'error': 'unknown action'};
  }

  Future<void> _download(DownloadStartRequest request) async {
    _say('Downloading…');
    try {
      final file = await fetchDownload(request, _userAgent);
      if (file == null) {
        _say('The file could not be downloaded.');
      } else if (mounted) {
        ScaffoldMessenger.maybeOf(context)?.hideCurrentSnackBar();
      }
    } catch (_) {
      _say('The file could not be downloaded.');
    }
  }

  /// The camera and the microphone, once the phone allows them, for Foorsa's
  /// pages only. iOS asks the person itself when the page first uses them.
  Future<PermissionResponse> _onPermission(InAppWebViewController controller, PermissionRequest request) async {
    final origin = request.origin;
    if (!CrmConfig.isFoorsa(origin)) {
      return PermissionResponse(resources: request.resources, action: PermissionResponseAction.DENY);
    }
    if (Platform.isAndroid) {
      final wanted = <ph.Permission>{};
      for (final resource in request.resources) {
        if (resource == PermissionResourceType.CAMERA || resource == PermissionResourceType.CAMERA_AND_MICROPHONE) {
          wanted.add(ph.Permission.camera);
        }
        if (resource == PermissionResourceType.MICROPHONE || resource == PermissionResourceType.CAMERA_AND_MICROPHONE) {
          wanted.add(ph.Permission.microphone);
        }
      }
      for (final permission in wanted) {
        if (!(await permission.request()).isGranted) {
          return PermissionResponse(resources: request.resources, action: PermissionResponseAction.DENY);
        }
      }
    }
    return PermissionResponse(resources: request.resources, action: PermissionResponseAction.GRANT);
  }

  Future<GeolocationPermissionShowPromptResponse> _onGeolocation(InAppWebViewController controller, String origin) async {
    final uri = Uri.tryParse(origin);
    var allow = false;
    if (uri != null && CrmConfig.isFoorsa(uri)) {
      allow = (await ph.Permission.locationWhenInUse.request()).isGranted;
    }
    return GeolocationPermissionShowPromptResponse(origin: origin, allow: allow, retain: allow);
  }

  Future<bool> _onCreateWindow(InAppWebViewController controller, CreateWindowAction action) async {
    final uri = action.request.url;
    if (uri == null) return false;
    switch (routeFor(uri)) {
      case LinkRoute.stay:
        if (!mounted) return false;
        if (_goesElsewhere(uri)) return false;
        unawaited(Navigator.of(context).push(MaterialPageRoute<void>(
          fullscreenDialog: true,
          builder: (_) => _WindowPage(windowId: action.windowId, url: uri, userAgent: CrmConfig.userAgentProduct),
        )));
        return true;
      case LinkRoute.external:
        await _openExternally(uri);
        return false;
      case LinkRoute.block:
        return false;
    }
  }

  Future<NavigationActionPolicy> _shouldOverride(InAppWebViewController controller, NavigationAction action) async {
    final uri = action.request.url;
    if (uri == null) return NavigationActionPolicy.ALLOW;
    // A frame inside a page (a video, MFC) keeps its own address.
    if (!action.isForMainFrame && (uri.scheme == 'https' || uri.scheme == 'http' || uri.scheme == 'about')) {
      return NavigationActionPolicy.ALLOW;
    }
    switch (routeFor(uri)) {
      case LinkRoute.stay:
        return _goesElsewhere(uri) ? NavigationActionPolicy.CANCEL : NavigationActionPolicy.ALLOW;
      case LinkRoute.external:
        await _openExternally(uri);
        return NavigationActionPolicy.CANCEL;
      case LinkRoute.block:
        return NavigationActionPolicy.CANCEL;
    }
  }

  /// A page of the other view, handed to it.
  bool _goesElsewhere(Uri uri) {
    if (!widget.hasOtherView() || !belongsInOtherView(uri, inChats: widget.chats)) return false;
    widget.onOther(uri);
    return true;
  }

  void _loaded(InAppWebViewController controller) {
    // Android also calls onLoadStop for failed loads. Keep Retry visible.
    if (!mounted || controller != _controller || _failedLoad) return;
    _loaderLimit?.cancel();
    if (_firstLoadDone && !_offline) return;
    setState(() {
      _firstLoadDone = true;
      _offline = false;
    });
  }

  void _rendererGone(InAppWebViewController controller) {
    if (!mounted || controller != _controller) return;
    _controller = null;
    final now = DateTime.now();
    _restarts.removeWhere((at) => now.difference(at) > const Duration(minutes: 2));
    if (_restarts.length >= 3) {
      _recoveryPaused = true;
      _loaderLimit?.cancel();
      setState(() => _offline = true);
      return;
    }
    _restarts.add(now);
    _rebuildView();
  }

  void _rebuildView() {
    setState(() {
      _generation++;
      _firstLoadDone = _failedLoad = _offline = false;
    });
    _watchStartup();
  }

  Future<void> _retry() async {
    if (!mounted || !_offline) return;
    if (_recoveryPaused) {
      _restarts.clear();
      _recoveryPaused = false;
    }
    final c = _controller;
    if (c == null) {
      _rebuildView();
      return;
    }
    setState(() => _offline = _firstLoadDone = false);
    _watchStartup();
    try {
      final current = await c.getUrl();
      if (!mounted || c != _controller) return;
      final target = recoverableCrmPage(current) ?? _lastPage ?? _home;
      await c.loadUrl(urlRequest: URLRequest(url: WebUri(target.toString())));
    } catch (_) {
      if (mounted && c == _controller) setState(() => _offline = true);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Offline when the app went to the background: try again on return.
    if (state != AppLifecycleState.resumed) {
      _loaderLimit?.cancel();
    } else if (_offline && !_recoveryPaused) {
      unawaited(_retry());
    } else if (!_firstLoadDone && !_recoveryPaused) {
      _watchStartup();
    }
  }

  @override
  Widget build(BuildContext context) {
    final generation = _generation;
    final initial = generation == 0 ? widget.start : _lastPage ?? _home;
    return Stack(
      fit: StackFit.expand,
      children: [
            SafeArea(
              // The CRM pads its own bottom (env(safe-area-inset-bottom)).
              bottom: false,
              child: InAppWebView(
                key: ValueKey<int>(generation),
                gestureRecognizers: _webGestures,
                initialUrlRequest: URLRequest(url: WebUri(initial.toString())),
                initialUserScripts: UnmodifiableListView<UserScript>([
                  UserScript(
                    source: nativeTabsScript,
                    injectionTime: UserScriptInjectionTime.AT_DOCUMENT_START,
                    forMainFrameOnly: true,
                  ),
                  UserScript(
                    source: downloadBridgeScript,
                    injectionTime: UserScriptInjectionTime.AT_DOCUMENT_START,
                    forMainFrameOnly: true,
                  ),
                ]),
                initialSettings: InAppWebViewSettings(
                  applicationNameForUserAgent: CrmConfig.userAgentProduct,
                  javaScriptEnabled: true,
                  javaScriptCanOpenWindowsAutomatically: true,
                  supportMultipleWindows: true,
                  useShouldOverrideUrlLoading: true,
                  useOnDownloadStart: true,
                  mediaPlaybackRequiresUserGesture: false,
                  allowsInlineMediaPlayback: true,
                  allowsBackForwardNavigationGestures: true,
                  allowsLinkPreview: false,
                  geolocationEnabled: true,
                  allowFileAccess: false,
                  useHybridComposition: true,
                  hardwareAcceleration: false,
                  useOnRenderProcessGone: true,
                  offscreenPreRaster: false,
                  // No previous / next / done bar above the iPhone's keyboard,
                  // in any field (asked 25 Dec 2026), as in the student app.
                  disableInputAccessoryView: true,
                  isInspectable: false,
                ),
                onWebViewCreated: (controller) {
                  if (!mounted || generation != _generation) return;
                  _controller = controller;
                  controller.addJavaScriptHandler(
                    handlerName: CrmConfig.bridgeName,
                    callback: (args) => _bridge(controller, args),
                  );
                  controller.addJavaScriptHandler(
                    handlerName: 'FoorsaShellTheme',
                    callback: (args) {
                      if (args.isNotEmpty) _setChrome(args.first);
                      return null;
                    },
                  );
                  // The sign-in screen can be interactive while a logo or
                  // another nonessential page resource is still downloading.
                  controller.addJavaScriptHandler(
                    handlerName: 'FoorsaCrmReady',
                    callback: (_) { _loaded(controller); return null; },
                  );
                  final pending = _pendingRoute;
                  _pendingRoute = null;
                  if (pending != null && pending != initial) {
                    unawaited(controller.loadUrl(urlRequest: URLRequest(url: WebUri(pending.toString()))));
                  }
                },
                onLoadStart: (controller, url) {
                  if (controller != _controller) return;
                  _failedLoad = false;
                  // A new page says again whether there is a bar.
                  widget.onReload();
                },
                onUpdateVisitedHistory: (controller, url, isReload) {
                  if (controller == _controller && !_failedLoad) _lastPage = recoverableCrmPage(url);
                },
                onLoadStop: (controller, url) {
                  if (controller == _controller && !_failedLoad) _lastPage = recoverableCrmPage(url);
                  // Some WebViews do not call shouldOverrideUrlLoading for a redirect.
                  if (widget.chats && controller == _controller && url != null &&
                      CrmConfig.isCrm(url) && url.path == '/' && url.queryParameters['widget'] == 'inbox') {
                    widget.onOther(url);
                    return;
                  }
                  _loaded(controller);
                  _readChrome();
                },
                onReceivedError: (controller, request, error) {
                  if (!mounted || controller != _controller || request.isForMainFrame != true) return;
                  if (error.type == WebResourceErrorType.CANCELLED ||
                      !crmLoadFailed(ios: Platform.isIOS, code: error.type.toNativeValue(), description: error.description)) {
                    return;
                  }
                  _loaderLimit?.cancel();
                  _failedLoad = true;
                  setState(() {
                    _offline = true;
                    _firstLoadDone = true;
                  });
                },
                onPermissionRequest: _onPermission,
                onGeolocationPermissionsShowPrompt: _onGeolocation,
                onDownloadStartRequest: (controller, request) => _download(request),
                onCreateWindow: _onCreateWindow,
                shouldOverrideUrlLoading: _shouldOverride,
                // Start a clean view at the most recent safe CRM path.
                onWebContentProcessDidTerminate: _rendererGone,
                onRenderProcessGone: (controller, detail) => _rendererGone(controller),
              ),
            ),
        if (!_firstLoadDone && !_offline) const _LoadingScreen(),
        if (_offline) _OfflineScreen(onRetry: _retry),
      ],
    );
  }
}

/// A Foorsa page the CRM opened in a new tab, over the CRM.
class _WindowPage extends StatelessWidget {
  const _WindowPage({required this.windowId, required this.url, required this.userAgent});

  final int windowId;
  final Uri url;
  final String userAgent;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(
        backgroundColor: const Color(CrmConfig.navy),
        foregroundColor: Colors.white,
        title: Text(url.host, style: const TextStyle(fontSize: 15)),
        leading: IconButton(
          icon: const Icon(Icons.close),
          tooltip: 'Close',
          onPressed: () => Navigator.of(context).pop(),
        ),
      ),
      body: InAppWebView(
        windowId: windowId,
        gestureRecognizers: _webGestures,
        initialSettings: InAppWebViewSettings(
          applicationNameForUserAgent: userAgent,
          mediaPlaybackRequiresUserGesture: false,
          allowsInlineMediaPlayback: true,
          useHybridComposition: true,
          hardwareAcceleration: false,
          useShouldOverrideUrlLoading: true,
          allowFileAccess: false,
          disableInputAccessoryView: true,
        ),
        shouldOverrideUrlLoading: (controller, action) async {
          final uri = action.request.url;
          if (uri == null || !action.isForMainFrame) return NavigationActionPolicy.ALLOW;
          switch (routeFor(uri)) {
            case LinkRoute.stay:
              return NavigationActionPolicy.ALLOW;
            case LinkRoute.external:
              await launchUrl(uri, mode: LaunchMode.externalApplication);
              return NavigationActionPolicy.CANCEL;
            case LinkRoute.block:
              return NavigationActionPolicy.CANCEL;
          }
        },
        onCloseWindow: (controller) {
          if (Navigator.of(context).canPop()) Navigator.of(context).pop();
        },
      ),
    );
  }
}

class _LoadingScreen extends StatelessWidget {
  const _LoadingScreen();

  @override
  Widget build(BuildContext context) {
    return Positioned.fill(
      child: ColoredBox(
        color: Colors.white,
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Image.asset('assets/logo.png', width: 104, height: 104, semanticLabel: 'Foorsa'),
              const SizedBox(height: 28),
              const SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(strokeWidth: 2.2, color: Color(CrmConfig.navy)),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _OfflineScreen extends StatelessWidget {
  const _OfflineScreen({required this.onRetry});

  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Positioned.fill(
      child: ColoredBox(
        color: Colors.white,
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 32),
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Image.asset('assets/logo.png', width: 72, height: 72, excludeFromSemantics: true),
                  const SizedBox(height: 24),
                  const Text(
                    'Foorsa CRM is not reachable',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: Color(CrmConfig.navy), fontSize: 20, fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 10),
                  const Text(
                    'Check your internet connection, then try again.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: Color(0xFF6E6E73), fontSize: 15, height: 1.4),
                  ),
                  const SizedBox(height: 28),
                  FilledButton(
                    style: FilledButton.styleFrom(
                      backgroundColor: const Color(CrmConfig.navy),
                      foregroundColor: Colors.white,
                      minimumSize: const Size(160, 48),
                      shape: const StadiumBorder(),
                    ),
                    onPressed: onRetry,
                    child: const Text('Try again', style: TextStyle(fontWeight: FontWeight.w600)),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
