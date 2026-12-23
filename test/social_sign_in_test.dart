import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:foorsa_student/src/social_sign_in.dart';

const _challenge = 'E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM';
const _code = 'k3n2Pq8sVb1Xo0ZtR7uYw5Ec9Ha4Jd6LmNfGiKlOpQr';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const apple = MethodChannel('ma.foorsa.student/apple-sign-in');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(apple, null));

  Future<Map<String, Object>> google(Future<String> Function(Uri) browser, {Object? request, bool publicApp = true}) =>
      signInWith('google', request ?? {'challenge': _challenge, 'language': 'fr'}, isIOS: false, publicApp: publicApp, browser: browser);
  Future<Map<String, Object>> withApple({bool isIOS = true}) => signInWith('apple', {'challenge': _challenge, 'language': 'en'},
      isIOS: isIOS, publicApp: true, browser: (_) async => fail('Apple never opens a browser'));

  test("Google opens Foorsa's own address in the phone's browser and comes back with a code", () async {
    late Uri opened;
    final answer = await google((url) async {
      opened = url;
      return 'foorsastudy://signed-in?code=$_code';
    });
    expect(answer, {'code': _code});
    expect(opened.origin, 'https://student.foorsa.ma');
    expect(opened.path, '/api/portal/social/google/start');
    expect(opened.queryParameters, {'challenge': _challenge, 'to': 'app', 'language': 'fr'});
    expect(googleSignInUrl(_challenge, 'xx').queryParameters['language'], 'en');
  });

  test('closing the browser, or saying no to Google, is no error', () async {
    expect(await google((_) async => throw PlatformException(code: 'CANCELED')), {'cancelled': true});
    expect(await google((_) async => 'foorsastudy://signed-in?error=cancelled'), {'cancelled': true});
  });

  test('anything else is a failure the page says in words, never a throw', () async {
    expect(await google((_) async => 'foorsastudy://signed-in?error=failed'), isEmpty);
    expect(await google((_) async => 'foorsastudy://signed-in?code=<script>'), isEmpty);
    expect(await google((_) async => throw PlatformException(code: 'NO_BROWSER')), isEmpty);
    expect(await google((_) async => throw StateError('no plugin')), isEmpty);
  });

  test('nothing opens for Foorsa Student, an unknown way or a request with no challenge', () async {
    Future<String> never(Uri _) async => fail('opened');
    expect(await google(never, publicApp: false), isEmpty);
    expect(await google(never, request: {'challenge': 'short'}), isEmpty);
    expect(await google(never, request: 'text'), isEmpty);
    expect(await signInWith('facebook', {'challenge': _challenge}, isIOS: true, publicApp: true, browser: never), isEmpty);
    expect(await withApple(isIOS: false), isEmpty);
  });

  test("Apple's sheet is given the challenge, and its code and first name go to the page", () async {
    messenger.setMockMethodCallHandler(apple, (call) async {
      expect(call.method, 'signIn');
      expect(call.arguments, _challenge);
      return {'code': 'c1a2', 'firstName': 'Salma'};
    });
    expect(await withApple(), {'code': 'c1a2', 'firstName': 'Salma'});
    messenger.setMockMethodCallHandler(apple, (_) async => {'cancelled': true});
    expect(await withApple(), {'cancelled': true});
    messenger.setMockMethodCallHandler(apple, (_) async => throw PlatformException(code: 'failed', message: 'com.apple.AuthenticationServices.AuthorizationError 1000'));
    expect(await withApple(), isEmpty);
  });

  test('the sheet is registered, and asks for the name and the address alone', () {
    final sheet = File('ios/Runner/AppleSignIn.swift').readAsStringSync();
    expect(sheet, contains('"ma.foorsa.student/apple-sign-in"'));
    expect(sheet, contains('request.requestedScopes = [.fullName, .email]'));
    expect(File('ios/Runner/AppDelegate.swift').readAsStringSync(), contains('AppleSignIn.register(with: registrar)'));
  });
}
