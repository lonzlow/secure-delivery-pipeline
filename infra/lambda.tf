resource "aws_cloudwatch_log_group" "app" {
  #checkov:skip=CKV_AWS_158:Logs use the AWS-managed key; a customer-managed KMS key costs money and this is a demo
  #checkov:skip=CKV_AWS_338:Demo logs kept 14 days on purpose to keep cost near zero; 1-year retention would not add value here
  name              = "/aws/lambda/${var.function_name}"
  retention_in_days = 14
}

resource "aws_iam_role" "lambda" {
  name = "${var.function_name}-lambda"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "lambda.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy_attachment" "lambda_logs" {
  role       = aws_iam_role.lambda.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

resource "aws_lambda_function" "app" {
  #checkov:skip=CKV_AWS_115:Reserved concurrency is the kill switch and is set by hand during an incident; it is not in Terraform
  #checkov:skip=CKV_AWS_116:Demo is synchronous HTTP; there is no async invoke to dead-letter
  #checkov:skip=CKV_AWS_117:Lambda is outside a VPC on purpose: it has no private resources and a VPC would add NAT cost
  #checkov:skip=CKV_AWS_173:Env vars hold no secrets (only a version string and a fault switch), so the AWS-managed key is enough
  #checkov:skip=CKV_AWS_272:Code signing is out of scope for a demo; images are verified by digest and Trivy instead
  #checkov:skip=CKV_AWS_301:Public demo endpoint: anyone with the URL may call it, by design
  #checkov:skip=CKV_AWS_50:X-Ray tracing adds cost and this demo has no downstream services to trace
  function_name = var.function_name
  role          = aws_iam_role.lambda.arn
  package_type  = "Image"
  # The pipeline owns the image, the environment and the alias version after the first apply.
  image_uri     = "${aws_ecr_repository.app.repository_url}:bootstrap"
  architectures = ["x86_64"]
  memory_size   = 256
  timeout       = 10
  publish       = true

  environment {
    variables = {
      APP_VERSION  = "bootstrap"
      INJECT_FAULT = "false"
    }
  }

  depends_on = [
    aws_cloudwatch_log_group.app,
    aws_ecr_repository_policy.app,
    aws_iam_role_policy_attachment.lambda_logs,
  ]

  lifecycle {
    ignore_changes = [image_uri, environment]
  }
}

resource "aws_lambda_alias" "live" {
  name             = "live"
  function_name    = aws_lambda_function.app.function_name
  function_version = aws_lambda_function.app.version

  # CodeDeploy moves this alias between versions during a release.
  lifecycle {
    ignore_changes = [function_version, routing_config]
  }
}

# Public URL for the demo. Anyone with the link can call it, which is why the URL is the cost risk.
resource "aws_lambda_function_url" "app" {
  #checkov:skip=CKV_AWS_258:Public demo URL with auth NONE, as designed; the kill switch and budget alert cap the risk
  function_name      = aws_lambda_function.app.function_name
  qualifier          = aws_lambda_alias.live.name
  authorization_type = "NONE"
}

resource "aws_lambda_permission" "url_invoke" {
  #checkov:skip=CKV_AWS_301:Public demo endpoint: the Function URL permission must allow any caller, by design
  statement_id           = "FunctionURLAllowPublicAccess"
  action                 = "lambda:InvokeFunctionUrl"
  function_name          = aws_lambda_function.app.function_name
  qualifier              = aws_lambda_alias.live.name
  principal              = "*"
  function_url_auth_type = "NONE"
}

resource "aws_lambda_permission" "url_invoke_fn" {
  #checkov:skip=CKV_AWS_301:Public demo endpoint: the Function URL permission must allow any caller, by design
  statement_id             = "FunctionURLInvokeAllowPublicAccess"
  action                   = "lambda:InvokeFunction"
  function_name            = aws_lambda_function.app.function_name
  qualifier                = aws_lambda_alias.live.name
  principal                = "*"
  invoked_via_function_url = true
}
