import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api.dart';
import 'offline_queue.dart';
import 'quiz_page.dart';

const String kSnapshotKey = 'qisi_path_snapshot_v1';
const String kLearnerKey = 'qisi_learner_id';

class HomePage extends StatefulWidget {
  final ApiClient api;
  final OfflineQueue queue;

  const HomePage({super.key, required this.api, required this.queue});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> with WidgetsBindingObserver {
  String _learnerId = kLearnerId;
  List<PathNode> _nodes = [];
  bool _loading = true;
  bool _fromSnapshot = false;
  String? _snapshotTime;
  String? _error;
  int _queueCount = 0;
  bool _syncing = false;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _restoreLearner();
    _refreshQueue();
    _loadPath();
    _sync(manual: false);
    // 每 15 秒：有待同步项就补发，离线且无数据就重试加载
    _timer = Timer.periodic(const Duration(seconds: 15), (_) {
      if (_queueCount > 0) {
        _sync(manual: false);
      } else if (_error != null) {
        _loadPath(silent: true);
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _sync(manual: false);
      _refreshQueue();
      if (_error != null) _loadPath(silent: true);
    }
  }

  Future<void> _restoreLearner() async {
    final sp = await SharedPreferences.getInstance();
    final saved = sp.getString(kLearnerKey);
    if (saved != null && saved.trim().isNotEmpty && mounted) {
      setState(() => _learnerId = saved.trim());
    }
  }

  Future<void> _refreshQueue() async {
    final n = await widget.queue.queueLength();
    if (mounted) setState(() => _queueCount = n);
  }

  Future<void> _loadPath({bool silent = false}) async {
    if (!silent && mounted) {
      setState(() {
        _loading = _nodes.isEmpty;
        _error = null;
      });
    }
    try {
      final nodes = await widget.api.fetchPath(_learnerId);
      final sp = await SharedPreferences.getInstance();
      final now = DateTime.now();
      final ts =
          '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';
      await sp.setString(
        kSnapshotKey,
        jsonEncode({
          'learner_id': _learnerId,
          'time': ts,
          'nodes': nodes.map((e) => e.toJson()).toList(),
        }),
      );
      if (!mounted) return;
      setState(() {
        _nodes = nodes;
        _loading = false;
        _fromSnapshot = false;
        _snapshotTime = null;
        _error = null;
      });
    } on ApiException catch (e) {
      String? snapTime;
      if (_nodes.isEmpty) {
        try {
          final sp = await SharedPreferences.getInstance();
          final raw = sp.getString(kSnapshotKey);
          if (raw != null) {
            final j = jsonDecode(raw) as Map<String, dynamic>;
            // 仅当快照属于当前学习者时展示
            if ((j['learner_id'] ?? _learnerId) == _learnerId) {
              final list = (j['nodes'] as List?) ?? const [];
              _nodes = list
                  .whereType<Map>()
                  .map((x) => PathNode.fromJson(Map<String, dynamic>.from(x)))
                  .toList();
              snapTime = (j['time'] ?? '').toString();
            }
          }
        } catch (_) {}
      }
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.toString();
        _fromSnapshot = _nodes.isNotEmpty;
        _snapshotTime = snapTime;
      });
    }
  }

  Future<void> _sync({bool manual = false}) async {
    if (_syncing) return;
    if (mounted) setState(() => _syncing = true);
    FlushResult res;
    try {
      res = await widget.queue.flushQueue();
    } on ApiException catch (e) {
      res = const FlushResult();
      if (manual && mounted) _toast('同步失败：$e');
    }
    await _refreshQueue();
    if (!mounted) return;
    setState(() => _syncing = false);

    if (res.success > 0) {
      _toast('离线答案同步：成功 ${res.success} 条'
          '${res.failed > 0 ? '，失败 ${res.failed} 条' : ''}'
          '${res.kept > 0 ? '，保留 ${res.kept} 条' : ''}');
      await _loadPath(silent: true);
    } else if (manual) {
      if (res.kept > 0) {
        _toast('暂时无法连接后端，${res.kept} 条已保留，稍后自动重试');
      } else if (res.failed > 0) {
        _toast('有 ${res.failed} 条失败项（4xx），已保留在队列中');
      } else {
        _toast('没有待同步的答案');
      }
    }
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(msg), behavior: SnackBarBehavior.floating));
  }

  void _onQuizChanged() {
    _loadPath(silent: true);
    _refreshQueue();
  }

  Future<void> _openQuiz(PathNode node) async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => QuizPage(
          api: widget.api,
          queue: widget.queue,
          learnerId: _learnerId,
          node: node,
          onChanged: _onQuizChanged,
        ),
      ),
    );
    _refreshQueue();
    _loadPath(silent: true);
  }

  Future<void> _shareReport() async {
    if (_nodes.isEmpty) {
      _toast('暂无可分享的学习数据');
      return;
    }
    final buf = StringBuffer('启思 · 学习报告\n学习者：$_learnerId\n');
    if (_fromSnapshot) buf.writeln('（离线快照${_snapshotTime == null ? '' : ' $_snapshotTime'}）');
    for (final n in _nodes) {
      buf.writeln(
          '· ${n.title}：掌握度 ${(n.mastery * 100).round()}%（作答 ${n.attempts} 次，答对 ${n.correct} 次）');
    }
    buf.writeln('—— 由启思 Android App 分享');
    try {
      await SharePlus.instance.share(
        ShareParams(text: buf.toString(), subject: '启思 · 学习报告'),
      );
    } catch (e) {
      _toast('调起系统分享失败：$e');
    }
  }

  Future<void> _editLearner() async {
    final ctrl = TextEditingController(text: _learnerId);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('切换学习者'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: 'learner_id',
            hintText: '例如 u_1001',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('确定')),
        ],
      ),
    );
    if (ok == true) {
      final id = ctrl.text.trim();
      if (id.isEmpty) return;
      final sp = await SharedPreferences.getInstance();
      await sp.setString(kLearnerKey, id);
      if (!mounted) return;
      setState(() {
        _learnerId = id;
        _nodes = [];
        _fromSnapshot = false;
        _snapshotTime = null;
        _error = null;
      });
      await _loadPath();
      await _sync(manual: false);
    }
  }

  Color _masteryColor(double m) {
    if (m >= 0.7) return const Color(0xFF16A34A);
    if (m >= 0.4) return const Color(0xFFD97706);
    return const Color(0xFFDC2626);
  }

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;
    return Scaffold(
      appBar: AppBar(
        toolbarHeight: 64,
        titleSpacing: 16,
        title: const Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('启思', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
            Text('个人学习智能体',
                style: TextStyle(fontSize: 11, color: Colors.black54, fontWeight: FontWeight.w400)),
          ],
        ),
        actions: [
          if (_queueCount > 0)
            Padding(
              padding: const EdgeInsets.only(right: 4),
              child: Badge(
                label: Text('$_queueCount'),
                backgroundColor: const Color(0xFFEA580C),
                child: IconButton(
                  tooltip: '待同步 $_queueCount 条，点击立即同步',
                  onPressed: _syncing ? null : () => _sync(manual: true),
                  icon: _syncing
                      ? const SizedBox(
                          width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.cloud_upload_outlined),
                ),
              ),
            ),
          IconButton(
            tooltip: '分享学习报告（系统原生分享）',
            onPressed: _shareReport,
            icon: const Icon(Icons.ios_share),
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: () => _loadPath(silent: false),
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
          children: [
            if (_fromSnapshot) _buildSnapshotBanner(),
            _buildLearnerBar(primary),
            if (_queueCount > 0) _buildSyncBanner(),
            const SizedBox(height: 8),
            Row(
              children: [
                const Text('学习路径',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                const SizedBox(width: 8),
                Text('${_nodes.length} 个知识点',
                    style: const TextStyle(fontSize: 12, color: Colors.black54)),
                const Spacer(),
                IconButton(
                  tooltip: '刷新',
                  onPressed: () => _loadPath(silent: false),
                  icon: const Icon(Icons.refresh, size: 20),
                ),
              ],
            ),
            const SizedBox(height: 4),
            if (_loading)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 48),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (_error != null && _nodes.isEmpty)
              _buildErrorPanel()
            else
              ...List.generate(_nodes.length, (i) => _buildNodeCard(i, _nodes[i], primary)),
          ],
        ),
      ),
    );
  }

  Widget _buildSnapshotBanner() {
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
      decoration: BoxDecoration(
        color: const Color(0xFFFFF7ED),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFFDBA74)),
      ),
      child: Row(
        children: [
          const Icon(Icons.wifi_off, size: 18, color: Color(0xFFC2410C)),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '无法连接后端服务，当前为离线快照${_snapshotTime == null ? '' : '（$_snapshotTime）'}，仅供查看',
              style: const TextStyle(fontSize: 12, color: Color(0xFF9A3412)),
            ),
          ),
          TextButton(
            onPressed: () => _loadPath(silent: false),
            style: TextButton.styleFrom(
                minimumSize: const Size(48, 32), padding: const EdgeInsets.symmetric(horizontal: 8)),
            child: const Text('重试', style: TextStyle(fontSize: 12)),
          ),
        ],
      ),
    );
  }

  Widget _buildLearnerBar(Color primary) {
    return Row(
      children: [
        ActionChip(
          avatar: Icon(Icons.person_outline, size: 18, color: primary),
          label: Text('学习者 $_learnerId',
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
          onPressed: _editLearner,
          tooltip: '点击切换学习者',
        ),
        const Spacer(),
        if (_syncing)
          const Text('同步中…', style: TextStyle(fontSize: 12, color: Colors.black54))
        else if (_error == null)
          const Row(
            children: [
              Icon(Icons.circle, size: 8, color: Color(0xFF16A34A)),
              SizedBox(width: 4),
              Text('已连接后端', style: TextStyle(fontSize: 12, color: Colors.black54)),
            ],
          )
        else
          const Row(
            children: [
              Icon(Icons.circle, size: 8, color: Color(0xFFDC2626)),
              SizedBox(width: 4),
              Text('后端不可达', style: TextStyle(fontSize: 12, color: Colors.black54)),
            ],
          ),
      ],
    );
  }

  Widget _buildSyncBanner() {
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Material(
        color: const Color(0xFFFFF7ED),
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: _syncing ? null : () => _sync(manual: true),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Row(
              children: [
                const Icon(Icons.cloud_queue, size: 18, color: Color(0xFFC2410C)),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '待同步 $_queueCount 条 · 点击立即同步',
                    style: const TextStyle(
                        fontSize: 13, color: Color(0xFF9A3412), fontWeight: FontWeight.w600),
                  ),
                ),
                const Icon(Icons.chevron_right, size: 18, color: Color(0xFFC2410C)),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildErrorPanel() {
    return Container(
      padding: const EdgeInsets.fromLTRB(20, 28, 20, 24),
      decoration: BoxDecoration(
        color: const Color(0xFFFEF2F2),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFFECACA)),
      ),
      child: Column(
        children: [
          const Icon(Icons.cloud_off, size: 44, color: Color(0xFFDC2626)),
          const SizedBox(height: 10),
          const Text('无法连接后端服务',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: Color(0xFF991B1B))),
          const SizedBox(height: 6),
          Text('$_error',
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 12, color: Color(0xFF7F1D1D))),
          const SizedBox(height: 6),
          const Text('请确认电脑已启动后端（--host 0.0.0.0），且手机与电脑在同一 Wi-Fi；模拟器请用 --dart-define=API_BASE=http://10.0.2.2:8000',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 11, color: Colors.black54)),
          const SizedBox(height: 14),
          FilledButton.icon(
            onPressed: () => _loadPath(silent: false),
            icon: const Icon(Icons.refresh, size: 18),
            label: const Text('重试'),
          ),
        ],
      ),
    );
  }

  Widget _buildNodeCard(int index, PathNode node, Color primary) {
    final pct = (node.mastery * 100).round();
    final color = _masteryColor(node.mastery);
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Material(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: () => _openQuiz(node),
          child: Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: const Color(0xFFE5E9F2)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 34,
                      height: 34,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: primary.withValues(alpha: 0.08),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text('${index + 1}',
                          style: TextStyle(
                              fontSize: 14, fontWeight: FontWeight.w800, color: primary)),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(node.title,
                              style: const TextStyle(
                                  fontSize: 15, fontWeight: FontWeight.w700)),
                          const SizedBox(height: 2),
                          Text(node.id,
                              style: const TextStyle(fontSize: 11, color: Colors.black45)),
                        ],
                      ),
                    ),
                    const Icon(Icons.chevron_right, size: 20, color: Colors.black38),
                  ],
                ),
                const SizedBox(height: 12),
                ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(
                    value: node.mastery.clamp(0.0, 1.0),
                    minHeight: 7,
                    backgroundColor: const Color(0xFFEDF1F7),
                    color: color,
                  ),
                ),
                const SizedBox(height: 7),
                Row(
                  children: [
                    Text('掌握度 $pct%',
                        style: TextStyle(
                            fontSize: 12, fontWeight: FontWeight.w700, color: color)),
                    const Spacer(),
                    Text('已答 ${node.attempts} 次 · 答对 ${node.correct} 次',
                        style: const TextStyle(fontSize: 11, color: Colors.black54)),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
