# Multi-stage: the "test" stage is a pipeline gate - if any test fails, the image is never built.
FROM python:3.12-slim AS test
WORKDIR /src
COPY app/ app/
COPY tests/ tests/
RUN python -m unittest discover -s tests/unit -v \
 && python -m unittest discover -s tests/integration -v

FROM python:3.12-slim AS runtime
RUN useradd --uid 10001 --create-home appuser
WORKDIR /app
COPY --from=test /src/app/app.py .
USER 10001
ARG APP_VERSION=v1
ENV PORT=8080 PYTHONUNBUFFERED=1 APP_VERSION=${APP_VERSION}
EXPOSE 8080
HEALTHCHECK --interval=10s --timeout=3s CMD python -c "import urllib.request;urllib.request.urlopen('http://127.0.0.1:8080/health')"
CMD ["python", "app.py"]
