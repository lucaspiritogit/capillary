FROM mirror.gcr.io/library/python:3.12-alpine
RUN pip install --no-cache-dir --root-user-action=ignore pg8000==1.31.2 redis==5.2.1
WORKDIR /app
COPY app.py .
USER nobody
CMD ["python", "app.py"]
