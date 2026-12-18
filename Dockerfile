# Lambda Python base; Python 3.13 is the runtime the function uses.
# Pinned by digest so every build starts from the same image.
FROM public.ecr.aws/lambda/python@sha256:cb07232b2c06ad9e488d0f14b1837fc4c86151e5d5b6f215c7c0eecfa58c4811 AS base
# Applies any updates the base image's package repo offers; it does not fix the findings in .trivyignore.yaml.
RUN dnf -y update && dnf clean all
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
