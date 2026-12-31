#!/bin/sh
# Optional: a role that deploys OwnAppAnalytics and can touch nothing else in the account.
#
#   server/deploy-role.sh <administrator profile> [region]
#
# Run it once before the first deployment and once after: API Gateway and Cognito choose their own identifiers, so the
# first run allows any API and user pool of the region, and the second only those of the stack.
set -eu
profile=$1
region=${2:-eu-west-1}
stack=${STACK:-ownappanalytics}
role=${ROLE:-OwnAppAnalyticsDeploy}
admin() { aws --profile "$profile" --region "$region" "$@"; }

account=$(admin sts get-caller-identity --query Account --output text)
caller=$(admin sts get-caller-identity --query Arn --output text)
physical() {
  admin cloudformation describe-stack-resource --stack-name "$stack" --logical-resource-id "$1" \
    --query StackResourceDetail.PhysicalResourceId --output text 2>/dev/null || true
}
api=$(physical Api) page=$(physical PageApi) pool=$(physical UserPool)
if [ -n "$api" ] && [ -n "$page" ] && [ -n "$pool" ]; then
  apis="\"arn:aws:apigateway:$region::/apis/$api\", \"arn:aws:apigateway:$region::/apis/$api/*\",
        \"arn:aws:apigateway:$region::/apis/$page\", \"arn:aws:apigateway:$region::/apis/$page/*\""
  scope="the stack only"
else
  apis="\"arn:aws:apigateway:$region::/apis\", \"arn:aws:apigateway:$region::/apis/*\""
  pool="*"
  scope="any API and user pool of $region: run again after the deployment"
fi

trust='{"Version": "2012-10-17", "Statement": [{"Effect": "Allow", "Principal": {"AWS": "'$caller'"}, "Action": "sts:AssumeRole"}]}'
policy=$(cat <<EOF
{"Version": "2012-10-17", "Statement": [
  {"Sid": "Stack", "Effect": "Allow", "Action": "cloudformation:*",
   "Resource": ["arn:aws:cloudformation:$region:$account:stack/$stack/*",
                "arn:aws:cloudformation:$region:aws:transform/Serverless-2016-10-31"]},
  {"Sid": "StackRead", "Effect": "Allow", "Action": ["cloudformation:ValidateTemplate", "cloudformation:GetTemplateSummary"], "Resource": "*"},
  {"Sid": "SamStack", "Effect": "Allow", "Action": "cloudformation:DescribeStacks",
   "Resource": "arn:aws:cloudformation:$region:$account:stack/aws-sam-cli-managed-default/*"},
  {"Sid": "SamBucket", "Effect": "Allow", "Action": ["s3:ListBucket", "s3:GetBucketLocation"],
   "Resource": "arn:aws:s3:::aws-sam-cli-managed-default-samclisourcebucket-*"},
  {"Sid": "SamFiles", "Effect": "Allow", "Action": ["s3:PutObject", "s3:GetObject"],
   "Resource": "arn:aws:s3:::aws-sam-cli-managed-default-samclisourcebucket-*/$stack/*"},
  {"Sid": "Functions", "Effect": "Allow", "Action": "lambda:*",
   "Resource": ["arn:aws:lambda:$region:$account:function:$stack", "arn:aws:lambda:$region:$account:function:$stack-*"]},
  {"Sid": "Table", "Effect": "Allow", "Action": "dynamodb:*", "Resource": "arn:aws:dynamodb:$region:$account:table/$stack"},
  {"Sid": "Logs", "Effect": "Allow", "Action": "logs:*", "Resource": "arn:aws:logs:$region:$account:log-group:/aws/lambda/$stack*"},
  {"Sid": "LogsList", "Effect": "Allow", "Action": "logs:DescribeLogGroups", "Resource": "*"},
  {"Sid": "FunctionRoles", "Effect": "Allow",
   "Action": ["iam:CreateRole", "iam:DeleteRole", "iam:GetRole", "iam:TagRole", "iam:UntagRole", "iam:AttachRolePolicy",
              "iam:DetachRolePolicy", "iam:PutRolePolicy", "iam:DeleteRolePolicy", "iam:GetRolePolicy",
              "iam:ListRolePolicies", "iam:ListAttachedRolePolicies", "iam:UpdateAssumeRolePolicy"],
   "Resource": "arn:aws:iam::$account:role/$stack-*"},
  {"Sid": "PassFunctionRoles", "Effect": "Allow", "Action": "iam:PassRole", "Resource": "arn:aws:iam::$account:role/$stack-*",
   "Condition": {"StringEquals": {"iam:PassedToService": "lambda.amazonaws.com"}}},
  {"Sid": "Apis", "Effect": "Allow", "Action": "apigateway:*", "Resource": [$apis]},
  {"Sid": "ApiTags", "Effect": "Allow", "Action": ["apigateway:GET", "apigateway:POST", "apigateway:PUT"], "Resource": "arn:aws:apigateway:$region::/tags/*"},
  {"Sid": "SignIn", "Effect": "Allow", "Action": "cognito-idp:*", "Resource": "arn:aws:cognito-idp:$region:$account:userpool/$pool"},
  {"Sid": "SignInDomain", "Effect": "Allow", "Action": "cognito-idp:DescribeUserPoolDomain", "Resource": "*"}
]}
EOF
)
if admin iam get-role --role-name "$role" >/dev/null 2>&1; then
  admin iam update-assume-role-policy --role-name "$role" --policy-document "$trust"
else
  admin iam create-role --role-name "$role" --assume-role-policy-document "$trust" --tags Key=Application,Value=OwnAppAnalytics \
    --description "Deploys OwnAppAnalytics" >/dev/null
fi
admin iam put-role-policy --role-name "$role" --policy-name deploy --policy-document "$policy"
echo "$role is ready, for $scope."
echo "In ~/.aws/config: [profile OWNAPPANALYTICS] region = $region, role_arn = arn:aws:iam::<account>:role/$role, source_profile = $profile"
