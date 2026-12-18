import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import 'local_backend.dart';

/// 后端地址：运行时由 --dart-define=API_BASE=... 注入
/// 默认 'local'：使用 APP 内置的本地题库与判分（不依赖任何服务器，手机用自己的网络即可）。
/// 如需连自建后端，传 --dart-define=API_BASE=http://<地址>:8000
const String kApiBase = String.fromEnvironment(
  'API_BASE',
  defaultValue: 'local',
);

const String kLearnerId = 'u_1001';

/// 统一错误对象，区分网络类失败与业务类失败（对应指南 err.network / err.status）
class ApiException implements Exception {
  final int? code;
  final String message;
  final bool network;

  const ApiException.network(this.message) : code = null, network = true;
  const ApiException.http(this.code, this.message) : network = false;

  /// 网络类失败（无状态码、5xx、408、429）可重试；4xx 业务失败不重试
  bool get isRetryable =>
      network || (code != null && (code! >= 500 || code == 408 || code == 429));

  @override
  String toString() => network ? message : 'HTTP $code: $message';
}

class PathNode {
  final String id;
  final String title;
  final double mastery;
  final int attempts;
  final int correct;
  final int total;
  final int nextIndex;

  const PathNode({
    required this.id,
    required this.title,
    required this.mastery,
    required this.attempts,
    required this.correct,
    required this.total,
    required this.nextIndex,
  });

  factory PathNode.fromJson(Map<String, dynamic> j) => PathNode(
        id: (j['id'] ?? '').toString(),
        title: (j['title'] ?? j['id'] ?? '').toString(),
        mastery: (j['mastery'] as num?)?.toDouble() ?? 0,
        attempts: (j['attempts'] as num?)?.toInt() ?? 0,
        correct: (j['correct'] as num?)?.toInt() ?? 0,
        total: (j['total'] as num?)?.toInt() ?? 0,
        nextIndex: (j['next_index'] as num?)?.toInt() ?? 0,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'mastery': mastery,
        'attempts': attempts,
        'correct': correct,
        'total': total,
        'next_index': nextIndex,
      };
}

class QuizQuestion {
  final int index;
  final String question;
  final List<String> options;
  final int total;

  const QuizQuestion({
    required this.index,
    required this.question,
    required this.options,
    required this.total,
  });
}

class AnswerResult {
  final bool duplicate;
  final bool correct;
  final int correctAnswer;
  final double mastery;
  final int attempts;

  const AnswerResult({
    required this.duplicate,
    required this.correct,
    required this.correctAnswer,
    required this.mastery,
    required this.attempts,
  });

  factory AnswerResult.fromJson(Map<String, dynamic> j) => AnswerResult(
        duplicate: j['duplicate'] == true,
        correct: j['correct'] == true,
        correctAnswer: (j['correct_answer'] as num?)?.toInt() ?? 0,
        mastery: (j['mastery'] as num?)?.toDouble() ?? 0,
        attempts: (j['attempts'] as num?)?.toInt() ?? 0,
      );
}

class ApiClient {
  final String baseUrl;
  final LocalBackend? _local;
  final http.Client _client = http.Client();

  ApiClient({String? baseUrl})
      : baseUrl = (baseUrl ?? kApiBase).replaceAll(RegExp(r'/+$'), ''),
        _local = ((baseUrl ?? kApiBase) == 'local' || (baseUrl ?? kApiBase).isEmpty)
            ? LocalBackend()
            : null;

  Future<dynamic> _request(
    String method,
    String path, {
    Map<String, dynamic>? body,
    Map<String, String>? query,
    int timeoutSec = 8,
  }) async {
    final uri = Uri.parse('$baseUrl$path').replace(queryParameters: query);
    try {
      late http.Response resp;
      const headers = {'Content-Type': 'application/json'};
      if (method == 'GET') {
        resp = await _client
            .get(uri, headers: headers)
            .timeout(Duration(seconds: timeoutSec));
      } else {
        resp = await _client
            .post(uri, headers: headers, body: jsonEncode(body ?? {}))
            .timeout(Duration(seconds: timeoutSec));
      }
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        return jsonDecode(utf8.decode(resp.bodyBytes));
      }
      var msg = 'HTTP ${resp.statusCode}';
      try {
        final j = jsonDecode(utf8.decode(resp.bodyBytes));
        if (j is Map && j['detail'] != null) msg = j['detail'].toString();
      } catch (_) {}
      throw ApiException.http(resp.statusCode, msg);
    } on ApiException {
      rethrow;
    } on TimeoutException {
      throw const ApiException.network('请求超时，请检查后端是否启动');
    } on SocketException catch (e) {
      throw ApiException.network('无法连接后端服务：${e.message}');
    } on http.ClientException catch (e) {
      throw ApiException.network('网络错误：${e.message}');
    } on FormatException {
      throw const ApiException.network('后端响应格式错误');
    }
  }

  Future<bool> ping() async {
    if (_local != null) return _local.ping();
    await _request('GET', '/api/health', timeoutSec: 2);
    return true;
  }

  Future<List<PathNode>> fetchPath(String learnerId) async {
    if (_local != null) return _local.fetchPath(learnerId);
    final j = await _request('GET', '/api/path', query: {'learner_id': learnerId});
    final list = (j['nodes'] as List?) ?? const [];
    return list
        .whereType<Map>()
        .map((e) => PathNode.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  Future<QuizQuestion> fetchQuiz(String learnerId, String nodeId) async {
    if (_local != null) return _local.fetchQuiz(learnerId, nodeId);
    final j = await _request('POST', '/api/quiz', body: {
      'learner_id': learnerId,
      'node_id': nodeId,
    });
    final q = Map<String, dynamic>.from(j['quiz'] as Map);
    return QuizQuestion(
      index: (q['index'] as num?)?.toInt() ?? 0,
      question: (q['question'] ?? '').toString(),
      options: ((q['options'] as List?) ?? const [])
          .map((e) => e.toString())
          .toList(),
      total: (q['total'] as num?)?.toInt() ?? 0,
    );
  }

  Future<AnswerResult> submitAnswer({
    required String learnerId,
    required String nodeId,
    required int index,
    required int answer,
    String? clientId,
    int timeoutSec = 8,
  }) async {
    if (_local != null) {
      return _local.submitAnswer(
        learnerId: learnerId,
        nodeId: nodeId,
        index: index,
        answer: answer,
        clientId: clientId,
      );
    }
    final j = await _request('POST', '/api/answer', timeoutSec: timeoutSec, body: {
      'learner_id': learnerId,
      'node_id': nodeId,
      'index': index,
      'answer': answer,
      if (clientId != null) 'client_id': clientId,
    });
    return AnswerResult.fromJson(Map<String, dynamic>.from(j as Map));
  }
}
