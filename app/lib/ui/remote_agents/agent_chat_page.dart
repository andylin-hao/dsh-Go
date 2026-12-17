import 'dart:async';
import 'dart:io';

import 'package:dsh_link/dsh_link.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:share_plus/share_plus.dart';

import '../../l10n/l10n.dart';
import '../../speech/call/agent_call.dart';
import '../../speech/read_aloud.dart';
import '../../speech/voice_cloud.dart';
import '../../state/account_state.dart';
import '../../state/android_features.dart';
import '../../state/attachments.dart';
import '../../state/connection_state.dart';
import '../../state/remote_agents_state.dart';
import '../../state/streaming_asr_state.dart';
import '../../state/streaming_pcm_state.dart';
import '../../state/voice_model_state.dart';
import '../../state/voice_settings.dart';
import '../../state/voice_state.dart';
import '../../usage/usage_stats.dart';
import '../../voice/live_words.dart';
import '../../voice/live_words_model.dart';
import '../../voice/streaming_pcm.dart';
import '../chat/composer.dart';
import '../chat/render/diff_view.dart';
import '../chat/render/markdown_body.dart';
import '../chat/voice/voice_controller.dart';
import '../chat/widgets/attachments.dart';
import '../chat/widgets/image_actions.dart';
import '../chat/widgets/message_actions.dart';
import '../chat/widgets/user_bubble.dart';
import '../common/brief_notice.dart';
import '../common/risk_notice.dart';
import '../phone/phone_widgets.dart';
import '../speech/speech_ui.dart';
import '../speech/voice_call_page.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';
import '../workspace/text_prompt.dart';
import 'agent_config_sheet.dart';
import 'agent_env_sheet.dart';
import 'agents_page.dart' show agentStatusText;

/// Max attachments per prompt sent over dsh-go-link (matches `MAX_FILES_PER_PROMPT` in daemon).
const _maxAgentAttachments = 8;

/// Max size of one uploaded image or legacy inline attachment (8 MB).
const _maxAgentFileBytes = 8 * 1024 * 1024;

/// Max combined size of inline attachments on older daemons without `agents.uploadChunks.v1` (10 MB).
const _maxAgentTotalBytes = 10 * 1024 * 1024;

/// Max size of one non-image file when `agents.uploadChunks.v1` is available (25 MB).
const _maxAgentChunkedFileBytes = 25 * 1024 * 1024;

/// Max combined size of all chunked attachments in one prompt (30 MB).
const _maxAgentChunkedTotalBytes = 30 * 1024 * 1024;

/// One agent session on a computer: what it says and does, its questions, and a composer.
class AgentChatPage extends ConsumerStatefulWidget {
  const AgentChatPage({super.key, required this.computer, required this.session});

  final String computer;
  final String session;

  static Route<void> route({required String computer, required String session}) => MaterialPageRoute<void>(
    builder: (_) => AgentChatPage(computer: computer, session: session),
  );

  @override
  ConsumerState<AgentChatPage> createState() => _AgentChatPageState();
}

class _AgentChatPageState extends ConsumerState<AgentChatPage> {
  final _input = TextEditingController();
  final _focus = FocusNode();
  final _scroll = ScrollController();
  final _showJump = ValueNotifier<bool>(false);
  final _hasNew = ValueNotifier<bool>(false);

  late final VoiceInputController _voice;
  late final VoiceInputActiveController _voiceFlag;
  late final ReadAloudController _readAloud;

  List<DraftAttachment> _drafts = const [];
  bool _sending = false;
  double? _uploadProgress;
  bool _pinned = true;
  bool _scrollScheduled = false;

  AgentChatKey get _key => (computer: widget.computer, session: widget.session);
  String get _readPrefix => 'agent:${widget.computer}:${widget.session}:';

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    _voice = VoiceInputController(
      input: _input,
      bridge: ref.read(voiceBridgeProvider),
      mode: () async {
        final mode = await ref.read(voiceSettingsProvider.notifier).ready();
        return mounted && ref.read(harmonyLocalVoiceProvider) ? voiceModeOnHarmonyLocal(mode) : mode;
      },
      harmony: () => ref.read(operatingSystemProvider) == 'ohos',
      cloud: (mode) => ref.read(voiceCloudProvider)(mode),
      cloudLikely: () => ref.read(voiceCloudLikelyProvider)(),
      signedIn: () => ref.read(accountProvider).signedIn,
      liveWords: (onWords) async {
        final pcm = ref.read(streamingPcmCaptureProvider);
        final asr = ref.read(streamingAsrProvider);
        try {
          final chosen = await liveWordsModel(ref);
          if (chosen == null || !mounted) return null;
          final live = LiveWords(pcm, asr, chosen.model, StreamingPcmSource.dictation, onWords, trial: chosen.trial);
          await live.start();
          return live;
        } on Object {
          return null;
        }
      },
      modelReady: () =>
          mounted &&
          ref.read(localConnectionProvider).value != null &&
          ref.read(voiceModelProvider).status == VoiceModelStatus.ready,
      client: () => mounted ? ref.read(localConnectionProvider).value?.client : null,
      inputOwner: () => mounted ? _key : null,
      onRecognized: () {
        if (mounted) ref.read(usageStatsProvider.notifier).count(UsageCount.voice);
      },
    );
    ref.listenManual(voiceModelProvider.select((s) => s.status == VoiceModelStatus.ready), (_, _) {
      if (mounted && ref.read(localConnectionProvider).value != null) {
        unawaited(_voice.refreshAfterModelChange());
      }
    });
    _voiceFlag = ref.read(voiceInputActiveProvider.notifier);
    _readAloud = ref.read(readAloudProvider.notifier);
    _voice.addListener(_reportVoice);
  }

  void _reportVoice() => _voiceFlag.set(_voice.active);

  @override
  void dispose() {
    _scroll.removeListener(_onScroll);
    _voice.removeListener(_reportVoice);
    _voice.dispose();
    final flag = _voiceFlag;
    final readAloud = _readAloud;
    final prefix = _readPrefix;
    scheduleMicrotask(() {
      flag.set(false);
      readAloud.stopWhere((id) => id.startsWith(prefix));
    });
    _showJump.dispose();
    _hasNew.dispose();
    _input.dispose();
    _focus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  AgentChatController get _chat => ref.read(agentChatProvider(_key).notifier);

  bool _atBottom([double slop = 24]) {
    if (!_scroll.hasClients) return true;
    final pos = _scroll.position;
    return pos.maxScrollExtent - pos.pixels <= slop;
  }

  void _onScroll() {
    if (!_scroll.hasClients) return;
    final atBottom = _atBottom();
    if (atBottom) {
      _pinned = true;
      if (_hasNew.value) _hasNew.value = false;
      if (_showJump.value) _showJump.value = false;
      return;
    }
    final far = !_atBottom(_showJump.value ? 24 : 160);
    if (_showJump.value != far) _showJump.value = far;
  }

  bool _onScrollNotification(ScrollNotification n) {
    if (n is UserScrollNotification && !_atBottom()) {
      _pinned = false;
    } else if (n is ScrollUpdateNotification && n.dragDetails != null && !_atBottom()) {
      _pinned = false;
    }
    return false;
  }

  void _scheduleToBottom() {
    if (!_pinned) {
      if (!_hasNew.value) _hasNew.value = true;
      return;
    }
    if (_scrollScheduled) return;
    _scrollScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollScheduled = false;
      if (!mounted || !_pinned || !_scroll.hasClients) return;
      _scroll.jumpTo(_scroll.position.maxScrollExtent);
    });
  }

  void _jumpToBottom() {
    _pinned = true;
    _hasNew.value = false;
    _showJump.value = false;
    if (!_scroll.hasClients) return;
    final pos = _scroll.position;
    final dist = pos.maxScrollExtent - pos.pixels;
    if (dist <= 0) return;
    final reduced = AppMotion.reduced(context);
    if (reduced || dist > 2000) {
      _scroll.jumpTo(pos.maxScrollExtent);
    } else {
      unawaited(_scroll.animateTo(pos.maxScrollExtent, duration: AppMotion.standard, curve: AppMotion.std));
    }
  }

  Future<void> _attach() async {
    final room = _maxAgentAttachments - _drafts.length;
    final allowFiles = ref.read(remoteAgentsProvider.notifier).hasFiles(widget.computer);
    final source = await showAttachMenu(context, files: allowFiles);
    if (!mounted || source == null) return;
    if (room <= 0) {
      showBriefNotice(context, appL10n.chatAttachmentLimit(_maxAgentAttachments));
      return;
    }
    final picker = ref.read(attachmentPickerProvider);
    final PickedAttachments picked;
    try {
      picked = switch (source) {
        AttachSource.gallery => PickedAttachments(await picker.pickImages(limit: room)),
        AttachSource.camera => PickedAttachments([?await picker.takePhoto()]),
        AttachSource.files => await picker.pickFiles(limit: room, heldBytes: totalAttachmentBytes(_drafts)),
      };
    } on PlatformException catch (e) {
      if (!mounted) return;
      showBriefNotice(
        context,
        e.code.contains('denied') || e.code.contains('permission')
            ? appL10n.chatAttachmentPermission
            : appL10n.chatOpenAttachmentFailed,
      );
      return;
    } catch (_) {
      if (!mounted) return;
      showBriefNotice(context, appL10n.chatReadFailed);
      return;
    }
    if (!mounted) return;
    _addDrafts(picked.attachments, problem: picked.problem);
  }

  void _pasteContent(KeyboardInsertedContent content) {
    final data = content.data;
    if (data == null || data.isEmpty) {
      showBriefNotice(context, appL10n.chatReadImageFailed);
      return;
    }
    final extension = switch (content.mimeType) {
      'image/jpeg' => 'jpg',
      'image/gif' => 'gif',
      'image/webp' => 'webp',
      _ => 'png',
    };
    _addDrafts([DraftAttachment.sniff('${appL10n.fileImageName}.$extension', data)]);
  }

  void _addDrafts(List<DraftAttachment> picked, {String? problem}) {
    final l10n = context.l10n;
    final agents = ref.read(remoteAgentsProvider.notifier);
    final allowFiles = agents.hasFiles(widget.computer);
    final chunked = agents.hasUploadChunks(widget.computer);
    final maxTotal = chunked ? _maxAgentChunkedTotalBytes : _maxAgentTotalBytes;
    final room = _maxAgentAttachments - _drafts.length;
    var heldBytes = totalAttachmentBytes(_drafts);
    final ok = <DraftAttachment>[];
    for (final a in picked) {
      if (!a.isImage && !allowFiles) {
        problem ??= l10n.agentsErrOther('files_unsupported');
        continue;
      }
      if (a.size == 0) {
        problem ??= appL10n.stateAttachmentEmpty(a.name);
        continue;
      }
      final maxSingle = (!a.isImage && chunked) ? _maxAgentChunkedFileBytes : _maxAgentFileBytes;
      if (a.size > maxSingle || heldBytes + a.size > maxTotal) {
        problem ??= l10n.agentsFileTooLarge;
        continue;
      }
      if (ok.length < room) {
        ok.add(a);
        heldBytes += a.size;
      } else {
        problem ??= appL10n.chatAttachmentLimit(_maxAgentAttachments);
      }
    }
    if (ok.isNotEmpty) setState(() => _drafts = [..._drafts, ...ok]);
    if (problem != null) showBriefNotice(context, problem);
  }

  void _removeDraft(DraftAttachment a) {
    setState(
      () => _drafts = [
        for (final d in _drafts)
          if (d.id != a.id) d,
      ],
    );
  }

  Future<void> _send() async {
    if (_sending) return;
    final text = _input.text.trim();
    if (text.isEmpty && _drafts.isEmpty) return;
    final drafts = _drafts;
    _readAloud.stop();
    setState(() {
      _sending = true;
      _uploadProgress = drafts.isNotEmpty ? 0.0 : null;
    });
    try {
      final imageDrafts = <DraftAttachment>[];
      final fileDrafts = <DraftAttachment>[];
      for (final d in drafts) {
        if (d.isImage) {
          imageDrafts.add(d);
        } else {
          fileDrafts.add(d);
        }
      }
      final ok = await _chat.send(
        text,
        imageDrafts: imageDrafts,
        fileDrafts: fileDrafts,
        onUploadProgress: drafts.isEmpty
            ? null
            : (sent, total) {
                if (!mounted || total <= 0) return;
                final next = (sent / total).clamp(0.0, 1.0);
                if (_uploadProgress == null || (next - _uploadProgress!).abs() >= 0.02 || next >= 1.0) {
                  setState(() => _uploadProgress = next);
                }
              },
      );
      if (ok && mounted) {
        _input.clear();
        setState(() => _drafts = const []);
        _pinned = true;
        _scheduleToBottom();
      }
    } finally {
      if (mounted) {
        setState(() {
          _sending = false;
          _uploadProgress = null;
        });
      }
    }
  }

  Future<void> _toggleBypass(AgentSessionInfo info) async {
    if (!info.bypass && !await confirmRisk(context, RiskNotices.agentBypass(info.agentName))) return;
    await _chat.setBypass(!info.bypass);
  }

  Future<void> _rename(AgentSessionInfo info) async {
    final l10n = context.l10n;
    final next = await showTextPrompt(
      context,
      title: l10n.commonRename,
      initial: info.title ?? '',
      maxLength: 200,
    );
    if (next == null || next == (info.title ?? '')) return;
    await _chat.rename(next);
  }

  Future<void> _startCall(AgentSessionInfo info) async {
    await _voice.cancel();
    _readAloud.stop();
    if (!mounted) return;
    final container = ProviderScope.containerOf(context, listen: false);
    final title = (info.title?.trim().isNotEmpty ?? false) ? info.title!.trim() : info.agentName;
    await openVoiceCall(context, title: title, conversation: AgentCallConversation(container, _key));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final state = ref.watch(agentChatProvider(_key));
    final computer = ref.watch(remoteAgentsProvider.select((m) => m[widget.computer]));
    final info = state.info;
    // Follow new items and streaming updates only while pinned to the bottom.
    ref.listen(agentChatProvider(_key).select((s) => s.items), (_, _) => _scheduleToBottom());
    ref.listen(agentChatProvider(_key).select((s) => s.error), (_, error) {
      if (error == null || !context.mounted) return;
      showBriefNotice(context, switch (error) {
        'busy' => l10n.agentsBusy,
        'closed' => l10n.agentsOffline,
        'bypass_unsupported' => l10n.agentsErrBypass,
        'bad_env' => l10n.agentsEnvBadName,
        'file_too_large' => l10n.agentsFileTooLarge,
        _ => l10n.agentsSendFailed(error),
      });
    });
    final agent = info?.agentName ?? '';
    final kind = computer?.agents.where((a) => a.id == info?.agent).firstOrNull;
    final agents = ref.read(remoteAgentsProvider.notifier);
    final v2 = agents.hasV2(widget.computer);
    final canConfig = agents.hasConfig(widget.computer);
    final showConfig =
        info != null &&
        info.status != 'closed' &&
        (canConfig || info.modes.length > 1 || (v2 && kind?.bypass != null));
    final modelLabel = canConfig
        ? (info?.currentModelName ?? l10n.viewModelSelect)
        : (info?.effectiveModes.where((m) => m.value == info.currentModeId).firstOrNull?.name ?? l10n.agentsMode);
    final effortLabelText = canConfig && info?.currentEffort != null
        ? agentEffortLabel(context, info!.currentEffort!, info.currentEffortName)
        : null;
    final wideBar = MediaQuery.sizeOf(context).width >= 440;
    final dsh = DshColors.of(context);
    void openConfig() => unawaited(showAgentConfigSheet(context, chatKey: _key));
    return Scaffold(
      backgroundColor: theme.colorScheme.surface,
      appBar: AppBar(
        centerTitle: false,
        leadingWidth: 44,
        titleSpacing: 0,
        title: InkWell(
          onTap: info != null && state.attached ? () => unawaited(_rename(info)) : null,
          borderRadius: AppShape.radiusSm,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  info?.title ?? agent,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleSmall?.copyWith(fontSize: 15, height: 1.3),
                ),
                if (info != null)
                  Text(
                    '$agent · ${computer?.name ?? ''} · ${info.folder} · ${agentStatusText(l10n, info)}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelSmall?.copyWith(
                      fontSize: 11,
                      height: 1.25,
                      color: dsh.textTertiary,
                    ),
                  ),
              ],
            ),
          ),
        ),
        actions: [
          if (showConfig)
            AgentModelChip(
              label: modelLabel,
              effort: wideBar ? effortLabelText : null,
              loading: state.refreshingConfig,
              maxWidth: wideBar ? 152 : 104,
              onTap: openConfig,
            ),
          if (info != null && state.attached)
            IconButton(
              key: const ValueKey('agent-voice-call'),
              tooltip: l10n.speechCallTile,
              icon: const Icon(AppIcons.call, size: 21),
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints.tightFor(width: 38, height: 40),
              onPressed: () => unawaited(_startCall(info)),
            ),
          PopupMenuButton<String>(
            icon: const Icon(AppIcons.more, size: 21),
            padding: EdgeInsets.zero,
            style: IconButton.styleFrom(
              minimumSize: const Size(38, 40),
              fixedSize: const Size(38, 40),
              padding: EdgeInsets.zero,
            ),
            onSelected: (v) async {
              switch (v) {
                case 'config' when info != null:
                  await showAgentConfigSheet(context, chatKey: _key);
                case 'rename' when info != null:
                  await _rename(info);
                case 'bypass' when info != null:
                  await _toggleBypass(info);
                case 'env' when info != null:
                  await showAgentEnvSheet(context, computer: widget.computer, agent: info.agent, agentName: agent);
                case 'end':
                  if (await _chat.close() && context.mounted) Navigator.of(context).pop();
              }
            },
            itemBuilder: (_) {
              final dsh = DshColors.of(context);
              final onSurface = theme.colorScheme.onSurfaceVariant;
              return [
                if (showConfig)
                  PopupMenuItem(
                    value: 'config',
                    child: _MenuRow(icon: AppIcons.plan, iconColor: onSurface, label: l10n.agentsConfigTitle),
                  ),
                if (info != null && state.attached)
                  PopupMenuItem(
                    value: 'rename',
                    child: _MenuRow(icon: AppIcons.rename, iconColor: onSurface, label: l10n.commonRename),
                  ),
                if (v2 && info != null && kind?.bypass != null)
                  PopupMenuItem(
                    value: 'bypass',
                    child: _MenuRow(
                      icon: AppIcons.approval,
                      iconColor: info.bypass ? dsh.warning : onSurface,
                      label: l10n.agentsBypass,
                      trailing: info.bypass ? Icon(AppIcons.selected, size: 18, color: dsh.warning) : null,
                    ),
                  ),
                if (v2 && info != null)
                  PopupMenuItem(
                    value: 'env',
                    child: _MenuRow(icon: AppIcons.terminal, iconColor: onSurface, label: l10n.agentsEnv),
                  ),
                PopupMenuItem(
                  value: 'end',
                  child: _MenuRow(
                    icon: AppIcons.close,
                    iconColor: dsh.danger,
                    label: l10n.agentsEndSession,
                    labelColor: dsh.danger,
                  ),
                ),
              ];
            },
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            if (!state.attached && !state.loading) PhoneNote(tone: NoteTone.warn, text: l10n.agentsOffline),
            if (info != null && info.bypass)
              _BypassBanner(
                text: l10n.agentsBypassOnNote(agent),
                onTurnOff: state.attached ? () => unawaited(_toggleBypass(info)) : null,
              ),
            Expanded(
              child: state.loading && state.items.isEmpty
                  ? const Center(child: CircularProgressIndicator())
                  : Stack(
                      children: [
                        NotificationListener<ScrollNotification>(
                          onNotification: _onScrollNotification,
                          child: ListView.builder(
                            controller: _scroll,
                            padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                            itemCount: state.items.length,
                            itemBuilder: (context, i) {
                              final item = state.items[i];
                              return Padding(
                                key: ValueKey(item.key),
                                padding: const EdgeInsets.only(bottom: 12),
                                child: _AgentItemView(
                                  item: item,
                                  agent: agent,
                                  readKey: '$_readPrefix${item.key}',
                                  attached: state.attached,
                                  sentImages: item is AgentUserItem ? state.sentImages[item.seq] : null,
                                  onAnswer: _chat.answer,
                                  onDownloadFile: _chat.downloadFile,
                                ),
                              );
                            },
                          ),
                        ),
                        Positioned(
                          right: 16,
                          bottom: 12,
                          child: _AgentJumpToBottom(
                            visible: _showJump,
                            hasNew: _hasNew,
                            onTap: _jumpToBottom,
                          ),
                        ),
                      ],
                    ),
            ),
            if (_sending && _uploadProgress != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
                child: Row(
                  children: [
                    Expanded(
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(2),
                        child: LinearProgressIndicator(
                          value: _uploadProgress! > 0 ? _uploadProgress : null,
                          minHeight: 3,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      '${(_uploadProgress! * 100).round()}%',
                      style: theme.textTheme.labelSmall?.copyWith(color: dsh.textTertiary),
                    ),
                  ],
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
              child: Composer(
                controller: _input,
                focusNode: _focus,
                connected: state.attached,
                running: state.busy,
                busy: _sending,
                placeholder: l10n.agentsComposerHint(agent),
                onSend: () => unawaited(_send()),
                onStop: () => unawaited(_chat.cancel()),
                voice: _voice,
                hasAttachments: _drafts.isNotEmpty,
                onContentInserted: state.attached ? _pasteContent : null,
                leading: AttachButton(onPressed: state.attached && !_sending ? _attach : null),
                keyboardInset: MediaQuery.viewInsetsOf(context).bottom,
                footer: showConfig
                    ? AgentComposerModelPill(
                        label: modelLabel,
                        effort: effortLabelText,
                        loading: state.refreshingConfig,
                        onTap: openConfig,
                      )
                    : null,
                tray: _drafts.isEmpty ? null : ComposerTray(items: _drafts, onRemove: _removeDraft),
                maxLines: Composer.linesFor(context),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _AgentJumpToBottom extends StatelessWidget {
  const _AgentJumpToBottom({required this.visible, required this.hasNew, required this.onTap});

  final ValueListenable<bool> visible;
  final ValueListenable<bool> hasNew;
  final VoidCallback onTap;

  static const _size = 44.0;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = Theme.of(context).colorScheme;
    final quick = AppMotion.of(context, AppMotion.quick);
    final fluid = AppMotion.fluid(context);

    final circle = Tooltip(
      message: l10n.agentsScrollToBottom,
      child: SizedBox.square(
        key: const ValueKey('agent-jump-to-bottom'),
        dimension: _size,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            Positioned.fill(
              child: GlassSurface(
                tier: GlassTier.chrome,
                blur: false,
                circle: true,
                onTap: onTap,
                child: Center(child: Icon(AppIcons.scrollToBottom, size: 22, color: colors.onSurface)),
              ),
            ),
            Positioned(
              top: 2,
              right: 2,
              child: ValueListenableBuilder<bool>(
                valueListenable: hasNew,
                builder: (context, fresh, _) => AnimatedScale(
                  scale: fresh ? 1 : 0,
                  duration: fluid && fresh ? AppMotion.popCurve.duration : quick,
                  curve: fluid && fresh ? AppMotion.popCurve : AppMotion.std,
                  child: Container(
                    width: 9,
                    height: 9,
                    decoration: BoxDecoration(
                      color: colors.primary,
                      shape: BoxShape.circle,
                      border: Border.all(color: colors.surface, width: 1.5),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );

    return ValueListenableBuilder<bool>(
      valueListenable: visible,
      builder: (context, show, child) => IgnorePointer(
        ignoring: !show,
        child: AnimatedSlide(
          offset: show ? Offset.zero : const Offset(0, 0.35),
          duration: quick,
          curve: AppMotion.std,
          child: AnimatedOpacity(
            opacity: show ? 1 : 0,
            duration: quick,
            child: child,
          ),
        ),
      ),
      child: circle,
    );
  }
}

class _MenuRow extends StatelessWidget {
  const _MenuRow({required this.icon, required this.iconColor, required this.label, this.labelColor, this.trailing});

  final IconData icon;
  final Color iconColor;
  final String label;
  final Color? labelColor;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Icon(icon, size: 18, color: iconColor),
      const SizedBox(width: 12),
      Expanded(
        child: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: labelColor == null ? null : TextStyle(color: labelColor),
        ),
      ),
      if (trailing case final trailing?) ...[const SizedBox(width: 8), trailing],
    ],
  );
}

class _BypassBanner extends StatelessWidget {
  const _BypassBanner({required this.text, this.onTurnOff});

  final String text;
  final VoidCallback? onTurnOff;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
      child: DecoratedBox(
        decoration: ShapeDecoration(
          color: colors.warningContainer,
          shape: const RoundedSuperellipseBorder(borderRadius: AppShape.radiusMd),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 4, 6, 4),
          child: Row(
            children: [
              Icon(AppIcons.warning, size: 16, color: colors.onWarningContainer),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  text,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelMedium?.copyWith(color: colors.onWarningContainer),
                ),
              ),
              if (onTurnOff != null)
                TextButton(
                  onPressed: onTurnOff,
                  style: TextButton.styleFrom(
                    foregroundColor: colors.onWarningContainer,
                    visualDensity: VisualDensity.compact,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    minimumSize: const Size(0, 30),
                  ),
                  child: Text(l10n.commonClose),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

typedef AgentFileDownloader =
    Future<File?> Function(AgentFileItem item, {void Function(int received, int total)? onProgress});

class _AgentItemView extends StatelessWidget {
  const _AgentItemView({
    required this.item,
    required this.agent,
    required this.readKey,
    required this.attached,
    this.sentImages,
    required this.onAnswer,
    required this.onDownloadFile,
  });

  final AgentItem item;
  final String agent;
  final String readKey;
  final bool attached;
  final List<DraftAttachment>? sentImages;
  final Future<bool> Function(String requestId, String? optionId) onAnswer;
  final AgentFileDownloader onDownloadFile;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    return switch (item) {
      AgentUserItem(:final text, :final images, :final files) => Align(
        alignment: Alignment.centerRight,
        child: UserBubble(
          text: text,
          attachments: images == 0 && files.isEmpty && (sentImages?.isEmpty ?? true)
              ? null
              : _UserAttachmentViews(images: images, files: files, sentImages: sentImages),
        ),
      ),
      AgentTextItem(:final text, :final thought, :final streaming) when thought => _Thought(
        text: text,
        streaming: streaming,
      ),
      AgentTextItem(:final text, :final streaming) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          MarkdownBody(text: text, streaming: streaming),
          if (!streaming && text.trim().isNotEmpty)
            Consumer(
              builder: (context, ref, _) => ReplyActionRow(
                text: () => text,
                onReadAloud: () => readAloudReply(context, readKey, text),
                reading: ref.watch(readAloudProvider.select((s) => s.phaseOf(readKey))),
              ),
            ),
        ],
      ),
      AgentToolItem() => _Tool(item as AgentToolItem),
      AgentPlanItem(:final entries) => _Card(
        title: l10n.agentsPlan,
        icon: AppIcons.plan,
        children: [
          for (final e in entries)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    e.status == 'completed' ? AppIcons.checkboxOn : AppIcons.checkboxOff,
                    size: 16,
                    color: e.status == 'in_progress' ? theme.colorScheme.primary : colors.textTertiary,
                  ),
                  const SizedBox(width: 8),
                  Expanded(child: Text(e.content, style: theme.textTheme.bodyMedium)),
                ],
              ),
            ),
        ],
      ),
      AgentPermissionItem(:final requestId, :final title, :final options, :final done, :final answered) => _Card(
        title: l10n.agentsPermissionTitle(title),
        icon: AppIcons.warning,
        accent: !done,
        children: [
          if (done)
            Text(
              answered == null
                  ? l10n.agentsPermissionCancelled
                  : l10n.agentsPermissionChosen(
                      options.where((o) => o.optionId == answered).firstOrNull?.name ?? answered,
                    ),
              style: theme.textTheme.bodySmall,
            )
          else
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final o in options)
                  o.allows
                      ? FilledButton.tonal(
                          onPressed: () => unawaited(onAnswer(requestId, o.optionId)),
                          child: Text(o.name),
                        )
                      : OutlinedButton(
                          onPressed: () => unawaited(onAnswer(requestId, o.optionId)),
                          child: Text(o.name),
                        ),
              ],
            ),
        ],
      ),
      AgentNoticeItem(:final kind, :final code, :final message) => PhoneNote(
        tone: kind == 'error' ? NoteTone.warn : NoteTone.info,
        margin: EdgeInsets.zero,
        text: switch ((kind, code)) {
          ('stopped', 'cancelled') => l10n.agentsStopped,
          ('stopped', 'max_tokens' || 'max_turn_requests') => l10n.agentsStoppedLength,
          ('stopped', 'refusal') => l10n.agentsStoppedRefusal,
          ('stopped', _) => l10n.agentsStoppedOther(code),
          ('error', 'auth_required') => l10n.agentsErrAuth(agent),
          ('error', 'agent_unavailable') => l10n.agentsErrUnavailable,
          ('error', 'agent_exited' || 'agent_gone') =>
            message.isEmpty ? l10n.agentsErrExited : '${l10n.agentsErrExited}\n$message',
          ('notice', 'context_lost') => l10n.agentsContextLost,
          ('notice', 'resumed') => l10n.agentsResumed,
          ('error', 'resume_unsupported') => l10n.agentsErrResume,
          ('error', 'mode_failed') => l10n.agentsErrMode(message),
          _ => l10n.agentsErrOther(message.isEmpty ? code : message),
        },
      ),
      AgentFileItem() => AgentFileView(
        item: item as AgentFileItem,
        attached: attached,
        onDownload: onDownloadFile,
      ),
    };
  }
}

/// Inline preview card (for images) or shareable file tile (for other files) sent by a remote agent.
@visibleForTesting
class AgentFileView extends StatefulWidget {
  const AgentFileView({
    super.key,
    required this.item,
    required this.onDownload,
    this.attached = true,
  });

  final AgentFileItem item;
  final bool attached;
  final AgentFileDownloader onDownload;

  @override
  State<AgentFileView> createState() => _AgentFileViewState();
}

class _AgentFileViewState extends State<AgentFileView> {
  static const _autoImageBytes = 8 * 1024 * 1024;

  File? _file;
  bool _loading = false;
  bool _failed = false;
  double? _progress;
  int _gen = 0;

  bool get _shouldAutoDownload => widget.item.isImage && widget.item.size <= _autoImageBytes;

  @override
  void initState() {
    super.initState();
    if (_shouldAutoDownload) {
      // Set initial state directly without calling setState() inside initState().
      _loading = true;
      unawaited(_runDownload());
    }
  }

  @override
  void didUpdateWidget(covariant AgentFileView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.item.fileId != oldWidget.item.fileId) {
      _gen++;
      _file = null;
      _failed = false;
      _progress = null;
      _loading = _shouldAutoDownload;
      if (_loading) unawaited(_runDownload());
      return;
    }
    if (widget.attached && !oldWidget.attached && _file == null && _failed && !_loading && _shouldAutoDownload) {
      unawaited(_ensureDownloaded());
    }
  }

  Future<File?> _ensureDownloaded() async {
    if (_file != null && await _file!.exists()) return _file;
    if (_loading) return null;
    if (!mounted) return null;
    setState(() {
      _loading = true;
      _failed = false;
      _progress = null;
    });
    return _runDownload();
  }

  Future<File?> _runDownload() async {
    final gen = ++_gen;
    File? file;
    try {
      file = await widget.onDownload(
        widget.item,
        onProgress: (received, total) {
          if (!mounted || gen != _gen || !_loading) return;
          final next = total > 0 ? (received / total).clamp(0.0, 1.0) : null;
          if (next != null && (_progress == null || (next - _progress!).abs() >= 0.02 || next >= 1.0)) {
            setState(() => _progress = next);
          }
        },
      );
    } catch (_) {
      file = null;
    }
    if (!mounted || gen != _gen) return file;
    setState(() {
      _file = file;
      _loading = false;
      _failed = file == null;
      _progress = null;
    });
    return file;
  }

  String _loadingLabel(L10n l10n) {
    final p = _progress;
    if (p == null || p <= 0) return l10n.agentsFileLoading;
    return '${l10n.agentsFileLoading} ${(p * 100).round()}%';
  }

  Future<void> _shareFile() async {
    final file = await _ensureDownloaded();
    if (!mounted) return;
    if (file == null) {
      showBriefNotice(context, context.l10n.agentsFileLoadFailed);
      return;
    }
    await SharePlus.instance.share(
      ShareParams(files: [XFile(file.path, mimeType: widget.item.mimeType, name: widget.item.name)]),
    );
  }

  static String _formatBytes(int bytes) {
    if (bytes <= 0) return '';
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    final item = widget.item;

    if (item.isImage) {
      final file = _file;
      final heroTag = 'agent-file-${item.fileId}';
      return Align(
        alignment: Alignment.centerLeft,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (file != null)
              GestureDetector(
                onTap: () => unawaited(
                  openImageViewer(context, FileImage(file), heroTag: heroTag, name: item.name),
                ),
                onLongPress: () => unawaited(
                  showImageActions(
                    context,
                    image: FileImage(file),
                    name: item.name,
                    load: () => file.readAsBytes(),
                  ),
                ),
                child: Hero(
                  tag: heroTag,
                  child: ClipRRect(
                    borderRadius: AppShape.radiusMd,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 260, maxHeight: 320),
                      child: Image.file(
                        file,
                        fit: BoxFit.cover,
                        errorBuilder: (_, _, _) => _buildFileTile(context, theme, colors),
                      ),
                    ),
                  ),
                ),
              )
            else
              InkWell(
                onTap: _loading ? null : () => unawaited(_ensureDownloaded()),
                borderRadius: AppShape.radiusMd,
                child: Container(
                  width: 220,
                  height: 120,
                  decoration: ShapeDecoration(
                    color: colors.codeWellBg,
                    shape: RoundedSuperellipseBorder(
                      borderRadius: AppShape.radiusMd,
                      side: BorderSide(color: colors.codeWellBorder),
                    ),
                  ),
                  alignment: Alignment.center,
                  padding: const EdgeInsets.all(12),
                  child: _loading
                      ? Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            SizedBox(
                              width: 20,
                              height: 20,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                value: _progress != null && _progress! > 0 ? _progress : null,
                              ),
                            ),
                            const SizedBox(height: 8),
                            Text(_loadingLabel(l10n), style: theme.textTheme.labelSmall),
                          ],
                        )
                      : Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(AppIcons.gallery, size: 24, color: colors.textTertiary),
                            const SizedBox(height: 6),
                            Text(
                              _failed ? l10n.agentsFileLoadFailed : '${item.name} (${_formatBytes(item.size)})',
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              textAlign: TextAlign.center,
                              style: theme.textTheme.labelSmall,
                            ),
                            if (!_failed) ...[
                              const SizedBox(height: 2),
                              Text(
                                l10n.agentsFileTapToLoad,
                                style: theme.textTheme.labelSmall?.copyWith(color: theme.colorScheme.primary),
                              ),
                            ],
                          ],
                        ),
                ),
              ),
            if (item.caption.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(item.caption, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
            ],
          ],
        ),
      );
    }

    return Align(
      alignment: Alignment.centerLeft,
      child: _buildFileTile(context, theme, colors),
    );
  }

  Widget _buildFileTile(BuildContext context, ThemeData theme, DshColors colors) {
    final l10n = context.l10n;
    final item = widget.item;
    final sizeText = _formatBytes(item.size);
    final subtitleParts = [
      if (sizeText.isNotEmpty) sizeText,
      if (_loading)
        _loadingLabel(l10n)
      else if (_failed)
        l10n.agentsFileLoadFailed
      else
        l10n.agentsFileShare,
    ];
    return InkWell(
      onTap: _loading ? null : () => unawaited(_shareFile()),
      borderRadius: AppShape.radiusMd,
      child: Container(
        constraints: const BoxConstraints(maxWidth: 320),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: ShapeDecoration(
          color: colors.codeWellBg,
          shape: RoundedSuperellipseBorder(
            borderRadius: AppShape.radiusMd,
            side: BorderSide(color: colors.codeWellBorder),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(item.isImage ? AppIcons.gallery : AppIcons.file, size: 22, color: theme.colorScheme.primary),
                const SizedBox(width: 10),
                Flexible(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        item.name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w500),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        subtitleParts.join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                if (_loading)
                  const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                else
                  Icon(AppIcons.share, size: 18, color: colors.textTertiary),
              ],
            ),
            if (item.caption.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(item.caption, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
            ],
          ],
        ),
      ),
    );
  }
}

class _UserAttachmentViews extends StatelessWidget {
  const _UserAttachmentViews({required this.images, required this.files, this.sentImages});

  final int images;
  final List<String> files;
  final List<DraftAttachment>? sentImages;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    final previews = sentImages ?? const <DraftAttachment>[];
    final children = <Widget>[
      if (previews.isNotEmpty) SentAttachments.pending(previews),
      if (previews.isEmpty && images > 0)
        DecoratedBox(
          decoration: ShapeDecoration(
            color: colors.codeWellBg,
            shape: RoundedSuperellipseBorder(
              borderRadius: AppShape.radiusSm,
              side: BorderSide(color: colors.codeWellBorder),
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(AppIcons.gallery, size: 15, color: colors.textTertiary),
                const SizedBox(width: 6),
                Text(l10n.agentsImagesAttached(images), style: theme.textTheme.labelMedium),
              ],
            ),
          ),
        ),
      if (files.isNotEmpty)
        Wrap(
          alignment: WrapAlignment.end,
          spacing: 4,
          runSpacing: 4,
          children: [for (final name in files) FileCard(name: name, bytes: null)],
        ),
    ];
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        for (var i = 0; i < children.length; i++) ...[
          if (i > 0) const SizedBox(height: 4),
          children[i],
        ],
      ],
    );
  }
}

class _Thought extends StatelessWidget {
  const _Thought({required this.text, required this.streaming});

  final String text;
  final bool streaming;

  @override
  Widget build(BuildContext context) {
    final colors = DshColors.of(context);
    return Theme(
      data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
      child: ExpansionTile(
        tilePadding: EdgeInsets.zero,
        dense: true,
        leading: Icon(AppIcons.askAi, size: 18, color: colors.textTertiary),
        title: Text(
          context.l10n.agentsThinking,
          style: Theme.of(context).textTheme.bodySmall?.copyWith(color: colors.textTertiary),
        ),
        children: [MarkdownBody(text: text, streaming: streaming, secondary: true)],
      ),
    );
  }
}

class _Tool extends StatelessWidget {
  const _Tool(this.tool);

  final AgentToolItem tool;

  IconData get _icon => switch (tool.kind) {
    'read' || 'search' || 'fetch' => AppIcons.search,
    'edit' || 'delete' || 'move' => AppIcons.edit,
    'execute' => AppIcons.terminal,
    'think' => AppIcons.askAi,
    _ => AppIcons.tool,
  };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    final status = switch (tool.status) {
      'completed' => Icon(AppIcons.allowed, size: 16, color: colors.success),
      'failed' => Icon(AppIcons.error, size: 16, color: colors.danger),
      _ => const SizedBox.square(dimension: 14, child: CircularProgressIndicator(strokeWidth: 2)),
    };
    final hasBody = tool.content.isNotEmpty;
    final header = Row(
      children: [
        Icon(_icon, size: 18, color: colors.textTertiary),
        const SizedBox(width: 8),
        Expanded(
          child: Text(tool.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: theme.textTheme.bodyMedium),
        ),
        const SizedBox(width: 8),
        status,
      ],
    );
    if (!hasBody) return header;
    return Theme(
      data: theme.copyWith(dividerColor: Colors.transparent),
      child: ExpansionTile(
        tilePadding: EdgeInsets.zero,
        dense: true,
        title: header,
        children: [
          for (final c in tool.content)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: switch (c) {
                AgentToolDiff(:final path, :final oldText, :final newText) => Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(path, style: theme.textTheme.bodySmall?.copyWith(fontFamily: 'JetBrainsMono')),
                    const SizedBox(height: 4),
                    _CachedDiffView(oldText: oldText ?? '', newText: newText),
                  ],
                ),
                AgentToolText(:final text) => SelectableText(
                  text.length > 4000 ? '${text.substring(0, 4000)}…' : text,
                  style: theme.textTheme.bodySmall?.copyWith(fontFamily: 'JetBrainsMono'),
                ),
                AgentToolTerminal(:final terminalId) => Text(terminalId, style: theme.textTheme.bodySmall),
              },
            ),
        ],
      ),
    );
  }
}

/// Computes the line diff only when the inputs change instead of on every rebuild.
class _CachedDiffView extends StatefulWidget {
  const _CachedDiffView({required this.oldText, required this.newText});

  final String oldText;
  final String newText;

  @override
  State<_CachedDiffView> createState() => _CachedDiffViewState();
}

class _CachedDiffViewState extends State<_CachedDiffView> {
  late List<DiffLine> _lines = computeLineDiff(widget.oldText, widget.newText);

  @override
  void didUpdateWidget(covariant _CachedDiffView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.oldText != widget.oldText || oldWidget.newText != widget.newText) {
      _lines = computeLineDiff(widget.oldText, widget.newText);
    }
  }

  @override
  Widget build(BuildContext context) => DiffView(lines: _lines, maxHeight: 320);
}

class _Card extends StatelessWidget {
  const _Card({required this.title, required this.icon, required this.children, this.accent = false});

  final String title;
  final IconData icon;
  final List<Widget> children;
  final bool accent;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    return DecoratedBox(
      decoration: ShapeDecoration(
        color: colors.codeWellBg,
        shape: RoundedSuperellipseBorder(
          borderRadius: AppShape.radiusMd,
          side: BorderSide(color: accent ? theme.colorScheme.primary : colors.codeWellBorder),
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, size: 18, color: accent ? theme.colorScheme.primary : colors.textTertiary),
                const SizedBox(width: 8),
                Expanded(child: Text(title, style: theme.textTheme.titleSmall)),
              ],
            ),
            const SizedBox(height: 8),
            ...children,
          ],
        ),
      ),
    );
  }
}
