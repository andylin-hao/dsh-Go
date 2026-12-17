// The phone as the cockpit (docs/design/remote-agents.md §5): Claude Code, Codex, Antigravity,
// OpenCode or Gemini CLI sessions that dsh-go-link runs on an attached computer (`agents.acp.v1`),
// listed per computer, and one session's chat. Sessions live on the computer: the phone only
// watches them, catching up by sequence number after a reconnect, and they keep running while the
// phone is away. With `agents.acp.v2` the phone also sets each agent's environment, turns its
// bypass on or off, and resumes a folder's earlier sessions.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dsh_link/dsh_link.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../remote/link/phone_link.dart';
import '../remote/secret_store.dart';
import 'attachments.dart';
import 'connection_state.dart';
import 'hosts_state.dart';
import 'phone_link_state.dart';

/// An agent's environment variables on one computer: kept in the secret store (they often hold
/// keys), sent with every request that may start that agent. The computer keeps them in memory.
class AgentEnvStore {
  AgentEnvStore(this._secrets);

  final SecretStore _secrets;

  static String _key(String computer, String agent) => 'agents.env.$computer.$agent';

  /// A shell variable name (what the computer accepts).
  static final name = RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$');

  Future<Map<String, String>> read(String computer, String agent) async {
    try {
      final raw = await _secrets.read(_key(computer, agent));
      final v = raw == null ? null : jsonDecode(raw);
      if (v is! Map) return const {};
      return {
        for (final e in v.entries)
          if (e.key is String && e.value is String && name.hasMatch(e.key as String))
            e.key as String: e.value as String,
      };
    } on Object {
      return const {};
    }
  }

  Future<void> write(String computer, String agent, Map<String, String> env) =>
      env.isEmpty ? _secrets.delete(_key(computer, agent)) : _secrets.write(_key(computer, agent), jsonEncode(env));
}

final agentEnvStoreProvider = Provider<AgentEnvStore>((ref) => AgentEnvStore(ref.watch(secretStoreProvider)));

/// Folders agent sessions were started or resumed in, per computer, newest first: the new-session
/// sheet offers them so a usual project is one tap away. Kept on this phone (preferences).
class AgentRecentFolders extends Notifier<Map<String, List<String>>> {
  static const key = 'agents_recent_folders';

  /// Per computer.
  static const max = 8;

  late Future<void> _loaded;

  @override
  Map<String, List<String>> build() {
    _loaded = _load();
    return const {};
  }

  Future<void> _load() async {
    try {
      final raw = (await SharedPreferences.getInstance()).getString(key);
      final v = raw == null ? null : jsonDecode(raw);
      if (v is! Map || !ref.mounted) return;
      state = {
        for (final e in v.entries)
          if (e.key is String && e.value is List)
            e.key as String: [
              for (final p in e.value as List)
                if (p is String && p.isNotEmpty) p,
            ].take(max).toList(),
      };
    } catch (_) {
      // No preferences backend, or nothing readable: no recent folders.
    }
  }

  /// [path] on [computer] becomes the most recent.
  Future<void> add(String computer, String path) async {
    if (path.isEmpty) return;
    await _loaded;
    if (!ref.mounted) return;
    final list = [path, ...?state[computer]?.where((p) => p != path)].take(max).toList();
    await _save({...state, computer: list});
  }

  Future<void> remove(String computer, String path) async {
    await _loaded;
    if (!ref.mounted) return;
    final list = [...?state[computer]?.where((p) => p != path)];
    await _save({...state, computer: list}..removeWhere((_, v) => v.isEmpty));
  }

  Future<void> _save(Map<String, List<String>> next) async {
    state = next;
    try {
      await (await SharedPreferences.getInstance()).setString(key, jsonEncode(next));
    } catch (_) {
      // Kept for this run only.
    }
  }
}

final agentRecentFoldersProvider = NotifierProvider<AgentRecentFolders, Map<String, List<String>>>(
  AgentRecentFolders.new,
);

/// One attached computer that can run agents.
class AgentComputer {
  const AgentComputer({
    required this.id,
    required this.name,
    this.agents = const [],
    this.sessions = const [],
    this.loading = true,
  });

  final String id;
  final String name;
  final List<AgentKind> agents;

  /// Newest activity first.
  final List<AgentSessionInfo> sessions;
  final bool loading;

  List<AgentKind> get available => [
    for (final a in agents)
      if (a.available) a,
  ];

  AgentComputer copyWith({List<AgentKind>? agents, List<AgentSessionInfo>? sessions, bool? loading}) => AgentComputer(
    id: id,
    name: name,
    agents: agents ?? this.agents,
    sessions: sessions ?? this.sessions,
    loading: loading ?? this.loading,
  );
}

List<AgentSessionInfo> _sorted(Iterable<AgentSessionInfo> s) =>
    s.where((x) => x.status != 'closed').toList()
      ..sort((a, b) => (b.updatedAt ?? DateTime(0)).compareTo(a.updatedAt ?? DateTime(0)));

/// Attached computers with agents, by computer id, kept current from the daemons' notices.
class RemoteAgentsController extends Notifier<Map<String, AgentComputer>> {
  final _watched = <String, LinkSession>{};
  final _subs = <String, StreamSubscription<LinkNotice>>{};

  @override
  Map<String, AgentComputer> build() {
    ref.onDispose(() {
      for (final s in _subs.values) {
        unawaited(s.cancel());
      }
    });
    ref.listen(phoneLinksProvider, (_, _) => _sync());
    scheduleMicrotask(_sync);
    return const {};
  }

  PhoneLink? _link(String id) => ref.read(phoneLinksProvider.notifier).link(id);

  /// The attached session of computer [id], when it runs agents.
  LinkSession? session(String id) {
    final s = _link(id)?.session;
    return s != null && !s.isClosed && s.host.has('agents.acp.v1') ? s : null;
  }

  /// Computer [id]'s daemon takes environments, bypass and earlier sessions (`agents.acp.v2`).
  bool hasV2(String id) => session(id)?.host.has('agents.acp.v2') ?? false;

  /// Computer [id]'s daemon accepts file attachments uploaded alongside prompts (`agents.files.v1`).
  bool hasFiles(String id) => session(id)?.host.has('agents.files.v1') ?? false;

  /// Computer [id]'s daemon supports chunked phone-to-computer uploads (`agents.uploadChunks.v1`).
  bool hasUploadChunks(String id) => session(id)?.host.has('agents.uploadChunks.v1') ?? false;

  /// Computer [id]'s daemon supports switching session model & ACP config options (`agents.config.v1`).
  bool hasConfig(String id) => session(id)?.host.has('agents.config.v1') ?? false;

  /// What every request that may start [agent] on computer [id] carries: its environment.
  Future<Map<String, Object?>> _start(String id, String agent) async =>
      hasV2(id) ? {'env': await ref.read(agentEnvStoreProvider).read(id, agent)} : const {};

  void _sync() {
    if (!ref.mounted) return;
    final statuses = ref.read(phoneLinksProvider);
    final next = <String, AgentComputer>{};
    for (final id in statuses.keys) {
      final s = session(id);
      if (s == null) continue;
      final link = _link(id)!;
      next[id] = state[id] ?? AgentComputer(id: id, name: link.dialer.label);
      if (!identical(_watched[id], s)) {
        _watched[id] = s;
        unawaited(_subs.remove(id)?.cancel());
        _subs[id] = s.notices.listen((n) => _onNotice(id, n));
        unawaited(refresh(id));
      }
    }
    for (final id in _watched.keys.toList()) {
      if (!next.containsKey(id)) {
        _watched.remove(id);
        unawaited(_subs.remove(id)?.cancel());
      }
    }
    state = next;
  }

  void _onNotice(String id, LinkNotice n) {
    if (n.name != 'sessions' || !ref.mounted) return;
    final info = AgentSessionInfo.fromJson(n.data);
    final c = state[id];
    if (info == null || c == null) return;
    state = {
      ...state,
      id: c.copyWith(sessions: _sorted([info, ...c.sessions.where((s) => s.id != info.id)])),
    };
  }

  /// Agents and sessions of computer [id], from the daemon.
  Future<void> refresh(String id) async {
    final s = session(id);
    if (s == null) return;
    try {
      final agents = await s.call('agents.list');
      final sessions = await s.call('sessions.list');
      final c = state[id];
      if (!ref.mounted || c == null) return;
      state = {
        ...state,
        id: c.copyWith(
          loading: false,
          agents: [for (final a in _list(agents, 'agents')) ?AgentKind.fromJson(a)],
          sessions: _sorted([for (final x in _list(sessions, 'sessions')) ?AgentSessionInfo.fromJson(x)]),
        ),
      };
    } on LinkCallError {
      final c = state[id];
      if (ref.mounted && c != null) state = {...state, id: c.copyWith(loading: false)};
    }
  }

  /// Starts [agent] in [cwd] on computer [id] ([bypass]: without permission prompts); the new
  /// session's id.
  Future<String> start(String id, String agent, String cwd, {bool bypass = false}) async {
    final s = session(id);
    if (s == null) throw const LinkCallError('closed');
    final r = await s.call('sessions.new', {
      'agent': agent,
      'cwd': cwd,
      ...await _start(id, agent),
      if (bypass && hasV2(id)) 'bypass': true,
    });
    return _took(id, r);
  }

  String _took(String id, Object? r) {
    final info = AgentSessionInfo.fromJson(r is Map ? r['session'] : null);
    if (info == null) throw const LinkCallError('malformed');
    _onNotice(id, LinkNotice('sessions', (r as Map)['session']));
    // The folder as the computer resolved it (`~` expanded).
    unawaited(ref.read(agentRecentFoldersProvider.notifier).add(id, info.cwd));
    return info.id;
  }

  /// [agent]'s earlier sessions in [cwd] on computer [id]: the ones the computer keeps and the
  /// agent's own (started in a terminal, say). Empty from a daemon without `agents.acp.v2`.
  Future<AgentHistory> history(String id, String agent, String cwd) async {
    final s = session(id);
    if (s == null) throw const LinkCallError('closed');
    if (!hasV2(id)) return const AgentHistory();
    return AgentHistory.fromJson(
      await s.call('sessions.history', {'agent': agent, 'cwd': cwd, ...await _start(id, agent)}),
    );
  }

  /// Opens [entry]: a session the computer keeps is only watched (its running turn goes on);
  /// another one becomes a session there, resumed with its history. The session's id.
  Future<String> resume(String id, String agent, String cwd, AgentHistoryEntry entry, {bool bypass = false}) async {
    if (entry.session case final kept?) {
      unawaited(ref.read(agentRecentFoldersProvider.notifier).add(id, kept.cwd));
      return kept.id;
    }
    final s = session(id);
    if (s == null) throw const LinkCallError('closed');
    final r = await s.call('sessions.resume', {
      'agent': agent,
      'agentSessionId': entry.agentSessionId,
      'cwd': cwd,
      'title': ?entry.title,
      ...await _start(id, agent),
      if (bypass) 'bypass': true,
    });
    return _took(id, r);
  }

  /// Renames [sessionId] on computer [id].
  Future<bool> rename(String id, String sessionId, String title) async {
    final s = session(id);
    if (s == null) return false;
    try {
      final r = await s.call('sessions.rename', {'id': sessionId, 'title': title});
      if (r is Map && r['session'] != null) _onNotice(id, LinkNotice('sessions', r['session']));
      return true;
    } on LinkCallError {
      return false;
    }
  }

  /// Folders on computer [id] (`fs.list`): its path, its parent, and the folders in it.
  Future<({String path, String? parent, List<String> dirs})> folders(String id, String? path) async {
    final s = session(id);
    if (s == null) throw const LinkCallError('closed');
    final r = await s.call('fs.list', {'path': ?path});
    final m = r is Map ? r : const {};
    return (
      path: '${m['path'] ?? ''}',
      parent: m['parent'] is String ? m['parent'] as String : null,
      dirs: [
        for (final d in _list(r, 'dirs'))
          if (d is String) d,
      ],
    );
  }
}

List<Object?> _list(Object? r, String key) => r is Map && r[key] is List ? (r[key] as List).cast<Object?>() : const [];

final remoteAgentsProvider = NotifierProvider<RemoteAgentsController, Map<String, AgentComputer>>(
  RemoteAgentsController.new,
);

/// SSH hosts confirmed during this app run to lack `dsh`, keyed by host id to its `connectionKey`.
/// Prevents re-running SSH `dsh` discovery every time the user switches back to an agents-only host
/// in the side bar. Cleared on explicit retry or when the host's connection/launch config changes.
class DshMissingHostsController extends Notifier<Map<String, String>> {
  @override
  Map<String, String> build() => const {};

  void mark(String hostId, String connectionKey) {
    if (state[hostId] == connectionKey) return;
    state = {...state, hostId: connectionKey};
  }

  void clear(String hostId) {
    if (!state.containsKey(hostId)) return;
    state = {...state}..remove(hostId);
  }
}

final dshMissingHostsProvider = NotifierProvider<DshMissingHostsController, Map<String, String>>(
  DshMissingHostsController.new,
);

/// An SSH host without DSH whose agents this phone reaches through dsh-go-link: its DSH
/// connection failed only because `dsh` is missing, and the attached computer of the same id runs
/// agents. The host then reads as connected for its agents, and the side bar lists their sessions
/// instead of the failure. Null otherwise.
final agentsOnlyHostProvider = Provider.autoDispose.family<AgentComputer?, HostRef>((ref, host) {
  if (host.kind != HostKind.ssh) return null;
  final computer = ref.watch(remoteAgentsProvider.select((m) => m[host.id]));
  if (computer == null) return null;
  final key = ref.watch(hostsProvider.select((s) => s.sshById(host.id)?.connectionKey));
  final remembered = ref.watch(dshMissingHostsProvider.select((m) => m[host.id]));
  if (key != null && remembered == key) return computer;
  final status = ref.watch(hostLinkStatusProvider(host)).value;
  if (status?.phase != HostLinkPhase.failed || status?.error?.kind != HostLinkErrorKind.dshNotFound) return null;
  return computer;
});

/// What an agent chat page shows.
class AgentChatState {
  const AgentChatState({
    this.info,
    this.items = const [],
    this.sentImages = const {},
    this.loading = true,
    this.refreshingConfig = false,
    this.attached = false,
    this.error,
  });

  final AgentSessionInfo? info;
  final List<AgentItem> items;

  /// Locally cached images sent from this phone, keyed by the `user` event's `seq`.
  final Map<int, List<DraftAttachment>> sentImages;
  final bool loading;

  /// True while waking a stopped session to fetch its ACP model/config options.
  final bool refreshingConfig;

  /// The computer is attached now (sending works).
  final bool attached;

  /// The last request's failure code (`busy`, `closed`, …), for a toast.
  final String? error;

  bool get busy => info?.busy ?? false;
}

typedef AgentChatKey = ({String computer, String session});

/// One session's chat: watched while the page is open, caught up after every reconnect.
class AgentChatController extends Notifier<AgentChatState> {
  AgentChatController(this.key);

  final AgentChatKey key;
  final _transcript = AgentTranscript();
  final _sentImages = <int, List<DraftAttachment>>{};
  List<DraftAttachment>? _pendingImages;
  final _fileDownloads = <String, Future<File?>>{};
  final _fileProgress = <String, List<void Function(int received, int total)>>{};
  LinkSession? _session;
  StreamSubscription<LinkNotice>? _notices;
  StreamSubscription<LinkSession?>? _sessions;
  Timer? _flush;
  bool _dirty = false;

  @override
  AgentChatState build() {
    ref.onDispose(() {
      _flush?.cancel();
      _flush = null;
      unawaited(_notices?.cancel());
      unawaited(_sessions?.cancel());
      final s = _session;
      if (s != null && !s.isClosed) {
        unawaited(s.call('sessions.unwatch', {'id': key.session}).catchError((Object _) => null));
      }
    });
    final link = ref.read(phoneLinksProvider.notifier).link(key.computer);
    _sessions = link?.sessions.listen(_attach);
    scheduleMicrotask(() => _attach(link?.session));
    return const AgentChatState();
  }

  static String _safePart(String raw) => raw.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');

  Future<Directory?> _imageDir(int seq) async {
    try {
      final root = await getTemporaryDirectory();
      return Directory('${root.path}/agent_sent_images/${_safePart(key.computer)}_${_safePart(key.session)}/$seq');
    } catch (_) {
      return null;
    }
  }

  void _bindSentImages(int seq, List<DraftAttachment> drafts) {
    if (drafts.isEmpty || _sentImages.containsKey(seq)) return;
    _sentImages[seq] = List.unmodifiable(drafts);
    unawaited(_saveCachedImages(seq, drafts));
  }

  Future<void> _saveCachedImages(int seq, List<DraftAttachment> drafts) async {
    try {
      final dir = await _imageDir(seq);
      if (dir == null) return;
      await dir.create(recursive: true);
      for (var i = 0; i < drafts.length; i++) {
        final d = drafts[i];
        final ext = switch (d.mediaType) {
          'image/jpeg' => 'jpg',
          'image/gif' => 'gif',
          'image/webp' => 'webp',
          _ => 'png',
        };
        await File('${dir.path}/$i.$ext').writeAsBytes(d.bytes, flush: false);
      }
    } catch (_) {
      // Best-effort local preview cache.
    }
  }

  Future<void> _hydrateCachedImages() async {
    final needed = [
      for (final item in _transcript.items)
        if (item is AgentUserItem && item.images > 0 && !_sentImages.containsKey(item.seq)) item.seq,
    ];
    if (needed.isEmpty) return;
    var loadedAny = false;
    for (final seq in needed) {
      try {
        final dir = await _imageDir(seq);
        if (dir == null || !await dir.exists()) continue;
        final files = await dir.list().where((e) => e is File).cast<File>().toList();
        files.sort((a, b) => a.path.compareTo(b.path));
        final list = <DraftAttachment>[];
        for (final f in files) {
          final bytes = await f.readAsBytes();
          if (bytes.isEmpty) continue;
          final name = f.uri.pathSegments.isEmpty ? 'image.png' : f.uri.pathSegments.last;
          final draft = DraftAttachment.sniff(name, bytes);
          if (draft.isImage) list.add(draft);
        }
        if (list.isNotEmpty) {
          _sentImages[seq] = List.unmodifiable(list);
          loadedAny = true;
        }
      } catch (_) {}
    }
    if (loadedAny && ref.mounted) _publish();
  }

  /// Coalesces rapid streaming/replay events to roughly one rebuild per two frames.
  void _schedulePublish() {
    _dirty = true;
    _flush ??= Timer(const Duration(milliseconds: 32), () {
      _flush = null;
      if (_dirty) _publish();
    });
  }

  void _publish({
    AgentSessionInfo? info,
    bool? loading,
    bool? refreshingConfig,
    String? error,
    bool clearError = false,
  }) {
    _dirty = false;
    _flush?.cancel();
    _flush = null;
    if (!ref.mounted) return;
    state = AgentChatState(
      info: info ?? state.info,
      items: List.unmodifiable(_transcript.items),
      sentImages: Map.unmodifiable(_sentImages),
      loading: loading ?? state.loading,
      refreshingConfig: refreshingConfig ?? state.refreshingConfig,
      attached: _session != null && !_session!.isClosed,
      error: clearError ? null : (error ?? state.error),
    );
  }

  Future<void> _attach(LinkSession? s) async {
    if (!ref.mounted) return;
    unawaited(_notices?.cancel());
    _notices = null;
    _session = s != null && !s.isClosed && s.host.has('agents.acp.v1') ? s : null;
    final session = _session;
    if (session == null) return _publish(loading: false);
    _notices = session.notices.listen((n) {
      final data = n.data;
      if (data is! Map || data['id'] != key.session) return;
      if (n.name == 'session' && data['event'] is Map) {
        final ev = (data['event'] as Map).cast<Object?, Object?>();
        if (ev['kind'] == 'user' && ev['seq'] is num && (ev['images'] is num && (ev['images'] as num) > 0)) {
          final pending = _pendingImages;
          if (pending != null) {
            _pendingImages = null;
            _bindSentImages((ev['seq'] as num).toInt(), pending);
          }
        }
        _transcript.apply(ev);
        final kind = ev['kind'];
        if (kind == 'update') {
          _schedulePublish();
        } else {
          _publish();
        }
      } else if (n.name == 'sessions') {
        _publish(info: AgentSessionInfo.fromJson(data));
      }
    });
    try {
      final r = await session.call('sessions.watch', {'id': key.session, 'afterSeq': _transcript.lastSeq});
      final m = r is Map ? r : const {};
      // Older events than we have were dropped on the computer: start over from what is there.
      if (m['truncated'] == true) _transcript.reset();
      for (final e in _list(r, 'events')) {
        if (e is Map) _transcript.apply(e.cast<Object?, Object?>());
      }
      final info = AgentSessionInfo.fromJson(m['session']);
      _publish(info: info, loading: false);
      unawaited(_hydrateCachedImages());
      if (info != null && info.needsConfigRefresh && session.host.has('agents.config.v1')) {
        unawaited(refreshConfig());
      }
    } on LinkCallError catch (e) {
      _publish(loading: false, error: e.code);
    }
  }

  /// [method] for this session; [starts]: it may start the agent, so it carries the agent's
  /// environment.
  Future<({bool ok, Object? result})> _callResult(
    String method,
    Map<String, Object?> params, {
    bool starts = false,
  }) async {
    final s = _session;
    if (s == null || s.isClosed) {
      _publish(error: 'closed');
      return (ok: false, result: null);
    }
    try {
      final agent = state.info?.agent;
      final env = starts && agent != null && s.host.has('agents.acp.v2')
          ? {'env': await ref.read(agentEnvStoreProvider).read(key.computer, agent)}
          : const <String, Object?>{};
      final r = await s.call(method, {'id': key.session, ...params, ...env});
      _publish(info: r is Map ? AgentSessionInfo.fromJson(r['session']) : null, clearError: true);
      return (ok: true, result: r);
    } on LinkCallError catch (e) {
      _publish(error: e.code);
      return (ok: false, result: null);
    }
  }

  Future<bool> _call(String method, Map<String, Object?> params, {bool starts = false}) async =>
      (await _callResult(method, params, starts: starts)).ok;

  static const _uploadChunkBytes = 128 * 1024;
  static const _uploadChunkTimeout = Duration(seconds: 25);

  Future<void> _cancelUploads(LinkSession s, List<String> uploadIds) async {
    if (s.isClosed || uploadIds.isEmpty) return;
    for (final id in uploadIds) {
      unawaited(s.call('sessions.cancelUpload', {'id': key.session, 'uploadId': id}).catchError((Object _) => null));
    }
  }

  Future<List<String>> _uploadDraftsChunked(
    LinkSession s,
    List<DraftAttachment> drafts, {
    void Function(int sent, int total)? onProgress,
  }) async {
    var total = 0;
    for (final d in drafts) {
      total += d.bytes.length;
    }
    var uploaded = 0;
    final ids = <String>[];
    onProgress?.call(0, total);
    try {
      for (final d in drafts) {
        final bytes = d.bytes;
        var offset = 0;
        String? uploadId;
        while (true) {
          if (s.isClosed) throw const LinkCallError('closed');
          final end = offset + _uploadChunkBytes > bytes.length ? bytes.length : offset + _uploadChunkBytes;
          final chunk = bytes.sublist(offset, end);
          final done = end >= bytes.length;
          final r = await s
              .call('sessions.uploadChunk', {
                'id': key.session,
                'uploadId': ?uploadId,
                if (uploadId == null) 'name': d.name,
                if (uploadId == null) 'mimeType': d.mediaType ?? 'application/octet-stream',
                if (uploadId == null && d.isImage) 'asImage': true,
                'offset': offset,
                'data': base64Encode(chunk),
                'done': done,
              })
              .timeout(_uploadChunkTimeout);
          if (r is! Map || r['uploadId'] is! String) throw const LinkCallError('malformed');
          uploadId = r['uploadId'] as String;
          offset = end;
          uploaded += chunk.length;
          onProgress?.call(uploaded, total);
          if (done) {
            ids.add(uploadId);
            break;
          }
        }
      }
      return ids;
    } catch (_) {
      unawaited(_cancelUploads(s, ids));
      rethrow;
    }
  }

  Future<bool> send(
    String text, {
    List<DraftAttachment> imageDrafts = const [],
    List<DraftAttachment> fileDrafts = const [],
    List<Map<String, Object?>> files = const [],
    void Function(int sent, int total)? onUploadProgress,
  }) async {
    final s = _session;
    if (s == null || s.isClosed) {
      _publish(error: 'closed');
      return false;
    }
    final useChunked = s.host.has('agents.uploadChunks.v1') && (imageDrafts.isNotEmpty || fileDrafts.isNotEmpty);
    if (imageDrafts.isNotEmpty) _pendingImages = imageDrafts;
    final uploadedIds = <String>[];
    if (useChunked) {
      try {
        uploadedIds.addAll(await _uploadDraftsChunked(s, [...imageDrafts, ...fileDrafts], onProgress: onUploadProgress));
      } on LinkCallError catch (e) {
        if (identical(_pendingImages, imageDrafts)) _pendingImages = null;
        _publish(error: e.code);
        return false;
      } on TimeoutException {
        if (identical(_pendingImages, imageDrafts)) _pendingImages = null;
        _publish(error: 'timeout');
        return false;
      } catch (_) {
        if (identical(_pendingImages, imageDrafts)) _pendingImages = null;
        _publish(error: 'upload_failed');
        return false;
      }
    }
    final inlineImages = useChunked
        ? const <Map<String, Object?>>[]
        : [
            for (final d in imageDrafts)
              if (d.isImage) {'data': base64Encode(d.bytes), 'mimeType': d.mediaType},
          ];
    final inlineFiles = useChunked
        ? files
        : [
            ...files,
            for (final d in fileDrafts)
              {'name': d.name, 'data': base64Encode(d.bytes), 'mimeType': d.mediaType ?? 'application/octet-stream'},
          ];
    final res = await _callResult('sessions.prompt', {
      'text': text,
      if (inlineImages.isNotEmpty) 'images': inlineImages,
      if (inlineFiles.isNotEmpty) 'files': inlineFiles,
      if (uploadedIds.isNotEmpty) 'uploadedFiles': uploadedIds,
    }, starts: true);
    if (!res.ok) {
      if (uploadedIds.isNotEmpty) unawaited(_cancelUploads(s, uploadedIds));
      if (identical(_pendingImages, imageDrafts)) _pendingImages = null;
      return false;
    }
    if (imageDrafts.isNotEmpty) {
      final seq = res.result is Map && (res.result as Map)['seq'] is num
          ? ((res.result as Map)['seq'] as num).toInt()
          : null;
      if (seq != null) {
        if (identical(_pendingImages, imageDrafts)) _pendingImages = null;
        _bindSentImages(seq, imageDrafts);
        _publish();
      }
    }
    return true;
  }

  Future<bool> cancel() => _call('sessions.cancel', const {});

  Future<bool> answer(String requestId, String? optionId) =>
      _call('sessions.permission', {'requestId': requestId, 'optionId': optionId});

  Future<bool> setMode(String modeId) => _call('sessions.mode', {'modeId': modeId}, starts: true);

  Future<bool> setModel(String modelId) => _call('sessions.setModel', {'modelId': modelId}, starts: true);

  Future<bool> setConfig(String configId, Object value) =>
      _call('sessions.setConfig', {'configId': configId, 'value': value}, starts: true);

  /// Wakes a stopped session (when needed) so its ACP `configOptions` and `models` are loaded.
  Future<bool> refreshConfig() async {
    final s = _session;
    if (s == null || s.isClosed || !s.host.has('agents.config.v1')) return false;
    if (state.refreshingConfig) return false;
    _publish(refreshingConfig: true);
    try {
      final agent = state.info?.agent;
      final env = agent != null && s.host.has('agents.acp.v2')
          ? {'env': await ref.read(agentEnvStoreProvider).read(key.computer, agent)}
          : const <String, Object?>{};
      final r = await s.call('sessions.refreshConfig', {'id': key.session, ...env});
      if (!ref.mounted) return false;
      _publish(
        info: r is Map ? AgentSessionInfo.fromJson(r['session']) : null,
        refreshingConfig: false,
      );
      return true;
    } on LinkCallError {
      // Older 0.3.3 daemon or unavailable agent: fail quietly; sheet still shows what we have.
      if (ref.mounted) _publish(refreshingConfig: false);
      return false;
    }
  }

  Future<bool> rename(String title) => _call('sessions.rename', {'title': title});

  static const _readFileChunkBytes = 128 * 1024;
  static const _readFileChunkTimeout = Duration(seconds: 25);

  /// Downloads a file sent by the remote agent in 128 KB chunks into a local cache file.
  /// Never throws; returns null on disconnect, timeout, or I/O error.
  Future<File?> downloadFile(
    AgentFileItem item, {
    void Function(int received, int total)? onProgress,
  }) async {
    final listeners = onProgress == null ? null : (_fileProgress[item.fileId] ??= []);
    listeners?.add(onProgress!);
    final existing = _fileDownloads[item.fileId];
    if (existing != null) {
      return existing.whenComplete(() => listeners?.remove(onProgress));
    }
    final future = _downloadFileImpl(item).whenComplete(() {
      _fileDownloads.remove(item.fileId);
      _fileProgress.remove(item.fileId);
    });
    _fileDownloads[item.fileId] = future;
    return future;
  }

  void _emitFileProgress(String fileId, int received, int total) {
    final listeners = _fileProgress[fileId];
    if (listeners == null || listeners.isEmpty) return;
    for (final cb in List<void Function(int, int)>.of(listeners)) {
      cb(received, total);
    }
  }

  Future<File?> _downloadFileImpl(AgentFileItem item) async {
    File? tmp;
    RandomAccessFile? raf;
    try {
      final root = await getTemporaryDirectory();
      final dir = Directory('${root.path}/agent_received_files/${_safePart(key.computer)}_${_safePart(key.session)}');
      final target = File('${dir.path}/${safeAgentCacheFileName(item.fileId, item.name)}');
      if (await target.exists()) {
        final len = await target.length();
        if (len > 0 && (item.size <= 0 || len == item.size)) return target;
      }
      final s = _session;
      if (s == null || s.isClosed || !s.host.has('agents.receiveFiles.v1')) return null;
      await dir.create(recursive: true);
      final partFile = tmp = File('${target.path}.part');
      raf = await partFile.open(mode: FileMode.write);
      var offset = 0;
      var total = item.size;
      while (true) {
        if (s.isClosed) throw const LinkCallError('closed');
        final r = await s
            .call('sessions.readFile', {
              'id': key.session,
              'fileId': item.fileId,
              'offset': offset,
              'maxBytes': _readFileChunkBytes,
            })
            .timeout(_readFileChunkTimeout);
        if (r is! Map) throw StateError('Invalid file chunk');
        if (r['size'] is num && (r['size'] as num).toInt() > 0) {
          total = (r['size'] as num).toInt();
        }
        final b64 = r['data'] is String ? r['data'] as String : '';
        final bytes = b64.isEmpty ? const <int>[] : base64Decode(b64);
        if (bytes.isNotEmpty) {
          await raf.writeFrom(bytes);
          offset += bytes.length;
          _emitFileProgress(item.fileId, offset, total);
        }
        final done = r['done'] == true || bytes.isEmpty;
        if (done) break;
      }
      await raf.close();
      raf = null;
      if (offset <= 0) {
        try {
          if (await partFile.exists()) await partFile.delete();
        } catch (_) {}
        return null;
      }
      if (await target.exists()) await target.delete();
      return await partFile.rename(target.path);
    } catch (_) {
      try {
        await raf?.close();
      } catch (_) {}
      try {
        if (tmp != null && await tmp.exists()) await tmp.delete();
      } catch (_) {}
      return null;
    }
  }

  /// Bypass on or off (`agents.acp.v2`): at once for an agent with a bypass mode; one that needs
  /// arguments stops between turns and starts with or without them on the next message.
  Future<bool> setBypass(bool on) => _call('sessions.bypass', {'on': on}, starts: true);

  Future<bool> close() => _call('sessions.close', const {});
}

final agentChatProvider = NotifierProvider.autoDispose.family<AgentChatController, AgentChatState, AgentChatKey>(
  AgentChatController.new,
);

/// Builds a filesystem-safe cache filename capped well below POSIX's 255-byte `NAME_MAX`
/// (leaving room for `.part`) while preserving any short extension.
String safeAgentCacheFileName(String fileId, String rawName) {
  final id = fileId.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
  final prefix = '${id.length > 32 ? id.substring(0, 32) : id}_';
  final cleaned = rawName.replaceAll(RegExp(r'[^A-Za-z0-9._\-\u4e00-\u9fff]+'), '_').replaceFirst(RegExp(r'^\.+'), '');
  final base = cleaned.isEmpty ? 'file' : cleaned;
  final dot = base.lastIndexOf('.');
  final hasExt = dot > 0 && base.length - dot <= 12;
  final ext = hasExt ? base.substring(dot) : '';
  final stem = hasExt ? base.substring(0, dot) : base;
  // Cap total UTF-8 bytes at 180 so `${name}.part` always fits in 255 bytes even on CJK names.
  final maxStemBytes = (180 - utf8.encode(prefix).length - utf8.encode(ext).length).clamp(8, 160);
  final out = StringBuffer();
  var used = 0;
  for (final rune in stem.runes) {
    final ch = String.fromCharCode(rune);
    final len = utf8.encode(ch).length;
    if (used + len > maxStemBytes) break;
    out.write(ch);
    used += len;
  }
  final finalStem = out.isEmpty ? 'file' : out.toString();
  return '$prefix$finalStem$ext';
}
