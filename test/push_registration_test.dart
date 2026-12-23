import 'dart:async';
import 'dart:io';

import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:foorsa_student/src/push_registration.dart';

// Keep the simulated clock independent of file I/O.
class _RecordedProblems extends PushProblems {
  final reasons = <String>[];

  @override
  Future<void> report(String reason) async => reasons.add(reason);
}

/// A phone for the registration, without Firebase.
class FakePlatform implements PushPlatform {
  FakePlatform({this.isIOS = true});

  @override
  final bool isIOS;
  Object? initError;
  int initCalls = 0;
  PushPermission answer = PushPermission.granted;
  Duration permissionDelay = Duration.zero;
  PushPermission system = PushPermission.notDetermined;
  final asked = <bool>[];
  bool autoInit = false;
  String? apns = 'apns-token';

  /// The APNs token arrives after this many asks.
  int apnsAfter = 0;
  int apnsAsks = 0;
  String? refusal;
  Object? tokenError;
  int tokenRequests = 0;
  bool failOnce = false;
  bool voipHangs = false;

  /// Firebase's token never comes (Google's servers do not answer, as in China).
  bool tokenHangs = false;
  String? fcm = 'fcm-token-${'x' * 140}';
  String? voip = 'a' * 64;

  @override
  Future<void> initialize() async {
    initCalls++;
    if (initError != null) throw initError!;
  }

  @override
  Future<PushPermission> permission({required bool ask}) async {
    asked.add(ask);
    if (permissionDelay > Duration.zero) await Future<void>.delayed(permissionDelay);
    return answer;
  }

  @override
  Future<PushPermission> systemPermission() async => system;

  @override
  Future<void> enableAutoInit() async => autoInit = true;

  @override
  Future<String?> apnsToken() async => apnsAsks++ >= apnsAfter ? apns : null;

  /// Each request for Firebase's token that Google has not answered yet.
  final unanswered = <Completer<String?>>[];

  @override
  Future<String?> fcmToken() async {
    if (tokenHangs) {
      final request = Completer<String?>();
      unanswered.add(request);
      return request.future;
    }
    tokenRequests++;
    if (tokenError != null && (!failOnce || tokenRequests == 1)) throw tokenError!;
    return fcm;
  }

  @override
  Future<String?> voipToken() async => voipHangs ? Completer<String?>().future : voip;

  @override
  Future<String?> apnsError() async => refusal;
}

void main() {
  late Directory dir;
  late List<String> sent;
  late DateTime clock;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('push_problems_');
    sent = [];
    clock = DateTime.utc(2026, 10, 31, 22);
  });
  tearDown(() => dir.deleteSync(recursive: true));

  PushProblems problems({bool deliver = true}) => PushProblems(
        send: (message) async {
          if (deliver) sent.add(message);
          return deliver;
        },
        directory: () async => dir,
        now: () => clock,
      );

  late PushProblems reporter;
  setUp(() => reporter = problems());
  // A report is sent in its own time, after a file is read. One still on its
  // way when its test ended was sent into the next test's list, and written
  // into its folder: on a busy runner, a test that did not wait failed the
  // one after it. Every test's reports are done before it ends.
  tearDown(() => reporter.idle());

  PushRegistration registration(FakePlatform platform) => PushRegistration(
        platform,
        reporter,
        apnsWait: const Duration(seconds: 1),
        apnsPoll: const Duration(milliseconds: 10),
        fcmWait: const Duration(milliseconds: 200),
        now: () => DateTime.now(),
      );

  /// Every report the registration asked for has been sent or dropped.
  Future<void> settle() => reporter.idle();

  test('an iPhone that can registers hands the portal everything the server stores', () async {
    final platform = FakePlatform();
    final device = await registration(platform).token(requestPermission: true, callsEnabled: true);
    expect(device['status'], 'ready');
    expect(device['platform'], 'ios');
    expect(device['token'], platform.fcm);
    expect(device['notificationVersion'], 2);
    expect(device['callsEnabled'], isTrue);
    expect(device['voipToken'], 'a' * 64);
    expect(device['permission'], 'granted');
    expect(platform.asked, [true]);
    expect(platform.autoInit, isTrue);
    await settle();
    expect(sent, isEmpty);
  });

  test('Apple’s token arriving a few seconds late is waited for, not given up on', () async {
    final platform = FakePlatform()..apnsAfter = 4;
    final device = await registration(platform).token(requestPermission: true, callsEnabled: false);
    expect(device['status'], 'ready');
    expect(platform.apnsAsks, greaterThan(4));
  });

  test('an Android phone does not wait for an APNs token', () async {
    final platform = FakePlatform(isIOS: false)..apns = null;
    final device = await registration(platform).token(requestPermission: true, callsEnabled: false);
    expect(device['status'], 'ready');
    expect(device['platform'], 'android');
    expect(platform.apnsAsks, 0);
  });

  test('a Firebase that cannot start says why, to the portal and to the crash board', () async {
    final platform = FakePlatform()..initError = FirebaseException(plugin: 'core', code: 'not-initialized', message: 'secret details');
    final device = await registration(platform).token(requestPermission: true, callsEnabled: false);
    expect(device, {'token': null, 'status': 'unconfigured', 'reason': 'FirebaseException core/not-initialized'});
    await settle();
    expect(sent, ['push: Firebase not configured: FirebaseException core/not-initialized']);
    expect(sent.single, isNot(contains('secret')));
  });

  test('a Firebase that did not start is tried again later, not written off for the app’s life', () async {
    var now = DateTime.utc(2026, 10, 31, 22);
    final platform = FakePlatform()..initError = PlatformException(code: 'channel-error');
    final steps = PushRegistration(platform, reporter, now: () => now, apnsWait: Duration.zero);
    expect((await steps.token(requestPermission: true, callsEnabled: false))['status'], 'unconfigured');
    expect((await steps.token(requestPermission: true, callsEnabled: false))['status'], 'unconfigured');
    expect(platform.initCalls, 1);
    platform.initError = null;
    now = now.add(const Duration(seconds: 31));
    expect((await steps.token(requestPermission: true, callsEnabled: false))['status'], 'ready');
    expect(platform.initCalls, 2);
  });

  test('a student who said no is reported once a day, and the portal is told', () async {
    final platform = FakePlatform()..answer = PushPermission.denied;
    final steps = registration(platform);
    expect(await steps.token(requestPermission: true, callsEnabled: false), {'token': null, 'status': 'denied', 'permission': 'denied'});
    await steps.token(requestPermission: true, callsEnabled: false);
    await settle();
    expect(sent, ['push: permission denied']);
  });

  test('an APNs token that never arrives says so, with Apple’s own refusal', () async {
    final platform = FakePlatform()
      ..apns = null
      ..refusal = 'NSCocoaErrorDomain 3000: no valid “aps-environment” entitlement string found for application';
    final device = await registration(platform).token(requestPermission: true, callsEnabled: true);
    expect(device['status'], 'pending');
    expect(device['reason'], 'apns');
    expect(device['apnsError'], platform.refusal);
    expect(device['token'], isNull);
    await settle();
    expect(sent, ['push: APNs token never arrived: ${platform.refusal}']);
  });

  test('one transient Android messaging error recovers without another permission prompt', () async {
    final platform = FakePlatform(isIOS: false)
      ..tokenError = FirebaseException(plugin: 'firebase_messaging', code: 'unknown')
      ..failOnce = true;
    final device = await registration(platform).token(requestPermission: true, callsEnabled: false);
    expect(device['token'], platform.fcm);
    expect(platform.asked, [true]);
    expect(platform.tokenRequests, 2);
    await settle();
    expect(sent, isEmpty);
  });

  test('a stalled optional call token cannot block notifications or the next registration', () async {
    final phone = FakePlatform()..voipHangs = true;
    final push = PushRegistration(phone, reporter, pluginWait: const Duration(milliseconds: 20));
    final first = await push.token(requestPermission: true, callsEnabled: true);
    expect(first['token'], phone.fcm);
    expect(first['voipToken'], isNull);
    phone.voipHangs = false;
    expect((await push.token(requestPermission: false, callsEnabled: true))['voipToken'], phone.voip);
  });

  test('a token Firebase refuses is named by its code, never its message', () async {
    final platform = FakePlatform(isIOS: false)..tokenError = FirebaseException(plugin: 'firebase_messaging', code: 'unknown', message: 'with a path /var/mobile');
    final device = await registration(platform).token(requestPermission: true, callsEnabled: false);
    expect(device['status'], 'error');
    expect(device['reason'], 'token: FirebaseException firebase_messaging/unknown');
    await settle();
    expect(sent, ['push: token failed: FirebaseException firebase_messaging/unknown']);
  });

  test('a step that fails unexpectedly is named, reported and tried again, never thrown at the portal', () async {
    final platform = _ThrowingPermission();
    final device = await registration(platform).token(requestPermission: true, callsEnabled: false);
    expect(device, {'token': null, 'status': 'error', 'reason': 'permission: PlatformException no-activity'});
    await settle();
    expect(sent, ['push: permission failed: PlatformException no-activity']);
  });

  test('a token that comes back empty is not handed to the portal', () async {
    final platform = FakePlatform(isIOS: false)..fcm = '';
    expect((await registration(platform).token(requestPermission: true, callsEnabled: false))['status'], 'error');
  });

  test('an iPhone that cannot reach Google registers with Apple, and its calls still ring', () async {
    final platform = FakePlatform()
      ..apns = 'AB${'c' * 62}'
      ..tokenError = FirebaseException(plugin: 'firebase_messaging', code: 'unknown', message: 'no network');
    final device = await registration(platform).token(requestPermission: true, callsEnabled: true);
    expect(device['status'], 'ready');
    expect(device['platform'], 'ios');
    expect(device['token'], 'apns:ab${'c' * 62}');
    expect(device['voipToken'], 'a' * 64);
    expect(device['callsEnabled'], isTrue);
    expect(device.containsKey('apnsToken'), isFalse);
    await settle();
    expect(sent, ['push: token failed: FirebaseException firebase_messaging/unknown (registered with Apple)']);
  });

  test('a Firebase token that never comes is given up on, and the iPhone registers with Apple', () async {
    final platform = FakePlatform()..tokenHangs = true;
    final started = DateTime.now();
    final device = await registration(platform).token(requestPermission: true, callsEnabled: false);
    expect(DateTime.now().difference(started), lessThan(const Duration(seconds: 5)));
    expect(device['token'], 'apns:apns-token');
    await settle();
    expect(sent, ['push: token failed: timeout (registered with Apple)']);
  });

  testWidgets('a slow permission answer still returns the Apple fallback before the portal gives up', (tester) async {
    final platform = FakePlatform()
      ..permissionDelay = const Duration(seconds: 43)
      ..tokenHangs = true;
    final reports = _RecordedProblems();
    final push = PushRegistration(platform, reports, now: tester.binding.clock.now);
    final answers = <Map<String, dynamic>>[];
    unawaited(push.token(requestPermission: true, callsEnabled: true).then(answers.add));
    await tester.pump();
    await tester.pump(const Duration(seconds: 43));
    expect(platform.unanswered, hasLength(1));
    expect(answers, isEmpty);
    await tester.pump(const Duration(seconds: 12));
    expect(answers.single['token'], 'apns:apns-token');
    expect(answers.single['voipToken'], platform.voip);
    expect(platform.asked, [true]);
    expect(reports.reasons, ['push: token failed: timeout (registered with Apple)']);

    // A shortened wait must not put Firebase into its ten-minute quiet period.
    platform
      ..permissionDelay = Duration.zero
      ..tokenHangs = false;
    final next = await push.token(requestPermission: false, callsEnabled: true);
    expect(next['token'], platform.fcm);
    expect(next['apnsToken'], platform.apns);
    expect(platform.asked, [true, false]);
  });

  testWidgets('late Apple and silent call tokens share the same bridge deadline', (tester) async {
    final platform = FakePlatform()
      ..permissionDelay = const Duration(seconds: 44)
      ..apnsAfter = 18 // Nine seconds of polling.
      ..tokenHangs = true
      ..voipHangs = true;
    final push = PushRegistration(platform, _RecordedProblems(), now: tester.binding.clock.now);
    final answers = <Map<String, dynamic>>[];
    unawaited(push.token(requestPermission: true, callsEnabled: true).then(answers.add));
    await tester.pump();
    await tester.pump(const Duration(seconds: 55));
    expect(answers.single['token'], 'apns:apns-token');
    expect(answers.single['voipToken'], isNull);
    expect(platform.asked, [true]);
  });

  test('an Android phone that cannot reach Google says so, with nothing to register', () async {
    final platform = FakePlatform(isIOS: false)
      ..apns = null
      ..tokenHangs = true;
    final device = await registration(platform).token(requestPermission: true, callsEnabled: false);
    expect(device, {'token': null, 'status': 'error', 'reason': 'token: timeout', 'permission': 'granted'});
  });

  test('the first Android request after a Firebase refresh gets the token despite a recent timeout', () async {
    final platform = FakePlatform(isIOS: false)..tokenHangs = true;
    final push = registration(platform);
    expect((await push.token(requestPermission: false, callsEnabled: false))['reason'], 'token: timeout');

    platform.tokenHangs = false;
    push.fcmTokenRefreshed();
    final device = await push.token(requestPermission: false, callsEnabled: false);
    expect(device['status'], 'ready');
    expect(device['token'], platform.fcm);
    expect(platform.asked, [false, false]);
    await settle();
    expect(sent, ['push: token failed: timeout']);
  });

  testWidgets('a stale Android timeout cannot undo a Firebase refresh during the lookup', (tester) async {
    final platform = FakePlatform(isIOS: false)..tokenHangs = true;
    final reports = _RecordedProblems();
    final push = PushRegistration(platform, reports, now: tester.binding.clock.now);
    final first = push.token(requestPermission: false, callsEnabled: false);
    await tester.pump();
    expect(platform.unanswered, hasLength(1));

    // The refresh is delivered separately from the pending getToken call.
    await tester.pump(const Duration(seconds: 19));
    platform.tokenHangs = false;
    push.fcmTokenRefreshed();
    await tester.pump(const Duration(seconds: 1));
    expect((await first)['reason'], 'token: timeout');
    expect(reports.reasons, ['push: token failed: timeout']);

    final next = await push.token(requestPermission: false, callsEnabled: false);
    expect(next['status'], 'ready');
    expect(next['token'], platform.fcm);
    expect(platform.asked, [false, false]);
    expect(platform.tokenRequests, 1);
  });

  test('a Firebase refresh still respects revoked notification permission', () async {
    final platform = FakePlatform(isIOS: false)..tokenHangs = true;
    final push = registration(platform);
    await push.token(requestPermission: false, callsEnabled: false);
    platform
      ..tokenHangs = false
      ..answer = PushPermission.denied;
    push.fcmTokenRefreshed();
    final device = await push.token(requestPermission: false, callsEnabled: false);
    expect(device['status'], 'denied');
    expect(device['token'], isNull);
    expect(platform.tokenRequests, 0);
  });

  // The stress test, 11 Nov 2026: the portal asks for the token at every
  // return to the app and after each failure, and in mainland China each of
  // those calls waited the whole of Firebase's time again.
  test('a Google that did not answer is not waited for again, until it answers', () async {
    final platform = FakePlatform()..tokenHangs = true;
    final push = registration(platform);
    final first = Stopwatch()..start();
    final apple = await push.token(requestPermission: true, callsEnabled: false);
    expect(first.elapsedMilliseconds, greaterThanOrEqualTo(190), reason: 'the first call gives Google its time');
    expect(apple['token'], 'apns:apns-token');

    final again = Stopwatch()..start();
    final second = await push.token(requestPermission: true, callsEnabled: false);
    expect(again.elapsedMilliseconds, lessThan(100), reason: 'the next call does not wait again');
    expect(second['token'], 'apns:apns-token');
    expect(second['status'], 'ready');
    // One request stays out, however often the portal asks.
    await push.token(requestPermission: true, callsEnabled: false);
    expect(platform.unanswered, hasLength(2));

    // Google answers (a VPN turned on): the next call waits for the token and has it.
    platform.tokenHangs = false;
    platform.unanswered.last.complete(platform.fcm);
    await Future<void>.delayed(Duration.zero);
    final third = await push.token(requestPermission: true, callsEnabled: false);
    expect(third['token'], platform.fcm);
    expect(third['apnsToken'], 'apns-token');
    await settle();
  });

  test('an Android phone that cannot reach Google is told so at once the second time, and asked again later', () async {
    final platform = FakePlatform(isIOS: false)..tokenHangs = true;
    final push = PushRegistration(platform, reporter,
        fcmWait: const Duration(milliseconds: 200), fcmQuiet: const Duration(milliseconds: 400), now: () => DateTime.now());
    expect((await push.token(requestPermission: true, callsEnabled: false))['reason'], 'token: timeout');
    final again = Stopwatch()..start();
    expect((await push.token(requestPermission: true, callsEnabled: false))['reason'], 'token: timeout');
    expect(again.elapsedMilliseconds, lessThan(100));
    // Once the quiet time has passed Google is given its time again.
    await Future<void>.delayed(const Duration(milliseconds: 450));
    final later = Stopwatch()..start();
    expect((await push.token(requestPermission: true, callsEnabled: false))['reason'], 'token: timeout');
    expect(later.elapsedMilliseconds, greaterThanOrEqualTo(190));
    await settle();
  });

  test('an iPhone with a Firebase token also names its Apple token, so the server drops an older Apple-only row', () async {
    final platform = FakePlatform()..apns = 'ABCD';
    final device = await registration(platform).token(requestPermission: true, callsEnabled: false);
    expect(device['token'], platform.fcm);
    expect(device['apnsToken'], 'abcd');
  });

  test('the Settings row reads where the phone stands without asking anything', () async {
    final platform = FakePlatform()..answer = PushPermission.notDetermined;
    expect(await registration(platform).status(), {'platform': 'ios', 'configured': true, 'permission': 'not_determined'});
    expect(platform.asked, [false]);
    final broken = FakePlatform()
      ..initError = PlatformException(code: 'channel-error')
      ..system = PushPermission.denied;
    expect(await registration(broken).status(),
        {'platform': 'ios', 'configured': false, 'reason': 'PlatformException channel-error', 'permission': 'denied'});
  });

  test('a reason goes to the crash board once a day per reason, across restarts', () async {
    await problems().report('push: permission denied');
    await problems().report('push: permission denied');
    await problems().report('push: APNs token never arrived');
    expect(sent, ['push: permission denied', 'push: APNs token never arrived']);
    clock = clock.add(const Duration(days: 1));
    await problems().report('push: permission denied');
    expect(sent.last, 'push: permission denied');
    expect(sent, hasLength(3));
  });

  test('a report that could not be sent is tried again, not counted as sent', () async {
    await problems(deliver: false).report('push: permission denied');
    await problems().report('push: permission denied');
    expect(sent, ['push: permission denied']);
  });

  test('a phone whose files cannot be written still reports, and never throws', () async {
    final reporter = PushProblems(
      send: (message) async {
        sent.add(message);
        return true;
      },
      directory: () async => throw const FileSystemException('no disk'),
    );
    await reporter.report('push: permission denied');
    expect(sent, ['push: permission denied']);
  });

  test('an error is named by its type and code only', () {
    expect(describePushError(PlatformException(code: 'channel-error', message: 'path /x')), 'PlatformException channel-error');
    expect(describePushError(StateError('boom')), 'StateError');
    expect(describePushError(FirebaseException(plugin: 'core', code: 'no-app')), 'FirebaseException core/no-app');
  });
}

class _ThrowingPermission extends FakePlatform {
  @override
  Future<PushPermission> permission({required bool ask}) async => throw PlatformException(code: 'no-activity');
}
