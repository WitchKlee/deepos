// First run, 「想让 DSH Go 帮你做哪些事」: what DSH Go should do, by feature
// (docs: lib/state/access_state.dart). Nothing is picked to begin with; 跳过
// leaves everything as it is.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../state/access_state.dart';
import '../../state/android_features.dart';
import '../common/risk_notice.dart';
import '../onboarding/onboarding_scaffold.dart';
import '../settings/settings_widgets.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';
import 'access_widgets.dart';

/// Picking 读写手机里的文件 confirms what AI may touch right there, the way
/// its switch in settings does; declining leaves the box empty.
class AccessPickPage extends ConsumerStatefulWidget {
  const AccessPickPage({super.key, required this.onPicked, required this.onSkip});

  final void Function(Set<AccessFeature> features, Object? phoneMode) onPicked;
  final VoidCallback onSkip;

  @override
  ConsumerState<AccessPickPage> createState() => _AccessPickPageState();
}

class _AccessPickPageState extends ConsumerState<AccessPickPage> {
  final _picked = <AccessFeature>{};
  bool _asking = false;

  Future<void> _toggle(AccessFeature feature) async {
    if (_asking) return;
    if (_picked.contains(feature)) {
      return setState(() => _picked.remove(feature));
    }
    _asking = true;
    try {
      final ok = feature == AccessFeature.files ? await confirmRisk(context, RiskNotices.phoneFilesFirstRun) : true;
      if (ok && mounted) setState(() => _picked.add(feature));
    } finally {
      _asking = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = DshColors.of(context);
    final metered = ref.watch(accessReadingsProvider.select((r) => r.value?.metered == true));
    final os = ref.watch(operatingSystemProvider);
    return OnboardingScaffold(
      children: [
        const Spacer(),
        OnboardingHeader(icon: AppIcons.systemAccess, title: l10n.accessPickTitle, message: l10n.accessPickMessage),
        const SizedBox(height: 28),
        SettingsSection(
          key: const ValueKey('access-pick-card'),
          margin: EdgeInsets.zero,
          children: [
            for (final feature in accessFeaturesFor(os))
              AccessFeatureRow(
                feature: feature,
                selected: _picked.contains(feature),
                onTap: () => unawaited(_toggle(feature)),
                lines: feature == AccessFeature.voice && accessVoiceDownloads(os)
                    ? [
                        (text: l10n.accessFeatureVoiceNeeds, color: null),
                        (text: l10n.accessVoiceModel(voiceModelApproxMb), color: null),
                        if (metered) (text: l10n.accessVoiceMetered, color: colors.warning),
                      ]
                    : const [],
              ),
          ],
        ),
        const Spacer(flex: 2),
        const SizedBox(height: 24),
        AccessActions(
          primary: l10n.accessPickConfirm,
          onPrimary: _picked.isEmpty ? null : () => widget.onPicked({..._picked}, null),
          secondary: [(l10n.accessSkip, widget.onSkip)],
        ),
      ],
    );
  }
}
