# Proof: this base image has known fixable HIGH CVEs, so the Trivy gate must block it. Do not merge.
# Lambda Python base; Python 3.13 is the runtime the function uses.
# Pinned by digest so every build starts from the same image.
FROM public.ecr.aws/lambda/python@sha256:c7be022ec2f81332c7e777616d3d39d9808723d31fb1f715f0dec8f2ab6af804 AS base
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
