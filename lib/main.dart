import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'src/app_language.dart';
import 'src/config.dart';
import 'src/crash_reports.dart';
import 'src/device_access.dart';
import 'src/onboarding/onboarding_gate.dart';
import 'src/onboarding/onboarding_sound.dart';
import 'src/onboarding/onboarding_store.dart';
import 'src/portal_handover.dart';
import 'src/student_calls.dart';
import 'src/shell_appearance.dart';
import 'src/shell_page.dart';
import 'src/web_view_touch.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // The app's own failures reach the crash board (crash_reports.dart), with
  // the Android release and WebView version once the phone has said them.
  reportUncaughtErrors();
  unawaited(CrashReports.instance.describeAndroid());
  // On an iPhone the web view takes its touches straight from iOS, with no
  // recognizer of Flutter's to wait for (web_view_touch.dart).
  useUnblockedWebViewTouches();
  SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(
    statusBarColor: Colors.transparent,
    statusBarIconBrightness: Brightness.light,
    statusBarBrightness: Brightness.dark,
  ));
  // The theme the student chose, before the first frame: the loading screen
  // opens in it rather than in the phone's. One small file, a few ms.
  final appearance = await ShellAppearanceStore().read();
  // And the language the student chose, so the app's own screens speak it
  // from the first frame (app_language.dart). Another small file.
  await ShellLanguage.instance.load();
  // First-time downloaders board through the onboarding; an update does not.
  // The public app has none: the onboarding asks for the camera and speaks of
  // a student's papers, and its first screen is the portal's own.
  final firstLaunch =
      !AppConfig.publicApp && await OnboardingStore().shouldShow();
  // And its sounds, behind the native splash, so the intro's starts with its
  // first frame: the intro is loaded first and the rest load behind it. Never
  // more than a moment; a late intro joins the picture where it has got to.
  final sounds = firstLaunch ? OnboardingSounds() : null;
  if (sounds != null) {
    await sounds
        .prepare()
        .timeout(const Duration(milliseconds: 900), onTimeout: () {});
  }
  // Never what keeps the app on its launch screen (student_calls.dart).
  await startStudentCalls();
  runApp(FoorsaStudentApp(
      appearance: appearance,
      firstLaunch: firstLaunch,
      sounds: sounds));
}

class FoorsaStudentApp extends StatelessWidget {
  const FoorsaStudentApp(
      {super.key,
      this.appearance,
      this.firstLaunch = false,
      this.sounds});

  final ShellAppearance? appearance;

  /// Show the first-launch onboarding over the shell (onboarding_store.dart).
  final bool firstLaunch;

  /// The onboarding's sounds, loaded before its first frame.
  final OnboardingSounds? sounds;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: AppConfig.appName,
      // Every screen of the app, and every dialog over it, speaks the
      // student's language (app_language.dart).
      builder: (context, child) => ListenableBuilder(
        listenable: ShellLanguage.instance,
        builder: (context, _) => AppLanguageScope(
          language: ShellLanguage.instance.current,
          child: StudentCallOverlay(child: child ?? const SizedBox.shrink()),
        ),
      ),
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(
            seedColor: const Color(AppConfig.brandColorValue)),
      ),
      home: FirstLaunchGate(
        show: firstLaunch,
        sounds: sounds,
        // Android's GPUs draw the glass's blurs from pictures
        // (onboarding/glass.dart).
        bakeGlass: Platform.isAndroid,
        child: DeviceAccess(
          // The public app never asks ahead: a converter needs no camera, and
          // each tool asks for what it uses when it is used.
          suppressed: firstLaunch || AppConfig.publicApp,
          // Its reminder comes in once the web view is on the screen, not
          // while it is made.
          after: PortalHandover.instance.webViewSettled,
          child: ShellPage(
            appearance: appearance,
            // After the takeoff, which a platform view's set-up would stall;
            // on any other start, as soon as the loader's first frame is
            // drawn (boot_loader_gate.dart).
            webViewDelay:
                firstLaunch ? FirstLaunchGate.webViewDelay : Duration.zero,
          ),
        ),
      ),
    );
  }
}
