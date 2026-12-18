import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:qisi_app/api.dart';
import 'package:qisi_app/local_backend.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
  });

  test('内置题库：8 个知识点、选项旋转与后端一致', () async {
    final api = ApiClient(baseUrl: 'local');
    final path = await api.fetchPath('u_1001');
    expect(path.length, 8);
    expect(path.first.id, 'series_intro');
    expect(path.first.mastery, closeTo(0.30, 1e-9));

    final q = await api.fetchQuiz('u_1001', 'series_intro');
    expect(q.index, 0);
    expect(q.total, 3);
    // 原始选项 ['1','2','1/2','发散']，shift=1 → 正确答案 '1' 移到下标 1
    expect(q.options, ['发散', '1', '2', '1/2']);
  });

  test('判分、掌握度、幂等去重与持久化', () async {
    final api = ApiClient(baseUrl: 'local');
    final q = await api.fetchQuiz('u_test', 'series_intro');
    final correctIdx = q.options.indexOf('1');

    final r1 = await api.submitAnswer(
      learnerId: 'u_test', nodeId: 'series_intro', index: 0, answer: correctIdx, clientId: 'cid-a');
    expect(r1.duplicate, false);
    expect(r1.correct, true);
    expect(r1.correctAnswer, correctIdx);
    expect(r1.mastery, closeTo(0.50, 1e-9));
    expect(r1.attempts, 1);

    // 同 client_id 重放：duplicate=true，不再计分
    final r2 = await api.submitAnswer(
      learnerId: 'u_test', nodeId: 'series_intro', index: 0, answer: correctIdx, clientId: 'cid-a');
    expect(r2.duplicate, true);
    expect(r2.attempts, 1);

    // 答错一次：0.50 - 0.08 = 0.42；下一题下标前进
    final r3 = await api.submitAnswer(
      learnerId: 'u_test', nodeId: 'series_intro', index: 1, answer: 0, clientId: 'cid-b');
    expect(r3.correct, false);
    expect(r3.mastery, closeTo(0.42, 1e-9));
    expect(r3.attempts, 2);

    final path = await api.fetchPath('u_test');
    expect(path.first.attempts, 2);
    expect(path.first.correct, 1);

    // 未知知识点 → 404 业务错误（不可重试）
    await expectLater(
      api.submitAnswer(learnerId: 'u_test', nodeId: 'nope', index: 0, answer: 0),
      throwsA(isA<ApiException>().having((e) => e.code, 'code', 404).having((e) => e.isRetryable, 'retryable', false)),
    );
  });

  test('LocalBackend 直接调用与 ApiClient 等价', () async {
    final lb = LocalBackend();
    expect(await lb.ping(), true);
    final nodes = await lb.fetchPath('u_x');
    expect(nodes.map((e) => e.id).toList(), LocalBackend.knowledge.map((e) => e.id).toList());
  });
}
