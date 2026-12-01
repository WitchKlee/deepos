// Keeps the live activity (lib/notify/live_activity.dart) fed from active
// agent sessions and pending interactions, pushed to `dsh/notify` whenever it
// changes.

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../l10n/l10n.dart';
import '../notify/live_activity.dart';
import 'android_features.dart';
import 'appearance_state.dart';
import 'hosts_state.dart';
import 'notify_state.dart';
import 'session_attention_state.dart';
import 'sessions_state.dart';

export '../notify/live_activity.dart';

/// Titles seen running or focused, so a conversation keeps its name.
final _liveTitlesProvider = Provider<Map<LiveTarget, String>>((ref) => <LiveTarget, String>{});

/// Start timestamps of currently running conversations, kept stable across
/// session list refreshes while a run continues.
final _liveSinceProvider = Provider<Map<LiveTarget, DateTime>>((ref) => <LiveTarget, DateTime>{});

/// What the live activity shows now; null: nothing.
final liveActivityProvider = Provider<LiveActivity?>((ref) {
  final host = ref.watch(activeHostProvider);
  final sessions = ref.watch(sessionsProvider).value ?? const [];
  final pendingMap = ref.watch(pendingInteractionsProvider);
  final currentId = ref.watch(currentSessionProvider);
  final titles = ref.watch(_liveTitlesProvider);
  final sinceMap = ref.watch(_liveSinceProvider);

  final activeTargets = <LiveTarget>{};
  final runs = <LiveRun>[];
  String? focusedTitle;

  for (final s in sessions) {
    if (s.sessionId == currentId) focusedTitle = s.title;
    if (!s.running || s.isSubagent) continue;
    final target = LiveTarget(host, s.sessionId);
    activeTargets.add(target);
    final since = sinceMap.putIfAbsent(target, DateTime.now);
    runs.add(LiveRun(host: host, root: s.sessionId, title: s.title, since: since));
  }
  sinceMap.removeWhere((target, _) => !activeTargets.contains(target));

  final pending = [
    for (final entry in pendingMap.entries)
      LivePending(
        target: LiveTarget(host, entry.key),
        question: entry.value == PendingKind.question,
      ),
  ];

  final focus = currentId == null ? null : LiveFocus(target: LiveTarget(host, currentId), title: focusedTitle);
  learnLiveTitles(titles, runs, focus: focus);

  return liveActivityOf(
    runs: runs,
    pending: pending,
    focus: focus,
    titles: titles,
  );
});

/// What `dsh/notify` is told: off with notifications or the switch, else the
/// active agent activity.
final livePushProvider = Provider<LivePush>((ref) {
  final enabled = ref.watch(notifyPrefsProvider.select((p) => p.enabled && p.live));
  return LivePush(
    enabled: enabled,
    activity: enabled ? ref.watch(liveActivityProvider) : null,
  );
});

/// What iOS draws besides the [LivePush]: the theme's accent (light, dark) and
/// whether 停止 can work.
typedef IosLive = ({LivePush push, int tint, int tintDark, bool canStop});

final iosLiveProvider = Provider<IosLive>((ref) {
  final push = ref.watch(livePushProvider);
  final accent = ref.watch(accentProvider);
  final activity = push.activity;
  final canStop = activity != null && activity.kind == LiveKind.running && activity.target != null;
  return (push: push, tint: accent.seed.toARGB32(), tintDark: accent.seedDark.toARGB32(), canStop: canStop);
});

/// Watch it to keep the live activity fed. Equal pushes are not sent twice.
final liveActivityBridgeProvider = Provider<void>((ref) {
  final os = ref.read(operatingSystemProvider);
  if (os == 'ios') {
    final sender = _IosLiveSender(ref);
    ref.listen<IosLive>(iosLiveProvider, (previous, next) {
      if (previous != next) sender.send(next);
    }, fireImmediately: true);
    return;
  }
  // Only OH owns an ordinary fallback here. Android keeps its original
  // native live-activity lifecycle and receives no extra disposal message.
  if (os == 'ohos') {
    final channel = ref.read(notifyChannelProvider);
    ref.onDispose(() => unawaited(channel.live(const LivePush(enabled: false))));
  }
  ref.listen<LivePush>(livePushProvider, (previous, next) {
    if (previous == next) return;
    unawaited(ref.read(notifyChannelProvider).live(next));
  }, fireImmediately: true);
});

/// One push at a time, in order.
class _IosLiveSender {
  _IosLiveSender(this.ref);

  final Ref ref;
  Future<void> _tail = Future.value();

  void send(IosLive live) => _tail = _tail.then((_) => _send(live)).catchError((Object _) {});

  Future<void> _send(IosLive live) async {
    if (!ref.mounted) return;
    final l10n = appL10n;
    await ref.read(notifyChannelProvider).liveWith(live.push, {
      'tint': live.tint,
      'tintDark': live.tintDark,
      'canStop': live.canStop,
      'labels': {'stop': l10n.liveStop, 'stale': l10n.liveStale},
      'artKey': null,
      'artPixel': false,
    });
  }
}

/// What the phone offers; re-read with `ref.invalidate` when the app comes back.
final liveSystemStatusProvider = FutureProvider<LiveSystemStatus>(
  (ref) => ref.watch(notifyChannelProvider).liveStatus(),
);
