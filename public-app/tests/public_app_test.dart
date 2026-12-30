// The public app, Foorsa: Study in China, as its own build sees itself. Run after
// public-app/apply.py, or with --dart-define=FOORSA_PUBLIC_APP=true.
import 'package:flutter_test/flutter_test.dart';
import 'package:foorsa_student/src/config.dart';
import 'package:foorsa_student/src/shell_capabilities.dart';
import 'package:foorsa_student/src/student_calls.dart';
import 'package:foorsa_student/src/student_push.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('the portal is told it is the public app, and still that it is an app', () {
    expect(AppConfig.publicApp, isTrue);
    expect(AppConfig.appName, 'Foorsa');
    // Everything the portal does for the app looks for the first; the free account looks for the second.
    expect(AppConfig.userAgentProduct.split(' '), ['FoorsaStudentApp', 'FoorsaStudyApp']);
  });

  test('it says nothing about push, and says the rest as Foorsa Student does', () {
    for (final isIOS in [true, false]) {
      final said = shellCapabilities(isIOS: isIOS);
      expect(said.containsKey('push'), isFalse);
      expect({...said}..remove('signInWith'), {...shellCapabilities(isIOS: isIOS, push: true, publicApp: false)}..remove('push'));
    }
  });

  test('it signs in with Google, and with Apple on an iPhone', () {
    expect(shellCapabilities(isIOS: true)['signInWith'], ['apple', 'google']);
    expect(shellCapabilities(isIOS: false)['signInWith'], ['google']);
  });

  test('push is never started, and the page is told so without an error', () async {
    final push = StudentPush(
      openChat: (_) async {},
      chatIsVisible: (_) async => false,
      openUpdate: (_) async {},
      openCalendar: () async {},
    );
    expect(push.remote, isFalse);
    expect(await push.token(), {'token': null, 'status': 'unconfigured', 'reason': 'no push in this app'});
    expect(await push.status(), {'configured': false, 'reason': 'no push in this app'});
  });

  test('an adviser call rings in the open app, never through the phone', () {
    expect(nativeAdviserCalls, isFalse);
  });
}
