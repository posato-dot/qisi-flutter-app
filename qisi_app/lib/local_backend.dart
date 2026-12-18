import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'api.dart';

/// 内置本地后端：把后端的数据与判分逻辑打包进 APP，不依赖任何服务器。
/// 手机用自己的网络（甚至飞行模式）都能完整答题，进度存在本机 SharedPreferences。
/// 与 backend/main.py 的题库、选项旋转、掌握度公式、client_id 幂等保持一致。
class LocalBackend {
  static const String _stateKey = 'qisi_local_state_v1';
  static const double initialMastery = 0.30;

  static const List<List<String>> _rawOptions = [
    ['1', '2', '1/2', '发散'],
    ['|r| < 1', '|r| ≤ 1', 'r > 1', '对任意 r 都收敛'],
    ['a_n → 0', 'a_n 单调递减', 'a_n > 0', 'Σ|a_n| 收敛'],
    ['2', '1', '3/2', '发散'],
    ['2', '3', '1', '3/2'],
    ['4/3', '2', '1', '3/4'],
    ['p > 1', 'p ≥ 1', 'p < 1', 'p > 0'],
    ['发散', '收敛', '条件收敛', '绝对收敛'],
    ['收敛', '发散', '条件收敛', '无法判断'],
    ['绝对收敛', '发散', '无法判断', '条件收敛'],
    ['|a_n| 单调递减且趋于 0', 'a_n 单调递增', 'a_n 不趋于 0', '级数绝对收敛'],
    ['发散', '绝对收敛', '条件收敛', '无法判断'],
    ['条件收敛', '绝对收敛', '发散', '无法判断'],
    ['绝对收敛', '条件收敛', '发散', '无法判断'],
    ['ln 2', '1', 'π/4', '1/2'],
    ['一定收敛', '可能发散', '一定发散', '不确定'],
    ['绝对收敛蕴含收敛', '收敛蕴含绝对收敛', '两者等价', '互不相关'],
    ['绝对收敛', '条件收敛', '发散', '无法判断'],
    ['1', '2', '0', '∞'],
    ['绝对收敛', '条件收敛', '发散', '不确定'],
    ['1', '2', '0', '∞'],
    ['1/n!', '1/n', 'n!', '1/2^n'],
    ['奇次幂项', '偶次幂项', '所有次幂项', '常数项'],
    ['(-1, 1]', '(-1, 1)', '[-1, 1]', '(0, 1)'],
  ];

  static const List<List<String>> _rawStems = [
    ['级数 Σ 1/(n(n+1)) 的和是？', '几何级数 Σ r^n 收敛的条件是？', '若级数 Σ a_n 收敛，则通项 a_n 一定满足？'],
    ['Σ_{n=0}^{∞} (1/2)^n = ?', 'Σ_{n=1}^{∞} (2/3)^n = ?', 'Σ_{n=0}^{∞} (1/4)^n = ?'],
    ['p-级数 Σ 1/n^p 收敛当且仅当？', '级数 Σ 1/n 是？', '级数 Σ 1/n² 是？'],
    ['比值判别法中，若极限 ρ < 1，则级数？', '交错级数的莱布尼茨判别法要求？', '根值判别法（柯西判别法）中，若极限 ρ > 1，则级数？'],
    ['级数 Σ (-1)^{n+1}/n 是？', '级数 Σ (-1)^{n+1}/n² 是？', '交错调和级数 Σ (-1)^{n+1}/n 的和是？'],
    ['若 Σ|a_n| 收敛，则 Σ a_n？', '绝对收敛与普通收敛的关系是？', '级数 Σ (-1)^n / n! 是？'],
    ['幂级数 Σ x^n 的收敛半径 R = ?', '在收敛半径 R 内（|x| < R），幂级数？', '幂级数 Σ x^n / n 的收敛半径是？'],
    ['e^x 在 x=0 的泰勒展开中 x^n 的系数是？', 'sin x 的麦克劳林级数只含？', 'ln(1+x) 的麦克劳林级数收敛区间是？'],
  ];

  static const List<String> _nodeIds = [
    'series_intro', 'geometric_series', 'p_series', 'convergence_test',
    'alternating_series', 'absolute_convergence', 'power_series', 'taylor_series',
  ];

  static const List<String> _nodeTitles = [
    '级数入门', '几何级数', 'p-级数', '审敛法',
    '交错级数', '绝对收敛', '幂级数', '泰勒级数',
  ];

  static const List<int> _shifts = [1, 2, 3, 0, 2, 1, 3, 1, 0, 2, 1, 3, 2, 0, 1, 3, 2, 1, 0, 3, 1, 2, 0, 1];

  /// 与 backend/main.py 相同的选项旋转：正确答案不总在 A
  static final List<LocalNode> knowledge = _buildKnowledge();

  static List<LocalNode> _buildKnowledge() {
    final nodes = <LocalNode>[];
    var k = 0;
    for (var n = 0; n < _nodeIds.length; n++) {
      final items = <LocalItem>[];
      for (var i = 0; i < 3; i++) {
        final raw = _rawOptions[k];
        final s = _shifts[k % _shifts.length];
        k++;
        final len = raw.length;
        final opts = List<String>.generate(len, (j) => raw[(j - s + len) % len]);
        items.add(LocalItem(stem: _rawStems[n][i], options: opts, answer: s % len));
      }
      nodes.add(LocalNode(id: _nodeIds[n], title: _nodeTitles[n], items: items));
    }
    return nodes;
  }

  static LocalNode? _node(String id) {
    for (final n in knowledge) {
      if (n.id == id) return n;
    }
    return null;
  }

  Map<String, dynamic> _state = {'learners': <String, dynamic>{}, 'dedup': <String, dynamic>{}};
  bool _loaded = false;

  Future<void> _ensureLoaded() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final sp = await SharedPreferences.getInstance();
      final raw = sp.getString(_stateKey);
      if (raw != null && raw.isNotEmpty) {
        final j = jsonDecode(raw);
        if (j is Map) {
          _state = {
            'learners': Map<String, dynamic>.from((j['learners'] as Map?) ?? {}),
            'dedup': Map<String, dynamic>.from((j['dedup'] as Map?) ?? {}),
          };
        }
      }
    } catch (_) {}
  }

  Future<void> _save() async {
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setString(_stateKey, jsonEncode(_state));
    } catch (_) {}
  }

  Map<String, dynamic> _nodeState(String learnerId, String nodeId) {
    final learners = _state['learners'] as Map<String, dynamic>;
    final learner = learners.putIfAbsent(learnerId, () => <String, dynamic>{});
    final map = learner as Map<String, dynamic>;
    final st = map[nodeId];
    if (st is Map) return Map<String, dynamic>.from(st);
    final fresh = <String, dynamic>{
      'attempts': 0,
      'correct': 0,
      'mastery': initialMastery,
      'events': <dynamic>[],
    };
    map[nodeId] = fresh;
    return fresh;
  }

  void _putNodeState(String learnerId, String nodeId, Map<String, dynamic> st) {
    final learners = _state['learners'] as Map<String, dynamic>;
    final learner = learners.putIfAbsent(learnerId, () => <String, dynamic>{});
    (learner as Map<String, dynamic>)[nodeId] = st;
  }

  static double _round3(double v) => (v * 1000).round() / 1000;

  Future<bool> ping() async => true;

  Future<List<PathNode>> fetchPath(String learnerId) async {
    await _ensureLoaded();
    final out = <PathNode>[];
    for (final node in knowledge) {
      final st = _nodeState(learnerId, node.id);
      final attempts = (st['attempts'] as num?)?.toInt() ?? 0;
      out.add(PathNode(
        id: node.id,
        title: node.title,
        mastery: _round3((st['mastery'] as num?)?.toDouble() ?? initialMastery),
        attempts: attempts,
        correct: (st['correct'] as num?)?.toInt() ?? 0,
        total: node.items.length,
        nextIndex: attempts % node.items.length,
      ));
    }
    await _save();
    return out;
  }

  Future<QuizQuestion> fetchQuiz(String learnerId, String nodeId) async {
    await _ensureLoaded();
    final node = _node(nodeId);
    if (node == null) {
      throw ApiException.http(404, '未知知识点: $nodeId');
    }
    final st = _nodeState(learnerId, nodeId);
    final idx = ((st['attempts'] as num?)?.toInt() ?? 0) % node.items.length;
    final item = node.items[idx];
    return QuizQuestion(
      index: idx,
      question: item.stem,
      options: List<String>.from(item.options),
      total: node.items.length,
    );
  }

  Future<AnswerResult> submitAnswer({
    required String learnerId,
    required String nodeId,
    required int index,
    required int answer,
    String? clientId,
  }) async {
    await _ensureLoaded();
    final node = _node(nodeId);
    if (node == null) {
      throw ApiException.http(404, '未知知识点: $nodeId');
    }
    if (index < 0 || index >= node.items.length) {
      throw ApiException.http(422, 'index 越界: $index');
    }
    final item = node.items[index];
    if (answer < 0 || answer >= item.options.length) {
      throw ApiException.http(422, 'answer 越界: $answer');
    }

    final dedup = _state['dedup'] as Map<String, dynamic>;
    if (clientId != null && clientId.isNotEmpty && dedup[clientId] is Map) {
      final first = Map<String, dynamic>.from(dedup[clientId] as Map);
      return AnswerResult(
        duplicate: true,
        correct: first['correct'] == true,
        correctAnswer: (first['correct_answer'] as num?)?.toInt() ?? 0,
        mastery: (first['mastery'] as num?)?.toDouble() ?? initialMastery,
        attempts: (first['attempts'] as num?)?.toInt() ?? 0,
      );
    }

    final st = _nodeState(learnerId, nodeId);
    var mastery = (st['mastery'] as num?)?.toDouble() ?? initialMastery;
    final correct = answer == item.answer;
    if (correct) {
      mastery = (mastery + 0.20).clamp(0.0, 1.0);
      st['correct'] = ((st['correct'] as num?)?.toInt() ?? 0) + 1;
    } else {
      mastery = (mastery - 0.08).clamp(0.05, 1.0);
    }
    final attempts = ((st['attempts'] as num?)?.toInt() ?? 0) + 1;
    st['mastery'] = mastery;
    st['attempts'] = attempts;
    final events = List<dynamic>.from((st['events'] as List?) ?? const []);
    events.add({
      'ts': DateTime.now().millisecondsSinceEpoch,
      'index': index,
      'answer': answer,
      'correct': correct,
      'client_id': clientId,
    });
    st['events'] = events;
    _putNodeState(learnerId, nodeId, st);

    final resp = <String, dynamic>{
      'duplicate': false,
      'correct': correct,
      'correct_answer': item.answer,
      'mastery': _round3(mastery),
      'attempts': attempts,
      'client_id': clientId,
    };
    if (clientId != null && clientId.isNotEmpty) {
      dedup[clientId] = Map<String, dynamic>.from(resp);
    }
    await _save();
    return AnswerResult.fromJson(resp);
  }
}

class LocalNode {
  final String id;
  final String title;
  final List<LocalItem> items;
  const LocalNode({required this.id, required this.title, required this.items});
}

class LocalItem {
  final String stem;
  final List<String> options;
  final int answer;
  const LocalItem({required this.stem, required this.options, required this.answer});
}
