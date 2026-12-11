import hashlib
import json
import os
import socket
import time
from contextlib import asynccontextmanager
from pathlib import Path

import joblib
import numpy as np
import redis
from fastapi import FastAPI
from fastapi.responses import Response
from prometheus_client import CONTENT_TYPE_LATEST, Counter, Histogram, generate_latest
from pydantic import BaseModel, Field

MODEL_PATH = os.getenv("MODEL_PATH", "/opt/model/model.joblib")
DATA_DIR = Path(os.getenv("DATA_DIR", "/data"))
REDIS_HOST = os.getenv("REDIS_HOST", "")
APP_VERSION = os.getenv("APP_VERSION", "dev")

PREDICTIONS = Counter("anomaly_predictions_total", "Predictions served", ["result"])
LATENCY = Histogram("anomaly_predict_latency_seconds", "Prediction latency in seconds")
state = {}

class Sample(BaseModel):
    cpu: float = Field(..., ge=0, le=1000)
    mem: float = Field(..., ge=0, le=100)
    latency_ms: float = Field(..., ge=0)

@asynccontextmanager
async def lifespan(app):
    bundle = joblib.load(MODEL_PATH)
    state["model"] = bundle["model"]
    state["meta"] = bundle["meta"]
    DATA_DIR.mkdir(parents=True, exist_ok=True)
    state["audit"] = open(DATA_DIR / "predictions.jsonl", "a", buffering=1)
    state["redis"] = (
        redis.Redis(host=REDIS_HOST, port=6379, socket_timeout=1, socket_connect_timeout=1)
        if REDIS_HOST else None
    )
    yield
    state["audit"].close()

app = FastAPI(title="anomaly-api", lifespan=lifespan)

@app.get("/healthz")
def healthz():
    return {"status": "ok"}

@app.get("/info")
def info():
    status = "disabled"
    r = state["redis"]
    if r is not None:
        try:
            r.ping()
            status = "ok"
        except redis.RedisError:
            status = "unreachable"
    return {
        "version": APP_VERSION,
        "hostname": socket.gethostname(),
        "uid": os.getuid(),
        "model": state["meta"],
        "redis": status
    }

@app.post("/predict")
def predict(s: Sample):
    start = time.perf_counter()
    features = [s.cpu, s.mem, s.latency_ms]
    key = "pred:" + hashlib.sha256(json.dumps(features).encode()).hexdigest()[:16]
    r = state["redis"]
    cached = None

    if r is not None:
        try:
            cached = r.get(key)
        except redis.RedisError:
            r = None

    if cached:
        result = json.loads(cached)
        result["cached"] = True
    else:
        X = np.array([features])
        score = float(state["model"].decision_function(X)[0])
        label = "anomaly" if state["model"].predict(X)[0] == -1 else "normal"
        result = {"label": label, "score": round(score, 4), "cached": False}
        if r is not None:
            try:
                r.setex(key, 300, json.dumps(result))
            except redis.RedisError:
                pass

    if r is not None:
        try:
            r.incr("stats:predictions")
        except redis.RedisError:
            pass

    PREDICTIONS.labels(result=result["label"]).inc()
    LATENCY.observe(time.perf_counter() - start)
    state["audit"].write(json.dumps({
        "ts": time.time(), "features": features, **result
    }) + "\n")
    return result

@app.get("/metrics")
def metrics():
    return Response(generate_latest(), media_type=CONTENT_TYPE_LATEST)
