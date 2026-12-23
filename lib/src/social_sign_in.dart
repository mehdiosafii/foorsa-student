/// "Continue with Google" and "Continue with Apple", for the public app's page
/// (foorsa-reward `src/portal/free/socialSignIn.ts` and its CLAUDE.md, "Foorsa:
/// Study in China, the public app"). Foorsa Student offers neither.
///
/// The page makes a secret and hands over only its SHA-256, the challenge. What
/// comes back here is a one-time code that is worth nothing without the secret,
/// which never leaves the page:
///
/// - **Google** refuses its sign-in inside an app's web view, so it opens in the
///   phone's browser (ASWebAuthenticationSession on an iPhone, a Custom Tab on
///   Android). Foorsa's server reads Google's answer and sends the browser to
///   `foorsastudy://signed-in?code=…`, which brings the person back here.
/// - **Apple** is the phone's own sheet (ios/Runner/AppleSignIn.swift), on an
///   iPhone or iPad only.
library;

import 'dart:async' show unawaited;
import 'dart:io' show Platform;

import 'package:flutter/services.dart';
import 'package:flutter_web_auth_2/flutter_web_auth_2.dart';

import 'config.dart';
import 'crash_reports.dart';

/// The address the browser comes back on: `STUDY_APP_SCHEME` on the server, and
/// the activity public-app/apply.py adds to the Android manifest.
const signInScheme = 'foorsastudy';

const _apple = MethodChannel('ma.foorsa.student/apple-sign-in');
final _challenge = RegExp(r'^[A-Za-z0-9_-]{43}$');

/// What this app can sign in with: the page draws a button for each one the
/// server has switched on.
List<String> signInWays({required bool isIOS, bool publicApp = AppConfig.publicApp}) =>
    publicApp ? [if (isIOS) 'apple', 'google'] : const [];

/// Google's page, by way of Foorsa's server, which knows the request.
Uri googleSignInUrl(String challenge, Object? language) => Uri.parse(AppConfig.baseUrl).replace(
      path: '/api/portal/social/google/start',
      queryParameters: {
        'challenge': challenge,
        'to': 'app',
        'language': const {'en', 'fr', 'ar'}.contains(language) ? language as String : 'en',
      },
    );

/// What the browser came back with: a code, `cancelled`, or nothing to use.
Map<String, Object> readGoogleReturn(String callback) {
  final query = Uri.tryParse(callback)?.queryParameters ?? const {};
  final code = query['code'] ?? '';
  if (_challenge.hasMatch(code)) return {'code': code};
  return query['error'] == 'cancelled' ? {'cancelled': true} : const {};
}

typedef BrowserSignIn = Future<String> Function(Uri url);

Future<String> _browser(Uri url) => FlutterWebAuth2.authenticate(
      url: url.toString(),
      callbackUrlScheme: signInScheme,
      // The browser's own session: somebody signed in to Google there picks the
      // account with one tap.
      options: const FlutterWebAuth2Options(preferEphemeral: false),
    );

/// Opens the sign-in the page asked for. Answers `{code, firstName?}`,
/// `{cancelled: true}` when the person closed it, or an empty map when it
/// failed, which the page says in words. Never throws.
Future<Map<String, Object>> signInWith(
  Object? way,
  Object? request, {
  bool? isIOS,
  bool publicApp = AppConfig.publicApp,
  BrowserSignIn browser = _browser,
}) async {
  final asked = request is Map ? request : const {};
  final challenge = '${asked['challenge'] ?? ''}';
  if (!signInWays(isIOS: isIOS ?? Platform.isIOS, publicApp: publicApp).contains(way) || !_challenge.hasMatch(challenge)) return const {};
  try {
    if (way == 'google') return readGoogleReturn(await browser(googleSignInUrl(challenge, asked['language'])));
    final answer = await _apple.invokeMapMethod<String, Object?>('signIn', challenge) ?? const {};
    if (answer['cancelled'] == true) return {'cancelled': true};
    final code = answer['code'];
    if (code is! String || code.isEmpty) return const {};
    return {'code': code, 'firstName': '${answer['firstName'] ?? ''}'};
  } on PlatformException catch (error) {
    if (error.code == 'CANCELED') return {'cancelled': true};
    // Which one, and the system's own code: nothing about the person.
    unawaited(CrashReports.instance.report('sign-in: $way ${error.code} ${error.message ?? ''}'));
    return const {};
  } catch (error) {
    unawaited(CrashReports.instance.report('sign-in: $way ${error.runtimeType}'));
    return const {};
  }
}
