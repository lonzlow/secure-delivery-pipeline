data "aws_caller_identity" "current" {}

resource "aws_iam_openid_connect_provider" "github" {
  url            = "https://token.actions.githubusercontent.com"
  client_id_list = ["sts.amazonaws.com"]
}

resource "aws_iam_role" "pipeline" {
  name = "${var.function_name}-pipeline"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Federated = aws_iam_openid_connect_provider.github.arn }
      Action    = "sts:AssumeRoleWithWebIdentity"
      Condition = {
        StringEquals = {
          "token.actions.githubusercontent.com:aud" = "sts.amazonaws.com"
          "token.actions.githubusercontent.com:sub" = var.github_oidc_subject
        }
      }
    }]
  })
}

locals {
  ecr_arn   = "arn:aws:ecr:${var.region}:${data.aws_caller_identity.current.account_id}:repository/${var.function_name}"
  fn_arn    = "arn:aws:lambda:${var.region}:${data.aws_caller_identity.current.account_id}:function:${var.function_name}"
  app_arn   = "arn:aws:codedeploy:${var.region}:${data.aws_caller_identity.current.account_id}:application:${var.function_name}"
  group_arn = "arn:aws:codedeploy:${var.region}:${data.aws_caller_identity.current.account_id}:deploymentgroup:${var.function_name}/${var.function_name}"
}

resource "aws_iam_role_policy" "pipeline" {
  name = "deploy-${var.function_name}"
  role = aws_iam_role.pipeline.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "EcrLogin"
        Effect   = "Allow"
        Action   = ["ecr:GetAuthorizationToken"]
        Resource = "*"
      },
      {
        Sid    = "EcrPush"
        Effect = "Allow"
        Action = [
          "ecr:BatchCheckLayerAvailability", "ecr:InitiateLayerUpload", "ecr:UploadLayerPart",
          "ecr:CompleteLayerUpload", "ecr:PutImage", "ecr:DescribeImages", "ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer",
        ]
        Resource = local.ecr_arn
      },
      {
        Sid    = "LambdaDeploy"
        Effect = "Allow"
        Action = [
          "lambda:UpdateFunctionCode", "lambda:UpdateFunctionConfiguration", "lambda:GetFunction",
          "lambda:GetFunctionConfiguration", "lambda:PublishVersion", "lambda:GetAlias", "lambda:InvokeFunction",
        ]
        Resource = [local.fn_arn, "${local.fn_arn}:*"]
      },
      {
        Sid    = "CodeDeployCanary"
        Effect = "Allow"
        Action = [
          "codedeploy:CreateDeployment", "codedeploy:GetDeployment",
          "codedeploy:GetDeploymentConfig", "codedeploy:GetApplicationRevision",
          "codedeploy:RegisterApplicationRevision",
        ]
        Resource = [local.app_arn, local.group_arn, "arn:aws:codedeploy:${var.region}:${data.aws_caller_identity.current.account_id}:deploymentconfig:*"]
      },
      {
        # AWS defines no resource type for StopDeployment, so it cannot be limited to one deployment group.
        Sid      = "CodeDeployStop"
        Effect   = "Allow"
        Action   = ["codedeploy:StopDeployment"]
        Resource = "*"
      },
    ]
  })
}
