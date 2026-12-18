FROM mirror.gcr.io/library/python:3.12-slim AS builder
WORKDIR /build
COPY requirements.txt .
COPY vendor ./vendor
RUN pip install --no-cache-dir --no-index --find-links=vendor --target=/deps -r requirements.txt

FROM mirror.gcr.io/library/python:3.12-slim
RUN apt-get update && apt-get upgrade -y \
    && apt-get install -y --only-upgrade login.defs passwd \
    && rm -rf /var/lib/apt/lists/* \
    && useradd -r -u 10001 appuser
WORKDIR /srv
COPY --from=builder /deps /deps
COPY app ./app
ENV PYTHONPATH=/deps
USER appuser
EXPOSE 8080
CMD ["python", "-m", "uvicorn", "app.main:app", "--host", "0.0.0.0", "--port", "8080"]
