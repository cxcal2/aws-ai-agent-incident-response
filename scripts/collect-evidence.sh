#!/usr/bin/env bash
# Save agent, role and logging configuration as incident evidence.
# Makes read-only AWS calls. Failed calls are recorded and do not stop the run.
set -uo pipefail
umask 077

usage() {
  cat <<'USAGE'
Usage: collect-evidence.sh --role ROLE_NAME [options]
  --role NAME            Execution role to capture (required)
  --agent-id ID          Bedrock Agents agent ID
  --agent-version VER    Agent version for action groups (default: DRAFT)
  --runtime-id ID        AgentCore runtime ID
  --function NAME        Lambda tool function (repeatable)
  --out DIR              Parent folder for output (default: evidence)
Set the account and Region with AWS_PROFILE and AWS_REGION.
Exit codes: 0 all captured, 1 some calls failed, 2 could not start.
USAGE
}

role= agent= version=DRAFT runtime= out=evidence functions=()
while [ $# -gt 0 ]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --role|--agent-id|--agent-version|--runtime-id|--function|--out)
      [ $# -ge 2 ] || { echo "Missing value for $1" >&2; exit 2; }
      case "$1" in
        --role) role=$2 ;; --agent-id) agent=$2 ;; --agent-version) version=$2 ;;
        --runtime-id) runtime=$2 ;; --function) functions+=("$2") ;; --out) out=$2 ;;
      esac
      shift 2 ;;
    *) echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
done
[ -n "$role" ] || { usage >&2; exit 2; }

dir="$out/$(date -u +%Y%m%dT%H%M%SZ)-$$"
mkdir -p "$out" && mkdir "$dir" || exit 2
failed=0

save() { # save FILE AWS_ARGS...
  local file=$1; shift
  if aws "$@" --output json > "$dir/$file" 2> "$dir/$file.err"; then
    rm -f "$dir/$file.err"; echo "saved   $file"
  else
    rm -f "$dir/$file"; failed=$((failed + 1)); echo "FAILED  $file (see $file.err)" >&2
  fi
}

save caller.json sts get-caller-identity
[ -f "$dir/caller.json" ] || { echo "AWS credentials are not working; stopping." >&2; exit 2; }

save role.json iam get-role --role-name "$role"
save role-attached.json iam list-attached-role-policies --role-name "$role"
save role-inline.json iam list-role-policies --role-name "$role"

if names=$(aws iam list-role-policies --role-name "$role" --query 'PolicyNames[]' --output text 2>/dev/null); then
  for name in $names; do
    [ "$name" = None ] || save "inline-$name.json" iam get-role-policy --role-name "$role" --policy-name "$name"
  done
fi
if arns=$(aws iam list-attached-role-policies --role-name "$role" --query 'AttachedPolicies[].PolicyArn' --output text 2>/dev/null); then
  for arn in $arns; do
    [ "$arn" = None ] && continue
    ver=$(aws iam get-policy --policy-arn "$arn" --query Policy.DefaultVersionId --output text 2>/dev/null)
    save "attached-${arn##*/}.json" iam get-policy-version --policy-arn "$arn" --version-id "${ver:-unknown}"
  done
fi

save invocation-logging.json bedrock get-model-invocation-logging-configuration
if [ -n "$agent" ]; then
  save agent.json bedrock-agent get-agent --agent-id "$agent"
  save agent-aliases.json bedrock-agent list-agent-aliases --agent-id "$agent"
  save agent-action-groups.json bedrock-agent list-agent-action-groups --agent-id "$agent" --agent-version "$version"
fi
[ -z "$runtime" ] || save runtime.json bedrock-agentcore-control get-agent-runtime --agent-runtime-id "$runtime"
for fn in ${functions[@]+"${functions[@]}"}; do
  save "lambda-${fn##*:}.json" lambda get-function-configuration --function-name "$fn"
  save "lambda-${fn##*:}-concurrency.json" lambda get-function-concurrency --function-name "$fn"
done

(cd "$dir" && sha256sum -- * > ../manifest.$$ && mv ../manifest.$$ SHA256SUMS) || failed=$((failed + 1))
echo "Evidence: $dir ($failed failed)"
echo "Treat it as sensitive: Lambda settings can include secrets in environment variables."
[ "$failed" -eq 0 ]
