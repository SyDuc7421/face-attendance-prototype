# face-detect-service: FastAPI + ONNX models. Build from the repository root (see docker-compose.yml).
# the full image already has curl and unzip; only the models leave this stage
FROM python:3.12 AS models
WORKDIR /app
COPY download_models.sh .
RUN ./download_models.sh

FROM python:3.12-slim
WORKDIR /app
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt
COPY --from=models /app/models models
COPY server server
# app.py also serves client/ at / and /static
COPY client client
RUN useradd --system app && mkdir /data && chown app /data
USER app
ENV DB_PATH=/data/attendance.db
WORKDIR /app/server
EXPOSE 8000
# one worker: each worker loads its own ~350 MB of models
CMD ["uvicorn", "app:app", "--host", "0.0.0.0", "--port", "8000"]
