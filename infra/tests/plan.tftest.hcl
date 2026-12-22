# Runs offline: the mock provider means no AWS account or credentials are needed.
mock_provider "aws" {
  mock_data "aws_caller_identity" {
    defaults = { account_id = "123456789012" }
  }
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::123456789012:role/mock" }
  }
  mock_resource "aws_iam_openid_connect_provider" {
    defaults = { arn = "arn:aws:iam::123456789012:oidc-provider/token.actions.githubusercontent.com" }
  }
  mock_resource "aws_ecr_repository" {
    defaults = { repository_url = "123456789012.dkr.ecr.ap-southeast-2.amazonaws.com/secure-delivery-demo" }
  }
}

variables {
  budget_email        = "alerts@example.com"
  github_oidc_subject = "repo:owner@1/repo@2:environment:production"
}

run "pipeline_role_trusts_only_this_repos_production_environment" {
  assert {
    condition = jsondecode(aws_iam_role.pipeline.assume_role_policy).Statement[0].Condition.StringEquals == {
      "token.actions.githubusercontent.com:aud" = "sts.amazonaws.com"
      "token.actions.githubusercontent.com:sub" = var.github_oidc_subject
    }
    error_message = "The pipeline role must accept exactly one OIDC subject and audience."
  }
}

run "pipeline_can_stop_a_deployment" {
  assert {
    # AWS defines no resource type for StopDeployment, so a specific ARN may never match.
    condition = anytrue([
      for s in jsondecode(aws_iam_role_policy.pipeline.policy).Statement :
      contains(flatten([s.Action]), "codedeploy:StopDeployment") && s.Resource == "*"
    ])
    error_message = "Without this a cancelled release would keep going, untested."
  }
}

run "lambda_can_pull_the_image" {
  assert {
    condition = (
      jsondecode(aws_ecr_repository_policy.app.policy).Statement[0].Principal.Service == "lambda.amazonaws.com" &&
      toset(jsondecode(aws_ecr_repository_policy.app.policy).Statement[0].Action) == toset(["ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer"])
    )
    error_message = "Lambda needs pull access to the image repository."
  }
}

run "errors_on_the_live_alias_roll_a_release_back" {
  assert {
    condition     = aws_iam_role_policy_attachment.codedeploy.policy_arn == "arn:aws:iam::aws:policy/service-role/AWSCodeDeployRoleForLambda"
    error_message = "CodeDeploy's managed policy lives under service-role/."
  }
  assert {
    condition = (
      aws_cloudwatch_metric_alarm.errors.dimensions["Resource"] == "secure-delivery-demo:live" &&
      aws_cloudwatch_metric_alarm.errors.threshold == 3 &&
      aws_cloudwatch_metric_alarm.errors.period == 60
    )
    error_message = "The alarm must fire at 3 errors in one minute on the live alias."
  }
  assert {
    condition = (
      contains(aws_codedeploy_deployment_group.app.auto_rollback_configuration[0].events, "DEPLOYMENT_STOP_ON_ALARM") &&
      contains(aws_codedeploy_deployment_group.app.alarm_configuration[0].alarms, aws_cloudwatch_metric_alarm.errors.alarm_name)
    )
    error_message = "The alarm must be wired to CodeDeploy's automatic rollback."
  }
}
