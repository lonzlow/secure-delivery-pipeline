# Proof: this base image has known fixable HIGH CVEs, so the Trivy gate must block it. Do not merge.
# Lambda Python base; Python 3.13 is the runtime the function uses.
FROM public.ecr.aws/lambda/python:3.13 AS base
WORKDIR ${LAMBDA_TASK_ROOT}

FROM base AS test
COPY requirements-dev.txt ./
RUN python -m pip install -r requirements-dev.txt
COPY pyproject.toml ./
COPY app ./app
COPY tests ./tests
COPY .github ./.github
RUN python -m pytest -q

FROM base AS final
COPY app ./app
CMD ["app.handler.handler"]
