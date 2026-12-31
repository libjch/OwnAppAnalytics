#!/bin/sh
# Creates an account that can read the page, or changes the apps it sees.
#
#   ./account.sh <email> all
#   ./account.sh <email> <app> [<app>...]
#
# STACK and AWS_PROFILE choose the deployment. A new account receives an email with a temporary password.
set -eu
[ $# -ge 2 ] || { sed -n '2,8p' "$0"; exit 2; }
email=$1; shift
stack=${STACK:-ownappanalytics}
output() { aws cloudformation describe-stacks --stack-name "$stack" --query "Stacks[0].$1" --output text; }
pool=$(output "Outputs[?OutputKey=='UserPoolId'].OutputValue")
apps=$(output "Parameters[?ParameterKey=='Apps'].ParameterValue")
for app in "$@"; do
  case ",$apps,all," in *",$app,"*) ;; *) echo "Unknown app: $app. Known: $apps" >&2; exit 1 ;; esac
done

if ! aws cognito-idp admin-get-user --user-pool-id "$pool" --username "$email" >/dev/null 2>&1; then
  aws cognito-idp admin-create-user --user-pool-id "$pool" --username "$email" --desired-delivery-mediums EMAIL \
    --user-attributes "Name=email,Value=$email" Name=email_verified,Value=true >/dev/null
  echo "Invitation sent to $email."
fi
groups() { aws cognito-idp admin-list-groups-for-user --user-pool-id "$pool" --username "$email" --query 'Groups[].GroupName' --output text; }
for old in $(groups); do
  case " $* " in *" $old "*) ;; *) aws cognito-idp admin-remove-user-from-group --user-pool-id "$pool" --username "$email" --group-name "$old" ;; esac
done
for app in "$@"; do
  aws cognito-idp get-group --user-pool-id "$pool" --group-name "$app" >/dev/null 2>&1 ||
    aws cognito-idp create-group --user-pool-id "$pool" --group-name "$app" >/dev/null
  aws cognito-idp admin-add-user-to-group --user-pool-id "$pool" --username "$email" --group-name "$app"
done
echo "$email sees: $(groups)"
