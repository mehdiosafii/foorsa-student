import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_callkit_incoming/flutter_callkit_incoming.dart';
import 'package:flutter_callkit_incoming/entities/entities.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:http/http.dart' as http;
import 'app_language.dart';
import 'config.dart';

/// What the call screens say, in the student's language. [StudentCalls.status]
/// stays the English word, which the overlay compares; [callStatusText] says
/// it.
const _adviser = Words('Foorsa adviser', 'Conseiller Foorsa', 'مستشار فرصة');
const _missedCall = Words('Missed adviser call',
    'Appel manqué de votre conseiller', 'مكالمة فائتة من مستشارك');
const _callInProgress = Words('Call in progress', 'Appel en cours', 'مكالمة جارية');
const _answer = Words('Answer', 'Répondre', 'الرد');
const _decline = Words('Decline', 'Refuser', 'رفض');
const _callsChannel =
    Words('Adviser calls', 'Appels du conseiller', 'مكالمات المستشار');
const _missedChannel = Words('Missed adviser calls',
    'Appels manqués du conseiller', 'مكالمات المستشار الفائتة');
const _voiceCall =
    Words('FOORSA · VOICE CALL', 'FOORSA · APPEL VOCAL', 'فرصة · مكالمة صوتية');
const _mute = Words('Mute', 'Silence', 'كتم الصوت');
const _unmute = Words('Unmute', 'Réactiver', 'إلغاء الكتم');
const _speaker = Words('Speaker', 'Haut-parleur', 'مكبر الصوت');
const _end = Words('End', 'Raccrocher', 'إنهاء');

const _statuses = <String, Words>{
  'Incoming call': Words('Incoming call', 'Appel entrant', 'مكالمة واردة'),
  'Connecting…': Words('Connecting…', 'Connexion…', 'جارٍ الاتصال…'),
  'Connected': Words('Connected', 'Connecté', 'تم الاتصال'),
  'Reconnecting…':
      Words('Reconnecting…', 'Reconnexion…', 'جارٍ إعادة الاتصال…'),
  'Call could not connect. Check microphone permission and your connection.':
      Words(
          'Call could not connect. Check microphone permission and your '
              'connection.',
          'L’appel n’a pas pu aboutir. Vérifiez l’accès au micro et votre '
              'connexion.',
          'تعذّر إجراء المكالمة. يرجى التحقق من إذن الميكروفون ومن اتصالك.'),
};

/// [status] as the student reads it.
String callStatusText(String status, AppLanguage language) =>
    _statuses[status]?.of(language) ?? status;

/// Whether this phone rings for an adviser call while the app is closed.
///
/// iPhone only for now (the owner, 31 Oct 2026). On Android the ringing and
/// the call in the background run in flutter_callkit_incoming's foreground
/// services, which Google Play accepts only with Play Console declarations
/// and a video of a real call. On Android a call still rings inside the chat
/// while it is open (the portal's own call screen). To bring native calls
/// back to Android, turn this on together with the foreground-service and
/// full-screen intent lines in AndroidManifest.xml, then file both Play
/// Console declarations.
///
/// Never in the public app, which has no push to ring a closed phone with
/// (public-app/README.md): there a call rings inside the open app, as on
/// Android.
bool get nativeAdviserCalls =>
    debugNativeAdviserCalls ?? (Platform.isIOS && !AppConfig.publicApp);

/// Tests set this to exercise either side of [nativeAdviserCalls].
@visibleForTesting
bool? debugNativeAdviserCalls;

String callDeviceId() {
  final bytes = List<int>.generate(16, (_) => Random.secure().nextInt(256));
  bytes[6] = (bytes[6] & 15) | 64;
  bytes[8] = (bytes[8] & 63) | 128;
  final s = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  return '${s.substring(0, 8)}-${s.substring(8, 12)}-${s.substring(12, 16)}-${s.substring(16, 20)}-${s.substring(20)}';
}

bool validStudentCall(Map<String, dynamic> data) {
  final expires = DateTime.tryParse('${data['expiresAt']}');
  return RegExp(r'^[a-fA-F0-9-]{36}$').hasMatch('${data['callId']}') &&
      data['token'] is String &&
      (data['token'] as String).length >= 64 &&
      (data['token'] as String).length <= 2048 &&
      expires != null &&
      expires.isAfter(DateTime.now()) &&
      expires.difference(DateTime.now()).inSeconds <= 60;
}

Future<Map<String, dynamic>> callSignal(
    Map<String, dynamic> invite, String operation,
    {String? sdp}) async {
  final response = await http
      .post(Uri.parse('${AppConfig.baseUrl}/api/portal/chat/call/receive'),
          headers: {
            'Content-Type': 'application/json',
            'Authorization': 'Bearer ${invite['token']}'
          },
          body: jsonEncode(
              {'operation': operation, 'device': invite['device'], 'sdp': sdp}))
      .timeout(const Duration(seconds: 12));
  if (response.statusCode != 200) throw StateError('Call unavailable');
  return jsonDecode(response.body) as Map<String, dynamic>;
}

/// Background Android declines must reach the server even when the UI engine is not running.
@pragma('vm:entry-point')
Future<void> studentCallBackground(CallEvent event) async {
  final params = switch (event) {
    CallEventActionCallDecline(:final callKitParams) => callKitParams,
    CallEventActionCallEnded(:final callKitParams) => callKitParams,
    _ => null
  };
  if (params?.extra != null) {
    try {
      await callSignal(params!.extra!,
          event is CallEventActionCallDecline ? 'decline' : 'end');
    } catch (_) {}
  }
}

Future<void> showStudentCall(Map<String, dynamic> invite) async {
  // A call push can still arrive at a phone registered before native calls
  // were switched off for it; it must never start the call services there.
  if (!nativeAdviserCalls || !validStudentCall(invite)) return;
  final calls = await FlutterCallkitIncoming.activeCalls();
  if (calls.any((c) => c.id == invite['callId'])) return;
  final extra = {...invite, 'device': callDeviceId()};
  if (calls.isNotEmpty) {
    try {
      await callSignal(extra, 'decline');
    } catch (_) {}
    return;
  }
  // The phone's call screen in the student's language (read from the phone
  // when this runs without the app's screens).
  await ShellLanguage.instance.load();
  final language = ShellLanguage.instance.current;
  await FlutterCallkitIncoming.showCallkitIncoming(CallKitParams(
      id: invite['callId'],
      nameCaller: '${invite['callerName'] ?? _adviser.of(language)}',
      appName: AppConfig.appName,
      handle: _adviser.of(language),
      type: 0,
      duration: DateTime.parse(invite['expiresAt'])
          .difference(DateTime.now())
          .inMilliseconds,
      extra: extra,
      missedCallNotification: NotificationParams(
          showNotification: true,
          isShowCallback: false,
          subtitle: _missedCall.of(language)),
      callingNotification: NotificationParams(
          showNotification: true,
          isShowCallback: false,
          subtitle: _callInProgress.of(language)),
      android: AndroidParams(
          isCustomNotification: true,
          isShowFullLockedScreen: true,
          backgroundColor: '#183250',
          actionColor: '#16a66c',
          textAccept: _answer.of(language),
          textDecline: _decline.of(language),
          incomingCallNotificationChannelName: _callsChannel.of(language),
          missedCallNotificationChannelName: _missedChannel.of(language)),
      ios: const IOSParams(
          handleType: 'generic',
          supportsVideo: false,
          maximumCallGroups: 1,
          maximumCallsPerCallGroup: 1,
          supportsDTMF: false,
          supportsHolding: false,
          supportsGrouping: false,
          supportsUngrouping: false,
          includesCallsInRecents: false,
          audioSessionMode: 'voiceChat',
          audioSessionActive: false)));
}

/// Starts adviser calls without ever holding the app back: whatever the
/// platform answers, or however long it takes, the app goes on to draw.
Future<void> startStudentCalls(
    {Future<void> Function()? start,
    Duration patience = const Duration(seconds: 2)}) async {
  try {
    await (start ?? StudentCalls.instance.start)().timeout(patience);
  } catch (error) {
    debugPrint('adviser calls not started: $error');
  }
}

class StudentCalls extends ChangeNotifier {
  static final instance = StudentCalls._();
  StudentCalls._();
  static const native = MethodChannel('ma.foorsa.student/calls');
  Map<String, dynamic>? invite;
  String status = '';
  bool muted = false, speaker = false;
  bool _answering = false;
  bool _started = false;
  int _generation = 0;
  RTCPeerConnection? _peer;
  MediaStream? _stream;
  Timer? _timer;
  DateTime _lastSuccess = DateTime.now();
  DateTime _lastPulse = DateTime.fromMillisecondsSinceEpoch(0);
  Future<void> start() async {
    if (_started) return;
    _started = true;
    native.setMethodCallHandler((call) async {
      if (call.method == 'reset') {
        await end();
      }
    });
    if (!nativeAdviserCalls) return;
    // Only Android runs a background isolate for calls. On iOS PushKit wakes
    // the app itself, and the plugin answers this method "not implemented":
    // thrown out of main, that kept every iPhone on the launch screen.
    if (Platform.isAndroid) {
      try {
        await FlutterCallkitIncoming.onBackgroundMessage(studentCallBackground);
      } catch (error) {
        debugPrint('adviser calls: no background handler: $error');
      }
    }
    FlutterCallkitIncoming.onEvent.listen((event) {
      if (event is CallEventActionCallAccept) {
        unawaited(answer(event.callKitParams));
      } else if (event is CallEventActionCallIncoming) {
        _watch(event.callKitParams);
      } else if (event is CallEventActionCallDecline) {
        unawaited(end(params: event.callKitParams, operation: 'decline'));
      } else if (event is CallEventActionCallEnded) {
        unawaited(end(params: event.callKitParams));
      } else if (event is CallEventActionCallTimeout) {
        unawaited(end());
      } else if (event is CallEventActionCallToggleMute) {
        mute(event.isMuted, syncSystem: false);
      } else if (event is CallEventActionDidUpdateDevicePushTokenVoip) {
        onTokenChanged?.call();
      }
      // Intentionally no outgoing or callback action.
    }, onError: (Object error) {
      debugPrint('adviser call events: $error');
    });
    try {
      for (final call in await FlutterCallkitIncoming.activeCalls()) {
        if (call.isAccepted) {
          unawaited(answer(call));
        } else {
          _watch(call);
        }
      }
    } catch (error) {
      debugPrint('adviser calls: active calls unknown: $error');
    }
  }

  void Function()? onTokenChanged;
  void _watch(CallKitParams params) {
    if (params.extra == null || invite != null) return;
    invite = params.extra;
    status = 'Incoming call';
    _lastSuccess = DateTime.now();
    notifyListeners();
    _poll();
  }

  Future<void> _poll() async {
    final own = _generation;
    final current = invite;
    if (current == null) return;
    try {
      final pulse =
          _peer != null && DateTime.now().difference(_lastPulse).inSeconds > 15;
      if (pulse) _lastPulse = DateTime.now();
      final result = await callSignal(current, pulse ? 'pulse' : 'get');
      if (own != _generation) return;
      _lastSuccess = DateTime.now();
      final call = result['call'];
      if (call == null ||
          !['ringing', 'connecting', 'active'].contains(call['state']) ||
          (call['receiver_id'] != null &&
              call['receiver_id'] != current['device'])) {
        await end(notifyServer: false);
        return;
      }
      if (DateTime.parse(call['expires_at']).isBefore(DateTime.now())) {
        await end(notifyServer: false);
        return;
      }
    } catch (_) {
      if (own == _generation) {
        if (DateTime.now().difference(_lastSuccess).inSeconds > 60) {
          await end(notifyServer: false);
          return;
        }
        status = 'Reconnecting…';
        notifyListeners();
      }
    }
    if (own == _generation && invite != null) {
      _timer = Timer(const Duration(seconds: 2), _poll);
    }
  }

  Future<void> answer(CallKitParams params) async {
    if (_answering || _peer != null || params.extra == null) return;
    _answering = true;
    invite = params.extra;
    status = 'Connecting…';
    notifyListeners();
    final own = _generation;
    try {
      final result = await callSignal(invite!, 'get');
      if (own != _generation) return;
      final call = result['call'];
      if (call == null ||
          call['state'] != 'ringing' ||
          DateTime.parse(call['expires_at']).isBefore(DateTime.now())) {
        throw StateError('Call ended');
      }
      final stream = await navigator.mediaDevices.getUserMedia({
        'audio': {
          'echoCancellation': true,
          'noiseSuppression': true,
          'autoGainControl': true
        },
        'video': false
      });
      if (own != _generation) {
        for (final t in stream.getTracks()) {
          await t.stop();
        }
        await stream.dispose();
        return;
      }
      _stream = stream;
      final pc = await createPeerConnection(
          {'iceServers': result['iceServers'], 'sdpSemantics': 'unified-plan'});
      if (own != _generation) {
        await pc.close();
        await pc.dispose();
        return;
      }
      _peer = pc;
      var answerSaved = false;
      for (final track in stream.getTracks()) {
        await pc.addTrack(track, stream);
      }
      final gathered = Completer<void>();
      pc.onIceGatheringState = (state) {
        if (state == RTCIceGatheringState.RTCIceGatheringStateComplete &&
            !gathered.isCompleted) {
          gathered.complete();
        }
      };
      pc.onConnectionState = (state) {
        if (own != _generation) return;
        if (state == RTCPeerConnectionState.RTCPeerConnectionStateConnected) {
          status = 'Connected';
          notifyListeners();
          if (answerSaved) {
            unawaited(callSignal(invite!, 'connected')
                .catchError((_) => <String, dynamic>{}));
          }
          unawaited(FlutterCallkitIncoming.setCallConnected(params.id));
        } else if (state ==
            RTCPeerConnectionState.RTCPeerConnectionStateFailed) {
          unawaited(end());
        } else if (state ==
            RTCPeerConnectionState.RTCPeerConnectionStateDisconnected) {
          status = 'Reconnecting…';
          notifyListeners();
        }
      };
      await pc
          .setRemoteDescription(RTCSessionDescription(call['offer'], 'offer'));
      await pc.setLocalDescription(await pc.createAnswer());
      await gathered.future.timeout(const Duration(seconds: 12));
      if (own != _generation) return;
      final description = await pc.getLocalDescription();
      await callSignal(invite!, 'answer', sdp: description?.sdp);
      answerSaved = true;
      if (own != _generation) return;
      if (pc.connectionState ==
          RTCPeerConnectionState.RTCPeerConnectionStateConnected) {
        await callSignal(invite!, 'connected');
      }
      if (Platform.isIOS) await native.invokeMethod('answerReady', params.id);
      _timer?.cancel();
      unawaited(_poll());
    } catch (_) {
      if (own == _generation) {
        await end();
        status =
            'Call could not connect. Check microphone permission and your connection.';
        notifyListeners();
      }
    } finally {
      _answering = false;
    }
  }

  void mute(bool value, {bool syncSystem = true}) {
    muted = value;
    if (syncSystem && invite != null) {
      unawaited(FlutterCallkitIncoming.muteCall('${invite!['callId']}',
          isMuted: value));
    }
    for (final track in _stream?.getAudioTracks() ?? <MediaStreamTrack>[]) {
      track.enabled = !value;
    }
    notifyListeners();
  }

  Future<void> toggleSpeaker() async {
    speaker = !speaker;
    await Helper.setSpeakerphoneOn(speaker);
    notifyListeners();
  }

  Future<void> end(
      {CallKitParams? params,
      String operation = 'end',
      bool notifyServer = true}) async {
    final current = invite ?? params?.extra;
    if (current == null) return;
    _generation++;
    invite = null;
    _timer?.cancel();
    final pc = _peer;
    _peer = null;
    await pc?.close();
    await pc?.dispose();
    final stream = _stream;
    _stream = null;
    for (final t in stream?.getTracks() ?? <MediaStreamTrack>[]) {
      await t.stop();
    }
    await stream?.dispose();
    muted = false;
    speaker = false;
    _answering = false;
    status = '';
    notifyListeners();
    await FlutterCallkitIncoming.endCall('${current['callId']}');
    if (notifyServer) {
      try {
        await callSignal(current, operation);
      } catch (_) {}
    }
  }
}

/// Who is calling, as the invite names them; null when it names nobody (no
/// name, an empty one, or only spaces).
String? callerNameOf(Map<dynamic, dynamic> invite) {
  final raw = invite['callerName'];
  if (raw is! String) return null;
  final name = raw.trim();
  return name.isEmpty ? null : name;
}

/// The letter in the call screen's circle: the name's first whole character
/// (an Arabic or accented letter is never cut in half), Foorsa's F for a call
/// that names nobody. An empty name used to throw here, inside the app's own
/// frame, and the whole app went grey for the length of the call.
String callerInitial(String? name) =>
    name == null || name.isEmpty ? 'F' : name.characters.first;

class StudentCallOverlay extends StatelessWidget {
  const StudentCallOverlay({super.key, required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
      listenable: StudentCalls.instance,
      builder: (context, _) {
        final calls = StudentCalls.instance;
        final invite = calls.invite;
        final language = AppLanguageScope.of(context);
        return Stack(children: [
          child,
          if (invite != null && calls.status != 'Incoming call')
            Positioned.fill(
                child: Directionality(
                    textDirection: language.direction,
                    child: Material(
                        color: const Color(0xff102b42),
                        child: SafeArea(
                            child: _CallScreen(
                                calls: calls,
                                invite: invite,
                                language: language)))))
        ]);
      });
}

/// The call, as tall as the phone allows.
///
/// It was one column of fixed heights: on a phone on its side it ran 85 to
/// 134 points past the bottom, taking Mute, Speaker and End with it, and a
/// long name or the phone's largest text did the same on a small phone (the
/// owner's stress test, 12 Nov 2026). The three controls now keep their
/// place at the foot whatever the room; what is above them gives up its gaps
/// and the size of its circle first, and scrolls if that is not enough. On a
/// phone held upright with room for it, nothing has moved.
class _CallScreen extends StatelessWidget {
  const _CallScreen(
      {required this.calls, required this.invite, required this.language});

  final StudentCalls calls;
  final Map<String, dynamic> invite;
  final AppLanguage language;

  /// Under this height (a phone on its side) the gaps and the circle shrink.
  static const _short = 520.0;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, box) {
      final short = box.maxHeight < _short;
      final gap = short ? 16.0 : 60.0;
      final name = callerNameOf(invite);
      return Column(children: [
        Expanded(
          child: LayoutBuilder(
            builder: (context, room) => SingleChildScrollView(
              child: ConstrainedBox(
                constraints: BoxConstraints(
                    minWidth: room.maxWidth, minHeight: room.maxHeight),
                child: IntrinsicHeight(
                  child: Column(children: [
                    SizedBox(height: gap),
                    Text(_voiceCall.of(language),
                        textAlign: TextAlign.center,
                        style: scriptStyle(
                            const TextStyle(
                                color: Colors.white70, letterSpacing: 2),
                            language)),
                    const Spacer(),
                    CircleAvatar(
                        radius: short ? 34 : 55,
                        backgroundColor: Colors.white12,
                        child: Text(callerInitial(name),
                            style: TextStyle(
                                fontSize: short ? 26 : 42,
                                color: Colors.white))),
                    SizedBox(height: short ? 12 : 28),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 24),
                      child: Text(name ?? _adviser.of(language),
                          textAlign: TextAlign.center,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              fontSize: 28, color: Colors.white)),
                    ),
                    const SizedBox(height: 14),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 24),
                      child: Text(callStatusText(calls.status, language),
                          textAlign: TextAlign.center,
                          style: const TextStyle(color: Colors.white70)),
                    ),
                    const Spacer(),
                  ]),
                ),
              ),
            ),
          ),
        ),
        // Each takes its own width while the three fit, as they always
        // stood; past that they share the row, and a long word (the French
        // « Haut-parleur » in large text) wraps under its button.
        Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Flexible(
                  child: _control(
                      calls.muted ? Icons.mic_off : Icons.mic,
                      (calls.muted ? _unmute : _mute).of(language),
                      () => calls.mute(!calls.muted))),
              Flexible(
                  child: _control(
                      calls.speaker ? Icons.volume_up : Icons.hearing,
                      _speaker.of(language),
                      () => calls.toggleSpeaker())),
              Flexible(
                  child: _control(
                      Icons.call_end, _end.of(language), () => calls.end(),
                      danger: true)),
            ]),
        SizedBox(height: gap),
      ]);
    });
  }

  Widget _control(IconData icon, String label, VoidCallback action,
          {bool danger = false}) =>
      Column(mainAxisSize: MainAxisSize.min, children: [
        IconButton.filled(
            onPressed: action,
            style: IconButton.styleFrom(
                backgroundColor:
                    danger ? const Color(0xffdf4053) : Colors.white24,
                padding: const EdgeInsets.all(22)),
            icon: Icon(icon, color: Colors.white, size: 28)),
        const SizedBox(height: 10),
        Text(label,
            textAlign: TextAlign.center,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: Colors.white))
      ]);
}
