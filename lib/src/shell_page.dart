/// The WebView shell around https://student.foorsa.ma.
///
/// Student edition: adviser-message push and incoming adviser calls, and no pull-to-refresh — the
/// portal refreshes itself quietly every 5 minutes, so the gesture would
/// only offer a jarring full reload. Uploads, downloads,
/// theme-matched status bar (via the FoorsaShellTheme bridge message), and
/// sensible back handling.
library;

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:open_filex/open_filex.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:flutter_pdfview/flutter_pdfview.dart';
import 'package:image_picker/image_picker.dart';
import 'package:file_picker/file_picker.dart';
import 'package:permission_handler/permission_handler.dart' as ph;
import 'package:url_launcher/url_launcher.dart' as launcher;

import 'app_distribution.dart';
import 'app_language.dart';
import 'boot_loader_gate.dart';
import 'bridge_files.dart';
import 'config.dart';
import 'embedded_navigation.dart';
import 'file_fetch.dart';
import 'kept_files.dart';
import 'quick_sign_in_offer.dart';
import 'shell_appearance.dart';
import 'shell_capabilities.dart';
import 'shell_haptics.dart';
import 'onboarding/flight_loader.dart';
import 'shell_screens.dart';
import 'social_sign_in.dart';
import 'guided_scanner/guided_scan_page.dart';
import 'guided_scanner/native_document_scanner.dart';
import 'guided_scanner/scan_document_profile.dart';
import 'onboarding/onboarding_gate.dart';
import 'portal_handover.dart';
import 'portal_permissions.dart';
import 'trusted_portal.dart';
import 'notification_taps.dart';
import 'student_push.dart';
import 'student_calls.dart';
import 'student_biometrics.dart';
import 'chat_viewport.dart';
import 'crash_reports.dart';
import 'web_back.dart';
import 'web_view_composition.dart';
import 'web_view_recovery.dart';

/// What the shell itself says around the portal, in the student's language.
const _quickSignInNotSaved = Words(
    'Quick sign-in could not be saved. You can keep using your password.',
    'La connexion rapide n’a pas pu être enregistrée. Vous pouvez continuer '
        'avec votre mot de passe.',
    'تعذّر حفظ تسجيل الدخول السريع. يمكنك مواصلة استخدام كلمة المرور.');
const _scanAlreadyOpen = Words(
    'A scan is already open. Finish or cancel it first.',
    'Un scan est déjà ouvert. Terminez-le ou annulez-le d’abord.',
    'هناك مسح ضوئي مفتوح بالفعل. يرجى إنهاؤه أو إلغاؤه أولًا.');
const _scanInPortal = Words(
    'Open your document in the student portal to scan it.',
    'Ouvrez votre document dans le portail étudiant pour le scanner.',
    'افتح وثيقتك في بوابة الطالب لمسحها ضوئيًا.');
const _scannerExpired = Words(
    'The scanner connection expired. Close and reopen your document to try '
        'again.',
    'La connexion au scanner a expiré. Fermez puis rouvrez votre document '
        'pour réessayer.',
    'انتهت صلاحية الاتصال بالماسح الضوئي. أغلق وثيقتك ثم افتحها من جديد '
        'لإعادة المحاولة.');
const _cameraAccess = Words(
    'Allow camera access for ${AppConfig.appName} in Settings, then try again.',
    'Autorisez l’accès à l’appareil photo pour ${AppConfig.appName} dans les '
        'Réglages, puis réessayez.',
    'اسمح لتطبيق ${AppConfig.appName} بالوصول إلى الكاميرا من الإعدادات، ثم أعد '
        'المحاولة.');
const _cameraCouldNotOpen = Words(
    'The document camera could not open. Please try again.',
    'L’appareil photo n’a pas pu s’ouvrir. Veuillez réessayer.',
    'تعذّر فتح كاميرا الوثائق. يرجى إعادة المحاولة.');
const _savedInFiles = Words('Saved in Files › ${AppConfig.appName}',
    'Enregistré dans Fichiers › ${AppConfig.appName}',
    'تم الحفظ في الملفات › ${AppConfig.appName}');
const _savedInDownloads = Words('Saved in Downloads',
    'Enregistré dans Téléchargements', 'تم الحفظ في التنزيلات');
const _open = Words('Open', 'Ouvrir', 'فتح');
const _couldNotOpen = Words('This file could not be opened',
    'Ce fichier n’a pas pu être ouvert', 'تعذّر فتح هذا الملف');
const _downloading =
    Words('Downloading {name}…', 'Téléchargement de {name}…', 'جارٍ تنزيل {name}…');
const _saved = Words('Saved: {name}', 'Enregistré\u00A0: {name}', 'تم الحفظ: {name}');
const _backAgain = Words('Press back again to exit',
    'Appuyez à nouveau sur Retour pour quitter',
    'اضغط على رجوع مرة أخرى للخروج');

class ShellPage extends StatefulWidget {
  const ShellPage({
    super.key,
    this.appearance,
    this.webViewDelay = Duration.zero,
  });

  /// The theme the portal last said the student chose (read before the first
  /// frame, main.dart); null follows the phone.
  final ShellAppearance? appearance;

  /// When the WebView is created. Its platform-view set-up holds the UI
  /// thread for a moment, so a first launch waits until the onboarding's
  /// takeoff has flown (onboarding/onboarding_gate.dart). With none, it is
  /// created as soon as the loading screen's first frame is drawn
  /// (boot_loader_gate.dart).
  final Duration webViewDelay;

  @override
  State<ShellPage> createState() => _ShellPageState();
}


class _ShellPageState extends State<ShellPage> with WidgetsBindingObserver {
  final PendingPage _pushOpen = PendingPage();
  late final StudentPush _push = StudentPush(
    openChat: (route) async {
      _pushOpen.ask(route);
      await _openPushChat();
    },
    openUpdate: (route) async { _pushOpen.ask(route); await _openPushChat(); },
    openCalendar: () async { _pushOpen.ask('/calendar'); await _openPushChat(); },
    chatIsVisible: (route) async {
      final url = await _controller?.getUrl();
      return _isTrustedPortal(url) && matchesPushPage(route, url);
    },
  );
  Future<void> _openPushChat() async {
    final controller = _controller;
    if (controller == null || !mounted) return;
    final destination = _pushOpen.take();
    if (destination == null) return;
    await controller.loadUrl(urlRequest: URLRequest(
      url: WebUri(Uri.parse(AppConfig.baseUrl).resolve(destination).toString()),
    ));
  }
  InAppWebViewController? _controller;
  PackageInfo? _packageInfo;
  /// When the loading screen gives way to the portal, and when its loader
  /// starts to move (boot_loader_gate.dart). On a first launch the loader is
  /// under the onboarding and does not rest.
  late final BootLoaderGate _loader =
      BootLoaderGate(rests: widget.webViewDelay == Duration.zero);
  Timer? _holdTimer;
  Timer? _restTimer;
  /// Gone from the tree once its fade has ended.
  bool _loaderRemoved = false;
  late ShellAppearance? _appearance = widget.appearance;
  final ShellAppearanceStore _appearanceStore = ShellAppearanceStore();
  final ShellHaptics _haptics = ShellHaptics();
  bool _bootWebView = false;
  late bool _chatUnderStatusBar = chatUsesStatusBarArea(
    Uri.parse(AppConfig.baseUrl), AppConfig.baseUrl, isIOS: Platform.isIOS,
  );
  bool _loadFailed = false;
  /// The CURRENT navigation reported a main-frame error. Android fires
  /// onLoadStop even for failed loads, so "finished" alone must never be
  /// trusted as success — this flag is what onLoadStop consults.
  bool _errorThisLoad = false;
  /// While offline: quiet retry loop behind the branded overlay.
  Timer? _retryTimer;
  /// When the main page's current load started, until it stops or fails: the
  /// retry leaves a slow load to finish (shouldRetryLoad).
  DateTime? _loadStartedAt;
  /// The page to come back to when the web view dies or a load fails
  /// (web_view_recovery.dart): never Home while a page was open.
  final WebViewRecovery _recovery = WebViewRecovery(Uri.parse(AppConfig.baseUrl));
  final AppPresence _presence = AppPresence();
  /// Bumped to build a new web view: Android's is unusable once its render
  /// process is gone.
  int _webViewGeneration = 0;
  /// Running from the moment a web view is put on the screen until it says it
  /// was created, while the app can draw (web_view_recovery.dart).
  late final WebViewStartWatch _startWatch = WebViewStartWatch(
    lifecycle: () => WidgetsBinding.instance.lifecycleState,
    onStuck: () {
      if (!mounted || _controller != null) return;
      unawaited(CrashReports.instance.report('Web view stopped: not created in time'));
      _enterOffline();
    },
  );
  // After WebKit loses a process the view still exists, but a request to
  // reload it can be acknowledged without a navigation ever starting.
  WebViewStartWatch? _reloadWatch;
  DateTime? _lastBackPress;
  Color _chromeColor = const Color(0xFF0B1220);
  String _scannerNonce = _newScannerNonce();
  bool _scanInProgress = false;
  /// What was picked or scanned, until a page has it (kept_files.dart).
  final KeptFiles _kept = KeptFiles();
  final StudentBiometrics _biometrics = StudentBiometrics(
    origin: Uri.parse(AppConfig.baseUrl).origin,
  );
  final String _biometricBoot = _newScannerNonce();
  String _biometricScript = '';
  bool _biometricWasEnabled = false;
  bool _biometricBusy = false;
  int _biometricGeneration = 0;

  Future<void> _prepareBiometrics() async {
    // Nothing here prompts or reads a credential. The first frame always
    // draws, and what the web view needs is read while the app waits for it
    // (on a first launch, for the takeoff), not after.
    final session = _readSession();
    final cutShort = Platform.isAndroid ? OpenPick.read() : null;
    await whenWebViewMayStart(
        delay: widget.webViewDelay,
        firstFrame: WidgetsBinding.instance.waitUntilFirstFrameRasterized);
    await session;
    if (await cutShort case final pick? when mounted) {
      // The page they were on, not Home.
      _recovery.notePage(pick.page, trusted: _isTrustedPortal(pick.page));
      unawaited(_kept.takeUp(pick));
    }
    if (!mounted) return;
    // The portal always opens, on the student's session when they have one:
    // it lasts across launches. Quick sign-in is for after a sign-out: the
    // sign-in screen then offers Face ID or the fingerprint (on a tap), with
    // the password underneath it.
    setState(() {
      _biometricWasEnabled = _biometrics.enabled;
      _bootWebView = true;
      _decideComposition();
    });
    _watchWebViewStart();
  }

  Future<void> _readSession() async {
    try {
      _biometricScript = await rootBundle.loadString('assets/biometric_session.js');
      await _biometrics.initialize();
    } catch (_) {
      // Never let unavailable preferences prevent ordinary password sign-in.
    }
  }

  UserScript _sessionScript() => UserScript(
    groupName: 'foorsa-biometric-session',
    source: _biometricScript.replaceFirst('const config = FOORSA_CONFIG;',
      'const config = ${jsonEncode({
        'origin': Uri.parse(AppConfig.baseUrl).origin,
        'boot': _biometricBoot,
        'protected': _biometricWasEnabled || _biometrics.enabled,
        'token': null,
      })};'),
    injectionTime: UserScriptInjectionTime.AT_DOCUMENT_START,
    forMainFrameOnly: true,
  );

  /// Rebuilds the session script after quick sign-in is forgotten or turned
  /// off. The script no longer moves the session for it (from 1.2.39), so a
  /// reload keeps the student signed in either way.
  Future<void> _refreshSessionScript() async {
    final controller = _controller;
    if (controller == null) return;
    await controller.removeUserScriptsByGroupName(groupName: 'foorsa-biometric-session');
    await controller.addUserScript(userScript: _sessionScript());
  }

  void _biometricNotice(String message) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  /// [words] in the student's language now.
  String _say(Words words) => words.of(ShellLanguage.instance.current);

  // ── The student's language (app_language.dart) ───────────────────────────
  static const _languageScriptGroup = 'foorsa-portal-language';

  /// Gives the portal the app's language before its code runs, when the app
  /// has one; null when nobody has chosen on this phone (the portal asks).
  UserScript? _languageScript() {
    final source = portalLanguageScriptFor(
        ShellLanguage.instance, Uri.parse(AppConfig.baseUrl).origin);
    if (source == null) return null;
    return UserScript(
      groupName: _languageScriptGroup,
      source: source,
      injectionTime: UserScriptInjectionTime.AT_DOCUMENT_START,
      forMainFrameOnly: true,
    );
  }

  /// The language changed (the onboarding's first step, or the portal's
  /// Settings): the app's screens redraw in it, the next page load is given
  /// it, and a choice made in the onboarding reaches the page already open
  /// behind it, which starts again in it.
  void _languageChanged() {
    if (!mounted) return;
    setState(() {});
    unawaited(_handLanguageToPortal());
  }

  Future<void> _handLanguageToPortal({bool refreshScript = true}) async {
    final controller = _controller;
    final language = ShellLanguage.instance.chosen;
    if (controller == null || language == null) return;
    try {
      if (refreshScript) {
        await controller.removeUserScriptsByGroupName(
            groupName: _languageScriptGroup);
        final script = _languageScript();
        if (script != null) await controller.addUserScript(userScript: script);
      }
      final handOver = ShellLanguage.instance.handOver;
      if (handOver != null && _isTrustedPortal(await controller.getUrl())) {
        await controller.evaluateJavascript(
            source: portalLanguageScript(
          origin: Uri.parse(AppConfig.baseUrl).origin,
          language: language,
          handOver: handOver,
          announce: true,
        ));
      }
    } catch (_) {
      // The next page load is given it, or the portal asks itself.
    }
  }

  static bool _isCancellation(PlatformException error) {
    final text = '${error.code} ${error.message ?? ''}'.toLowerCase();
    return text.contains('cancel') || text.contains('-128');
  }

  Future<bool> _biometricSessionIsCurrent(String token, String nonce) async {
    final controller = _controller;
    if (!mounted || controller == null || nonce != _scannerNonce ||
        !_isTrustedPortal(await controller.getUrl())) {
      return false;
    }
    return await controller.evaluateJavascript(source:
      'location.origin === ${jsonEncode(Uri.parse(AppConfig.baseUrl).origin)} && '
      'window.__foorsaBiometrics?.matches(${jsonEncode(token)}) === true') == true;
  }

  Future<bool> _protectWebSession(String token) async => await _controller?.evaluateJavascript(source:
      'location.origin === ${jsonEncode(Uri.parse(AppConfig.baseUrl).origin)} && '
      'window.__foorsaBiometrics?.protect(${jsonEncode(token)}) === true') == true;

  Future<Object?> _handleBiometrics(List<dynamic> args) async {
    if (args.isEmpty || args.first is! Map) return null;
    final data = args.first as Map;
    final nonce = data['nonce'];
    if (nonce is! String || nonce != _scannerNonce ||
        !_isTrustedPortal(await _controller?.getUrl())) {
      return null;
    }
    switch (data['operation']) {
      case 'forget':
        // An expired or rejected session, or a deleted account. Signing out
        // keeps quick sign-in and never sends this.
        _biometricGeneration++;
        try { await _biometrics.forget(); } catch (_) { /* No credential is returned. */ }
        _biometricWasEnabled = false;
        try { await _refreshSessionScript(); } catch (_) { /* The web view may have closed. */ }
        return null;
      case 'status':
        final available = await _biometrics.available();
        return {'available': available, 'enabled': _biometrics.enabled, 'kind': _biometrics.kind};
      case 'unlock':
        return _unlockForPortal();
      case 'enable':
        return _enableForPortal(data['token'], nonce);
      case 'disable':
        _biometricGeneration++;
        try { await _biometrics.forget(); } catch (_) { return {'ok': false, 'reason': 'failed'}; }
        _biometricWasEnabled = false;
        try { await _refreshSessionScript(); } catch (_) { /* The next launch reads the stored state. */ }
        return {'ok': true};
      case 'session':
        return _offerAfterSignIn(data['token'], nonce, fresh: data['fresh'] == true);
    }
    return null;
  }

  /// The sign-in screen's Face ID / fingerprint button. The OS prompt reads the
  /// saved session; the server confirms it before the portal is handed it.
  Future<Map<String, Object?>> _unlockForPortal() async {
    if (_biometricBusy) return {'ok': false, 'reason': 'busy'};
    if (!_biometrics.enabled) return {'ok': false, 'reason': 'unavailable'};
    _biometricBusy = true;
    try {
      final StudentSession? session;
      try {
        session = await _biometrics.unlock();
      } on PlatformException catch (error) {
        return {'ok': false, 'reason': _isCancellation(error) ? 'cancelled' : 'failed'};
      }
      if (session == null) {
        // Nothing usable is saved any more (a changed Face ID or fingerprint
        // set removes it): the password is the way back in.
        await _biometrics.forget();
        _biometricWasEnabled = false;
        return {'ok': false, 'reason': 'expired'};
      }
      switch (await _biometrics.validate(session)) {
        case SessionValidity.unavailable:
          return {'ok': false, 'reason': 'offline'};
        case SessionValidity.expired:
          await _biometrics.forget();
          _biometricWasEnabled = false;
          return {'ok': false, 'reason': 'expired'};
        case SessionValidity.valid:
          _biometricWasEnabled = true;
          return {'ok': true, 'token': session.token};
      }
    } catch (_) {
      return {'ok': false, 'reason': 'failed'};
    } finally {
      _biometricBusy = false;
    }
  }

  /// Profile › Settings turned it on for the session open now.
  Future<Map<String, Object?>> _enableForPortal(Object? token, String nonce) async {
    if (token is! String) return {'ok': false, 'reason': 'unavailable'};
    if (_biometricBusy) return {'ok': false, 'reason': 'busy'};
    final session = StudentSession.parse(token);
    if (session == null) return {'ok': false, 'reason': 'unavailable'};
    final generation = _biometricGeneration;
    _biometricBusy = true;
    try {
      if (!await _biometricSessionIsCurrent(session.token, nonce)) return {'ok': false, 'reason': 'unavailable'};
      if (!await _biometrics.available()) return {'ok': false, 'reason': 'not_set_up'};
      switch (await _biometrics.validate(session)) {
        case SessionValidity.unavailable:
          return {'ok': false, 'reason': 'offline'};
        case SessionValidity.expired:
          return {'ok': false, 'reason': 'expired'};
        case SessionValidity.valid:
          break;
      }
      // A different account must never inherit the previous student's vault.
      if (_biometrics.enabled && !_biometrics.hasSavedSession(session)) await _biometrics.forget();
      if (!await _biometrics.save(session)) return {'ok': false, 'reason': 'failed'};
      if (generation != _biometricGeneration || !await _biometricSessionIsCurrent(session.token, nonce) ||
          !await _protectWebSession(session.token)) {
        await _biometrics.forget();
        return {'ok': false, 'reason': 'failed'};
      }
      _biometricWasEnabled = true;
      return {'ok': true};
    } on PlatformException catch (error) {
      return {'ok': false, 'reason': _isCancellation(error) ? 'cancelled' : 'failed'};
    } catch (_) {
      return {'ok': false, 'reason': 'failed'};
    } finally {
      _biometricBusy = false;
    }
  }

  /// After a password sign-in, once the server has confirmed the session; also
  /// for a session kept from an earlier launch ([fresh] false), offered at most
  /// once a week to a student who has not turned quick sign-in on.
  Future<Object?> _offerAfterSignIn(Object? token, String nonce, {required bool fresh}) async {
    if (token is! String) return null;
    if (_biometricBusy) return {'retry': true};
    final session = StudentSession.parse(token);
    if (session == null) return null;
    final generation = _biometricGeneration;
    _biometricBusy = true;
    try {
      if (!await _biometricSessionIsCurrent(session.token, nonce)) return null;
      // A different account must never inherit the previous student's vault.
      if (_biometrics.replacedBy(session, fresh: fresh)) await _biometrics.forget();
      if (!_biometrics.shouldOffer(session.owner) || !await _biometrics.available() ||
          await _biometrics.validate(session) != SessionValidity.valid ||
          !await _biometricSessionIsCurrent(session.token, nonce) || !mounted) {
        return null;
      }
      final enable = await showQuickSignInOffer(context, label: _biometrics.label, dark: _isDark(context));
      if (generation != _biometricGeneration || !await _biometricSessionIsCurrent(session.token, nonce)) return null;
      if (!enable) { await _biometrics.defer(session.owner); return null; }
      if (!await _biometrics.save(session)) return null;
      if (generation != _biometricGeneration || !await _biometricSessionIsCurrent(session.token, nonce)) {
        await _biometrics.forget();
        return null;
      }
      if (!await _protectWebSession(session.token)) {
        await _biometrics.forget();
        throw StateError('The session changed before it could be protected');
      }
      // No note on success: the system's own Face ID check has just said it.
      _biometricWasEnabled = true;
    } catch (_) {
      _biometricNotice(_say(_quickSignInNotSaved));
    } finally {
      _biometricBusy = false;
    }
    return null;
  }


  void _updateChatViewport(Uri? url) {
    final enabled = chatUsesStatusBarArea(
      url, AppConfig.baseUrl, isIOS: Platform.isIOS,
    );
    if (mounted && enabled != _chatUnderStatusBar) {
      setState(() => _chatUnderStatusBar = enabled);
    }
  }

  static String _newScannerNonce() {
    final random = math.Random.secure();
    return base64UrlEncode(
      List<int>.generate(24, (_) => random.nextInt(256)),
    );
  }

  Future<void> _republishScannerNonce() async {
    final controller = _controller;
    if (controller == null) return;
    try {
      await _publishScannerNonce(controller);
    } catch (_) {
      // The page is going; the next load publishes it.
    }
  }

  Future<void> _publishScannerNonce(InAppWebViewController controller) async {
    final current = await controller.getUrl();
    if (!_isTrustedPortal(current)) return;
    final nonce = _scannerNonce;
    // evaluateJavascript executes in the main frame. A cross-origin iframe
    // cannot read this token, so it cannot request an official-document
    // capture through the old List-arguments JS handler in WebView 6.1.5.
    await controller.evaluateJavascript(source:
      'if (location.origin === ${jsonEncode(Uri.parse(AppConfig.baseUrl).origin)}) {'
      'Object.defineProperty(window, "__foorsaScannerNonce", '
      '{value: ${jsonEncode(nonce)}, configurable: true, enumerable: false});'
      // Quick sign-in talks to the shell with the same nonce. Until 1.2.21 it
      // was handed over only before a scan, so the sign-in offer never showed.
      'window.__foorsaBiometrics?.ready(${jsonEncode(nonce)});'
      // The push registration waits for it (studentPush.ts): the portal
      // often asks before the page has finished loading, and was answered
      // "pending" until it gave up.
      'window.dispatchEvent(new Event("foorsa-shell-session"));}'
    );
  }

  @override
  void initState() {
    super.initState();
    // The web view's start is timed only while the app is on screen.
    WidgetsBinding.instance.addObserver(this);
    ShellLanguage.instance.addListener(_languageChanged);
    _push.onTokenChanged = () async {
      final controller = _controller;
      if (controller != null && _isTrustedPortal(await controller.getUrl())) {
        await controller.evaluateJavascript(source: "window.dispatchEvent(new Event('foorsa-push-token-changed'))");
      }
    };
    unawaited(_push.start());
    // Minimum splash so a fast load can't flash it; the screen otherwise
    // lifts when the portal has its first screen (BootLoaderGate).
    Timer(BootLoaderGate.minimum, () {
      if (mounted) setState(_loader.minimumPassed);
    });
    // The loader rests on its first picture until the web view is made
    // (onWebViewCreated), and never for long.
    if (_loader.resting) {
      _restTimer = Timer(BootLoaderGate.restLimit, () {
        if (mounted && _loader.resting) setState(_loader.restExpired);
      });
    }
    // Let the loading screen paint its first frame before the WebView's
    // platform-view init grabs the UI thread.
    unawaited(_prepareBiometrics());
    PackageInfo.fromPlatform().then((v) {
      _packageInfo = v;
      CrashReports.instance.build = '${v.version}+${v.buildNumber}';
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.light,
        statusBarBrightness: Brightness.dark,
      ));
    });
  }


  // ── Offline handling ──────────────────────────────────────────────────────
  void _enterOffline() {
    if (!_loadFailed) {
      setState(() {
        _loadFailed = true;
        _loader.pageLoaded();
      });
    }
    // Auto-recover: retry quietly until a load succeeds. The branded offline
    // screen stays on top the whole time, so a failed retry can never flash
    // the WebView's own error page.
    _retryTimer ??=
        Timer.periodic(const Duration(seconds: 6), (_) => _retry());
  }

  /// The page the student was on, not the start page: loading Home here sent
  /// a student back to Home after any failed or interrupted load.
  // A deliberate tap can recover a stalled renderer immediately. Keep the
  // periodic retry conservative so slow connections have time to finish.
  DateTime? _lastManualRetry;
  void _retryNow() {
    if (!mounted || !_loadFailed || _recovery.restartPending ||
        !appCanDraw(WidgetsBinding.instance.lifecycleState)) {
      return;
    }
    final now = DateTime.now();
    final previous = _lastManualRetry;
    if (previous != null && now.difference(previous) < const Duration(seconds: 3)) return;
    _lastManualRetry = now;
    if (_controller == null || _reloadWatch != null || _loadStartedAt != null) {
      _loadStartedAt = null;
      _rebuildWebView();
    } else {
      _retry();
    }
  }

  void _retry() {
    if (_recovery.restartPending || _reloadWatch != null || !appCanDraw(WidgetsBinding.instance.lifecycleState)) return;
    final controller = _controller;
    if (controller == null) {
      // A web view still being made is left to finish: a new one every six
      // seconds threw each away before a slow phone was done with it.
      if (!_startWatch.mayRebuild()) return;
      _rebuildWebView();
      return;
    }
    final now = DateTime.now();
    if (!shouldRetryLoad(loadStartedAt: _loadStartedAt, now: now)) return;
    _loadStartedAt = now;
    unawaited(_loadSavedPage(controller, _recovery.pageToReload(),
        limit: retryLoadPatience));
  }

  /// A new web view on the page the student was on (Android, after its render
  /// process is gone: the old one must not be touched again).
  void _rebuildWebView() {
    if (!mounted) return;
    _stopReloadWatch();
    setState(() {
      _controller = null;
      PortalHandover.instance.controller = null;
      _webViewGeneration++;
      _decideComposition();
    });
    _watchWebViewStart();
  }

  /// A web view that never says it was created (on 1 Nov 2026 some phones'
  /// WebView refused a settings call while it was being made) would leave the
  /// student on the loader for good. After [webViewStartLimit] on screen the
  /// offline screen takes over: it says so, and its retry makes a new web
  /// view. Time the app spends hidden does not count (WebViewStartWatch).
  void _watchWebViewStart() => _startWatch.start();

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _presence.lifecycleChanged(state);
    _startWatch.lifecycleChanged(state);
    _reloadWatch?.lifecycleChanged(state);
    if (_recovery.restartPending) {
      unawaited(_resumePage(state));
    } else if (state == AppLifecycleState.resumed && _loadFailed) {
      _retry();
    }
  }

  void _stopReloadWatch([InAppWebViewController? source]) {
    if (source != null && !identical(source.platform, _controller?.platform)) return;
    _reloadWatch?.dispose();
    _reloadWatch = null;
  }

  Future<void> _webViewDied(String why, {required bool rebuild, bool crashed = false}) async {
    if (!mounted) return;
    _stopReloadWatch();
    unawaited(CrashReports.instance.report(
        pageGoneReport(why, away: _presence.wasAway, scanning: _scanInProgress, crashed: crashed),
        screen: _recovery.pageToReload().toString()));
    _loadStartedAt = null;
    if (rebuild) {
      // No bridge or pending handover may use a dead Android renderer.
      _controller = null;
      PortalHandover.instance.controller = null;
    }
    _recovery.processGone(rebuild: rebuild);
    await _resumePage(WidgetsBinding.instance.lifecycleState);
  }

  Future<void> _resumePage(AppLifecycleState? state) async {
    final rebuild = _recovery.takeRestart(state);
    if (rebuild == null || !mounted) return;
    if (!_recovery.mayRestart(DateTime.now())) {
      _enterOffline();
      return;
    }
    final controller = _controller;
    if (rebuild || controller == null) {
      _rebuildWebView();
      return;
    }
    await _loadSavedPage(controller, _recovery.pageToReload());
  }

  // The iOS channel can acknowledge a load without starting a navigation.
  // This can also happen on the offline screen's next attempt. Give that
  // retry its usual deadline and stop watching as soon as navigation starts.
  Future<void> _loadSavedPage(InAppWebViewController controller, Uri page,
      {Duration limit = webViewStartLimit}) async {
    void replaceIfStuck() {
      if (!mounted || !identical(controller, _controller)) return;
      final state = WidgetsBinding.instance.lifecycleState;
      if (state != null && state != AppLifecycleState.resumed) return;
      _rebuildWebView();
    }
    final watch = WebViewStartWatch(
      limit: limit,
      lifecycle: () => WidgetsBinding.instance.lifecycleState,
      onStuck: replaceIfStuck,
    );
    _reloadWatch = watch..start();
    try {
      await controller.loadUrl(urlRequest: URLRequest(url: WebUri(page.toString())));
    } catch (_) {
      if (identical(watch, _reloadWatch)) replaceIfStuck();
    }
  }

  void _exitOffline() {
    _retryTimer?.cancel();
    _retryTimer = null;
    _lastManualRetry = null;
    if (_loadFailed) setState(() => _loadFailed = false);
  }

  bool _isInternal(Uri uri) {
    if (uri.scheme != 'http' && uri.scheme != 'https') return false;
    final host = uri.host.toLowerCase();
    if (AppConfig.internalHosts.contains(host)) return true;
    return AppConfig.internalHostSuffixes.any((s) => host.endsWith(s));
  }

  bool _isTrustedPortal(Uri? uri) {
    return isTrustedPortalOrigin(uri, AppConfig.baseUrl);
  }

  Future<bool> _openExternally(Uri uri) async {
    try {
      return await launcher.launchUrl(uri,
          mode: launcher.LaunchMode.externalApplication);
    } catch (_) {
      return false;
    }
  }


  // ── Native pick for portal uploads (FoorsaShellPickFile) ─────────────────
  // Each file's base64 is made off the UI isolate (bridge_files.dart).
  Future<Map<String, dynamic>> _fileEntry(String name, List<int> bytes) =>
      bridgeFileEntry(name, bytes);

  /// Photos picked at once from the library: the portal reviews them as the
  /// pages of one paper, and each crosses the bridge as a data URL.
  static const _maxPickedPhotos = 10;

  /// Without a [tag] (a portal before 24 Dec 2026) every file crosses at once.
  /// With one the page is given the names, and takes the files one by one from
  /// what the app keeps (kept_files.dart): this page, or the one that takes
  /// its place if the phone closes it meanwhile.
  Future<Map<String, dynamic>> _pickForWeb(String mode, bool multiple, {String? tag}) async {
    if (tag == null) return filesForPage(await _pick(mode, multiple));
    _kept.opened(tag);
    final files = await _pick(mode, multiple, tag: tag);
    _kept.picked(tag, files);
    return files.isEmpty ? {'cancelled': true} : {'kept': KeptFiles.names(files)};
  }

  /// What the student chose: nothing when they cancelled, or when the picker
  /// could not open. On Android the pick is noted while it is open, because the
  /// phone may close the whole app behind it.
  Future<List<KeptFile>> _pick(String mode, bool multiple, {String? tag}) async {
    final noted = tag != null && Platform.isAndroid;
    if (noted) await OpenPick(tag: tag, mode: mode, page: _recovery.pageToReload()).write();
    try {
      // Several photos from the library are the pages of one paper (both
      // sides of each parent's card); the portal reviews them as one scan.
      if (mode == 'photo' && multiple) {
        final shots = await ImagePicker().pickMultiImage(
          maxWidth: 2600,
          imageQuality: 92,
          limit: _maxPickedPhotos,
        );
        return [for (final shot in shots.take(_maxPickedPhotos)) (name: shot.name, path: shot.path)];
      }
      if (mode == 'camera' || mode == 'photo') {
        if (mode == 'camera') await ph.Permission.camera.request();
        final shot = await ImagePicker().pickImage(
          source: mode == 'camera' ? ImageSource.camera : ImageSource.gallery,
          maxWidth: 2600,
          imageQuality: 92,
        );
        return [if (shot != null) (name: shot.name, path: shot.path)];
      }
      final res = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['jpg', 'jpeg', 'png', 'webp', 'heic', 'pdf'],
        allowMultiple: multiple,
        // Keep paths, not every original alongside the encoded copies.
        withData: false,
      );
      return [
        for (final file in res?.files ?? const <PlatformFile>[])
          if (file.path case final path?) (name: file.name, path: path),
      ];
    } catch (_) {
      return const [];
    } finally {
      if (noted) unawaited(OpenPick.clear());
    }
  }

  /// FoorsaShellKeptFiles (tag, 'look' | 'take' | 'scan' | 'done', index).
  Future<Object?> _keptForWeb(InAppWebViewController controller, List<dynamic> args) async {
    final tag = args.isEmpty ? null : keptTag(args[0]);
    // Official papers: only the portal's own page, as for the scanner.
    if (tag == null || !_isTrustedPortal(await controller.getUrl())) return null;
    switch (args.length > 1 ? args[1] : null) {
      case 'look':
        return _kept.look(tag);
      case 'take':
        return _kept.take(tag, args.length > 2 ? args[2] : null);
      case 'scan':
        return _kept.scan(tag);
      case 'done':
        _kept.done(tag);
    }
    return null;
  }

  // ── Guided document capture (new shells; old shells keep the picker) ──
  static const guidedScanNoBackCamera =
      'This device has no back camera to scan with. Choose a photo or a file instead.';

  Future<Map<String, dynamic>> _guidedScanForWeb(
      Object? request, Object? callingNonce, {String? tag}) async {
    if (!mounted || (!Platform.isIOS && !Platform.isAndroid)) {
      return {'unsupported': true};
    }
    if (_scanInProgress) {
      return {'error': _say(_scanAlreadyOpen)};
    }
    _scanInProgress = true;
    try {
      // The shell can navigate to external/embedded hosts. Only the exact
      // configured student portal may invoke a scanner that returns sensitive
      // passport/ID pixels over the JS bridge. The broad _isInternal() host
      // whitelist used for navigation is NOT sufficient authorization here.
      final activeUrl = await _controller?.getUrl();
      if (!_isTrustedPortal(activeUrl)) {
        return {'error': _say(_scanInPortal)};
      }
      if (callingNonce is! String || callingNonce.isEmpty ||
          callingNonce != _scannerNonce) {
        return {'error': _say(_scannerExpired)};
      }
      final status = await ph.Permission.camera.request();
      if (!status.isGranted) {
        return {'error': _say(_cameraAccess)};
      }
      if (!mounted) return {'cancelled': true};
      final profile = GuidedDocumentProfile.fromPortal(
          request, ShellLanguage.instance.current);
      if (tag != null) _kept.opened(tag);
      final scan = await _scan(profile, tag);
      if (tag != null) _kept.scanned(tag, scan);
      // Recheck the trusted origin after the camera closes: a WebView
      // navigation meanwhile must not receive official-document pixels, even
      // if the original request was from the correct host. The portal's page
      // that took this one's place asks for them by the tag (kept_files.dart).
      final destination = await _controller?.getUrl();
      if (!mounted || !_isTrustedPortal(destination) || callingNonce != _scannerNonce) {
        return {'cancelled': true};
      }
      return scan;
    } catch (_) {
      return {'error': _say(_cameraCouldNotOpen)};
    } finally {
      _scanInProgress = false;
    }
  }

  /// The camera's answer: its page, a cancel, or what went wrong.
  Future<Map<String, dynamic>> _scan(GuidedDocumentProfile profile, String? tag) async {
    try {
      if (Platform.isIOS) {
        final native = await NativeDocumentScanner()
            .scan(profile: profile, language: ShellLanguage.instance.current);
        // Errors and cancellation never silently switch to an ordinary photo
        // picker. The native scanner answers "unsupported" only for a device
        // with no back camera, and the Flutter camera would find none either
        // (on an iPhone it would also sound its shutter: the camera plugin
        // cannot silence a still), so the student is told instead.
        if (native['unsupported'] != true) return native;
        return {'error': guidedScanNoBackCamera};
      }
      if (!mounted) return {'cancelled': true};
      final result = await Navigator.of(context).push<GuidedScanResult>(
        MaterialPageRoute<GuidedScanResult>(
          fullscreenDialog: true,
          builder: (_) => GuidedScanPage(
            profile: profile,
          ),
        ),
      );
      if (result == null) return {'cancelled': true};
      if (result.useLegacyCamera) {
        // The phone's own camera app: another app, as the photo library is.
        return await filesForPage(await _pick('camera', false, tag: tag));
      }
      final picture = result.file;
      if (picture == null) return {'cancelled': true};
      // The photo made ready on the phone (upright, bounded, no metadata),
      // else the camera's own file.
      final bytes = result.bytes ?? await picture.readAsBytes();
      // This is an official-document photo. The portal receives its bytes
      // immediately; don't retain a second unencrypted copy in camera temp.
      try {
        await File(picture.path).delete();
      } catch (_) {
        // Device camera providers may manage the temporary file themselves.
      }
      return {
        'files': [await _fileEntry(picture.name, bytes)],
        if (result.liveReading != null) 'liveReading': result.liveReading,
      };
    } catch (_) {
      return {'error': _say(_cameraCouldNotOpen)};
    }
  }

  // ── Native download (FoorsaShellDownloadFile) ────────────────────────────
  static const MethodChannel _downloadsChannel = MethodChannel('foorsa/downloads');

  Future<Map<String, dynamic>> _downloadForWeb(
      String url, String filename, String mime) async {
    final uri = Uri.tryParse(url);
    if (uri == null || url.isEmpty) return {'ok': false, 'error': 'bad url'};
    final messenger = ScaffoldMessenger.maybeOf(context);
    // Its own route, taken away by name (file_fetch.dart): a student who
    // closed it with Android's back button loses nothing else.
    final spinner = mounted
        ? ShellSpinner.show(context, child: const FlightLoader(size: 30))
        : null;
    void dismissSpinner() => spinner?.dismiss();

    try {
      var name = filename.trim().isEmpty ? 'document' : filename.trim();
      name = name.replaceAll(RegExp('[^A-Za-z0-9._ ()-]'), '_');
      final tmpDir = await getTemporaryDirectory();
      final tmp = File('${tmpDir.path}/dl_$name');

      // Same fetch as the preview: the URL is pre-authenticated (?t=) and
      // already carries Content-Disposition — no extra headers. Given up
      // when the connection stalls, so the loader never stays for good.
      await fetchToFile(uri, tmp);

      var openPath = tmp.path;
      if (Platform.isAndroid) {
        bool? savedViaStore;
        try {
          savedViaStore = await _downloadsChannel.invokeMethod<bool>(
            'saveToDownloads',
            {
              'path': tmp.path,
              'name': name,
              'mime': mime.isEmpty ? 'application/octet-stream' : mime,
            },
          );
        } catch (e) {
          // On API 29+ a MediaStore failure cannot be repaired with a
          // legacy storage permission. Let the web layer use its fallback.
          throw FileSystemException(
            'Could not save to Downloads',
            tmp.path,
            e is OSError ? e : null,
          );
        }
        if (savedViaStore == null) {
          throw const FileSystemException('Could not save to Downloads');
        }
        if (!savedViaStore) {
          // API <= 28: direct write to the public Downloads directory.
          final st = await ph.Permission.storage.request();
          if (!st.isGranted) {
            dismissSpinner();
            return {'ok': false, 'error': 'storage permission denied'};
          }
          final downloads = Directory('/storage/emulated/0/Download');
          if (!await downloads.exists()) {
            await downloads.create(recursive: true);
          }
          final dot = name.lastIndexOf('.');
          final stem = dot > 0 ? name.substring(0, dot) : name;
          final ext = dot > 0 ? name.substring(dot) : '';
          var target = File('${downloads.path}/$name');
          var n = 1;
          while (await target.exists()) {
            target = File('${downloads.path}/$stem ($n)$ext');
            n += 1;
          }
          await tmp.copy(target.path);
          openPath = target.path;
        }
      } else {
        // iOS: no public Downloads folder — keep the file in the app's
        // documents, shown in Files under "On My iPhone › Foorsa Student"
        // (UIFileSharingEnabled + LSSupportsOpeningDocumentsInPlace). The
        // share sheet ships with the iOS build milestone.
        final docs = await getApplicationDocumentsDirectory();
        final dot = name.lastIndexOf('.');
        final stem = dot > 0 ? name.substring(0, dot) : name;
        final ext = dot > 0 ? name.substring(dot) : '';
        var target = File('${docs.path}/$name');
        var n = 1;
        while (await target.exists()) {
          target = File('${docs.path}/$stem ($n)$ext');
          n += 1;
        }
        await tmp.copy(target.path);
        openPath = target.path;
      }

      dismissSpinner();
      final path = openPath;
      messenger?.showSnackBar(SnackBar(
        content: Text(
            _say(Platform.isIOS ? _savedInFiles : _savedInDownloads)),
        action: SnackBarAction(
          label: _say(_open),
          onPressed: () {
            OpenFilex.open(path, type: mime.isEmpty ? null : mime);
          },
        ),
      ));
      return {'ok': true};
    } catch (e) {
      dismissSpinner();
      var reason = e.toString();
      if (reason.length > 90) reason = reason.substring(0, 90);
      return {'ok': false, 'error': reason};
    }
  }


  // ── In-app file preview (FoorsaShellPreviewFile) ─────────────────────────
  bool _previewBusy = false;

  Future<void> _previewFile(String url, String filename, String mime) async {
    if (_previewBusy) return;
    final uri = Uri.tryParse(url);
    if (uri == null) return;
    _previewBusy = true;
    final messenger = ScaffoldMessenger.maybeOf(context);
    final spinner = mounted
        ? ShellSpinner.show(context, child: const FlightLoader(size: 30))
        : null;
    void dismissSpinner() => spinner?.dismiss();

    try {
      final dir = await getTemporaryDirectory();
      var name = filename.trim().isEmpty ? 'document' : filename.trim();
      name = name.replaceAll(RegExp('[^A-Za-z0-9._ -]'), '_');
      final file = File('${dir.path}/$name');

      // Two different applicant documents can share a filename and size.
      // Fetch the authenticated URL every time so a prior preview never
      // appears in place of the document the student just opened.
      await fetchToFile(uri, file);

      dismissSpinner();
      if (!mounted) return;
      final kind = mime.toLowerCase().trim();
      if (kind == 'application/pdf' || name.toLowerCase().endsWith('.pdf')) {
        await Navigator.of(context).push(MaterialPageRoute<void>(
            builder: (_) => _PdfPreviewPage(path: file.path, title: name)));
      } else if (kind.startsWith('image/')) {
        await Navigator.of(context).push(MaterialPageRoute<void>(
            builder: (_) => _ImagePreviewPage(path: file.path, title: name)));
      } else {
        final result =
            await OpenFilex.open(file.path, type: kind.isEmpty ? null : kind);
        if (result.type != ResultType.done) {
          messenger?.showSnackBar(
              SnackBar(content: Text(_say(_couldNotOpen))));
        }
      }
    } catch (_) {
      dismissSpinner();
      messenger?.showSnackBar(
          SnackBar(content: Text(_say(_couldNotOpen))));
    } finally {
      _previewBusy = false;
    }
  }

  Future<void> _download(DownloadStartRequest req) async {
    final uri = req.url;
    final segs = uri.pathSegments;
    final name = (req.suggestedFilename ??
            (segs.isEmpty ? 'download' : segs.last))
        .replaceAll(RegExp('[/\\\\]'), '_');
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger?.showSnackBar(SnackBar(
        content: Text(_say(_downloading).replaceFirst('{name}', name))));
    try {
      final cookies = await CookieManager.instance().getCookies(url: uri);
      final cookieHeader =
          cookies.map((c) => '${c.name}=${c.value}').join('; ');
      final dir = await getApplicationDocumentsDirectory();
      final downloads = Directory('${dir.path}/FoorsaDownloads');
      if (!await downloads.exists()) await downloads.create(recursive: true);
      final file = File('${downloads.path}/$name');
      // Closed whatever happens, and given up when it stalls (file_fetch.dart).
      await fetchToFile(uri, file, headers: {
        if (cookieHeader.isNotEmpty) 'Cookie': cookieHeader,
        HttpHeaders.userAgentHeader:
            '${AppConfig.userAgentProduct}/${_packageInfo?.version ?? ''}',
      });
      messenger?.hideCurrentSnackBar();
      final result = await OpenFilex.open(file.path);
      if (result.type != ResultType.done) {
        messenger?.showSnackBar(SnackBar(
            content: Text(_say(_saved).replaceFirst('{name}', name))));
      }
    } catch (_) {
      messenger?.hideCurrentSnackBar();
      await _openExternally(uri);
    }
  }


  /// Whether the loading and offline screens are dark: the student's choice
  /// in the portal, the phone's for System, else light (the default).
  bool _isDark(BuildContext context) => ShellAppearanceStore.isDark(_appearance,
      phoneIsDark: MediaQuery.platformBrightnessOf(context) == Brightness.dark);

  void _applyAppearance(Object? value) {
    final next = ShellAppearanceStore.parse(value);
    if (next == _appearance || !mounted) return;
    setState(() => _appearance = next);
    _appearanceStore.write(next);
  }

  void _portalLoading(Object? message) {
    if (!mounted) return;
    var startHold = false;
    setState(() => startHold = _loader.portalSays(message));
    if (startHold) {
      _holdTimer ??= Timer(BootLoaderGate.holdLimit, () {
        if (mounted) setState(_loader.holdExpired);
      });
    }
  }

  void _applyChromeColor(String css) {
    final s = css.trim().toLowerCase();
    Color? c;
    if (s.startsWith('rgb')) {
      final open = s.indexOf('(');
      final close = s.indexOf(')');
      if (open > 0 && close > open) {
        final parts = s.substring(open + 1, close).split(',');
        if (parts.length >= 3) {
          final r = int.tryParse(parts[0].trim());
          final g = int.tryParse(parts[1].trim());
          final b = int.tryParse(parts[2].trim());
          double a = 1.0;
          if (parts.length >= 4) {
            a = double.tryParse(parts[3].trim()) ?? 1.0;
          }
          if (r != null && g != null && b != null && a >= 0.4) {
            c = Color.fromARGB(255, r, g, b);
          }
        }
      }
    } else if (s.startsWith('#') && s.length == 7) {
      final v = int.tryParse(s.substring(1), radix: 16);
      if (v != null) c = Color(0xFF000000 | v);
    }
    if (c == null || c == _chromeColor || !mounted) return;
    final picked = c;
    setState(() => _chromeColor = picked);
    _chromeReported = true;
    _applyStatusBar();
  }

  bool _chromeReported = false;

  /// The status bar for the page's colour. While the first-launch onboarding
  /// is over the portal its night owns the status bar, so the colour waits.
  void _applyStatusBar() {
    if (OnboardingScope.isActive(context)) return;
    final lightBg = _chromeColor.computeLuminance() > 0.5;
    SystemChrome.setSystemUIOverlayStyle(SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: lightBg ? Brightness.dark : Brightness.light,
      statusBarBrightness: lightBg ? Brightness.light : Brightness.dark,
    ));
  }

  bool _onboardingShown = false;

  /// The onboarding hides the shell from edge to edge (onboarding_gate.dart):
  /// what is drawn under it nobody sees.
  bool _covered = false;

  /// How the web view now being made is put on the screen, decided as it is
  /// made (web_view_composition.dart): on Android, in a texture while the
  /// first-launch onboarding is over it, else in the window as before.
  bool _webViewHybrid = true;

  void _decideComposition() {
    _webViewHybrid = webViewUsesHybridComposition(
        android: Platform.isAndroid, underOnboarding: _onboardingShown);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _covered = OnboardingScope.coveringOf(context);
    final onboarding = OnboardingScope.activeOf(context);
    // The onboarding has just gone: the portal's colour takes the bar back.
    if (_onboardingShown && !onboarding && _chromeReported) _applyStatusBar();
    _onboardingShown = onboarding;
  }

  Future<Map<String, dynamic>> _handleBridgeCall(List<dynamic> args) async {
    String action = '';
    if (args.isNotEmpty && args[0] is Map) {
      action = ((args[0] as Map)['action'] ?? '').toString();
    }
    switch (action) {
      case 'incomingCall':
        if (!_isTrustedPortal(await _controller?.getUrl()) || (args[0] as Map)['nonce'] != _scannerNonce) return {'ok': false};
        final invite = Map<String, dynamic>.from(args[0] as Map);
        if (!validStudentCall(invite)) return {'ok': false};
        await showStudentCall(invite);
        // Only a phone that rang says so: told yes, the page does not ring
        // itself, and on Android nothing would.
        return {'ok': nativeAdviserCalls};
      case 'getPushToken':
        if (!_isTrustedPortal(await _controller?.getUrl()) || (args[0] as Map)['nonce'] != _scannerNonce) {
          // Asked before this page had the session (or with an old one): hand
          // it over and say so, so the portal asks again at once.
          unawaited(_republishScannerNonce());
          return {'token': null, 'status': 'pending', 'reason': 'session'};
        }
        return {...await _push.token(), 'repChatPush': true};
      // Where this phone stands, without asking anything: the portal's
      // Settings row (On, Off, Not set up yet).
      case 'pushStatus':
        if (!_isTrustedPortal(await _controller?.getUrl()) || (args[0] as Map)['nonce'] != _scannerNonce) {
          unawaited(_republishScannerNonce());
          return {'status': 'pending', 'reason': 'session'};
        }
        return _push.status();
      // Off in the phone's settings: the button that takes the student there.
      case 'openNotificationSettings':
        if (!_isTrustedPortal(await _controller?.getUrl()) || (args[0] as Map)['nonce'] != _scannerNonce) return {'ok': false};
        return {'ok': await _push.openSettings()};
      case 'clearPushToken':
        if (!_isTrustedPortal(await _controller?.getUrl()) || (args[0] as Map)['nonce'] != _scannerNonce) return {'ok': false};
        await _push.clear();
        return {'ok': true};
      case 'calendarStatus':
      case 'calendarEnable':
      case 'calendarClear':
      case 'calendarSync':
        if (!_isTrustedPortal(await _controller?.getUrl()) || (args[0] as Map)['nonce'] != _scannerNonce) return {'supported': false};
        return _push.calendar(action, args[0] as Map);
      // The adhan at prayer times (student_adhan.dart): the portal's calls, behind its session.
      case 'adhanStatus':
      case 'adhanEnable':
      case 'adhanSync':
      case 'adhanClear':
      case 'adhanExactAlarms':
        if (!_isTrustedPortal(await _controller?.getUrl()) || (args[0] as Map)['nonce'] != _scannerNonce) return {'supported': false};
        return _push.adhan(action, args[0] as Map);
      case 'appInfo':
        return {
          'platform': Platform.isIOS ? 'ios' : 'android',
          'version': _packageInfo?.version,
        };
      default:
        return {'error': 'unknown action'};
    }
  }

  /// Only the trusted portal is granted anything, as portal_permissions.dart
  /// decides: its camera and microphone, apart or together, once the phone
  /// allows them, and how the phone is held (iOS asks), which needs nothing
  /// from the phone.
  Future<PermissionResponse> _onPermissionRequest(
      InAppWebViewController controller, PermissionRequest request) async {
    final phoneFirst = phonePermissionsBeforeGrant(
      origin: request.origin,
      page: await controller.getUrl(),
      resources: request.resources,
      baseUrl: AppConfig.baseUrl,
    );
    var granted = phoneFirst != null;
    for (final permission in phoneFirst ?? const <ph.Permission>[]) {
      if (!(await permission.request()).isGranted) { granted = false; break; }
    }
    return PermissionResponse(resources: request.resources,
      action: granted ? PermissionResponseAction.GRANT : PermissionResponseAction.DENY);
  }

  /// The portal's prayer times ask for the phone's location and compute the
  /// times on the phone. Only portal pages may ask (Android; iOS asks through
  /// WebKit with NSLocationWhenInUseUsageDescription).
  Future<GeolocationPermissionShowPromptResponse> _onGeolocationPrompt(
      InAppWebViewController controller, String origin) async {
    var allow = false;
    final uri = Uri.tryParse(origin);
    if (uri != null && _isInternal(uri)) {
      allow = (await ph.Permission.locationWhenInUse.request()).isGranted;
    }
    return GeolocationPermissionShowPromptResponse(
        origin: origin, allow: allow, retain: allow);
  }

  /// A back press is being answered: a second one in that moment is the same
  /// press, not another step back.
  bool _backBusy = false;

  Future<void> _handleBack() async {
    if (_backBusy) return;
    _backBusy = true;
    try {
      await _answerBack();
    } finally {
      _backBusy = false;
    }
  }

  Future<void> _answerBack() async {
    final c = _controller;
    // What is open over the screen (a sheet, a viewer) takes the press first
    // (web_back.dart); only with nothing open is back a step in the history.
    if (c != null &&
        await closeTopWebLayer(
            (source) => c.evaluateJavascript(source: source))) {
      return;
    }
    if (c != null && await c.canGoBack()) {
      await c.goBack();
      return;
    }
    if (!mounted) return;
    final now = DateTime.now();
    if (_lastBackPress != null &&
        now.difference(_lastBackPress!) < const Duration(seconds: 2)) {
      SystemNavigator.pop();
      return;
    }
    _lastBackPress = now;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
          content: Text(_say(_backAgain)),
          duration: const Duration(seconds: 2)),
    );
  }

  @override
  void dispose() {
    ShellLanguage.instance.removeListener(_languageChanged);
    _biometricGeneration++;
    _biometrics.dispose();
    _push.dispose();
    _retryTimer?.cancel();
    _holdTimer?.cancel();
    _restTimer?.cancel();
    _startWatch.dispose();
    _kept.dispose();
    _stopReloadWatch();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        // The first-launch onboarding answers the back button while it is up.
        if (!didPop && !OnboardingScope.isActive(context)) _handleBack();
      },
      child: Scaffold(
        backgroundColor: _chromeColor,
        body: Stack(
          children: [
            SafeArea(
              // The onboarding finds the sign-in's arrow through it.
              key: PortalHandover.instance.webViewArea,
              // Chat owns its top inset through viewport-fit=cover and CSS
              // env(safe-area-inset-top), including the translucent backdrop.
              top: !_chatUnderStatusBar,
              bottom: false,
              child: !_bootWebView
                  ? const SizedBox.expand()
                  // Not drawn while the onboarding hides it, when it is in a
                  // texture: it keeps loading and drawing into it, and the
                  // onboarding's frames no longer carry it.
                  : CoveredByOnboarding(
                      covered: webViewHiddenUnderOnboarding(
                          android: Platform.isAndroid,
                          hybridComposition: _webViewHybrid,
                          covered: _covered),
                      child: labelPortalView(
                        android: Platform.isAndroid,
                        child: InAppWebView(
                // A new one after Android's render process is gone (_webViewDied).
                key: ValueKey<int>(_webViewGeneration),
                // The page takes every touch at once: held in Flutter's
                // gesture arena, a long press reached WebKit late or not at
                // all, and the Copy / Paste menu came and went (the owner,
                // 30 Oct 2026: "copy past ... needs to be working stably").
                gestureRecognizers: <Factory<OneSequenceGestureRecognizer>>{
                  Factory<OneSequenceGestureRecognizer>(EagerGestureRecognizer.new),
                },
                initialUserScripts: UnmodifiableListView([
                  _sessionScript(),
                  // The student's language before the portal's code runs.
                  if (_languageScript() case final language?) language,
                ]),
                // The start page, or after a rebuild the page the student was on.
                initialUrlRequest: URLRequest(url: WebUri((_pushOpen.pending == null
                    ? _recovery.pageToReload()
                    : Uri.parse(AppConfig.baseUrl).resolve(_pushOpen.pending!)).toString())),
                initialSettings: InAppWebViewSettings(
                  // The portal is remote; no file:// page is ever loaded, and
                  // uploads come back as data URLs from the native picker.
                  allowFileAccess: false,
                  geolocationEnabled: true,
                  javaScriptEnabled: true,
                  javaScriptCanOpenWindowsAutomatically: true,
                  supportMultipleWindows: true,
                  useShouldOverrideUrlLoading: true,
                  useOnDownloadStart: true,
                  mediaPlaybackRequiresUserGesture: false,
                  allowsInlineMediaPlayback: true,
                  allowsBackForwardNavigationGestures: true,
                  applicationNameForUserAgent: AppConfig.userAgentProduct,
                  transparentBackground: true,
                  // Android: drawn by the GPU straight into the window, with
                  // no offscreen layer of its own in between
                  // (web_view_composition.dart).
                  hardwareAcceleration: webViewOffscreenLayer,
                  // Android: in the window, as always, except while the
                  // first-launch onboarding is drawn over it
                  // (web_view_composition.dart).
                  useHybridComposition: _webViewHybrid,
                  // Android only, and off: it rasterised every tile of the page
                  // in view and kept it, on top of what the page itself holds,
                  // in a web view a phone closes when it grows too large (after
                  // uploads, the owner, 1 Nov 2026: "the app still freezes").
                  // Chromium already rasters a margin round the view.
                  offscreenPreRaster: false,
                  // iOS draws its form toolbar (previous, next, done) above the
                  // keyboard in a web view. The portal's fields carry their own
                  // controls, and in the live chat the bar sat between the
                  // composer and the keyboard (the owner, 25 Oct 2026).
                  disableInputAccessoryView: true,
                  // Without it a render process killed for memory takes the
                  // whole Android app down (WebViewClient.onRenderProcessGone).
                  useOnRenderProcessGone: true,
                ),
                onWebViewCreated: (controller) {
                  _startWatch.created();
                  _controller = controller;
                  PortalHandover.instance.controller = controller;
                  // It is made, which is what holds the thread longest: the
                  // loader plays.
                  if (_loader.resting) setState(_loader.webViewMade);
                  controller.addJavaScriptHandler(
                    handlerName: 'FoorsaStudentBiometrics',
                    callback: _handleBiometrics,
                  );
                  controller.addJavaScriptHandler(
                    handlerName: AppConfig.bridgeName,
                    callback: _handleBridgeCall,
                  );
                  controller.addJavaScriptHandler(
                    handlerName: 'FoorsaShellTheme',
                    callback: (args) {
                      if (args.isNotEmpty) {
                        _applyChromeColor(args[0].toString());
                      }
                      return null;
                    },
                  );
                  // The theme the student chose ('light', 'dark', 'system'),
                  // kept for the next start's loading screen.
                  controller.addJavaScriptHandler(
                    handlerName: 'FoorsaShellAppearance',
                    callback: (args) {
                      _applyAppearance(args.isNotEmpty ? args[0] : null);
                      return null;
                    },
                  );
                  // The language the portal runs in ('en', 'fr', 'ar'), when
                  // it starts and when the student changes it in Settings:
                  // the app's own screens follow (app_language.dart).
                  controller.addJavaScriptHandler(
                    handlerName: 'FoorsaShellLanguage',
                    callback: (args) async {
                      if (args.isNotEmpty &&
                          _isTrustedPortal(await controller.getUrl())) {
                        ShellLanguage.instance.portalSays(args[0]);
                      }
                      return null;
                    },
                  );
                  // "Continue with Google" and "Continue with Apple", which
                  // only the public app offers (social_sign_in.dart). The
                  // answer is a one-time code for the page's own secret.
                  controller.addJavaScriptHandler(
                    handlerName: 'FoorsaShellSignIn',
                    callback: (args) async {
                      if (!_isTrustedPortal(await controller.getUrl())) return null;
                      return signInWith(args.isNotEmpty ? args[0] : null, args.length > 1 ? args[1] : null);
                    },
                  );
                  // 'hold': the portal shows its own loader until its first
                  // screen; 'ready': it has one (BootLoaderGate).
                  controller.addJavaScriptHandler(
                    handlerName: 'FoorsaShellLoading',
                    callback: (args) {
                      _portalLoading(args.isNotEmpty ? args[0] : null);
                      return null;
                    },
                  );
                  // Opens a URL OUTSIDE the WebView, letting Android pick the
                  // native app (wa.me -> WhatsApp, ig.me -> Instagram, ...).
                  // Called by the portal's Contact button.
                  controller.addJavaScriptHandler(
                    handlerName: 'FoorsaShellOpenUrl',
                    callback: (args) async {
                      if (args.isNotEmpty) {
                        final uri = Uri.tryParse(args[0].toString());
                        if (uri != null && await _openExternally(uri)) {
                          return true;
                        }
                      }
                      // The portal falls back to same-frame navigation only
                      // when this bridge call rejects.
                      throw PlatformException(
                          code: 'external_open_failed',
                          message: 'Could not open external URL');
                    },
                  );
                  // Tactile tick for portal button presses —
                  // navigator.vibrate is unreliable inside the WebView.
                  // What this build can do, so the portal can tell it from
                  // older builds (shell_capabilities.dart).
                  controller.addJavaScriptHandler(
                    handlerName: 'FoorsaShellCapabilities',
                    callback: (args) async {
                      final info = _packageInfo ?? await PackageInfo.fromPlatform().catchError((Object _) => PackageInfo(appName: '', packageName: '', version: '', buildNumber: ''));
                      final distribution = await appDistribution();
                      return shellCapabilities(isIOS: Platform.isIOS, appVersion: info.version, appBuild: info.buildNumber, distribution: distribution);
                    },
                  );
                  // A texture by name (and the grain's level), or a number for
                  // an ordinary press: shell_haptics.dart.
                  controller.addJavaScriptHandler(
                    handlerName: 'FoorsaShellHaptic',
                    callback: (args) {
                      _haptics.play(
                        args.isNotEmpty ? args[0] : null,
                        args.length > 1 ? args[1] : null,
                      );
                      return null;
                    },
                  );
                  // In-app preview of an authenticated backend file:
                  // (url, filename, mime) -> PDF viewer / image viewer /
                  // system app chooser. Called from Mes Documents.
                  // Camera-capture support for <input type=file capture>:
                  // status = current grant (no prompt); ensure = lazy
                  // one-time runtime request on first Scanner tap.
                  // Native file/camera pick — bypasses the WebView's own
                  // file chooser entirely (it fails to launch on some
                  // devices). The web layer receives data URLs back.
                  controller.addJavaScriptHandler(
                    handlerName: 'FoorsaShellPickFile',
                    callback: (args) => _pickForWeb(
                      args.isNotEmpty ? args[0].toString() : 'file',
                      args.length > 1 && args[1] == true,
                      tag: args.length > 2 ? keptTag(args[2]) : null,
                    ),
                  );
                  // What was picked or scanned for a page the phone closed
                  // meanwhile, and each picked file on its own.
                  controller.addJavaScriptHandler(
                    handlerName: 'FoorsaShellKeptFiles',
                    callback: (args) => _keptForWeb(controller, args),
                  );
                  // The guided scanner is opt-in and only called by the
                  // document workflow. Existing camera/file handlers remain
                  // unchanged for receipts, profile photos and old versions.
                  controller.addJavaScriptHandler(
                    handlerName: 'FoorsaShellScanDocument',
                    callback: (args) => _guidedScanForWeb(
                      args.isNotEmpty ? args[0] : 'page',
                      args.length > 1 ? args[1] : null,
                      tag: args.length > 2 ? keptTag(args[2]) : null,
                    ),
                  );
                  controller.addJavaScriptHandler(
                    handlerName: 'FoorsaShellScannerSession',
                    callback: (args) async {
                      // Publish into the trusted main frame, never return the
                      // capability to an iframe that requested this refresh.
                      await _publishScannerNonce(controller);
                      return {'ready': true};
                    },
                  );
                  controller.addJavaScriptHandler(
                    handlerName: 'FoorsaShellCameraStatus',
                    callback: (args) async {
                      final granted = await ph.Permission.camera.isGranted;
                      return {'granted': granted};
                    },
                  );
                  controller.addJavaScriptHandler(
                    handlerName: 'FoorsaShellEnsureCamera',
                    callback: (args) async {
                      try {
                        final status = await ph.Permission.camera.request();
                        return {'granted': status.isGranted};
                      } catch (_) {
                        return {'granted': false};
                      }
                    },
                  );
                  // Native save into the device's Downloads. Contract:
                  // {'ok': true} ONLY on a real save — anything else makes
                  // the portal fall back to the system browser.
                  controller.addJavaScriptHandler(
                    handlerName: 'FoorsaShellDownloadFile',
                    callback: (args) => _downloadForWeb(
                      args.isNotEmpty ? args[0].toString() : '',
                      args.length > 1 ? args[1].toString() : 'document',
                      args.length > 2 ? args[2].toString() : '',
                    ),
                  );
                  controller.addJavaScriptHandler(
                    handlerName: 'FoorsaShellPreviewFile',
                    callback: (args) {
                      if (args.isNotEmpty) {
                        _previewFile(
                          args[0].toString(),
                          args.length > 1 ? args[1].toString() : 'document',
                          args.length > 2 ? args[2].toString() : '',
                        );
                      }
                      return null;
                    },
                  );
                },
                onUpdateVisitedHistory: (controller, url, isReload) {
                  // React Router navigation does not trigger onLoadStart.
                  _updateChatViewport(url);
                  _recovery.notePage(url, trusted: _isTrustedPortal(url));
                },
                onLoadStart: (controller, url) {
                  if (!mounted || !identical(controller.platform, _controller?.platform)) return;
                  _stopReloadWatch(controller);
                  _updateChatViewport(url);
                  _errorThisLoad = false;
                  _loadStartedAt = DateTime.now();
                  _scannerNonce = _newScannerNonce();
                },
                onLoadStop: (controller, url) async {
                  if (!mounted || !identical(controller.platform, _controller?.platform)) return;
                  _stopReloadWatch(controller);
                  _loadStartedAt = null;
                  if (_errorThisLoad) return;
                  if (_isTrustedPortal(url)) _pushOpen.seen(url);
                  _recovery.notePage(url, trusted: _isTrustedPortal(url));
                  _exitOffline();
                  await _openPushChat();
                  if (!mounted || !identical(controller.platform, _controller?.platform)) return;
                  // A choice made in the onboarding while this page loaded.
                  if (ShellLanguage.instance.handOver != null) {
                    unawaited(_handLanguageToPortal(refreshScript: false));
                  }
                  if (_loader.showing) setState(_loader.pageLoaded);
                  if (!_errorThisLoad) {

                    try {
                      await _publishScannerNonce(controller);
                    } catch (_) {
                      // The portal can request publication again just before
                      // scanning, without depending on page load timing.
                    }
                  }
                },
                onReceivedError: (controller, request, error) {
                  if (!mounted || !identical(controller.platform, _controller?.platform)) return;
                  // A load the app or the page stopped on purpose (a download,
                  // a link handed to another app, a newer navigation) is not
                  // being offline (web_view_recovery.dart).
                  if ((request.isForMainFrame ?? true) &&
                      isLoadFailure(
                          code: error.type.toNativeValue(),
                          description: error.description,
                          isIOS: Platform.isIOS)) {
                    _stopReloadWatch(controller);
                    _errorThisLoad = true;
                    _loadStartedAt = null;
                    _enterOffline();
                  }
                },
                // The plugin wraps the same platform controller separately
                // for creation and events. Ignore events from replaced views.
                // iPhone normally keeps the view usable after a termination.
                onWebContentProcessDidTerminate: (controller) {
                  if (!identical(controller.platform, _controller?.platform)) return;
                  unawaited(_webViewDied('content process terminated', rebuild: false));
                },
                // Android: the render process is gone; this web view is dead.
                onRenderProcessGone: (controller, detail) {
                  if (!identical(controller.platform, _controller?.platform)) return;
                  unawaited(_webViewDied(
                      detail.didCrash ? 'render process crashed' : 'render process killed for memory',
                      rebuild: true,
                      crashed: detail.didCrash));
                },
                onPermissionRequest: _onPermissionRequest,
                onGeolocationPermissionsShowPrompt: _onGeolocationPrompt,
                onDownloadStartRequest: (controller, request) =>
                    _download(request),
                onCreateWindow: (controller, action) async {
                  final uri = action.request.url;
                  if (uri != null) {
                    final file = _isInternal(uri) ? previewableFile(uri) : null;
                    if (file != null) {
                      // A picture or a PDF of the portal's own (a paper's
                      // sample) opens in the app's viewer, never in place of
                      // the app (embedded_navigation.dart).
                      unawaited(_previewFile(uri.toString(), file.name, file.mime));
                    } else if (_isInternal(uri)) {
                      controller.loadUrl(urlRequest: URLRequest(url: uri));
                    } else {
                      _openExternally(uri);
                    }
                  }
                  return false;
                },
                shouldOverrideUrlLoading: (controller, action) async {
                  final uri = action.request.url;
                  if (uri == null) return NavigationActionPolicy.ALLOW;
                  // An iframe loading its page (the YouTube player on a
                  // place's card) stays in its frame; only the page itself
                  // leaves the app for a non-Foorsa address.
                  if (isEmbeddedWebNavigation(uri,
                      isForMainFrame: action.isForMainFrame)) {
                    return NavigationActionPolicy.ALLOW;
                  }
                  if (_isInternal(uri)) {
                    return NavigationActionPolicy.ALLOW;
                  }
                  await _openExternally(uri);
                  return NavigationActionPolicy.CANCEL;
                },
                        ),
                      ),
                    ),
            ),
            if (!_loaderRemoved)
              // Neither drawn nor animated while the first-launch onboarding
              // hides it (shell_screens.dart).
              ShellLoadingLayer(
                showing: _loader.showing,
                covered: _covered,
                dark: _isDark(context),
                // Still until the web view is made (boot_loader_gate.dart).
                resting: _loader.resting,
                // Android's GPUs draw its glass's blurs from pictures.
                bakeGlass: Platform.isAndroid,
                onGone: () {
                  if (mounted) setState(() => _loaderRemoved = true);
                },
              ),
            if (_loadFailed)
              ShellOfflineScreen(onRetry: _retryNow, dark: _isDark(context)),
          ],
        ),
      ),
    );
  }
}

// ── full-screen viewers for FoorsaShellPreviewFile ─────────────────────────
class _PreviewScaffold extends StatelessWidget {
  const _PreviewScaffold({required this.title, required this.child});
  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: AppLanguageScope.of(context).direction,
      child: _scaffold(),
    );
  }

  Widget _scaffold() {
    return Scaffold(
      backgroundColor: const Color(0xFF10192E),
      appBar: AppBar(
        backgroundColor: const Color(0xFF0D1526),
        foregroundColor: Colors.white,
        elevation: 0,
        title: Text(title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 15)),
      ),
      body: child,
    );
  }
}

class _PdfPreviewPage extends StatefulWidget {
  const _PdfPreviewPage({required this.path, required this.title});
  final String path;
  final String title;

  @override
  State<_PdfPreviewPage> createState() => _PdfPreviewPageState();
}

class _PdfPreviewPageState extends State<_PdfPreviewPage> {
  bool _failed = false;

  @override
  Widget build(BuildContext context) {
    return _PreviewScaffold(
      title: widget.title,
      child: _failed
          ? Center(
              child: Text(_couldNotOpen.of(AppLanguageScope.of(context)),
                  style: const TextStyle(color: Colors.white70)))
          : PDFView(
              filePath: widget.path,
              enableSwipe: true,
              autoSpacing: true,
              pageFling: false,
              onError: (_) {
                if (mounted) setState(() => _failed = true);
              },
              onPageError: (_, __) {
                if (mounted) setState(() => _failed = true);
              },
            ),
    );
  }
}

class _ImagePreviewPage extends StatefulWidget {
  const _ImagePreviewPage({required this.path, required this.title});
  final String path;
  final String title;

  @override
  State<_ImagePreviewPage> createState() => _ImagePreviewPageState();
}

class _ImagePreviewPageState extends State<_ImagePreviewPage> {
  final TransformationController _tc = TransformationController();

  @override
  void dispose() {
    _tc.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return _PreviewScaffold(
      title: widget.title,
      child: GestureDetector(
        onDoubleTap: () => _tc.value = Matrix4.identity(),
        child: InteractiveViewer(
          transformationController: _tc,
          maxScale: 6,
          child: Center(
            child: Image.file(
              File(widget.path),
              errorBuilder: (context, __, ___) => Text(
                  _couldNotOpen.of(AppLanguageScope.of(context)),
                  style: const TextStyle(color: Colors.white70)),
            ),
          ),
        ),
      ),
    );
  }
}
