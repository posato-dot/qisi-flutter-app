import 'package:flutter/material.dart';

import 'api.dart';
import 'offline_queue.dart';

class QuizPage extends StatefulWidget {
  final ApiClient api;
  final OfflineQueue queue;
  final String learnerId;
  final PathNode node;
  final VoidCallback onChanged;

  const QuizPage({
    super.key,
    required this.api,
    required this.queue,
    required this.learnerId,
    required this.node,
    required this.onChanged,
  });

  @override
  State<QuizPage> createState() => _QuizPageState();
}

class _QuizPageState extends State<QuizPage> {
  QuizQuestion? _quiz;
  bool _loading = true;
  ApiException? _error;
  bool _submitting = false;
  AnswerResult? _result;
  bool _queued = false;
  int _pendingCount = 0;
  int? _selected;

  @override
  void initState() {
    super.initState();
    _loadQuiz();
  }

  Future<void> _loadQuiz() async {
    setState(() {
      _loading = true;
      _error = null;
      _result = null;
      _queued = false;
      _selected = null;
      _submitting = false;
    });
    try {
      final q = await widget.api.fetchQuiz(widget.learnerId, widget.node.id);
      if (!mounted) return;
      setState(() {
        _quiz = q;
        _loading = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e;
        _loading = false;
      });
    }
  }

  Future<void> _submit(int optionIdx) async {
    final quiz = _quiz;
    if (quiz == null || _submitting || _result != null || _queued) return;
    setState(() {
      _submitting = true;
      _selected = optionIdx;
    });
    // 每次提交都带 client_id：在线直传与离线重放共用同一个幂等键
    final clientId = OfflineQueue.newClientId(widget.learnerId);
    try {
      final res = await widget.api.submitAnswer(
        learnerId: widget.learnerId,
        nodeId: widget.node.id,
        index: quiz.index,
        answer: optionIdx,
        clientId: clientId,
      );
      if (!mounted) return;
      setState(() {
        _result = res;
        _submitting = false;
      });
      widget.onChanged();
    } on ApiException catch (e) {
      if (e.isRetryable) {
        // 网络类失败：写入离线队列，等待联网后串行重放
        await widget.queue.enqueueAnswer(
          learnerId: widget.learnerId,
          nodeId: widget.node.id,
          index: quiz.index,
          answer: optionIdx,
          clientId: clientId,
        );
        final n = await widget.queue.queueLength();
        if (!mounted) return;
        setState(() {
          _queued = true;
          _pendingCount = n;
          _submitting = false;
        });
        widget.onChanged();
      } else {
        if (!mounted) return;
        setState(() {
          _submitting = false;
          _selected = null;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('提交失败：$e'), behavior: SnackBarBehavior.floating),
        );
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _selected = null;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('提交失败：$e'), behavior: SnackBarBehavior.floating),
      );
    }
  }

  String _letter(int i) => String.fromCharCode(65 + i);

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;
    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(widget.node.title,
                style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
            Text(widget.node.id,
                style: const TextStyle(fontSize: 11, color: Colors.black54, fontWeight: FontWeight.w400)),
          ],
        ),
        actions: [
          if (_queued)
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: Center(
                child: Badge(
                  label: Text('$_pendingCount'),
                  backgroundColor: const Color(0xFFEA580C),
                  child: const Icon(Icons.cloud_upload_outlined),
                ),
              ),
            ),
        ],
      ),
      body: _buildBody(primary),
    );
  }

  Widget _buildBody(Color primary) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null && _quiz == null) {
      return _buildLoadError();
    }
    final quiz = _quiz!;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      children: [
        Row(
          children: [
            Chip(
              label: Text('题目 ${quiz.index + 1} / ${quiz.total}',
                  style: const TextStyle(fontSize: 12)),
              visualDensity: VisualDensity.compact,
              backgroundColor: primary.withValues(alpha: 0.08),
              side: BorderSide.none,
            ),
            const Spacer(),
            Text('掌握度 ${(widget.node.mastery * 100).round()}%',
                style: const TextStyle(fontSize: 12, color: Colors.black54)),
          ],
        ),
        const SizedBox(height: 12),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: const Color(0xFFE5E9F2)),
          ),
          child: Text(
            quiz.question,
            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700, height: 1.45),
          ),
        ),
        const SizedBox(height: 14),
        ...List.generate(quiz.options.length, (i) => _buildOption(i, quiz)),
        const SizedBox(height: 12),
        if (_submitting)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 8),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
                SizedBox(width: 8),
                Text('正在提交…', style: TextStyle(fontSize: 12, color: Colors.black54)),
              ],
            ),
          ),
        if (_result != null) _buildResultCard(_result!, quiz),
        if (_queued) _buildQueuedCard(),
      ],
    );
  }

  Widget _buildLoadError() {
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 40, 20, 24),
      children: [
        const Icon(Icons.cloud_off, size: 44, color: Color(0xFFDC2626)),
        const SizedBox(height: 10),
        const Center(
          child: Text('无法获取题目',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
        ),
        const SizedBox(height: 6),
        Text('${_error ?? ''}',
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 12, color: Colors.black54)),
        const SizedBox(height: 6),
        const Center(
          child: Text('获取题目需要联网，请检查后端与网络后重试',
              style: TextStyle(fontSize: 12, color: Colors.black54)),
        ),
        const SizedBox(height: 16),
        Center(
          child: FilledButton.icon(
            onPressed: _loadQuiz,
            icon: const Icon(Icons.refresh, size: 18),
            label: const Text('重试'),
          ),
        ),
      ],
    );
  }

  Widget _buildOption(int i, QuizQuestion quiz) {
    final res = _result;
    final selected = _selected == i;
    Color border = const Color(0xFFE5E9F2);
    Color bg = Colors.white;
    Color fg = Colors.black87;
    IconData? trailing;

    if (_queued) {
      if (selected) {
        border = const Color(0xFFF59E0B);
        bg = const Color(0xFFFFFBEB);
        trailing = Icons.cloud_off;
      }
    } else if (res != null) {
      if (i == res.correctAnswer) {
        border = const Color(0xFF16A34A);
        bg = const Color(0xFFF0FDF4);
        fg = const Color(0xFF166534);
        trailing = Icons.check_circle;
      } else if (selected) {
        border = const Color(0xFFDC2626);
        bg = const Color(0xFFFEF2F2);
        fg = const Color(0xFF991B1B);
        trailing = Icons.cancel;
      }
    } else if (selected && _submitting) {
      border = Theme.of(context).colorScheme.primary;
      bg = Theme.of(context).colorScheme.primary.withValues(alpha: 0.05);
    }

    final enabled = !_submitting && res == null && !_queued;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: bg,
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: enabled ? () => _submit(i) : null,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: border, width: trailing != null ? 1.6 : 1),
            ),
            child: Row(
              children: [
                Container(
                  width: 28,
                  height: 28,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: border == const Color(0xFFE5E9F2)
                        ? const Color(0xFFF1F5F9)
                        : border.withValues(alpha: 0.15),
                    shape: BoxShape.circle,
                  ),
                  child: Text(_letter(i),
                      style: TextStyle(
                          fontSize: 13, fontWeight: FontWeight.w800, color: fg)),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(quiz.options[i],
                      style: TextStyle(fontSize: 15, color: fg, fontWeight: FontWeight.w500)),
                ),
                if (trailing != null) Icon(trailing, size: 20, color: border),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildResultCard(AnswerResult res, QuizQuestion quiz) {
    final ok = res.correct;
    final color = ok ? const Color(0xFF16A34A) : const Color(0xFFDC2626);
    final bg = ok ? const Color(0xFFF0FDF4) : const Color(0xFFFEF2F2);
    final border = ok ? const Color(0xFF86EFAC) : const Color(0xFFFECACA);
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(ok ? Icons.check_circle : Icons.cancel, color: color, size: 22),
              const SizedBox(width: 8),
              Text(ok ? '回答正确' : '回答错误',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: color)),
              const Spacer(),
              if (res.duplicate)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(color: const Color(0xFFCBD5E1)),
                  ),
                  child: const Text('duplicate: true（未重复计分）',
                      style: TextStyle(fontSize: 10, color: Colors.black54)),
                ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            '正确答案：${_letter(res.correctAnswer)}. ${quiz.options[res.correctAnswer]}',
            style: const TextStyle(fontSize: 13, color: Colors.black87),
          ),
          const SizedBox(height: 4),
          Text(
            '掌握度更新为 ${(res.mastery * 100).round()}% · 累计作答 ${res.attempts} 次',
            style: const TextStyle(fontSize: 13, color: Colors.black87),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              FilledButton.icon(
                onPressed: _loadQuiz,
                icon: const Icon(Icons.arrow_forward, size: 18),
                label: const Text('下一题'),
              ),
              const SizedBox(width: 10),
              OutlinedButton(
                onPressed: () => Navigator.of(context).pop(true),
                child: const Text('返回首页'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildQueuedCard() {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFFFFFBEB),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFFFCD34D)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Row(
            children: [
              Icon(Icons.cloud_off, color: Color(0xFFB45309), size: 20),
              SizedBox(width: 8),
              Expanded(
                child: Text('已离线保存，联网后自动同步',
                    style: TextStyle(
                        fontSize: 15, fontWeight: FontWeight.w800, color: Color(0xFF92400E))),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text('待同步 $_pendingCount 条（顶栏角标同步更新）',
              style: const TextStyle(fontSize: 13, color: Color(0xFF92400E))),
          const SizedBox(height: 4),
          const Text('答案已写入本地队列，恢复网络后会按入队顺序带 client_id 重放，重复提交不会重复计分。',
              style: TextStyle(fontSize: 11, color: Colors.black54)),
          const SizedBox(height: 12),
          Row(
            children: [
              FilledButton(
                onPressed: () => Navigator.of(context).pop(true),
                child: const Text('返回首页'),
              ),
              const SizedBox(width: 10),
              OutlinedButton(
                onPressed: () => _loadQuiz(),
                child: const Text('再试一次'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
