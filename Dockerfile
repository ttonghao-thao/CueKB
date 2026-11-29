# syntax=docker/dockerfile:1

FROM python:3.12.10-slim AS builder
ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PIP_DISABLE_PIP_VERSION_CHECK=1
WORKDIR /app
RUN python -m venv /app/.venv
ENV PATH="/app/.venv/bin:$PATH"
COPY pyproject.toml requirements.lock README.md ./
COPY src/ ./src/

FROM builder AS api-builder
RUN --mount=type=cache,target=/root/.cache/pip \
    --mount=type=secret,id=proxy_ca,required=false \
    if [ -f /run/secrets/proxy_ca ]; then export PIP_CERT=/run/secrets/proxy_ca; fi; \
    python -m pip install --constraint requirements.lock '.[api]'

FROM builder AS worker-builder
RUN --mount=type=cache,target=/root/.cache/pip \
    --mount=type=secret,id=proxy_ca,required=false \
    if [ -f /run/secrets/proxy_ca ]; then export PIP_CERT=/run/secrets/proxy_ca; fi; \
    python -m pip install --constraint requirements.lock \
        --index-url https://download.pytorch.org/whl/cpu \
        --no-deps torch torchvision \
    && python -m pip install --constraint requirements.lock '.[ingestion]'

FROM python:3.12.10-slim AS worker-models
COPY deploy/docling-models.lock /tmp/docling-models.lock
RUN --mount=type=secret,id=proxy_ca,required=false <<'SH'
set -eu
if [ -f /run/secrets/proxy_ca ]; then export SSL_CERT_FILE=/run/secrets/proxy_ca; fi
python - <<'PY'
from hashlib import file_digest
from pathlib import Path
from shutil import copyfileobj
from urllib.request import urlopen

root = Path("/opt/cuekb/docling-models")
for line in Path("/tmp/docling-models.lock").read_text().splitlines():
    if not line or line.startswith("#"):
        continue
    checksum, relative_path, url = line.split()
    destination = root / relative_path
    destination.parent.mkdir(parents=True, exist_ok=True)
    print(f"Fetching {relative_path}", flush=True)
    with urlopen(url, timeout=60) as response, destination.open("wb") as output:
        copyfileobj(response, output)
    with destination.open("rb") as downloaded:
        if file_digest(downloaded, "sha256").hexdigest() != checksum:
            raise ValueError(f"SHA256 mismatch for {relative_path}")
PY
SH

FROM python:3.12.10-slim AS runtime
ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PATH="/app/.venv/bin:$PATH"
WORKDIR /app
RUN useradd --create-home --uid 10001 cuekb \
    && mkdir -p /data/originals /home/cuekb/.cache \
    && chown -R cuekb:cuekb /data/originals /home/cuekb/.cache

FROM runtime AS api
COPY --from=api-builder /app/.venv /app/.venv
USER cuekb
EXPOSE 8080
CMD ["uvicorn", "cuekb.main:app", "--host", "0.0.0.0", "--port", "8080", "--workers", "2", "--proxy-headers"]

FROM runtime AS worker
ENV DOCLING_ARTIFACTS_PATH=/opt/cuekb/docling-models \
    HF_HUB_OFFLINE=1
RUN apt-get update \
    && apt-get install -y --no-install-recommends libgl1 libglib2.0-0 \
    && rm -rf /var/lib/apt/lists/*
COPY --from=worker-builder /app/.venv /app/.venv
COPY --from=worker-models /opt/cuekb/docling-models /opt/cuekb/docling-models
USER cuekb
RUN --network=none python - <<'PY'
import torch
from torchvision.ops import nms

nms(torch.zeros((0, 4)), torch.zeros(0), 0.5)
PY
CMD ["cuekb-worker"]
