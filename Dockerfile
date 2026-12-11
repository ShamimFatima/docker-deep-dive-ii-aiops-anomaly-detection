# syntax=docker/dockerfile:1.7
ARG PYTHON_IMAGE=python:3.11-slim-bookworm

FROM ${PYTHON_IMAGE} AS builder
ENV PIP_DISABLE_PIP_VERSION_CHECK=1
RUN python -m venv /opt/venv
ENV PATH="/opt/venv/bin:$PATH"
WORKDIR /build
COPY requirements.txt .
RUN --mount=type=cache,target=/root/.cache/pip \
    pip install -r requirements.txt

FROM builder AS trainer
COPY app/train.py .
RUN --mount=type=secret,id=model_token,required=true \
    python train.py --out /opt/model/model.joblib

FROM ${PYTHON_IMAGE} AS runtime
ARG APP_VERSION=1.0
LABEL org.opencontainers.image.title="anomaly-api" \
      org.opencontainers.image.version="${APP_VERSION}" \
      org.opencontainers.image.description="IsolationForest anomaly detection API for AIOps telemetry" \
      org.opencontainers.image.licenses="MIT"
ENV PATH="/opt/venv/bin:$PATH" \
    PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    APP_VERSION=${APP_VERSION} \
    MODEL_PATH=/opt/model/model.joblib \
    DATA_DIR=/data
RUN groupadd --system --gid 10001 appuser \
 && useradd --system --uid 10001 --gid appuser --no-create-home --shell /usr/sbin/nologin appuser \
 && mkdir -p /data && chown appuser:appuser /data
COPY --from=builder /opt/venv /opt/venv
COPY --from=trainer /opt/model /opt/model
WORKDIR /srv
COPY app/ ./app/
USER 10001:10001
EXPOSE 8000
HEALTHCHECK --interval=10s --timeout=3s --start-period=20s --retries=3 \
  CMD ["python", "-c", "import urllib.request,sys; sys.exit(0 if urllib.request.urlopen('http://127.0.0.1:8000/healthz', timeout=2).status == 200 else 1)"]
CMD ["uvicorn", "app.main:app", "--host", "0.0.0.0", "--port", "8000"]
