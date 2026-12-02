import 'dart:async';

import 'package:dsh_link/dsh_link.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../feel/feel.dart';
import '../../l10n/l10n.dart';
import '../../state/remote_agents_state.dart';
import '../chat/model_sheet.dart' show effortLabel;
import '../common/app_sheet.dart';
import '../common/pressable.dart';
import '../common/risk_notice.dart';
import '../common/segmented_pill.dart';
import '../common/sheet_title_bar.dart';
import '../common/smooth_size.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';

/// Friendly label for an ACP `thought_level` / `reasoning_effort` / `effort` value,
/// matching the local chat model picker's terminology.
String agentEffortLabel(BuildContext context, String value, [String? fallback]) {
  final lower = value.trim().toLowerCase();
  if (lower == 'default') return context.l10n.commonDefault;
  return effortLabel(lower, fallback);
}

/// Bottom sheet for switching a remote computer agent session's model, reasoning effort /
/// thinking level, permission mode, and adapter-specific ACP config options.
/// Visual layout matches the local chat `ModelChip` / `_ModelSheet`.
Future<void> showAgentConfigSheet(BuildContext context, {required AgentChatKey chatKey}) =>
    showAppSheet<void>(context, builder: (_) => _AgentConfigSheet(chatKey: chatKey));

/// Header glass stadium chip matching local `ModelChip`: `Model · 思考深度 ⌄`.
class AgentModelChip extends StatelessWidget {
  const AgentModelChip({
    super.key,
    required this.label,
    this.effort,
    this.loading = false,
    this.maxWidth = 136,
    required this.onTap,
  });

  final String label;
  final String? effort;
  final bool loading;
  final double maxWidth;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final dsh = DshColors.of(context);
    final quick = AppMotion.of(context, AppMotion.quick);
    final style = theme.textTheme.labelMedium?.copyWith(fontSize: 12.5);
    return Padding(
      padding: const EdgeInsets.only(right: 2),
      child: Center(
        child: GlassSurface(
          tier: GlassTier.chrome,
          style: DshThemeStyle.of(context).headerGlass(colors),
          stadium: true,
          onTap: onTap,
          child: Semantics(
            button: true,
            label: [
              l10n.viewModelLabel(label),
              if (effort != null) l10n.viewModelEffortLabel(effort!),
            ].join(l10n.viewListSeparator),
            onTap: onTap,
            excludeSemantics: true,
            child: ConstrainedBox(
              key: const ValueKey('agent-model-chip'),
              constraints: BoxConstraints(minHeight: 34, maxWidth: maxWidth),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(10, 0, 6, 0),
                child: SmoothSize(
                  duration: AppMotion.of(context, AppMotion.standard),
                  curve: AppMotion.std,
                  alignment: Alignment.centerRight,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (loading) ...[
                        SizedBox.square(
                          dimension: 12,
                          child: CircularProgressIndicator(
                            strokeWidth: 1.6,
                            strokeCap: StrokeCap.round,
                            color: dsh.textTertiary,
                          ),
                        ),
                        const SizedBox(width: 6),
                      ],
                      Flexible(
                        child: AnimatedSwitcher(
                          duration: quick,
                          layoutBuilder: (current, previous) =>
                              Stack(alignment: Alignment.centerLeft, children: [...previous, ?current]),
                          child: Text.rich(
                            key: ValueKey('$label\u0000$effort'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            TextSpan(
                              style: style,
                              children: [
                                TextSpan(text: label),
                                if (effort != null)
                                  TextSpan(
                                    text: ' · $effort',
                                    style: TextStyle(color: dsh.textTertiary, fontWeight: FontWeight.w400),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      Icon(AppIcons.expand, size: 16, color: dsh.textTertiary),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Composer footer pill matching local `ComposerModelPill`, placed beside `+` in the composer.
class AgentComposerModelPill extends StatelessWidget {
  const AgentComposerModelPill({
    super.key,
    required this.label,
    this.effort,
    this.loading = false,
    required this.onTap,
  });

  final String label;
  final String? effort;
  final bool loading;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final dsh = DshColors.of(context);
    final text = effort == null ? label : '$label $effort';
    return Semantics(
      button: true,
      label: [
        l10n.viewModelLabel(label),
        if (effort != null) l10n.viewModelEffortLabel(effort!),
      ].join(l10n.viewListSeparator),
      excludeSemantics: true,
      onTap: onTap,
      child: InkResponse(
        key: const ValueKey('agent-composer-model'),
        onTap: onTap,
        highlightShape: BoxShape.rectangle,
        borderRadius: BorderRadius.circular(20),
        child: Container(
          constraints: const BoxConstraints(minHeight: 36),
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: ShapeDecoration(color: colors.onSurface.withValues(alpha: 0.06), shape: const StadiumBorder()),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (loading) ...[
                SizedBox.square(
                  dimension: 12,
                  child: CircularProgressIndicator(
                    strokeWidth: 1.6,
                    strokeCap: StrokeCap.round,
                    color: dsh.textTertiary,
                  ),
                ),
                const SizedBox(width: 6),
              ],
              Flexible(
                child: Text(
                  text,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelMedium?.copyWith(
                    fontSize: 12.5,
                    color: colors.onSurface,
                    fontWeight: FontWeight.w400,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _AgentConfigSheet extends ConsumerStatefulWidget {
  const _AgentConfigSheet({required this.chatKey});

  final AgentChatKey chatKey;

  @override
  ConsumerState<_AgentConfigSheet> createState() => _AgentConfigSheetState();
}

class _AgentConfigSheetState extends ConsumerState<_AgentConfigSheet> {
  String? _busyKey;
  String? _selectedGroup;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final state = ref.read(agentChatProvider(widget.chatKey));
      final info = state.info;
      final canConfig = ref.read(remoteAgentsProvider.notifier).hasConfig(widget.chatKey.computer);
      if (canConfig && info != null && info.needsConfigRefresh && !state.refreshingConfig) {
        unawaited(ref.read(agentChatProvider(widget.chatKey).notifier).refreshConfig());
      }
    });
  }

  Future<void> _apply(String key, Future<bool> Function() action) async {
    if (_busyKey != null) return;
    Feel.tick();
    setState(() => _busyKey = key);
    try {
      await action();
    } finally {
      if (mounted) setState(() => _busyKey = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final dsh = DshColors.of(context);
    final state = ref.watch(agentChatProvider(widget.chatKey));
    final info = state.info;
    final chat = ref.read(agentChatProvider(widget.chatKey).notifier);
    final agents = ref.read(remoteAgentsProvider.notifier);
    final canConfig = agents.hasConfig(widget.chatKey.computer);
    final v2 = agents.hasV2(widget.chatKey.computer);
    final computer = ref.watch(remoteAgentsProvider.select((m) => m[widget.chatKey.computer]));
    final kind = computer?.agents.where((a) => a.id == info?.agent).firstOrNull;
    final bypassKind = v2 ? kind?.bypass : null;

    final models = canConfig ? (info?.effectiveModels ?? const <AgentConfigChoice>[]) : const <AgentConfigChoice>[];
    final effortOpt = canConfig ? info?.effortConfig : null;
    final modes = info?.effectiveModes ?? const <AgentConfigChoice>[];
    final toolPermOpt = canConfig ? info?.toolPermissionConfig : null;
    final extraOpts = canConfig ? (info?.extraConfigOptions ?? const <AgentConfigOption>[]) : const <AgentConfigOption>[];

    final isInitialLoading =
        state.refreshingConfig && models.isEmpty && effortOpt == null && extraOpts.isEmpty;
    final hasAny =
        models.isNotEmpty ||
        effortOpt != null ||
        modes.length > 1 ||
        toolPermOpt != null ||
        extraOpts.isNotEmpty ||
        bypassKind != null;

    final groups = _distinctGroups(models);
    final activeGroup = _resolveGroup(groups, models, info?.currentModelId);
    final visibleModels = activeGroup == null
        ? models
        : [
            for (final m in models)
              if (m.group == activeGroup) m,
          ];

    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: const EdgeInsets.only(bottom: 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            SheetTitleBar(models.isNotEmpty || canConfig ? l10n.viewModelSelect : l10n.agentsConfigTitle),
            if (isInitialLoading)
              const _SheetLoading()
            else if (info == null || !hasAny)
              Padding(
                padding: const EdgeInsets.fromLTRB(SheetTitleBar.inset, 8, SheetTitleBar.inset, 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l10n.agentsConfigEmpty,
                      style: theme.textTheme.bodyMedium?.copyWith(color: dsh.textTertiary),
                    ),
                    if (canConfig && info != null && state.attached && info.status != 'closed') ...[
                      const SizedBox(height: 12),
                      FilledButton.tonal(
                        onPressed: state.refreshingConfig ? null : () => unawaited(chat.refreshConfig()),
                        child: Text(l10n.commonRetry),
                      ),
                    ],
                  ],
                ),
              )
            else ...[
              if (models.isNotEmpty) ...[
                if (groups.length > 1 && activeGroup != null) ...[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(SheetTitleBar.inset, 2, SheetTitleBar.inset, 12),
                    child: _GroupBar(
                      groups: groups,
                      active: activeGroup,
                      onChanged: (g) => setState(() => _selectedGroup = g),
                    ),
                  ),
                ],
                Padding(
                  padding: const EdgeInsets.fromLTRB(SheetTitleBar.inset, 4, SheetTitleBar.inset, 0),
                  child: _AgentChoiceGrid(
                    choices: visibleModels,
                    selectedValue: info.currentModelId,
                    busyPrefix: 'model:',
                    busyKey: _busyKey,
                    enabled: state.attached && _busyKey == null,
                    onPick: (choice) => unawaited(
                      _apply('model:${choice.value}', () => chat.setModel(choice.value)),
                    ),
                  ),
                ),
              ],
              SmoothSize(
                duration: AppMotion.of(context, AppMotion.standard),
                curve: AppMotion.std,
                alignment: Alignment.topCenter,
                child: AnimatedSwitcher(
                  duration: AppMotion.of(context, AppMotion.quick),
                  child: effortOpt != null && effortOpt.choices.length >= 2
                      ? _EffortSection(
                          key: ValueKey('effort:${effortOpt.id}:${effortOpt.choices.map((c) => c.value).join(",")}'),
                          option: effortOpt,
                          enabled: state.attached && _busyKey == null,
                          onPick: (v) => unawaited(_apply('cfg:${effortOpt.id}:$v', () => chat.setConfig(effortOpt.id, v))),
                        )
                      : const SizedBox.shrink(key: ValueKey('no-effort')),
                ),
              ),
              if (modes.length > 1)
                _ModeSection(
                  modes: modes,
                  currentModeId: info.currentModeId,
                  busyKey: _busyKey,
                  enabled: state.attached && _busyKey == null,
                  onPick: (modeId) {
                    final modeOpt = info.modeConfig;
                    return unawaited(
                      _apply(
                        'mode:$modeId',
                        () => canConfig && modeOpt != null ? chat.setConfig(modeOpt.id, modeId) : chat.setMode(modeId),
                      ),
                    );
                  },
                ),
              if (toolPermOpt != null && toolPermOpt.choices.isNotEmpty)
                _ToolPermissionSection(
                  option: toolPermOpt,
                  busyKey: _busyKey,
                  enabled: state.attached && _busyKey == null,
                  onPick: (value) async {
                    if (value == 'always-proceed' &&
                        toolPermOpt.currentValue != 'always-proceed' &&
                        !await confirmRisk(context, RiskNotices.agentBypass(info.agentName))) {
                      return;
                    }
                    if (!mounted) return;
                    await _apply('cfg:${toolPermOpt.id}:$value', () => chat.setConfig(toolPermOpt.id, value));
                  },
                ),
              if (bypassKind != null)
                _BypassSection(
                  bypass: bypassKind,
                  active: info.bypass,
                  busy: _busyKey == 'bypass',
                  enabled: state.attached && _busyKey == null,
                  onToggle: (on) async {
                    if (on && !await confirmRisk(context, RiskNotices.agentBypass(info.agentName))) return;
                    if (!mounted) return;
                    await _apply('bypass', () => chat.setBypass(on));
                  },
                ),
              for (final opt in extraOpts)
                _ExtraOptionSection(
                  option: opt,
                  busyKey: _busyKey,
                  enabled: state.attached && _busyKey == null,
                  onToggle: (v) => unawaited(_apply('cfg:${opt.id}', () => chat.setConfig(opt.id, v))),
                  onPick: (v) => unawaited(_apply('cfg:${opt.id}:$v', () => chat.setConfig(opt.id, v))),
                ),
            ],
          ],
        ),
      ),
    );
  }

  List<String> _distinctGroups(List<AgentConfigChoice> choices) {
    final seen = <String>{};
    final out = <String>[];
    for (final c in choices) {
      final g = c.group;
      if (g != null && g.isNotEmpty && seen.add(g)) out.add(g);
    }
    return out;
  }

  String? _resolveGroup(List<String> groups, List<AgentConfigChoice> choices, String? currentValue) {
    if (groups.length <= 1) return null;
    if (_selectedGroup != null && groups.contains(_selectedGroup)) return _selectedGroup;
    if (currentValue != null) {
      for (final c in choices) {
        if (c.value == currentValue && c.group != null && groups.contains(c.group)) return c.group;
      }
    }
    return groups.first;
  }
}

class _GroupBar extends StatelessWidget {
  const _GroupBar({required this.groups, required this.active, required this.onChanged});

  final List<String> groups;
  final String active;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    if (groups.length <= 4) {
      return SegmentedPill<String>(
        height: 36,
        segments: [for (final g in groups) PillSegment(g, g)],
        selected: active,
        onChanged: onChanged,
      );
    }
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          for (var i = 0; i < groups.length; i++) ...[
            if (i > 0) const SizedBox(width: 8),
            Pressable(
              onTap: () => onChanged(groups[i]),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                decoration: ShapeDecoration(
                  color: groups[i] == active
                      ? colors.primary.withValues(alpha: dark ? 0.2 : 0.1)
                      : colors.onSurface.withValues(alpha: dark ? 0.07 : 0.05),
                  shape: const StadiumBorder(),
                ),
                child: Text(
                  groups[i],
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: groups[i] == active ? colors.primary : colors.onSurface,
                    fontWeight: groups[i] == active ? FontWeight.w600 : FontWeight.w400,
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _EffortSection extends StatelessWidget {
  const _EffortSection({super.key, required this.option, required this.enabled, required this.onPick});

  final AgentConfigOption option;
  final bool enabled;
  final ValueChanged<String> onPick;

  @override
  Widget build(BuildContext context) {
    final selected = option.choices.any((c) => c.value == option.currentValue)
        ? option.currentValue!
        : option.choices.first.value;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        SheetSectionLabel(context.l10n.viewModelEffort),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: SheetTitleBar.inset),
          child: SegmentedPill<String>(
            height: 40,
            segments: [
              for (final c in option.choices) PillSegment(c.value, agentEffortLabel(context, c.value, c.name)),
            ],
            selected: selected,
            onChanged: enabled ? onPick : null,
          ),
        ),
      ],
    );
  }
}

class _ModeSection extends StatelessWidget {
  const _ModeSection({
    required this.modes,
    required this.currentModeId,
    required this.busyKey,
    required this.enabled,
    required this.onPick,
  });

  final List<AgentConfigChoice> modes;
  final String? currentModeId;
  final String? busyKey;
  final bool enabled;
  final ValueChanged<String> onPick;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dsh = DshColors.of(context);
    final selected = modes.any((m) => m.value == currentModeId) ? currentModeId! : modes.first.value;
    final activeChoice = modes.firstWhere((m) => m.value == selected, orElse: () => modes.first);
    final usePill = modes.length <= 4;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        SheetSectionLabel(context.l10n.agentsMode),
        if (usePill) ...[
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: SheetTitleBar.inset),
            child: SegmentedPill<String>(
              height: 40,
              segments: [for (final m in modes) PillSegment(m.value, m.name)],
              selected: selected,
              onChanged: enabled ? onPick : null,
            ),
          ),
          if (activeChoice.description != null && activeChoice.description!.trim().isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(SheetTitleBar.inset + 4, 8, SheetTitleBar.inset + 4, 0),
              child: Text(
                activeChoice.description!.trim(),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(color: dsh.textTertiary),
              ),
            ),
        ] else
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: SheetTitleBar.inset),
            child: _AgentChoiceGrid(
              choices: modes,
              selectedValue: selected,
              busyPrefix: 'mode:',
              busyKey: busyKey,
              enabled: enabled,
              onPick: (c) => onPick(c.value),
            ),
          ),
      ],
    );
  }
}

class _ToolPermissionSection extends StatelessWidget {
  const _ToolPermissionSection({
    required this.option,
    required this.busyKey,
    required this.enabled,
    required this.onPick,
  });

  final AgentConfigOption option;
  final String? busyKey;
  final bool enabled;
  final Future<void> Function(String value) onPick;

  AgentConfigChoice _localized(BuildContext context, AgentConfigChoice c) {
    final l10n = context.l10n;
    return switch (c.value) {
      'request-review' => AgentConfigChoice(
        value: c.value,
        name: l10n.agentsToolPermissionRequestReview,
        description: l10n.agentsToolPermissionRequestReviewDesc,
      ),
      'proceed-in-sandbox' => AgentConfigChoice(
        value: c.value,
        name: l10n.agentsToolPermissionSandbox,
        description: l10n.agentsToolPermissionSandboxDesc,
      ),
      'always-proceed' => AgentConfigChoice(
        value: c.value,
        name: l10n.agentsToolPermissionAlwaysProceed,
        description: l10n.agentsToolPermissionAlwaysProceedDesc,
      ),
      'strict' => AgentConfigChoice(
        value: c.value,
        name: l10n.agentsToolPermissionStrict,
        description: l10n.agentsToolPermissionStrictDesc,
      ),
      _ => c,
    };
  }

  @override
  Widget build(BuildContext context) {
    final choices = [for (final c in option.choices) _localized(context, c)];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        SheetSectionLabel(context.l10n.agentsToolPermission),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: SheetTitleBar.inset),
          child: _AgentChoiceGrid(
            choices: choices,
            selectedValue: option.currentValue,
            busyPrefix: 'cfg:${option.id}:',
            busyKey: busyKey,
            enabled: enabled,
            warningValue: 'always-proceed',
            onPick: (c) => unawaited(onPick(c.value)),
          ),
        ),
      ],
    );
  }
}

class _BypassSection extends StatelessWidget {
  const _BypassSection({
    required this.bypass,
    required this.active,
    required this.busy,
    required this.enabled,
    required this.onToggle,
  });

  final AgentBypass bypass;
  final bool active;
  final bool busy;
  final bool enabled;
  final Future<void> Function(bool on) onToggle;

  static const _radius = BorderRadius.all(Radius.circular(AppShape.lg));

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final dsh = DshColors.of(context);
    final dark = theme.brightness == Brightness.dark;
    final duration = AppMotion.of(context, AppMotion.quick);
    void toggle() {
      if (!enabled) return;
      unawaited(onToggle(!active));
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(SheetTitleBar.inset, 16, SheetTitleBar.inset, 0),
      child: Pressable(
        onTap: enabled ? toggle : null,
        child: GlassSurface(
          tier: GlassTier.card,
          borderRadius: _radius,
          child: AnimatedContainer(
            duration: duration,
            curve: AppMotion.std,
            padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
            decoration: ShapeDecoration(
              color: active
                  ? dsh.warning.withValues(alpha: dark ? 0.14 : 0.08)
                  : dsh.warning.withValues(alpha: 0),
              shape: RoundedSuperellipseBorder(
                borderRadius: _radius,
                side: BorderSide(
                  color: active
                      ? dsh.warning.withValues(alpha: dark ? 0.55 : 0.45)
                      : dsh.warning.withValues(alpha: 0),
                  width: 1.5,
                ),
              ),
            ),
            child: Row(
              children: [
                Icon(
                  AppIcons.approval,
                  size: 20,
                  color: active ? dsh.warning : theme.colorScheme.onSurfaceVariant,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(l10n.agentsBypass, style: theme.textTheme.titleSmall),
                      const SizedBox(height: 2),
                      Text(
                        bypass == AgentBypass.mode ? l10n.agentsBypassHintMode : l10n.agentsBypassHintRestart,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(color: dsh.textTertiary),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                if (busy)
                  SizedBox.square(
                    dimension: 20,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      strokeCap: StrokeCap.round,
                      color: dsh.warning,
                    ),
                  )
                else
                  SwitchTheme(
                    data: SwitchTheme.of(context).copyWith(materialTapTargetSize: MaterialTapTargetSize.shrinkWrap),
                    child: Switch(
                      value: active,
                      onChanged: enabled ? (v) => unawaited(onToggle(v)) : null,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ExtraOptionSection extends StatelessWidget {
  const _ExtraOptionSection({
    required this.option,
    required this.busyKey,
    required this.enabled,
    required this.onToggle,
    required this.onPick,
  });

  final AgentConfigOption option;
  final String? busyKey;
  final bool enabled;
  final ValueChanged<bool> onToggle;
  final ValueChanged<String> onPick;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dsh = DshColors.of(context);
    if (option.isBoolean) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(SheetTitleBar.inset, 16, SheetTitleBar.inset, 0),
        child: GlassSurface(
          tier: GlassTier.card,
          borderRadius: const BorderRadius.all(Radius.circular(AppShape.lg)),
          child: SwitchListTile(
            title: Text(option.name, style: theme.textTheme.titleSmall),
            subtitle: option.description == null
                ? null
                : Text(
                    option.description!,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(color: dsh.textTertiary),
                  ),
            value: option.boolValue,
            onChanged: enabled ? onToggle : null,
          ),
        ),
      );
    }
    if (option.choices.length < 2) return const SizedBox.shrink();
    final selected = option.choices.any((c) => c.value == option.currentValue)
        ? option.currentValue!
        : option.choices.first.value;
    final activeChoice = option.choices.firstWhere((c) => c.value == selected, orElse: () => option.choices.first);
    if (option.choices.length <= 4) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          SheetSectionLabel(option.name),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: SheetTitleBar.inset),
            child: SegmentedPill<String>(
              height: 40,
              segments: [for (final c in option.choices) PillSegment(c.value, c.name)],
              selected: selected,
              onChanged: enabled ? onPick : null,
            ),
          ),
          if (activeChoice.description != null && activeChoice.description!.trim().isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(SheetTitleBar.inset + 4, 8, SheetTitleBar.inset + 4, 0),
              child: Text(
                activeChoice.description!.trim(),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(color: dsh.textTertiary),
              ),
            ),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        SheetSectionLabel(option.name),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: SheetTitleBar.inset),
          child: _AgentChoiceGrid(
            choices: option.choices,
            selectedValue: selected,
            busyPrefix: 'cfg:${option.id}:',
            busyKey: busyKey,
            enabled: enabled,
            onPick: (c) => onPick(c.value),
          ),
        ),
      ],
    );
  }
}

/// 2-column equal-height glass card grid matching local `_ModelGrid`, falling back to
/// 1 column if names exceed 2 lines in half-width.
class _AgentChoiceGrid extends StatelessWidget {
  const _AgentChoiceGrid({
    required this.choices,
    required this.selectedValue,
    required this.busyPrefix,
    required this.busyKey,
    required this.enabled,
    this.warningValue,
    required this.onPick,
  });

  final List<AgentConfigChoice> choices;
  final String? selectedValue;
  final String busyPrefix;
  final String? busyKey;
  final bool enabled;
  final String? warningValue;
  final ValueChanged<AgentConfigChoice> onPick;

  static const gap = 10.0;

  bool _fitsTwoColumns(BuildContext context, double width) {
    final half = (width - gap) / 2;
    final nameWidth = half - _AgentChoiceCard.padding * 2 - _CheckMark.size - 8;
    if (nameWidth <= 0) return false;
    final style = _AgentChoiceCard.nameStyle(Theme.of(context));
    final scaler = MediaQuery.textScalerOf(context);
    final direction = Directionality.of(context);
    for (final c in choices) {
      final painter = TextPainter(
        text: TextSpan(text: c.name, style: style),
        maxLines: 2,
        textDirection: direction,
        textScaler: scaler,
      )..layout(maxWidth: nameWidth);
      final overflows = painter.didExceedMaxLines;
      painter.dispose();
      if (overflows) return false;
    }
    return true;
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final twoCol = choices.length > 1 && _fitsTwoColumns(context, constraints.maxWidth);
        Widget card(AgentConfigChoice c) => _AgentChoiceCard(
          key: ValueKey('agent-choice:${c.value}'),
          choice: c,
          selected: c.value == selectedValue,
          busy: busyKey == '$busyPrefix${c.value}',
          warning: warningValue != null && c.value == warningValue,
          onTap: enabled ? () => onPick(c) : null,
        );
        if (!twoCol) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var i = 0; i < choices.length; i++) ...[
                if (i > 0) const SizedBox(height: gap),
                card(choices[i]),
              ],
            ],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var i = 0; i < choices.length; i += 2) ...[
              if (i > 0) const SizedBox(height: gap),
              if (i + 1 < choices.length)
                IntrinsicHeight(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(child: card(choices[i])),
                      const SizedBox(width: gap),
                      Expanded(child: card(choices[i + 1])),
                    ],
                  ),
                )
              else
                card(choices[i]),
            ],
          ],
        );
      },
    );
  }
}

/// Glass model/option card matching local `_ModelCard` pixel-for-pixel.
class _AgentChoiceCard extends StatelessWidget {
  const _AgentChoiceCard({
    super.key,
    required this.choice,
    required this.selected,
    required this.busy,
    this.warning = false,
    required this.onTap,
  });

  final AgentConfigChoice choice;
  final bool selected;
  final bool busy;
  final bool warning;
  final VoidCallback? onTap;

  static const radius = BorderRadius.all(Radius.circular(AppShape.lg));
  static const padding = 16.0;
  static const border = 1.5;

  static TextStyle? nameStyle(ThemeData theme) => theme.textTheme.titleSmall?.copyWith(height: 1.35);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final dsh = DshColors.of(context);
    final dark = theme.brightness == Brightness.dark;
    final accent = warning ? dsh.warning : colors.primary;
    final description = choice.description?.trim();
    final duration = AppMotion.of(context, AppMotion.quick);
    return Semantics(
      button: true,
      enabled: onTap != null,
      selected: selected,
      inMutuallyExclusiveGroup: true,
      label: description == null || description.isEmpty
          ? choice.name
          : context.l10n.viewDescribedValue(choice.name, description),
      onTap: onTap,
      excludeSemantics: true,
      child: Pressable(
        onTap: onTap,
        child: GlassSurface(
          tier: GlassTier.card,
          borderRadius: radius,
          child: AnimatedContainer(
            duration: duration,
            curve: AppMotion.std,
            padding: const EdgeInsets.all(padding),
            decoration: ShapeDecoration(
              color: selected
                  ? accent.withValues(alpha: dark ? 0.14 : 0.07)
                  : accent.withValues(alpha: 0),
              shape: RoundedSuperellipseBorder(
                borderRadius: radius,
                side: BorderSide(
                  color: selected
                      ? accent.withValues(alpha: dark ? 0.7 : 0.55)
                      : accent.withValues(alpha: 0),
                  width: border,
                ),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(choice.name, maxLines: 2, overflow: TextOverflow.ellipsis, style: nameStyle(theme)),
                    ),
                    const SizedBox(width: 8),
                    if (busy)
                      SizedBox.square(
                        dimension: _CheckMark.size,
                        child: Padding(
                          padding: const EdgeInsets.all(2),
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            strokeCap: StrokeCap.round,
                            color: accent,
                          ),
                        ),
                      )
                    else
                      _CheckMark(selected: selected, accent: accent),
                  ],
                ),
                if (description != null && description.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    description,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(color: dsh.textTertiary),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _CheckMark extends StatelessWidget {
  const _CheckMark({required this.selected, this.accent});

  final bool selected;
  final Color? accent;

  static const size = 20.0;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final fill = accent ?? colors.primary;
    final ring = theme.brightness == Brightness.dark
        ? Colors.white.withValues(alpha: 0.22)
        : colors.onSurface.withValues(alpha: 0.18);
    return SizedBox.square(
      dimension: size,
      child: Stack(
        fit: StackFit.expand,
        children: [
          DecoratedBox(
            decoration: ShapeDecoration(
              shape: CircleBorder(side: BorderSide(color: ring, width: 1.5)),
            ),
          ),
          AnimatedScale(
            scale: selected ? 1 : 0.5,
            duration: AppMotion.of(context, AppMotion.quick),
            curve: AppMotion.std,
            child: AnimatedOpacity(
              opacity: selected ? 1 : 0,
              duration: AppMotion.of(context, AppMotion.quick),
              child: DecoratedBox(
                decoration: ShapeDecoration(color: fill, shape: const CircleBorder()),
                child: Icon(AppIcons.selected, size: 14, color: colors.onPrimary),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SheetLoading extends StatelessWidget {
  const _SheetLoading();

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 120,
    child: Center(
      child: SizedBox.square(
        dimension: 20,
        child: CircularProgressIndicator(
          strokeWidth: 2,
          strokeCap: StrokeCap.round,
          color: DshColors.of(context).textTertiary,
        ),
      ),
    ),
  );
}
