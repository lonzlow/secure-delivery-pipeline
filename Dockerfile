# Proof: this base image has known fixable HIGH CVEs, so the Trivy gate must block it. Do not merge.
# Lambda Python base; Python 3.13 is the runtime the function uses.
# Pinned by digest so every build starts from the same image.
# The tag stays next to the digest so Dependabot keeps to Python 3.13.
FROM public.ecr.aws/lambda/python:3.13@sha256:52dd585ea7dcaf2f13d7fc3c8413472c9afac1747dd56177e37bdaa94852c23a AS base
# Amazon Linux locks dnf to the image's own release, so without --releasever=latest no security fix is ever found.
RUN dnf -y upgrade --releasever=latest && dnf clean all
WORKDIR ${LAMBDA_TASK_ROOT}

FROM base AS test
RUN dnf -y install jq
COPY requirements-dev.txt ./
RUN python -m pip install -r requirements-dev.txt
COPY pyproject.toml ./
COPY app ./app
COPY tests ./tests
COPY .github ./.github
RUN python -m pytest -q

FROM base AS final
# pip bundles its own vulnerable libraries and the running function never uses it.
RUN python -m pip uninstall -y pip
COPY app ./app
CMD ["app.handler.handler"]
