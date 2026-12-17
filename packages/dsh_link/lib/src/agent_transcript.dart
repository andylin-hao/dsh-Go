/// The phone as the cockpit (`agents.acp.v1`): agent sessions as the daemon reports them, and a
/// reducer from a session's event log (ACP `session/update`s plus the daemon's own events) to the
/// items a chat page shows. Replaying the same events is harmless: each applies once, by `seq`.
library;

String? _s(Object? v) => v is String && v.isNotEmpty ? v : null;

int _i(Object? v) => v is num ? v.toInt() : 0;

Map<Object?, Object?> _m(Object? v) => v is Map ? v.cast<Object?, Object?>() : const {};

List<Object?> _l(Object? v) => v is List ? v.cast<Object?>() : const [];

/// How an agent runs without asking for permission (`agents.list`, `agents.acp.v2`).
enum AgentBypass {
  /// One of its modes: switched at any time.
  mode,

  /// Arguments it starts with: switching restarts it, between turns only.
  restart,
}

/// An agent the computer can run (`agents.list`).
class AgentKind {
  const AgentKind({required this.id, required this.name, required this.available, this.bypass});

  static AgentKind? fromJson(Object? v) {
    final m = _m(v);
    final id = _s(m['id']);
    if (id == null) return null;
    return AgentKind(
      id: id,
      name: _s(m['name']) ?? id,
      available: m['available'] == true,
      bypass: switch (m['bypass']) {
        'mode' => AgentBypass.mode,
        'restart' => AgentBypass.restart,
        _ => null,
      },
    );
  }

  final String id;
  final String name;

  /// Installed on the computer (the agent's CLI and its ACP command were found).
  final bool available;

  /// Null: the agent has no way to skip permission requests (or the daemon predates it).
  final AgentBypass? bypass;
}

class AgentMode {
  const AgentMode(this.id, this.name, [this.description]);

  final String id;
  final String name;
  final String? description;
}

/// One model an ACP agent offers (`models.availableModels`).
class AgentModelOption {
  const AgentModelOption(this.id, this.name, [this.description]);

  final String id;
  final String name;
  final String? description;
}

/// One selectable value of an [AgentConfigOption].
class AgentConfigChoice {
  const AgentConfigChoice({required this.value, required this.name, this.description, this.group});

  final String value;
  final String name;
  final String? description;
  final String? group;
}

/// One ACP session configuration option (`configOptions`: model, mode, thought_level, fast mode…).
class AgentConfigOption {
  const AgentConfigOption({
    required this.id,
    required this.name,
    this.description,
    this.category,
    this.type = 'select',
    this.currentValue,
    this.choices = const [],
  });

  static AgentConfigOption? fromJson(Object? v) {
    final m = _m(v);
    final id = _s(m['id']);
    if (id == null) return null;
    final choices = <AgentConfigChoice>[];
    for (final raw in _l(m['options'])) {
      final o = _m(raw);
      if (o['options'] is List) {
        final groupName = _s(o['name']) ?? _s(o['group']);
        for (final sub in _l(o['options'])) {
          final s = _m(sub);
          final value = _s(s['value']);
          if (value != null) {
            choices.add(
              AgentConfigChoice(
                value: value,
                name: _s(s['name']) ?? value,
                description: _s(s['description']),
                group: groupName,
              ),
            );
          }
        }
      } else {
        final value = _s(o['value']);
        if (value != null) {
          choices.add(AgentConfigChoice(value: value, name: _s(o['name']) ?? value, description: _s(o['description'])));
        }
      }
    }
    final rawVal = m['currentValue'];
    final current = switch (rawVal) {
      final String s when s.isNotEmpty => s,
      final bool b => b ? 'true' : 'false',
      _ => null,
    };
    return AgentConfigOption(
      id: id,
      name: _s(m['name']) ?? id,
      description: _s(m['description']),
      category: _s(m['category']),
      type: _s(m['type']) ?? 'select',
      currentValue: current,
      choices: choices,
    );
  }

  final String id;
  final String name;
  final String? description;

  /// Standard ACP categories: `'model'`, `'mode'`, `'thought_level'`, or adapter-specific.
  final String? category;

  /// `'select'` or `'boolean'`.
  final String type;
  final String? currentValue;
  final List<AgentConfigChoice> choices;

  bool get isBoolean => type == 'boolean';
  bool get boolValue => currentValue == 'true' || currentValue == 'on';

  /// Friendly display name of [currentValue], if found in [choices].
  String? get currentName {
    final cur = currentValue;
    if (cur == null) return null;
    for (final c in choices) {
      if (c.value == cur) return c.name;
    }
    return cur;
  }
}

/// One session (`sessions.list`, `sessions` notices).
class AgentSessionInfo {
  const AgentSessionInfo({
    required this.id,
    required this.agent,
    required this.agentName,
    required this.cwd,
    this.title,
    this.updatedAt,
    this.status = 'stopped',
    this.seq = 0,
    this.modes = const [],
    this.mode,
    this.models = const [],
    this.model,
    this.configOptions = const [],
    this.pending = const [],
    this.bypass = false,
    this.agentSessionId,
  });

  static AgentSessionInfo? fromJson(Object? v) {
    final m = _m(v);
    final id = _s(m['id']);
    if (id == null) return null;
    final modes = _m(m['modes']);
    final models = _m(m['models']);
    return AgentSessionInfo(
      id: id,
      agent: _s(m['agent']) ?? '',
      agentName: _s(m['agentName']) ?? _s(m['agent']) ?? '',
      cwd: _s(m['cwd']) ?? '',
      title: _s(m['title']),
      updatedAt: DateTime.tryParse(_s(m['updatedAt']) ?? '')?.toLocal(),
      status: _s(m['status']) ?? 'stopped',
      seq: _i(m['seq']),
      modes: [
        for (final x in _l(modes['availableModes']))
          if (_s(_m(x)['id']) case final id?) AgentMode(id, _s(_m(x)['name']) ?? id, _s(_m(x)['description'])),
      ],
      mode: _s(modes['currentModeId']),
      models: [
        for (final x in _l(models['availableModels']))
          if (_s(_m(x)['modelId']) ?? _s(_m(x)['id']) case final mid?)
            AgentModelOption(mid, _s(_m(x)['name']) ?? mid, _s(_m(x)['description'])),
      ],
      model: _s(models['currentModelId']),
      configOptions: [for (final x in _l(m['configOptions'])) ?AgentConfigOption.fromJson(x)],
      pending: [for (final p in _l(m['pending'])) ?_s(p)],
      bypass: m['bypass'] == true,
      agentSessionId: _s(m['agentSessionId']),
    );
  }

  final String id;
  final String agent;
  final String agentName;
  final String cwd;
  final String? title;
  final DateTime? updatedAt;

  /// `starting`, `idle`, `running`, `stopped` (no process; resumes on the next prompt), `closed`.
  final String status;
  final int seq;
  final List<AgentMode> modes;
  final String? mode;
  final List<AgentModelOption> models;
  final String? model;
  final List<AgentConfigOption> configOptions;

  /// Permission requests waiting for the person.
  final List<String> pending;

  /// The agent runs without asking (its bypass mode, or started with its bypass arguments), as
  /// the daemon last saw the agent confirm it.
  final bool bypass;

  /// The agent's own id for the session (what its session list shows).
  final String? agentSessionId;

  bool get busy => status == 'running' || status == 'starting';

  /// The model selector inside [configOptions], if the adapter exposes one.
  AgentConfigOption? get modelConfig {
    for (final o in configOptions) {
      if (o.category == 'model' || o.id == 'model') return o;
    }
    return null;
  }

  /// The reasoning / thinking depth option inside [configOptions], if the adapter exposes one.
  AgentConfigOption? get effortConfig {
    for (final o in configOptions) {
      if (o.category == 'thought_level' || o.id == 'thought_level' || o.id == 'reasoning_effort' || o.id == 'effort') {
        return o;
      }
    }
    return null;
  }

  /// The mode selector inside [configOptions], if the adapter exposes one.
  AgentConfigOption? get modeConfig {
    for (final o in configOptions) {
      if (o.category == 'mode' || o.id == 'mode') return o;
    }
    return null;
  }

  /// The tool permission policy inside [configOptions] (e.g. Antigravity's `toolPermission`).
  AgentConfigOption? get toolPermissionConfig {
    for (final o in configOptions) {
      if (o.category == 'tool_permission' || o.id == 'tool_permission') return o;
    }
    return null;
  }

  /// All other adapter-specific config options (e.g. Fast mode, Collaboration mode, Agent).
  List<AgentConfigOption> get extraConfigOptions {
    final modelOpt = modelConfig;
    final effortOpt = effortConfig;
    final modeOpt = modeConfig;
    final toolPermOpt = toolPermissionConfig;
    return [
      for (final o in configOptions)
        if (!identical(o, modelOpt) &&
            !identical(o, effortOpt) &&
            !identical(o, modeOpt) &&
            !identical(o, toolPermOpt) &&
            (o.isBoolean || o.choices.isNotEmpty))
          o,
    ];
  }

  /// Switchable models from [modelConfig] (preferred) or legacy [models].
  List<AgentConfigChoice> get effectiveModels {
    final cfg = modelConfig;
    if (cfg != null && cfg.choices.isNotEmpty) return cfg.choices;
    return [for (final m in models) AgentConfigChoice(value: m.id, name: m.name, description: m.description)];
  }

  /// Switchable permission modes from [modeConfig] (preferred) or legacy [modes].
  List<AgentConfigChoice> get effectiveModes {
    final cfg = modeConfig;
    if (cfg != null && cfg.choices.isNotEmpty) return cfg.choices;
    return [for (final m in modes) AgentConfigChoice(value: m.id, name: m.name, description: m.description)];
  }

  /// Currently selected model id (from [modelConfig] or legacy [model]).
  String? get currentModelId => modelConfig?.currentValue ?? model;

  /// Display name of the currently active model (from [modelConfig] or legacy [models]).
  String? get currentModelName {
    final cfg = modelConfig;
    if (cfg != null) return cfg.currentName;
    final cur = model;
    if (cur == null) return null;
    for (final m in models) {
      if (m.id == cur) return m.name;
    }
    return cur;
  }

  /// Currently selected effort / thinking depth id, if exposed.
  String? get currentEffort => effortConfig?.currentValue;

  /// Friendly display name of the currently selected effort, if exposed.
  String? get currentEffortName => effortConfig?.currentName;

  /// Currently selected mode id (from [modeConfig] or legacy [mode]).
  String? get currentModeId => modeConfig?.currentValue ?? mode;

  /// True when this stopped session has not yet loaded its ACP model list (e.g. saved
  /// before `agents.config.v1` or after a daemon restart before `session/load`).
  bool get needsConfigRefresh => status == 'stopped' && effectiveModels.isEmpty;

  /// Whether this session exposes any switchable model, config option, or multiple modes.
  bool get hasConfigurableOptions =>
      models.isNotEmpty ||
      configOptions.any((o) => o.isBoolean || o.choices.isNotEmpty) ||
      modes.length > 1;

  /// The folder's last part, for a subtitle.
  String get folder {
    final parts = cwd.split(RegExp(r'[/\\]')).where((p) => p.isNotEmpty);
    return parts.isEmpty ? cwd : parts.last;
  }
}

/// One of a folder's earlier sessions of an agent (`sessions.history`): one the daemon keeps
/// ([session], opened as it is), or one from the agent's own list (started in a terminal, or here
/// before it was ended), resumed with `sessions.resume`.
class AgentHistoryEntry {
  const AgentHistoryEntry({this.agentSessionId, this.title, this.updatedAt, this.session});

  static AgentHistoryEntry? fromJson(Object? v) {
    final m = _m(v);
    final session = AgentSessionInfo.fromJson(m['session']);
    final agentSessionId = _s(m['agentSessionId']);
    if (session == null && agentSessionId == null) return null;
    return AgentHistoryEntry(
      agentSessionId: agentSessionId,
      title: _s(m['title']),
      updatedAt: DateTime.tryParse(_s(m['updatedAt']) ?? '')?.toLocal(),
      session: session,
    );
  }

  final String? agentSessionId;
  final String? title;
  final DateTime? updatedAt;

  /// Kept by the daemon: opening it only watches (a running turn goes on).
  final AgentSessionInfo? session;
}

/// A folder's earlier sessions of an agent (`sessions.history`).
class AgentHistory {
  const AgentHistory({this.entries = const [], this.listed = false, this.canLoad = false, this.error});

  static AgentHistory fromJson(Object? v) {
    final m = _m(v);
    return AgentHistory(
      entries: [for (final e in _l(m['sessions'])) ?AgentHistoryEntry.fromJson(e)],
      listed: m['listed'] == true,
      canLoad: m['canLoad'] == true,
      error: _s(m['error']),
    );
  }

  final List<AgentHistoryEntry> entries;

  /// The agent listed its own sessions (otherwise only the daemon's are here).
  final bool listed;

  /// The agent can reopen its own sessions (`session/load`).
  final bool canLoad;

  /// Why the agent's list is missing (`timeout`, `spawn_failed`, …).
  final String? error;
}

sealed class AgentItem {
  const AgentItem();

  /// Stable across rebuilds, for list diffing.
  String get key;
}

final class AgentUserItem extends AgentItem {
  const AgentUserItem(this.seq, this.text, {this.images = 0, this.files = const []});

  final int seq;
  final String text;
  final int images;
  final List<String> files;

  @override
  String get key => 'u$seq';
}

/// The agent's answer, or its thinking ([thought]), as it streams.
final class AgentTextItem extends AgentItem {
  const AgentTextItem(this.seq, this.text, {this.thought = false, this.streaming = false});

  final int seq;
  final String text;
  final bool thought;
  final bool streaming;

  AgentTextItem _plus(String more, {required bool streaming}) =>
      AgentTextItem(seq, text + more, thought: thought, streaming: streaming);

  @override
  String get key => '${thought ? 'th' : 'a'}$seq';
}

sealed class AgentToolContent {
  const AgentToolContent();
}

final class AgentToolText extends AgentToolContent {
  const AgentToolText(this.text);

  final String text;
}

final class AgentToolDiff extends AgentToolContent {
  const AgentToolDiff(this.path, this.oldText, this.newText);

  final String path;
  final String? oldText;
  final String newText;
}

final class AgentToolTerminal extends AgentToolContent {
  const AgentToolTerminal(this.terminalId);

  final String terminalId;
}

/// A tool call: `pending`, `in_progress`, `completed`, `failed`.
final class AgentToolItem extends AgentItem {
  const AgentToolItem({
    required this.id,
    required this.title,
    this.kind,
    this.status = 'pending',
    this.content = const [],
    this.locations = const [],
  });

  final String id;
  final String title;

  /// `read`, `edit`, `delete`, `move`, `search`, `execute`, `think`, `fetch`, `other`.
  final String? kind;
  final String status;
  final List<AgentToolContent> content;
  final List<String> locations;

  bool get running => status == 'pending' || status == 'in_progress';

  AgentToolItem merge(Map<Object?, Object?> u) => AgentToolItem(
    id: id,
    title: _s(u['title']) ?? title,
    kind: _s(u['kind']) ?? kind,
    status: _s(u['status']) ?? status,
    content: u.containsKey('content') ? _content(u['content']) : content,
    locations: u.containsKey('locations') ? _locations(u['locations']) : locations,
  );

  @override
  String get key => 't$id';
}

class AgentPlanEntry {
  const AgentPlanEntry(this.content, this.status);

  final String content;

  /// `pending`, `in_progress`, `completed`.
  final String status;
}

final class AgentPlanItem extends AgentItem {
  const AgentPlanItem(this.seq, this.entries);

  final int seq;
  final List<AgentPlanEntry> entries;

  @override
  String get key => 'p$seq';
}

class AgentPermissionOption {
  const AgentPermissionOption(this.optionId, this.name, this.kind);

  final String optionId;
  final String name;

  /// `allow_once`, `allow_always`, `reject_once`, `reject_always`.
  final String kind;

  bool get allows => kind.startsWith('allow');
}

/// The agent asks before a tool call. [answered]: the chosen option (null: cancelled) once [done].
final class AgentPermissionItem extends AgentItem {
  const AgentPermissionItem({
    required this.requestId,
    required this.title,
    required this.options,
    this.done = false,
    this.answered,
  });

  final String requestId;
  final String title;
  final List<AgentPermissionOption> options;
  final bool done;
  final String? answered;

  @override
  String get key => 'q$requestId';
}

/// Something about the turn rather than from the agent: an error, a turn that stopped early
/// (`stopReason` other than `end_turn`), or the daemon's own notice (`context_lost`).
final class AgentNoticeItem extends AgentItem {
  const AgentNoticeItem(this.seq, this.kind, this.code, [this.message = '']);

  final int seq;

  /// `error`, `stopped`, `notice`.
  final String kind;
  final String code;
  final String message;

  @override
  String get key => 'n$seq';
}

/// A file or image sent by the agent from the computer (`send_file` MCP tool or auto-detected link).
final class AgentFileItem extends AgentItem {
  const AgentFileItem({
    required this.seq,
    required this.fileId,
    required this.name,
    required this.mimeType,
    required this.size,
    this.isImage = false,
    this.caption = '',
  });

  final int seq;
  final String fileId;
  final String name;
  final String mimeType;
  final int size;
  final bool isImage;
  final String caption;

  @override
  String get key => 'f$seq';
}

const _maxToolTextChars = 16000;
const _maxToolDiffChars = 32000;

String _clip(String s, int max) => s.length > max ? '${s.substring(0, max)}…' : s;

List<AgentToolContent> _content(Object? v) => [
  for (final c in _l(v))
    if (_m(c) case final m)
      switch (m['type']) {
        'content' => switch (_m(m['content'])) {
          final b when b['type'] == 'text' && b['text'] is String => AgentToolText(
            _clip(b['text'] as String, _maxToolTextChars),
          ),
          _ => null,
        },
        'diff' when m['path'] is String => AgentToolDiff(
          m['path'] as String,
          _s(m['oldText']) == null ? null : _clip(_s(m['oldText'])!, _maxToolDiffChars),
          _clip('${m['newText'] ?? ''}', _maxToolDiffChars),
        ),
        'terminal' when m['terminalId'] is String => AgentToolTerminal(m['terminalId'] as String),
        _ => null,
      },
].whereType<AgentToolContent>().toList();

List<String> _locations(Object? v) => [for (final l in _l(v)) ?_s(_m(l)['path'])];

String _blockText(Object? content) {
  final m = _m(content);
  if (m['type'] == 'text') return '${m['text'] ?? ''}';
  if (m['type'] == 'resource_link') return _s(m['name']) ?? _s(m['uri']) ?? '';
  return '';
}

/// Folds a session's events into [items]. Feed events in order; each `seq` applies once.
class AgentTranscript {
  AgentTranscript({this.maxItems = 300});

  /// Bounds kept items so long sessions do not exhaust phone memory.
  final int maxItems;

  final List<AgentItem> _items = [];
  int lastSeq = 0;

  /// Index of the text item still receiving chunks (answer, thought); null after anything else.
  int? _answer;
  int? _thought;
  StringBuffer? _answerBuf;
  StringBuffer? _thoughtBuf;
  int? _plan;
  final _tools = <String, int>{};
  final _permissions = <String, int>{};

  bool get streaming => _answer != null || _thought != null;

  /// Current transcript items, materializing any buffered streaming text once.
  List<AgentItem> get items {
    _flushBuffers();
    return _items;
  }

  void _flushBuffers() {
    if (_answer case final i? when _answerBuf != null && _answerBuf!.isNotEmpty) {
      final t = _items[i] as AgentTextItem;
      _items[i] = t._plus(_answerBuf.toString(), streaming: true);
      _answerBuf!.clear();
    }
    if (_thought case final i? when _thoughtBuf != null && _thoughtBuf!.isNotEmpty) {
      final t = _items[i] as AgentTextItem;
      _items[i] = t._plus(_thoughtBuf.toString(), streaming: true);
      _thoughtBuf!.clear();
    }
  }

  void _trim() {
    if (maxItems <= 0 || _items.length <= maxItems) return;
    final drop = _items.length - maxItems;
    _items.removeRange(0, drop);
    int? shift(int? i) => i == null || i < drop ? null : i - drop;
    _answer = shift(_answer);
    if (_answer == null) _answerBuf = null;
    _thought = shift(_thought);
    if (_thought == null) _thoughtBuf = null;
    _plan = shift(_plan);
    _tools.removeWhere((_, i) => i < drop);
    _tools.updateAll((_, i) => i - drop);
    _permissions.removeWhere((_, i) => i < drop);
    _permissions.updateAll((_, i) => i - drop);
  }

  void reset() {
    _items.clear();
    lastSeq = 0;
    // Text still streaming went with the items (closing it would index the emptied list).
    _answer = null;
    _thought = null;
    _answerBuf = null;
    _thoughtBuf = null;
    _plan = null;
    _tools.clear();
    _permissions.clear();
  }

  void _closeText({bool keepAnswer = false, bool keepThought = false}) {
    _flushBuffers();
    if (!keepAnswer && _answer != null) {
      final t = _items[_answer!] as AgentTextItem;
      _items[_answer!] = AgentTextItem(t.seq, t.text, thought: t.thought);
      _answer = null;
      _answerBuf = null;
    }
    if (!keepThought && _thought != null) {
      final t = _items[_thought!] as AgentTextItem;
      _items[_thought!] = AgentTextItem(t.seq, t.text, thought: t.thought);
      _thought = null;
      _thoughtBuf = null;
    }
  }

  void _add(AgentItem item) {
    _closeText();
    _items.add(item);
    _trim();
  }

  /// One event (`{seq, kind, …}`) from `sessions.watch` or a `session` notice.
  void apply(Map<Object?, Object?> event) {
    final seq = _i(event['seq']);
    if (seq <= lastSeq) return;
    lastSeq = seq;
    switch (event['kind']) {
      // The computer reloaded the session from the agent's own record (it went on in a terminal):
      // the history follows in full.
      case 'reset':
        reset();
        lastSeq = seq;
      case 'user':
        _plan = null;
        final files = [for (final f in _l(event['files'])) ?_s(f)];
        _add(AgentUserItem(seq, '${event['text'] ?? ''}', images: _i(event['images']), files: files));
      case 'update':
        _update(seq, _m(event['update']));
      case 'permission':
        final call = _m(event['toolCall']);
        final id = _s(event['requestId']) ?? '$seq';
        _add(
          AgentPermissionItem(
            requestId: id,
            title: _s(call['title']) ?? _s(call['toolCallId']) ?? '',
            options: [
              for (final o in _l(event['options']))
                if (_s(_m(o)['optionId']) case final oid?)
                  AgentPermissionOption(oid, _s(_m(o)['name']) ?? oid, _s(_m(o)['kind']) ?? ''),
            ],
          ),
        );
        _permissions[id] = _items.length - 1;
      case 'permission_done':
        final i = _permissions[_s(event['requestId'])];
        if (i != null) {
          final p = _items[i] as AgentPermissionItem;
          _items[i] = AgentPermissionItem(
            requestId: p.requestId,
            title: p.title,
            options: p.options,
            done: true,
            answered: _s(event['optionId']),
          );
        }
      case 'turn_end':
        _closeText();
        final reason = _s(event['stopReason']) ?? 'end_turn';
        if (reason != 'end_turn' && reason != 'error') {
          _items.add(AgentNoticeItem(seq, 'stopped', reason));
          _trim();
        }
        for (final e in _tools.entries) {
          final t = _items[e.value] as AgentToolItem;
          if (t.running && reason == 'cancelled') _items[e.value] = t.merge(const {'status': 'failed'});
        }
      case 'error':
        _add(AgentNoticeItem(seq, 'error', _s(event['code']) ?? 'error', '${event['message'] ?? ''}'));
      case 'notice':
        _add(AgentNoticeItem(seq, 'notice', _s(event['code']) ?? 'notice'));
      case 'file':
        final fileId = _s(event['fileId']);
        if (fileId != null) {
          _add(
            AgentFileItem(
              seq: seq,
              fileId: fileId,
              name: _s(event['name']) ?? 'file',
              mimeType: _s(event['mimeType']) ?? 'application/octet-stream',
              size: _i(event['size']),
              isImage: event['isImage'] == true,
              caption: _s(event['caption']) ?? '',
            ),
          );
        }
    }
  }

  void _update(int seq, Map<Object?, Object?> u) {
    switch (u['sessionUpdate']) {
      case 'agent_message_chunk' || 'agent_thought_chunk':
        final thought = u['sessionUpdate'] == 'agent_thought_chunk';
        final text = _blockText(u['content']);
        final open = thought ? _thought : _answer;
        if (open != null) {
          if (thought) {
            (_thoughtBuf ??= StringBuffer()).write(text);
          } else {
            (_answerBuf ??= StringBuffer()).write(text);
          }
          return;
        }
        // A thought and an answer may interleave; anything else ends both.
        _closeText(keepAnswer: thought, keepThought: !thought);
        _items.add(AgentTextItem(seq, text, thought: thought, streaming: true));
        if (thought) {
          _thought = _items.length - 1;
          _thoughtBuf = StringBuffer();
        } else {
          _answer = _items.length - 1;
          _answerBuf = StringBuffer();
        }
        _trim();
      case 'user_message_chunk':
        // The daemon logs what the person sent (`user`) and drops session/load's replay; some agents
        // (Antigravity) also echo the prompt live. Showing it would repeat the message.
        return;
      case 'tool_call':
        final id = _s(u['toolCallId']) ?? '$seq';
        final existing = _tools[id];
        if (existing != null) {
          _items[existing] = (_items[existing] as AgentToolItem).merge(u);
          return;
        }
        _add(AgentToolItem(id: id, title: _s(u['title']) ?? id).merge(u));
        _tools[id] = _items.length - 1;
      case 'tool_call_update':
        final id = _s(u['toolCallId']);
        final i = _tools[id];
        if (i == null) {
          if (id == null) return;
          _add(AgentToolItem(id: id, title: _s(u['title']) ?? id).merge(u));
          _tools[id] = _items.length - 1;
          return;
        }
        _items[i] = (_items[i] as AgentToolItem).merge(u);
      case 'plan':
        final entries = [
          for (final e in _l(u['entries']))
            if (_s(_m(e)['content']) case final c?) AgentPlanEntry(c, _s(_m(e)['status']) ?? 'pending'),
        ];
        final at = _plan;
        if (at != null) {
          _items[at] = AgentPlanItem((_items[at] as AgentPlanItem).seq, entries);
        } else {
          _add(AgentPlanItem(seq, entries));
          _plan = _items.length - 1;
        }
    }
  }
}
