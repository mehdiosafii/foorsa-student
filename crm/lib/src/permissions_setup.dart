/// The first screen of the app: everything it needs from the phone, asked for
/// up front so a call, a scan or a check-in never stops on a permission prompt.
///
/// Shown once, at first launch, over the CRM (which loads underneath). Each row
/// asks the phone itself; "Allow all" asks them one after another. Anything the
/// person refused can be turned on again from Settings, which the row offers.
/// The page still asks again when it needs something (crm_shell.dart).
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:local_auth/local_auth.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart' as ph;

import 'config.dart';

enum SetupItem { notifications, camera, microphone, location, biometrics }

enum SetupState { waiting, asking, allowed, refused }

class PermissionsSetup {
  PermissionsSetup._();

  static const _flagName = 'permissions-asked-v1';

  static Future<File> _flag() async =>
      File('${(await getApplicationSupportDirectory()).path}/$_flagName');

  /// Whether the setup screen has been shown on this phone.
  static Future<bool> done() async {
    try {
      return await (await _flag()).exists();
    } catch (_) {
      return true; // Never block the app on a file it cannot read.
    }
  }

  static Future<void> markDone() async {
    try {
      final f = await _flag();
      await f.parent.create(recursive: true);
      await f.writeAsString(DateTime.now().toIso8601String());
    } catch (_) {/* shown again next time: harmless */}
  }

  /// The rows this phone has: Face ID / Touch ID / fingerprint only when the
  /// phone has one set up.
  static List<SetupItem> items(String? biometric) {
    final list = [SetupItem.notifications, SetupItem.camera, SetupItem.microphone, SetupItem.location];
    if (biometric != null) list.add(SetupItem.biometrics);
    return list;
  }

  /// 'Face ID', 'Touch ID' or 'Fingerprint', or null when the phone has none.
  static Future<String?> biometricKind() async {
    // Android shows no permission prompt for the fingerprint (the app may use
    // it as soon as it is installed), so the row is an iPhone and iPad one.
    if (!Platform.isIOS) return null;
    try {
      final auth = LocalAuthentication();
      if (!await auth.isDeviceSupported()) return null;
      final kinds = await auth.getAvailableBiometrics();
      if (kinds.contains(BiometricType.face)) return 'Face ID';
      if (kinds.contains(BiometricType.fingerprint)) return 'Touch ID';
      if (kinds.isNotEmpty) return 'Face ID';
      return null;
    } catch (_) {
      return null;
    }
  }

  /// What the phone currently says, without asking.
  static Future<SetupState> current(SetupItem item) async {
    try {
      switch (item) {
        case SetupItem.notifications:
          return _state(await ph.Permission.notification.status);
        case SetupItem.camera:
          return _state(await ph.Permission.camera.status);
        case SetupItem.microphone:
          return _state(await ph.Permission.microphone.status);
        case SetupItem.location:
          return _state(await ph.Permission.locationWhenInUse.status);
        case SetupItem.biometrics:
          return SetupState.waiting;
      }
    } catch (_) {
      return SetupState.waiting;
    }
  }

  static SetupState _state(ph.PermissionStatus s) {
    if (s.isGranted || s.isLimited || s.isProvisional) return SetupState.allowed;
    if (s.isPermanentlyDenied || s.isRestricted) return SetupState.refused;
    return SetupState.waiting;
  }

  /// Asks the phone for one item; the answer the person gave.
  static Future<SetupState> ask(SetupItem item) async {
    try {
      switch (item) {
        case SetupItem.notifications:
          // Only wait for the user's choice. The signed-in CRM registers
          // the push token independently, even on a slow APNs connection.
          return _state(await ph.Permission.notification.request());
        case SetupItem.camera:
          return _state(await ph.Permission.camera.request());
        case SetupItem.microphone:
          return _state(await ph.Permission.microphone.request());
        case SetupItem.location:
          return _state(await ph.Permission.locationWhenInUse.request());
        case SetupItem.biometrics:
          final ok = await LocalAuthentication().authenticate(
            localizedReason: 'Allow Foorsa CRM to confirm it is you',
            options: const AuthenticationOptions(biometricOnly: true, stickyAuth: true),
          );
          return ok ? SetupState.allowed : SetupState.refused;
      }
    } on PlatformException {
      return SetupState.refused;
    } catch (_) {
      return SetupState.refused;
    }
  }
}

class PermissionsSetupPage extends StatefulWidget {
  const PermissionsSetupPage({super.key, required this.items, this.biometricName = 'Face ID'});

  final List<SetupItem> items;
  final String biometricName;

  @override
  State<PermissionsSetupPage> createState() => _PermissionsSetupPageState();
}

class _PermissionsSetupPageState extends State<PermissionsSetupPage> with WidgetsBindingObserver {
  late final Map<SetupItem, SetupState> _states = {for (final i in widget.items) i: SetupState.waiting};
  bool _running = false;

  static const _navy = Color(CrmConfig.navy);
  static const _grey = Color(0xFF6E6E73);
  static const _green = Color(0xFF1F9D55);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.dark,
      statusBarBrightness: Brightness.light,
    ));
    _refresh();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  // Back from Settings: show what the person turned on there.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && !_running) _refresh();
  }

  Future<void> _refresh() async {
    final items = widget.items.where((item) => item != SetupItem.biometrics).toList();
    final answers = await Future.wait(items.map(PermissionsSetup.current));
    if (!mounted || _running) return;
    setState(() {
      for (var i = 0; i < items.length; i++) {
        if (_states[items[i]] == SetupState.waiting || answers[i] == SetupState.allowed) {
          _states[items[i]] = answers[i];
        }
      }
    });
  }

  Future<void> _askOne(SetupItem item) async {
    if (_running) return;
    if (_states[item] == SetupState.refused && item != SetupItem.biometrics) {
      await ph.openAppSettings();
      return;
    }
    setState(() {
      _running = true;
      _states[item] = SetupState.asking;
    });
    final s = await PermissionsSetup.ask(item);
    if (mounted) setState(() {
      _states[item] = s;
      _running = false;
    });
  }

  Future<void> _allowAll() async {
    if (_running) return;
    setState(() => _running = true);
    final pending = widget.items.where((item) => _states[item] != SetupState.allowed).toList();
    for (final item in pending) {
      if (!mounted) return;
      setState(() => _states[item] = SetupState.asking);
      final s = await PermissionsSetup.ask(item);
      if (!mounted) return;
      setState(() => _states[item] = s);
      // Give iOS a moment between two of its own prompts.
      if (Platform.isIOS && item != pending.last) {
        await Future<void>.delayed(const Duration(milliseconds: 350));
      }
    }
    if (mounted) setState(() => _running = false);
  }

  Future<void> _finish() async {
    await PermissionsSetup.markDone();
    if (mounted) Navigator.of(context).pop();
  }

  bool get _allAnswered => _states.values.every((s) => s == SetupState.allowed || s == SetupState.refused);

  ({IconData icon, String title, String why}) _copy(SetupItem item) {
    switch (item) {
      case SetupItem.notifications:
        return (icon: Icons.notifications_none_rounded, title: 'Notifications', why: 'Messages, calls and reminders, even when the app is closed.');
      case SetupItem.camera:
        return (icon: Icons.photo_camera_outlined, title: 'Camera', why: 'Scan documents for applicant files, check in and video calls.');
      case SetupItem.microphone:
        return (icon: Icons.mic_none_rounded, title: 'Microphone', why: 'Office phone calls, team calls and voice messages.');
      case SetupItem.location:
        return (icon: Icons.location_on_outlined, title: 'Location', why: 'Check-in and supervised remote days, only while the app is open.');
      case SetupItem.biometrics:
        return (
          icon: widget.biometricName == 'Touch ID' ? Icons.fingerprint_rounded : Icons.face_retouching_natural_outlined,
          title: widget.biometricName,
          why: 'Confirm it is you when you sign in or approve a change.',
        );
    }
  }

  Widget _row(SetupItem item) {
    final c = _copy(item);
    final state = _states[item]!;
    Widget trailing;
    switch (state) {
      case SetupState.allowed:
        trailing = const Icon(Icons.check_circle_rounded, color: _green, size: 26, semanticLabel: 'Allowed');
      case SetupState.asking:
        trailing = const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.4, color: _navy));
      case SetupState.refused:
        trailing = TextButton(
          onPressed: _running ? null : () => _askOne(item),
          child: Text(item == SetupItem.biometrics ? 'Try again' : 'Settings'),
        );
      case SetupState.waiting:
        trailing = OutlinedButton(
          onPressed: _running ? null : () => _askOne(item),
          style: OutlinedButton.styleFrom(
            foregroundColor: _navy,
            side: const BorderSide(color: Color(0xFFD2D2D7)),
            shape: const StadiumBorder(),
            visualDensity: VisualDensity.compact,
          ),
          child: const Text('Allow'),
        );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Row(
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(color: const Color(0xFFF1F3F7), borderRadius: BorderRadius.circular(12)),
            child: Icon(c.icon, color: _navy, size: 24),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(c.title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: _navy)),
                const SizedBox(height: 2),
                Text(c.why, style: const TextStyle(fontSize: 13, height: 1.3, color: _grey)),
              ],
            ),
          ),
          const SizedBox(width: 10),
          trailing,
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      child: Scaffold(
        backgroundColor: Colors.white,
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 24, 24, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (MediaQuery.sizeOf(context).height >= 540) ...[
                  Image.asset('assets/logo.png', width: 56, height: 56),
                  const SizedBox(height: 22),
                  const Text(
                    'Allow Foorsa CRM',
                    style: TextStyle(fontSize: 30, fontWeight: FontWeight.w700, letterSpacing: -0.8, color: _navy),
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'So calls, scans, check-ins and notifications work the moment you need them.',
                    style: TextStyle(fontSize: 15, height: 1.35, color: _grey),
                  ),
                  const SizedBox(height: 18),
                ],
                Expanded(
                  child: ListView.separated(
                    itemCount: widget.items.length,
                    separatorBuilder: (_, __) => const Divider(height: 1, thickness: 0.5, color: Color(0xFFD2D2D7)),
                    itemBuilder: (_, i) => _row(widget.items[i]),
                  ),
                ),
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  height: 52,
                  child: FilledButton(
                    onPressed: _running ? null : (_allAnswered ? _finish : _allowAll),
                    style: FilledButton.styleFrom(backgroundColor: _navy, shape: const StadiumBorder()),
                    child: Text(
                      _running ? 'Asking…' : (_allAnswered ? 'Continue' : 'Allow all'),
                      style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                    ),
                  ),
                ),
                if (!_allAnswered)
                  Center(
                    child: TextButton(
                      onPressed: _running ? null : _finish,
                      child: const Text('Not now', style: TextStyle(color: _grey)),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
