#!/usr/bin/env bash
# Usage: ./deploy.sh <web-acl-name> [region]
# Deploy in the same region as the ALB and web ACL. The stack finds the
# web ACL's Count mode rules itself and creates one alarm per rule.
# Re-running re-reads the rules, so run it again after changing the web ACL.
set -euo pipefail

WEB_ACL="${1:?usage: $0 <web-acl-name> [region]}"
REGION="${2:-${AWS_REGION:-$(aws configure get region)}}"
STACK="waf-count-alerts-${WEB_ACL}"

aws cloudformation deploy \
  --region "$REGION" \
  --stack-name "$STACK" \
  --template-file "$(dirname "$0")/template.yaml" \
  --capabilities CAPABILITY_IAM \
  --parameter-overrides \
    "WebACLName=${WEB_ACL}" \
    "NotificationEmail=Acompany@email.com" \
    "Threshold=100" \
    "PeriodSeconds=300" \
    "EvaluationPeriods=1" \
    "RescanToken=$(date +%s)"

aws cloudformation describe-stacks --region "$REGION" --stack-name "$STACK" \
  --query "Stacks[0].Outputs[?OutputKey=='MonitoredRules' || OutputKey=='AlarmCount'].[OutputKey,OutputValue]" \
  --output text
echo "If this is the first deploy, confirm the SNS subscription email sent to Acompany@email.com."
