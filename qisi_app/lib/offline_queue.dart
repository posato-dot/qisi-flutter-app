import 'dart:convert';
import 'dart:math';

import 'package:shared_preferences/shared_preferences.dart';

import 'api.dart';

/// 与指南 localStorage 键名保持一致
const String kQueueKey = 'qisi_offline_answers_v1';
const String kDoneKey = 'qisi_offline_done_v1';
const int kDoneLimit = 200;

class FlushResult {
  final int success;
  final int failed;
  final int kept;

  const FlushResult({this.success = 0, this.failed = 0, this.kept = 0});

  int get total => success + failed + kept;
}

/// 离线答题队列：SharedPreferences 持久化 + ts 升序串行重放 + client_id 幂等
class OfflineQueue {
  final ApiClient api;
  OfflineQueue(this.api);

  bool _flushing = false;

  static String newClientId(String learnerId) {
    final ts = DateTime.now().millisecondsSinceEpoch;
    final rand = Random().nextInt(0x7fffffff).toRadixString(36).padLeft(5, '0');
    return '${learnerId}_${ts}_$rand';
  }

  Future<List<Map<String, dynamic>>> getQueue() async {
    final sp = await SharedPreferences.getInstance();
    final raw = sp.getStringList(kQueueKey) ?? const <String>[];
    final out = <Map<String, dynamic>>[];
    for (final s in raw) {
      try {
        final v = jsonDecode(s);
        if (v is Map<String, dynamic>) out.add(v);
      } catch (_) {}
    }
    out.sort((a, b) =>
        ((a['ts'] as num?)?.toInt() ?? 0).compareTo((b['ts'] as num?)?.toInt() ?? 0));
    return out;
  }

  Future<void> _writeQueue(List<Map<String, dynamic>> q) async {
    final sp = await SharedPreferences.getInstance();
    q.sort((a, b) =>
        ((a['ts'] as num?)?.toInt() ?? 0).compareTo((b['ts'] as num?)?.toInt() ?? 0));
    await sp.setStringList(kQueueKey, q.map((e) => jsonEncode(e)).toList());
  }

  /// 队列总条数（pending + failed），用于顶栏角标「待同步 N 条」
  Future<int> queueLength() async => (await getQueue()).length;

  Future<List<String>> getDone() async {
    final sp = await SharedPreferences.getInstance();
    return sp.getStringList(kDoneKey) ?? <String>[];
  }

  /// 断网/请求失败时入队。同 client_id 已在 done 或队列中则不重复加入。
  Future<Map<String, dynamic>> enqueueAnswer({
    required String learnerId,
    required String nodeId,
    required int index,
    required int answer,
    String? clientId,
  }) async {
    final sp = await SharedPreferences.getInstance();
    final done = sp.getStringList(kDoneKey) ?? <String>[];
    final id = clientId ?? newClientId(learnerId);
    if (done.contains(id)) {
      return {'client_id': id, 'skipped': true};
    }
    final q = await getQueue();
    for (final e in q) {
      if (e['client_id'] == id) return e;
    }
    final item = <String, dynamic>{
      'client_id': id,
      'learner_id': learnerId,
      'node_id': nodeId,
      'index': index,
      'answer': answer,
      'ts': DateTime.now().millisecondsSinceEpoch,
      'status': 'pending',
      'attempts': 0,
    };
    q.add(item);
    await _writeQueue(q);
    return item;
  }

  /// 按 ts 升序串行重放：
  /// - 2xx：出队并把 client_id 记入 done
  /// - 网络类失败（无状态码 / 5xx / 408 / 429）：保留 pending，下次再试
  /// - 业务类失败（4xx）：标 failed 保留待处理，不再自动重试
  Future<FlushResult> flushQueue() async {
    if (_flushing) return const FlushResult();
    _flushing = true;
    try {
      final sp = await SharedPreferences.getInstance();
      final q = await getQueue();
      if (q.isEmpty) return const FlushResult();

      final pending = q.where((e) => e['status'] != 'failed').length;
      final alreadyFailed = q.length - pending;
      if (pending == 0) {
        return FlushResult(failed: alreadyFailed);
      }

      // 先快速探活，避免离线时逐条等超时
      try {
        await api.ping();
      } on ApiException {
        return FlushResult(kept: pending, failed: alreadyFailed);
      }

      final done = List<String>.from(sp.getStringList(kDoneKey) ?? const <String>[]);
      final remaining = <Map<String, dynamic>>[];
      var success = 0;
      var failed = 0;
      var kept = 0;

      for (final item in q) {
        if (item['status'] == 'failed') {
          remaining.add(item);
          failed++;
          continue;
        }
        try {
          await api.submitAnswer(
            learnerId: item['learner_id'] as String,
            nodeId: item['node_id'] as String,
            index: (item['index'] as num).toInt(),
            answer: (item['answer'] as num).toInt(),
            clientId: item['client_id'] as String?,
          );
          success++;
          final id = item['client_id'];
          if (id is String) {
            done.remove(id);
            done.add(id);
          }
        } on ApiException catch (e) {
          item['attempts'] = ((item['attempts'] as num?)?.toInt() ?? 0) + 1;
          if (e.isRetryable) {
            kept++;
          } else {
            item['status'] = 'failed';
            item['error'] = e.toString();
            failed++;
          }
          remaining.add(item);
        }
      }

      final trimmed =
          done.length > kDoneLimit ? done.sublist(done.length - kDoneLimit) : done;
      await sp.setStringList(kDoneKey, trimmed);
      await _writeQueue(remaining);
      return FlushResult(success: success, failed: failed, kept: kept);
    } finally {
      _flushing = false;
    }
  }
}
