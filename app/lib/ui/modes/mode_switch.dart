// Switching 模式 (lib/state/app_mode_state.dart).
//
// 工作 is the home mode.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../feel/feel.dart';
import '../../l10n/l10n.dart';
import '../../state/app_mode_state.dart';
import '../common/app_sheet.dart';
import '../common/sheet_title_bar.dart';
import '../settings/settings_widgets.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';

/// The page of a mode other than 工作.
Widget appModePage(AppMode mode) => throw ArgumentError.value(mode, 'mode', '工作 is the home, not a page');

/// Shows [mode]: returns to the home screen.
void openAppMode(BuildContext context, AppMode mode) {
  Navigator.of(context).popUntil((route) => route.isFirst);
  feelAppMode(mode);
}

/// 声音与触感 for arriving in [mode].
void feelAppMode(AppMode mode) => Feel.moment(Haptic.modeWork, Cue.modeWork);

String appModeLabel(L10n l10n, AppMode mode) => l10n.modeWork;

IconData appModeIcon(AppMode mode) => AppIcons.chat;

/// 模式: 工作 mode sheet.
Future<void> showModeSheet(BuildContext context, {required AppMode current}) => showAppSheet<void>(
  context,
  isScrollControlled: true,
  builder: (_) => ModeSheet(current: current, onOpen: (mode) => openAppMode(context, mode)),
);

class ModeSheet extends ConsumerWidget {
  const ModeSheet({super.key, required this.current, required this.onOpen});

  final AppMode current;
  final ValueChanged<AppMode> onOpen;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    const mode = AppMode.work;
    return SafeArea(
      top: false,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SheetTitleBar(l10n.modeSheetTitle),
          SheetGroup(
            margin: const EdgeInsets.fromLTRB(SheetTitleBar.inset, 0, SheetTitleBar.inset, 12),
            children: [
              Semantics(
                key: ValueKey('mode-row-${mode.name}'),
                selected: mode == current,
                inMutuallyExclusiveGroup: true,
                child: SettingsTile(
                  icon: appModeIcon(mode),
                  tinted: false,
                  title: appModeLabel(l10n, mode),
                  subtitle: l10n.modeWorkSubtitle,
                  onTap: () => mode == current ? Navigator.of(context).pop() : onOpen(mode),
                  trailing: mode == current
                      ? Icon(AppIcons.selected, size: 20, color: scheme.primary)
                      : const SizedBox(width: 20),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
        ],
      ),
    );
  }
}

/// One word per mode, for the startup switch.
String appModeShortLabel(L10n l10n, AppMode mode) => l10n.modeWork;

/// The drawer's key to 模式 (hidden while 工作 is the sole mode).
class ModeKey extends StatelessWidget {
  const ModeKey({super.key, this.current = AppMode.work, this.size = 36, this.tier = GlassTier.pill});

  final AppMode current;
  final double size;
  final GlassTier tier;

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}

/// Pass-through launch wrapper (工作 is the sole mode).
class ModeLaunch extends ConsumerStatefulWidget {
  const ModeLaunch({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<ModeLaunch> createState() => _ModeLaunchState();
}

/// Set once the startup mode has been opened this launch.
final modeLaunchedProvider = NotifierProvider<_Launched, bool>(_Launched.new);

class _Launched extends Notifier<bool> {
  @override
  bool build() => false;

  void mark() => state = true;
}

class _ModeLaunchState extends ConsumerState<ModeLaunch> {
  @override
  Widget build(BuildContext context) {
    final launched = ref.watch(modeLaunchedProvider);
    if (!launched) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) ref.read(modeLaunchedProvider.notifier).mark();
      });
    }
    return widget.child;
  }
}
