# AWS AI agent incident response

A runbook, policies and queries for responding when an AI agent on AWS is attacked, leaks data or takes an action it should not. It covers Amazon Bedrock Agents, Bedrock AgentCore and self-hosted agents that call Bedrock models.

**In an incident now?** Go to [First 15 minutes](RUNBOOK.md#first-15-minutes).

## Contents

| Path | Use |
| --- | --- |
| [RUNBOOK.md](RUNBOOK.md) | Triage, evidence, containment, six scenario playbooks and recovery |
| [scripts/collect-evidence.sh](scripts/collect-evidence.sh) | Saves role, agent, tool and logging configuration with SHA-256 hashes |
| [policies/quarantine.json](policies/quarantine.json) | Denies everything to a compromised role |
| [policies/revoke-older-sessions.json](policies/revoke-older-sessions.json) | Blocks old sessions before the quarantine is lifted |
| [policies/scp-deny-ai-invocation.json](policies/scp-deny-ai-invocation.json) | Stops model and agent invocation across an account |
| [queries/](queries) | `.sql` files for Athena, `.txt` files for CloudWatch Logs Insights |

## Before you rely on it

- [ ] Test the policies, script and queries in a non-production account
- [ ] Fill in the agent inventory, contacts and deadlines listed in [Scope and assumptions](RUNBOOK.md#scope-and-assumptions)
- [ ] Work through the [Readiness checklist](RUNBOOK.md#readiness-checklist), starting with logging

Keep account IDs, contact details and evidence out of this repository if it will be shared or made public.

## Collect evidence

Requires Bash and a recent AWS CLI v2. Older versions lack the `bedrock-agentcore` commands. The script makes read-only AWS calls.

```bash
AWS_PROFILE=incident AWS_REGION=us-east-1 ./scripts/collect-evidence.sh \
  --role AGENT_ROLE --agent-id AGENT_ID --agent-version 3 --function TOOL_FUNCTION
```

Output goes to `evidence/`, which Git ignores. It captures configuration only, so export logs, traces and session output separately.

## Quarantine a role

This stops every workload using the role. Check whether it is shared first.

```bash
aws iam put-role-policy --role-name ROLE --policy-name IncidentQuarantine \
  --policy-document file://policies/quarantine.json
```

Before removing the quarantine, set the current UTC time (such as `2026-01-01T00:00:00Z`) in `revoke-older-sessions.json` and attach it as a separate policy. Otherwise, stolen credentials that have not expired work again.

## License

[MIT](LICENSE)
