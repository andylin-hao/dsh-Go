// A voice call with a remote computer agent session (Claude Code, Codex, OpenCode, etc. over
// dsh-go-link): what the person says is sent as a prompt, streamed assistant replies are read aloud
// sentence by sentence, and barge-in cancels the running turn.

import 'dart:async';

import 'package:dsh_link/dsh_link.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../state/remote_agents_state.dart';
import 'voice_call.dart';

class AgentCallConversation implements CallConversation {
  AgentCallConversation(this._container, this._key);

  final ProviderContainer _container;
  final AgentChatKey _key;
  final _replies = StreamController<CallReply>.broadcast();
  ProviderSubscription<AgentChatState>? _sub;
  bool _disposed = false;

  /// Non-thought assistant items already present before the latest prompt.
  Set<String> _before = const {};
  bool _tracking = false;
  bool _sawBusy = false;
  String _last = '';
  Timer? _idle;

  @override
  Stream<CallReply> get replies => _replies.stream;

  @override
  bool get waiting {
    final state = _container.read(agentChatProvider(_key));
    return state.items.any((i) => i is AgentPermissionItem && !i.done);
  }

  void _ensureListening() {
    _sub ??= _container.listen<AgentChatState>(agentChatProvider(_key), (_, next) => _changed(next));
  }

  @override
  Future<bool> send(String text) async {
    if (_disposed) return false;
    _ensureListening();
    final state = _container.read(agentChatProvider(_key));
    if (!state.attached) return false;
    _before = {
      for (final item in state.items)
        if (item is AgentTextItem && !item.thought) item.key,
    };
    _tracking = true;
    _sawBusy = state.busy;
    _last = '';
    final ok = await _container.read(agentChatProvider(_key).notifier).send(text);
    if (!ok) {
      _tracking = false;
      return false;
    }
    if (_disposed) return true;
    _idle?.cancel();
    _idle = Timer(const Duration(seconds: 90), () {
      if (_tracking && !_sawBusy) _done();
    });
    // Check immediately in case status already flipped before send() returned.
    _changed(_container.read(agentChatProvider(_key)));
    return true;
  }

  void _changed(AgentChatState state) {
    if (!_tracking) return;
    if (state.busy) _sawBusy = true;
    final steps = [
      for (final item in state.items)
        if (item is AgentTextItem && !item.thought && !_before.contains(item.key) && item.text.trim().isNotEmpty)
          item.text.trim(),
    ];
    final text = steps.join('\n');
    if (text != _last && text.length >= _last.length) {
      _last = text;
      if (!_replies.isClosed) _replies.add(CallReply(text, done: false));
    }
    if (_sawBusy && !state.busy) _done();
  }

  void _done() {
    if (!_tracking) return;
    _tracking = false;
    _idle?.cancel();
    if (!_replies.isClosed) _replies.add(CallReply(_last, done: true));
  }

  @override
  Future<void> interrupt() async {
    _tracking = false;
    _idle?.cancel();
    if (_container.read(agentChatProvider(_key)).busy) {
      await _container.read(agentChatProvider(_key).notifier).cancel();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _idle?.cancel();
    _sub?.close();
    _sub = null;
    unawaited(_replies.close());
  }
}
