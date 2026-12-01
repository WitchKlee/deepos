// The live activity (native: android/.../notify/LiveActivity.kt): one ongoing
// notification Android 16 promotes to a Live Update — the status bar chip, the
// top of the shade, the lock screen — and HyperOS, ColorOS and MagicOS draw in
// their islands.

import 'package:flutter/foundation.dart';

import '../l10n/l10n.dart';
import '../state/hosts_state.dart';
import 'chat_alerts.dart' show alertTitle;

enum LiveKind { running, waiting, done, failed }

/// The conversation a live activity represents and opens on tap.
@immutable
class LiveTarget {
  const LiveTarget(this.host, this.sessionId);

  final HostRef host;
  final String sessionId;

  Map<String, Object?> toMap() => {'host': host.encode(), 'sessionId': sessionId};

  @override
  bool operator ==(Object other) => other is LiveTarget && other.host == host && other.sessionId == sessionId;

  @override
  int get hashCode => Object.hash(host, sessionId);
}

/// One running conversation (or subagent mapped to its root conversation).
@immutable
class LiveRun {
  const LiveRun({required this.host, required this.root, this.title, this.since});

  final HostRef host;
  final String root;
  final String? title;
  final DateTime? since;
}

/// A pending approval or question waiting on the user.
@immutable
class LivePending {
  const LivePending({required this.target, this.key, this.question = false});

  final LiveTarget target;
  final String? key;
  final bool question;
}

/// The currently open conversation, if any.
@immutable
class LiveFocus {
  const LiveFocus({required this.target, this.title});

  final LiveTarget target;
  final String? title;
}

/// What the live activity says. Equal values are not pushed again.
@immutable
class LiveActivity {
  const LiveActivity({
    required this.kind,
    required this.title,
    required this.text,
    required this.chip,
    required this.publicText,
    this.mood,
    this.since,
    this.target,
    this.eventId,
  });

  final LiveKind kind;

  /// The conversation's title, masked.
  final String title;
  final String text;

  /// A word or two for the chip and the island.
  final String chip;

  /// The lock screen's line when it hides sensitive content.
  final String publicText;

  /// Wire state name for native templates; defaults from [kind].
  final String? mood;

  /// When the run started: the chip counts up from it.
  final DateTime? since;

  /// The conversation a tap opens.
  final LiveTarget? target;

  /// The request it waits on.
  final String? eventId;

  String get _wireMood =>
      mood ??
      switch (kind) {
        LiveKind.running => 'thinking',
        LiveKind.waiting => 'notification',
        LiveKind.done => 'attention',
        LiveKind.failed => 'error',
      };

  Map<String, Object?> toMap() => {
    'kind': kind.name,
    'title': title,
    'text': text,
    'chip': chip,
    'publicText': publicText,
    'mood': _wireMood,
    'sinceMs': ?since?.millisecondsSinceEpoch,
    if (target case final target?) ...target.toMap(),
    'eventId': ?eventId,
  };

  @override
  bool operator ==(Object other) =>
      other is LiveActivity &&
      other.kind == kind &&
      other.title == title &&
      other.text == text &&
      other.chip == chip &&
      other.publicText == publicText &&
      other._wireMood == _wireMood &&
      other.since == since &&
      other.target == target &&
      other.eventId == eventId;

  @override
  int get hashCode => Object.hash(kind, title, text, chip, publicText, _wireMood, since, target, eventId);

  @override
  String toString() => 'LiveActivity(${kind.name} "$title" · $text)';
}

/// What the live activity shows for the agent's current runs and pending requests;
/// null when nothing is active.
///
/// [titles] holds the titles of conversations seen running (unmasked), so a
/// waiting or finished conversation keeps its name.
LiveActivity? liveActivityOf({
  required List<LiveRun> runs,
  required List<LivePending> pending,
  LiveFocus? focus,
  Map<LiveTarget, String> titles = const {},
}) {
  final l10n = appL10n;
  final roots = {for (final r in runs) LiveTarget(r.host, r.root)};
  final running = roots.isNotEmpty;

  LivePending? chosenPending;
  if (pending.isNotEmpty) {
    chosenPending = focus == null
        ? pending.first
        : pending.where((p) => p.target == focus.target).firstOrNull ?? pending.first;
  }

  final LiveTarget target;
  if (chosenPending != null) {
    target = chosenPending.target;
  } else if (running) {
    target = focus != null && roots.contains(focus.target) ? focus.target : roots.first;
  } else {
    return null;
  }

  DateTime? started(LiveTarget t) {
    DateTime? first;
    for (final r in runs) {
      final since = r.since;
      if (r.host != t.host || r.root != t.sessionId || since == null) continue;
      if (first == null || since.isBefore(first)) first = since;
    }
    return first;
  }

  // Its own title while it runs, else the one it last had.
  var title = titles[target];
  for (final r in runs) {
    final t = r.title;
    if (r.host == target.host && r.root == target.sessionId && t != null && t.trim().isNotEmpty) {
      title = t;
      break;
    }
  }
  // The open chat already follows title changes that an older list misses.
  final focusedTitle = focus?.title;
  if (focus?.target == target && focusedTitle != null && focusedTitle.trim().isNotEmpty) {
    title = focusedTitle;
  }

  // More conversations than the one it names: 「· 3 个对话在跑」.
  String counted(String line) => roots.length > 1 ? '$line · ${l10n.liveRunsCount(roots.length)}' : line;

  LiveActivity make(LiveKind kind, String text, String chip, String publicText, {String? eventId}) => LiveActivity(
    kind: kind,
    title: alertTitle(title),
    text: text,
    chip: chip,
    publicText: publicText,
    since: kind == LiveKind.running || kind == LiveKind.waiting ? started(target) : null,
    target: target,
    eventId: eventId,
  );

  if (chosenPending != null) {
    final question = chosenPending.question;
    return make(
      LiveKind.waiting,
      counted(question ? l10n.commonWaitingAnswer : l10n.commonWaitingApproval),
      question ? l10n.liveChipQuestion : l10n.liveChipApproval,
      l10n.livePublicWaiting,
      eventId: chosenPending.key,
    );
  }

  return make(LiveKind.running, counted(l10n.liveThinking), l10n.liveChipThinking, l10n.livePublicRunning);
}

/// Remembers titles from [runs] and then the current [focus], newest last,
/// keeping at most [max].
void learnLiveTitles(Map<LiveTarget, String> titles, List<LiveRun> runs, {LiveFocus? focus, int max = 32}) {
  for (final r in runs) {
    final title = r.title;
    if (title == null || title.trim().isEmpty) continue;
    final key = LiveTarget(r.host, r.root);
    titles.remove(key);
    titles[key] = title;
  }
  final focusedTitle = focus?.title;
  if (focus != null && focusedTitle != null && focusedTitle.trim().isNotEmpty) {
    titles.remove(focus.target);
    titles[focus.target] = focusedTitle;
  }
  while (titles.length > max) {
    titles.remove(titles.keys.first);
  }
}
