"""启思 · 实验三最小后端（无实验材料包时的自建替代）

接口：
  GET  /api/health
  GET  /api/path?learner_id=u_1001
  POST /api/quiz      {learner_id, node_id}
  POST /api/answer    {learner_id, node_id, index, answer, client_id?}
  GET  /api/report/{learner_id}

幂等：client_id 写入 answer_dedup 表，重复提交返回首次响应 + duplicate=true，不再计分。
启动：python -m uvicorn main:app --host 0.0.0.0 --port 8000
"""
from __future__ import annotations

import copy
import json
import threading
import time
from pathlib import Path
from typing import Any, Optional

from fastapi import FastAPI, HTTPException, Query
from fastapi.middleware.cors import CORSMiddleware
from pydantic import BaseModel

BASE_DIR = Path(__file__).resolve().parent
STATE_FILE = BASE_DIR / "state.json"

# ---------------------------------------------------------------- 题库
# 8 个知识点 id 与实验指南 kg_math.json 保持一致
KNOWLEDGE: list[dict[str, Any]] = [
    {
        "id": "series_intro", "title": "级数入门",
        "items": [
            {"stem": "级数 Σ 1/(n(n+1)) 的和是？", "options": ["1", "2", "1/2", "发散"], "answer": 0},
            {"stem": "几何级数 Σ r^n 收敛的条件是？", "options": ["|r| < 1", "|r| ≤ 1", "r > 1", "对任意 r 都收敛"], "answer": 0},
            {"stem": "若级数 Σ a_n 收敛，则通项 a_n 一定满足？", "options": ["a_n → 0", "a_n 单调递减", "a_n > 0", "Σ|a_n| 收敛"], "answer": 0},
        ],
    },
    {
        "id": "geometric_series", "title": "几何级数",
        "items": [
            {"stem": "Σ_{n=0}^{∞} (1/2)^n = ?", "options": ["2", "1", "3/2", "发散"], "answer": 0},
            {"stem": "Σ_{n=1}^{∞} (2/3)^n = ?", "options": ["2", "3", "1", "3/2"], "answer": 0},
            {"stem": "Σ_{n=0}^{∞} (1/4)^n = ?", "options": ["4/3", "2", "1", "3/4"], "answer": 0},
        ],
    },
    {
        "id": "p_series", "title": "p-级数",
        "items": [
            {"stem": "p-级数 Σ 1/n^p 收敛当且仅当？", "options": ["p > 1", "p ≥ 1", "p < 1", "p > 0"], "answer": 0},
            {"stem": "级数 Σ 1/n 是？", "options": ["发散", "收敛", "条件收敛", "绝对收敛"], "answer": 0},
            {"stem": "级数 Σ 1/n² 是？", "options": ["收敛", "发散", "条件收敛", "无法判断"], "answer": 0},
        ],
    },
    {
        "id": "convergence_test", "title": "审敛法",
        "items": [
            {"stem": "比值判别法中，若极限 ρ < 1，则级数？", "options": ["绝对收敛", "发散", "无法判断", "条件收敛"], "answer": 0},
            {"stem": "交错级数的莱布尼茨判别法要求？", "options": ["|a_n| 单调递减且趋于 0", "a_n 单调递增", "a_n 不趋于 0", "级数绝对收敛"], "answer": 0},
            {"stem": "根值判别法（柯西判别法）中，若极限 ρ > 1，则级数？", "options": ["发散", "绝对收敛", "条件收敛", "无法判断"], "answer": 0},
        ],
    },
    {
        "id": "alternating_series", "title": "交错级数",
        "items": [
            {"stem": "级数 Σ (-1)^{n+1}/n 是？", "options": ["条件收敛", "绝对收敛", "发散", "无法判断"], "answer": 0},
            {"stem": "级数 Σ (-1)^{n+1}/n² 是？", "options": ["绝对收敛", "条件收敛", "发散", "无法判断"], "answer": 0},
            {"stem": "交错调和级数 Σ (-1)^{n+1}/n 的和是？", "options": ["ln 2", "1", "π/4", "1/2"], "answer": 0},
        ],
    },
    {
        "id": "absolute_convergence", "title": "绝对收敛",
        "items": [
            {"stem": "若 Σ|a_n| 收敛，则 Σ a_n？", "options": ["一定收敛", "可能发散", "一定发散", "不确定"], "answer": 0},
            {"stem": "绝对收敛与普通收敛的关系是？", "options": ["绝对收敛蕴含收敛", "收敛蕴含绝对收敛", "两者等价", "互不相关"], "answer": 0},
            {"stem": "级数 Σ (-1)^n / n! 是？", "options": ["绝对收敛", "条件收敛", "发散", "无法判断"], "answer": 0},
        ],
    },
    {
        "id": "power_series", "title": "幂级数",
        "items": [
            {"stem": "幂级数 Σ x^n 的收敛半径 R = ?", "options": ["1", "2", "0", "∞"], "answer": 0},
            {"stem": "在收敛半径 R 内（|x| < R），幂级数？", "options": ["绝对收敛", "条件收敛", "发散", "不确定"], "answer": 0},
            {"stem": "幂级数 Σ x^n / n 的收敛半径是？", "options": ["1", "2", "0", "∞"], "answer": 0},
        ],
    },
    {
        "id": "taylor_series", "title": "泰勒级数",
        "items": [
            {"stem": "e^x 在 x=0 的泰勒展开中 x^n 的系数是？", "options": ["1/n!", "1/n", "n!", "1/2^n"], "answer": 0},
            {"stem": "sin x 的麦克劳林级数只含？", "options": ["奇次幂项", "偶次幂项", "所有次幂项", "常数项"], "answer": 0},
            {"stem": "ln(1+x) 的麦克劳林级数收敛区间是？", "options": ["(-1, 1]", "(-1, 1)", "[-1, 1]", "(0, 1)"], "answer": 0},
        ],
    },
]

# 让正确答案位置不要总在 A：把部分题目的选项旋转一下
def _rotate_options() -> None:
    shifts = [1, 2, 3, 0, 2, 1, 3, 1, 0, 2, 1, 3, 2, 0, 1, 3, 2, 1, 0, 3, 1, 2, 0, 1]
    k = 0
    for node in KNOWLEDGE:
        for item in node["items"]:
            s = shifts[k % len(shifts)]
            k += 1
            opts = item["options"]
            ans = item["answer"]
            n = len(opts)
            new_opts = [opts[(i - s) % n] for i in range(n)]
            item["options"] = new_opts
            item["answer"] = (ans + s) % n


_rotate_options()
NODE_MAP: dict[str, dict[str, Any]] = {n["id"]: n for n in KNOWLEDGE}
INITIAL_MASTERY = 0.30

# ---------------------------------------------------------------- 状态
_lock = threading.Lock()


def _default_state() -> dict[str, Any]:
    return {"learners": {}, "dedup": {}}


def _load_state() -> dict[str, Any]:
    if STATE_FILE.exists():
        try:
            return json.loads(STATE_FILE.read_text(encoding="utf-8"))
        except Exception:
            pass
    return _default_state()


STATE: dict[str, Any] = _load_state()


def _save_state() -> None:
    try:
        tmp = STATE_FILE.with_suffix(".tmp")
        tmp.write_text(json.dumps(STATE, ensure_ascii=False, indent=2), encoding="utf-8")
        tmp.replace(STATE_FILE)
    except Exception:
        pass


def _node_state(learner_id: str, node_id: str) -> dict[str, Any]:
    learners = STATE["learners"].setdefault(learner_id, {})
    st = learners.get(node_id)
    if st is None:
        st = {"attempts": 0, "correct": 0, "mastery": INITIAL_MASTERY, "events": []}
        learners[node_id] = st
    return st


# ---------------------------------------------------------------- 模型
class QuizReq(BaseModel):
    learner_id: str
    node_id: str


class AnswerReq(BaseModel):
    learner_id: str
    node_id: str
    index: int
    answer: int
    client_id: Optional[str] = None


app = FastAPI(title="启思 · 实验三最小后端", version="1.0.0")
app.add_middleware(
    CORSMiddleware,
    allow_origins=["*"],
    allow_credentials=False,
    allow_methods=["*"],
    allow_headers=["*"],
)


@app.get("/api/health")
def health() -> dict[str, Any]:
    return {"ok": True, "service": "qisi-mini-backend", "ts": int(time.time() * 1000)}


@app.get("/api/path")
def get_path(learner_id: str = Query(default="u_1001")) -> dict[str, Any]:
    with _lock:
        nodes = []
        for node in KNOWLEDGE:
            st = _node_state(learner_id, node["id"])
            nodes.append({
                "id": node["id"],
                "title": node["title"],
                "mastery": round(st["mastery"], 3),
                "attempts": st["attempts"],
                "correct": st["correct"],
                "total": len(node["items"]),
                "next_index": st["attempts"] % len(node["items"]),
            })
        _save_state()
    return {"learner_id": learner_id, "nodes": nodes}


@app.post("/api/quiz")
def get_quiz(req: QuizReq) -> dict[str, Any]:
    node = NODE_MAP.get(req.node_id)
    if node is None:
        raise HTTPException(status_code=404, detail=f"未知知识点: {req.node_id}")
    with _lock:
        st = _node_state(req.learner_id, req.node_id)
        idx = st["attempts"] % len(node["items"])
    item = node["items"][idx]
    return {
        "learner_id": req.learner_id,
        "node_id": node["id"],
        "node_title": node["title"],
        "quiz": {
            "index": idx,
            "question": item["stem"],
            "options": item["options"],
            "total": len(node["items"]),
        },
    }


@app.post("/api/answer")
def submit_answer(req: AnswerReq) -> dict[str, Any]:
    node = NODE_MAP.get(req.node_id)
    if node is None:
        raise HTTPException(status_code=404, detail=f"未知知识点: {req.node_id}")
    if req.index < 0 or req.index >= len(node["items"]):
        raise HTTPException(status_code=422, detail=f"index 越界: {req.index}")
    item = node["items"][req.index]
    if req.answer < 0 or req.answer >= len(item["options"]):
        raise HTTPException(status_code=422, detail=f"answer 越界: {req.answer}")

    with _lock:
        # 幂等：先查去重表
        if req.client_id:
            dedup = STATE.setdefault("dedup", {})
            if req.client_id in dedup:
                resp = copy.deepcopy(dedup[req.client_id])
                resp["duplicate"] = True
                return resp

        st = _node_state(req.learner_id, req.node_id)
        correct = req.answer == item["answer"]
        if correct:
            st["mastery"] = min(1.0, st["mastery"] + 0.20)
            st["correct"] += 1
        else:
            st["mastery"] = max(0.05, st["mastery"] - 0.08)
        st["attempts"] += 1
        st["events"].append({
            "ts": int(time.time() * 1000),
            "index": req.index,
            "answer": req.answer,
            "correct": correct,
            "client_id": req.client_id,
        })
        resp = {
            "duplicate": False,
            "correct": correct,
            "correct_answer": item["answer"],
            "mastery": round(st["mastery"], 3),
            "attempts": st["attempts"],
            "client_id": req.client_id,
        }
        if req.client_id:
            # 首次处理完写入去重表（锁内），并发重放也只会计分一次
            STATE.setdefault("dedup", {})[req.client_id] = copy.deepcopy(resp)
        _save_state()
    return resp


@app.get("/api/report/{learner_id}")
def get_report(learner_id: str) -> dict[str, Any]:
    with _lock:
        nodes: dict[str, Any] = {}
        total_events = 0
        for node in KNOWLEDGE:
            st = _node_state(learner_id, node["id"])
            n_events = len(st["events"])
            total_events += n_events
            nodes[node["id"]] = {
                "title": node["title"],
                "attempts": st["attempts"],
                "correct": st["correct"],
                "mastery": round(st["mastery"], 3),
                "events": n_events,
            }
        _save_state()
    return {"learner_id": learner_id, "total_events": total_events, "nodes": nodes}


if __name__ == "__main__":
    import uvicorn

    uvicorn.run(app, host="0.0.0.0", port=8000)
