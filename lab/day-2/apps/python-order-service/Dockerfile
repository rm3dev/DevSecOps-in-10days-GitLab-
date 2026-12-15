FROM mirror.gcr.io/library/python:3.12-slim AS builder
WORKDIR /build
COPY requirements.txt .
COPY vendor ./vendor
RUN pip install --no-cache-dir --no-index --find-links=vendor --target=/deps -r requirements.txt

FROM mirror.gcr.io/library/python:3.12-slim
RUN apt-get update && rm -rf /var/lib/apt/lists/* \
    && useradd -r -u 10001 appuser
# PART-E-REVERT: 'apt-get upgrade -y' intentionally removed to re-introduce deb13u5 CVE rows for the trivy gate-flip demo. Restore after proof.
WORKDIR /srv
COPY --from=builder /deps /deps
COPY app ./app
ENV PYTHONPATH=/deps
USER appuser
EXPOSE 8080
CMD ["python", "-m", "uvicorn", "app.main:app", "--host", "0.0.0.0", "--port", "8080"]
