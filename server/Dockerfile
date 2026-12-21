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
COPY client client
RUN useradd --system app && mkdir /data && chown app /data
USER app
ENV DB_PATH=/data/attendance.db
WORKDIR /app/server
EXPOSE 8000
CMD ["uvicorn", "app:app", "--host", "0.0.0.0", "--port", "8000"]
