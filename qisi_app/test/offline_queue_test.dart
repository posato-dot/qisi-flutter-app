import 'package:flutter_test/flutter_test.dart';
import 'package:qisi_app/api.dart';
import 'package:qisi_app/offline_queue.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 假 API：可配置为成功 / 网络失败 / 4xx 业务失败
class FakeApi extends ApiClient {
  final List<String> calls = [];
  int mode = 0; // 0=成功 1=网络失败 2=404

  FakeApi() : super(baseUrl: 'http://fake');

  @override
  Future<bool> ping() async => true;

  @override
  Future<AnswerResult> submitAnswer({
    required String learnerId,
    required String nodeId,
    required int index,
    required int answer,
    String? clientId,
    int timeoutSec = 8,
  }) async {
    if (mode == 1) throw const ApiException.network('offline');
    if (mode == 2) throw const ApiException.http(404, '未知知识点');
    calls.add(clientId ?? '');
    return AnswerResult(
      duplicate: calls.length > 1,
      correct: answer == 0,
      correctAnswer: 0,
      mastery: 0.5,
      attempts: calls.length,
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('入队：写入 qisi_offline_answers_v1 且字段完整', () async {
    final api = FakeApi();
    final q = OfflineQueue(api);
    final item = await q.enqueueAnswer(
      learnerId: 'u_1001',
      nodeId: 'convergence_test',
      index: 1,
      answer: 2,
      clientId: 'cid-a',
    );
    expect(item['status'], 'pending');
    expect(item['ts'], isA<int>());
    expect(await q.queueLength(), 1);
    final saved = await q.getQueue();
    expect(saved.first['index'], 1);
    expect(saved.first['answer'], 2);
    expect(saved.first['attempts'], 0);
  });

  test('同步成功：出队 + done 记录 client_id', () async {
    final api = FakeApi();
    final q = OfflineQueue(api);
    await q.enqueueAnswer(
        learnerId: 'u_1001', nodeId: 'p_series', index: 0, answer: 1, clientId: 'cid-b');
    final res = await q.flushQueue();
    expect(res.success, 1);
    expect(await q.queueLength(), 0);
    expect((await q.getDone()).contains('cid-b'), isTrue);
    expect(api.calls, ['cid-b']);
  });

  test('done 去重：同 client_id 再次入队被跳过', () async {
    final api = FakeApi();
    final q = OfflineQueue(api);
    await q.enqueueAnswer(
        learnerId: 'u_1001', nodeId: 'p_series', index: 0, answer: 1, clientId: 'cid-c');
    await q.flushQueue();
    final skipped = await q.enqueueAnswer(
        learnerId: 'u_1001', nodeId: 'p_series', index: 0, answer: 1, clientId: 'cid-c');
    expect(skipped['skipped'], isTrue);
    expect(await q.queueLength(), 0);
  });

  test('4xx 业务失败：标 failed 保留，不自动重试', () async {
    final api = FakeApi()..mode = 2;
    final q = OfflineQueue(api);
    await q.enqueueAnswer(
        learnerId: 'u_1001', nodeId: 'bad_node', index: 0, answer: 1, clientId: 'cid-d');
    final res = await q.flushQueue();
    expect(res.failed, 1);
    expect(api.calls, isEmpty);
    final saved = await q.getQueue();
    expect(saved.length, 1);
    expect(saved.first['status'], 'failed');
    expect(saved.first['error'].toString(), contains('404'));
  });

  test('网络失败：保持 pending 下次再试', () async {
    final api = FakeApi()..mode = 1;
    final q = OfflineQueue(api);
    await q.enqueueAnswer(
        learnerId: 'u_1001', nodeId: 'taylor_series', index: 0, answer: 1, clientId: 'cid-e');
    final res = await q.flushQueue();
    expect(res.kept, 1);
    final saved = await q.getQueue();
    expect(saved.first['status'], 'pending');
    api.mode = 0;
    final res2 = await q.flushQueue();
    expect(res2.success, 1);
    expect(await q.queueLength(), 0);
  });

  test('按 ts 升序串行重放', () async {
    final api = FakeApi();
    final q = OfflineQueue(api);
    // 手动写入乱序的三条
    final sp = await SharedPreferences.getInstance();
    await sp.setStringList(kQueueKey, [
      '{"client_id":"c3","learner_id":"u_1001","node_id":"p_series","index":0,"answer":1,"ts":3000,"status":"pending","attempts":0}',
      '{"client_id":"c1","learner_id":"u_1001","node_id":"p_series","index":0,"answer":1,"ts":1000,"status":"pending","attempts":0}',
      '{"client_id":"c2","learner_id":"u_1001","node_id":"p_series","index":0,"answer":1,"ts":2000,"status":"pending","attempts":0}',
    ]);
    await q.flushQueue();
    expect(api.calls, ['c1', 'c2', 'c3']);
  });
}
