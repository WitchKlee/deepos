// 系统操作 state stub: phone-control session management has been removed.

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../runtime/runtime_state.dart';

/// Whether this build and device can set alarms and timers. Even then the service
/// can say no when asked: it may not be turned on, or be at its limit.
enum ReminderAccess { available, notThisBuild, notThisDevice }

/// Null while it's being asked, or if the native side couldn't say.
final reminderAccessProvider = FutureProvider<ReminderAccess?>((ref) async {
  try {
    return switch (await ref.read(runtimeBridgeProvider).reminderAccess()) {
      'granted' => ReminderAccess.available,
      'denied' => ReminderAccess.notThisBuild,
      'unsupported' => ReminderAccess.notThisDevice,
      _ => null,
    };
  } catch (_) {
    return null;
  }
});

/// Where the switch stands right now.
enum SystemActionsLink {
  off,
  waitingEngine,
  offScreen,
  connecting,
  ready,
  unavailable,
  unsupported,
}

class SystemActionsState {
  const SystemActionsState({
    this.loaded = true,
    this.enabled = false,
    this.disclosureAccepted = false,
    this.link = SystemActionsLink.unsupported,
  });

  final bool loaded;
  final bool enabled;
  final bool disclosureAccepted;
  final SystemActionsLink link;

  SystemActionsState copyWith({
    bool? loaded,
    bool? enabled,
    bool? disclosureAccepted,
    SystemActionsLink? link,
  }) => SystemActionsState(
    loaded: loaded ?? this.loaded,
    enabled: enabled ?? this.enabled,
    disclosureAccepted: disclosureAccepted ?? this.disclosureAccepted,
    link: link ?? this.link,
  );
}

class SystemActionsController extends Notifier<SystemActionsState> {
  @override
  SystemActionsState build() => const SystemActionsState();

  Future<void> acceptDisclosure() async {
    state = state.copyWith(disclosureAccepted: true);
  }

  Future<bool> setEnabled(bool enabled) async => false;
}

final systemActionsProvider = NotifierProvider<SystemActionsController, SystemActionsState>(
  SystemActionsController.new,
);
