# 启思 · 实验三 Flutter 轻量原生 Android APP

> 实验三（APP / PWA）选做加分题——用 Flutter 重写「启思」核心流程：选知识点 → 自适应答题 → 离线入队 → 幂等同步。

## 直接体验

- 安装包：[`启思.apk`](./启思.apk)（48.3 MB，Android，debug 签名，可直接安装）
- 打开即用：题库与判分逻辑内嵌在 APP 中，**不依赖服务器、不需要同一 Wi-Fi**，手机用自己的网络即可完整答题
- 学习进度保存在本机 `SharedPreferences`，关掉重开继续上次的掌握度与下一题

## 功能

| 模块 | 说明 |
|---|---|
| 首页 | 学习者 `u_1001`、8 个数学知识点卡片、掌握度进度条；下拉刷新；顶栏「待同步 N 条」角标 |
| 答题页 | 出题 → 选 A/B/C/D → 对错反馈、正确答案、掌握度变化 → 下一题 |
| 本地判分 | 8 个知识点 × 3 题 = 24 题，选项旋转规则、掌握度公式（初始 0.30，答对 +0.20，答错 −0.08）、`client_id` 幂等与后端完全一致 |
| 离线队列 | `SharedPreferences` 持久化（`qisi_offline_answers_v1` / `qisi_offline_done_v1`），断网入队提示「已离线保存」，恢复网络 / 回前台 / 每 15 秒 / 点角标自动重放；按 `ts` 升序串行；4xx 标 `failed` 不重试，5xx/网络失败保留 `pending` |
| 原生能力 | `share_plus` 调起系统分享面板导出学习报告 |
| 离线快照 | 远程模式下连不上后端时展示上次缓存的知识点列表并标注「离线快照」 |

## 目录结构

```
qisi_app/                Flutter 工程（Flutter 3.50.3 / Dart 3.14.3）
  lib/
    main.dart            入口
    api.dart             ApiClient：local 模式走内置后端，HTTP 模式走自建后端（--dart-define=API_BASE=...）
    local_backend.dart   内置题库 + 判分 + 幂等去重 + 本地持久化
    offline_queue.dart   离线队列：入队 / done 去重 / flushQueue 串行重放
    home_page.dart       首页（知识点列表、角标、快照、分享）
    quiz_page.dart       答题页
  test/
    offline_queue_test.dart   6 项：入队、成功出队、done 去重、4xx 标 failed、网络失败保留、ts 升序重放
    local_backend_test.dart   3 项：题库与旋转一致、判分/掌握度/幂等/404、LocalBackend 与 ApiClient 等价
  android/               Android 工程配置（已声明 INTERNET 权限、允许明文 HTTP）
backend/
  main.py                自建 FastAPI 最小后端（可选）：/api/health /api/path /api/quiz /api/answer /api/report/{id}
启思.apk                 可直接安装的 release APK
```

## 验证

```bash
flutter analyze   # 0 error / 0 warning（仅 3 条 material.dart 弃用 info）
flutter test      # 9/9 全部通过
```

## 构建

```bash
cd qisi_app
flutter pub get
flutter build apk --release                 # 默认内置题库模式（API_BASE=local）
# 如需连接自建后端：
# flutter build apk --release --dart-define=API_BASE=http://<服务器IP>:8000
```

> 注意：Flutter 的 Dart AOT 步骤无法读取中文工程路径下的 `app.dill`，请把工程放在纯英文路径下构建。

## 可选：连接自建后端

```bash
cd backend
python -m uvicorn main:app --host 0.0.0.0 --port 8000
```

接口：`GET /api/health`、`GET /api/path?learner_id=u_1001`、`POST /api/quiz`、`POST /api/answer`（`client_id` 幂等去重）、`GET /api/report/{learner_id}`。
