import 'dart:async';
import 'any_harness.dart';
import 'goose_acp.dart';
import 'secure_channel.dart';

/// The caller authenticates the paired peer and excludes relayed connections.
/// Do not retry a prompt once delivered: an action may already have run.
Future<String> sendAnyTask(
    SecureChannel channel,
    String prompt,
    String effort,
    AnyCancellation token,
    void Function(String) delta,
    void Function(String) tool,
    AskPermission ask) async {
  token.check();
  token.onStop = () {
    unawaited(channel
        .sendJson('anyCancel', const {})
        .catchError((_) {})
        .whenComplete(channel.socket.destroy));
  };
  try {
    await channel.sendJson('anyTask', {'prompt': prompt, 'effort': effort});
    final text = StringBuffer();
    while (true) {
      final event = await channel.read(timeout: const Duration(minutes: 5));
      token.check();
      final value = event.header['text'] as String? ?? '';
      switch (event.type) {
        case 'anyText':
          text.write(value);
          delta(value);
        case 'anyUsage':
          final parts = value.split(',');
          if (parts.length == 4) {
            final total = int.tryParse(parts[0]);
            final output = int.tryParse(parts[1]);
            final prompt = int.tryParse(parts[2]);
            final cached = int.tryParse(parts[3]);
            if (total != null && output != null) {
              token.onUsage?.call(total, output);
              token.onUsageDetail?.call(
                totalTokens: total,
                completionTokens: output,
                promptTokens: prompt != null && prompt >= 0 ? prompt : null,
                cachedTokens: cached != null && cached >= 0 ? cached : null,
              );
            }
          } else if (parts.length == 2) {
            final total = int.tryParse(parts.first);
            final output = int.tryParse(parts.last);
            if (total != null && output != null) {
              token.onUsage?.call(total, output);
            }
          }
        case 'anyThought':
          token.onThought?.call(value);
        case 'anyTool':
          tool(value);
        case 'anyAsk':
          final approved = await ask(value);
          token.check();
          await channel.sendJson(
              'anyDecision', {'id': event.header['id'], 'approved': approved});
        case 'anyDone':
          return text.isEmpty ? value : text.toString();
        case 'anyError':
          throw StateError(value);
        default:
          throw const FormatException('无法识别的电脑响应');
      }
    }
  } finally {
    token.onStop = null;
    await channel.close();
  }
}

typedef RemoteRunner = Future<String> Function(
    String prompt,
    String effort,
    AnyCancellation token,
    void Function(String) delta,
    void Function(String) tool,
    AskPermission ask);

Future<void> serveAnyTask(
    SecureChannel channel, Json data, RemoteRunner run) async {
  final prompt = data['prompt'];
  if (prompt is! String || prompt.trim().isEmpty || prompt.length > 64000) {
    return;
  }
  final token = AnyCancellation();
  final pending = <int, Completer<bool>>{};
  var seq = 0;
  var done = false;
  Future<void> sent = Future.value();
  void send(String type, String text, [int? id]) {
    if (done || token.stopped) return;
    sent = sent
        .then((_) =>
            channel.sendJson(type, {'text': text, if (id != null) 'id': id}))
        .catchError((Object e) {
      token.stop();
      channel.socket.destroy();
    });
  }

  Future<void> decisions() async {
    try {
      while (!done) {
        final e = await channel.read(timeout: const Duration(minutes: 10));
        if (e.type == 'anyCancel') {
          token.stop();
          break;
        }
        if (e.type != 'anyDecision') break;
        pending.remove(e.header['id'])?.complete(e.header['approved'] == true);
      }
    } catch (_) {
    } finally {
      if (!done) token.stop();
      for (final c in pending.values) {
        if (!c.isCompleted) c.complete(false);
      }
    }
  }

  unawaited(decisions());
  token.onUsage = (total, output) => send('anyUsage', '$total,$output');
  token.onUsageDetail = (
          {required int totalTokens,
          required int completionTokens,
          int? promptTokens,
          int? cachedTokens}) =>
      send('anyUsage',
          '$totalTokens,$completionTokens,${promptTokens ?? -1},${cachedTokens ?? -1}');
  token.onThought = (s) {
    if (s.isNotEmpty) send('anyThought', s);
  };
  try {
    final answer = await run(prompt, data['effort'] as String? ?? 'auto', token,
        (s) => send('anyText', s), (s) => send('anyTool', s), (s) async {
      final id = ++seq;
      final c = pending[id] = Completer<bool>();
      send('anyAsk', s, id);
      return c.future
          .timeout(const Duration(minutes: 2), onTimeout: () => false);
    });
    send('anyDone', answer.length < 16000 ? answer : '已完成');
  } catch (_) {
    send('anyError', '电脑未执行或执行中断，请在电脑端检查授权、模型与连接。');
  } finally {
    await sent;
    done = true;
  }
}
