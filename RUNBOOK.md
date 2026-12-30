# AWS AI agent incident response runbook

Last updated: 2026-12-30

An AI agent incident is a credential incident with a decision-maker attached: cut the agent’s ability to act first, then work out why it acted. A blocked prompt does not undo a tool call that already ran.

## First 15 minutes

1. **Open the incident.** Record the time in UTC, the reporter, the account, the Region and the agent ID or ARN. Page the incident commander.
2. **Ask whether the agent is still acting.** Check its tool calls in the last 15 minutes. If it is writing, deleting, sending or spending, contain now and collect evidence in parallel.
3. **Identify every role involved.** The blast radius is the agent’s execution role, plus the role of each tool function, plus any credentials held for outside systems.
4. **Snapshot what containment destroys.** Save the agent configuration, session IDs and live session output (see Preserve evidence).
5. **Cut the tools, then the identity.** Throttle tool functions to zero. If that is not enough, attach the quarantine policy to the execution role (see Contain).
6. **Set the severity** and start the matching scenario playbook.

The on-call responder may take steps 1 to 5 without approval when they suspect a SEV1 or SEV2.

## Scope and assumptions

This runbook covers agents built on Amazon Bedrock Agents, on Bedrock AgentCore, or self-hosted on Lambda, ECS, EKS or EC2 and calling Bedrock models. It assumes a multi-account AWS Organization with a separate security account.

AWS responds to incidents in the Bedrock service itself. You respond to incidents [on your side of the shared responsibility model](https://docs.aws.amazon.com/bedrock/latest/userguide/security-incident-response.html): identities, prompts, tools, data and configuration.

Fill these in before adopting the runbook:

- [ ] Agent inventory: agent, owner, account, execution role, tools, data sources
- [ ] Names and contact details for each role below
- [ ] Break-glass role that can change IAM in every agent account
- [ ] Evidence bucket and its KMS key
- [ ] Regulatory and contractual notification deadlines, confirmed by legal

## Severity and roles

Severity follows what the agent did or could still do, not how alarming the prompt looks. The time targets are proposed starting points to adjust to your own commitments.

| Severity | Criteria | Contain within |
| --- | --- | --- |
| SEV1 | Confirmed data exposure, destructive or financial action, or stolen credentials in use | 15 minutes |
| SEV2 | Unauthorized tool call or poisoned data source, with no confirmed loss | 1 hour |
| SEV3 | Attack attempt that reached the model but caused no unauthorized action | 1 business day |
| SEV4 | Attempt blocked by a guardrail, or a policy question | Review weekly |

When unsure, choose the higher level and lower it later.

| Role | Decides or does |
| --- | --- |
| Incident commander | Sets severity, approves business-impacting containment, closes the incident |
| Cloud responder | Runs containment and evidence commands |
| Agent owner | Explains expected behavior, tools and prompts; builds the fix |
| Data owner | Confirms the sensitivity of data the agent could reach |
| Legal and privacy | Decides on notification and evidence hold |
| Communications lead | Sends internal and customer updates |

## Detect and triage

No single AWS alert covers agent misuse, so correlate identity, model and tool signals.

| Signal | Source | What it suggests |
| --- | --- | --- |
| `Impact:IAMUser/AnomalousModelInvocation` | GuardDuty AI Protection | Stolen credentials or model probing |
| `Impact:IAMUser/CostHarvesting` | GuardDuty AI Protection | Token abuse |
| `Impact:IAMUser/PromptInjection.Direct` | GuardDuty AI Protection with a Bedrock guardrail | Direct prompt attack that a guardrail caught |
| `GUARDRAIL_INTERVENED` spike | CloudTrail `ApplyGuardrail` data events | Active probing |
| New API or resource used by the execution role | CloudTrail | Tool misuse or role compromise |
| Changes to agents, guardrails, knowledge bases or logging | CloudTrail management events | Tampering |
| Sudden rise in tool calls or session length | CloudWatch, agent traces | Runaway loop or hijacked session |

> ⚠️ All three GuardDuty AI findings [default to Low severity](https://docs.aws.amazon.com/guardduty/latest/ug/findings-ai-protection.html). Route them by finding type, not severity, or they will sit unread. None is documented as covering indirect injection, where the malicious text arrives in a document, web page or tool result.

### Triage questions

These adapt the seven elements in the [AWS CIRT methodology for generative AI incidents](https://aws.amazon.com/blogs/security/methodology-for-incident-response-on-generative-ai-workloads) to agents.

1. **Access:** Who or what invoked the agent, and was that expected?
2. **Infrastructure:** Did anything change in the surrounding accounts, functions or networks?
3. **AI configuration:** Did the prompt, model, guardrail, tools or alias change?
4. **Data stores:** Did knowledge base sources, agent memory or training data change?
5. **Invocation:** Which inputs, including retrieved text and tool results, preceded the bad action?
6. **Private data:** What sensitive data did the agent read, and where did the output go?
7. **Agency:** Which actions did it take, and under whose permissions?

## Preserve evidence

Capture agent state before stopping it, because an AgentCore session’s microVM is [terminated and its memory sanitized](https://docs.aws.amazon.com/bedrock-agentcore/latest/devguide/runtime-sessions.html) when the session ends. If the agent is actively causing harm, contain first and record what was lost.

| Evidence | Where it lives | Watch for |
| --- | --- | --- |
| Prompts, responses, token counts | Bedrock model invocation logs | [Off by default](https://docs.aws.amazon.com/bedrock/latest/userguide/model-invocation-logging.html); covers only the `bedrock-runtime` endpoint |
| Agent and knowledge base calls | CloudTrail data events | Must be enabled per resource type |
| Model calls and configuration changes | CloudTrail management events | Event history keeps 90 days; use a trail for longer |
| Reasoning steps and tool calls | Agent traces, AgentCore spans in CloudWatch | Requires tracing or instrumentation beforehand |
| Tool activity | Lambda, container and gateway logs | Tool arguments are missing unless your code logs them |
| Retrieved content | S3 object versions, vector store, agent memory | Later syncs can overwrite the poisoned version |

Run [scripts/collect-evidence.sh](scripts/collect-evidence.sh), or save the configuration and permissions by hand:

```bash
# Bedrock Agents
aws bedrock-agent get-agent --agent-id AGENT_ID > agent.json
aws bedrock-agent list-agent-aliases --agent-id AGENT_ID > aliases.json
aws bedrock-agent list-agent-action-groups --agent-id AGENT_ID \
  --agent-version VERSION > action-groups.json

# AgentCore
aws bedrock-agentcore-control get-agent-runtime \
  --agent-runtime-id RUNTIME_ID > runtime.json

# Execution role and logging state
aws iam list-attached-role-policies --role-name ROLE > attached.json
aws iam list-role-policies --role-name ROLE > inline.json
aws bedrock get-model-invocation-logging-configuration > logging.json
```

- Copy evidence to a bucket in the security account with S3 Object Lock and restricted access.
- Record a SHA-256 hash, the collector and the UTC time for each file.
- Treat captured prompts as sensitive data and as hostile input. Do not paste them into another agent that has tools.

## Contain

Use the narrowest cut that stops the harm, and move to the next level if it does not hold. Check first whether other workloads share the tool or role.

```mermaid
flowchart LR
  caller["<b>Caller</b><br/>Block at the app or gateway<br/>Deactivate Bedrock API keys"]
  agent["<b>Agent and its role</b><br/>Quarantine the execution role<br/>Stop the runtime session<br/>Roll back the alias"]
  model["<b>Model</b><br/>Deny model invocation<br/>Enforce a guardrail"]
  knowledge["<b>Knowledge and memory</b><br/>Deny retrieval to the role<br/>Pause source ingestion"]
  tools["<b>Tools</b><br/>Set function concurrency to 0<br/>Delete the gateway target"]
  external["<b>Data and outside systems</b><br/>Rotate the tool credentials<br/>Revoke OAuth grants"]
  caller --> agent
  knowledge --> agent
  agent --> model
  agent --> tools
  tools --> external
```

### Level 1: Cut one tool

Setting reserved concurrency to zero stops new invocations of a Lambda tool. Record the current setting first so you can restore it.

```bash
aws lambda get-function-concurrency --function-name TOOL_FUNCTION
aws lambda put-function-concurrency --function-name TOOL_FUNCTION \
  --reserved-concurrent-executions 0
```

For an AgentCore Gateway tool, export the target, then delete it:

```bash
aws bedrock-agentcore-control get-gateway-target \
  --gateway-identifier GATEWAY_ID --target-id TARGET_ID > target.json
aws bedrock-agentcore-control delete-gateway-target \
  --gateway-identifier GATEWAY_ID --target-id TARGET_ID
```

> ⚠️ Disabling a Bedrock Agents action group does not protect production by itself. The API [edits only the `DRAFT` version](https://docs.aws.amazon.com/bedrock/latest/APIReference/API_agent_UpdateAgentActionGroup.html), while production aliases point to published versions. Cut the Lambda function, or move the alias to a known-good version.

### Level 2: Stop the session

```bash
aws bedrock-agentcore stop-runtime-session \
  --agent-runtime-arn RUNTIME_ARN --runtime-session-id SESSION_ID
```

This ends one session. The caller can start another, so pair it with a block on the caller or Level 3.

### Level 3: Quarantine the execution role

Use [policies/quarantine.json](policies/quarantine.json):

```json
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Sid": "IncidentQuarantine",
      "Effect": "Deny",
      "Action": "*",
      "Resource": "*"
    }
  ]
}
```

```bash
aws iam put-role-policy --role-name ROLE \
  --policy-name IncidentQuarantine \
  --policy-document file://policies/quarantine.json
```

The deny covers existing and new sessions once IAM propagates it. It also blocks any logging the agent does through this role. Lambda tools run under their own roles, so quarantine those too if a tool is compromised.

> ⚠️ Do not rely on **Revoke active sessions** alone. It [does not affect sessions created after about 30 seconds](https://docs.aws.amazon.com/IAM/latest/UserGuide/id_roles_use_revoke-sessions.html), and a running agent service simply assumes the role again.

### Level 4: Cut credentials outside the role

- **Long-term Bedrock API key:** deactivate it with the command below.
- **Short-term Bedrock API key:** it [cannot be revoked individually](https://docs.aws.amazon.com/bedrock/latest/userguide/api-keys-revoke.html). Invalidate the session that generated it, or deny both `bedrock:CallWithBearerToken` and `bedrock-mantle:CallWithBearerToken`.
- **Third-party tokens:** revoke them at the provider. An IAM deny does not cancel a token the agent has already fetched.

```bash
aws iam update-service-specific-credential --user-name USER \
  --service-specific-credential-id CREDENTIAL_ID --status Inactive
```

### Level 5: Isolate the account

Attach a pre-approved service control policy (SCP) that denies model and agent invocation, such as [policies/scp-deny-ai-invocation.json](policies/scp-deny-ai-invocation.json). This needs the incident commander’s approval. SCPs [do not affect the management account or service-linked roles](https://docs.aws.amazon.com/organizations/latest/userguide/orgs_manage_policies_scps.html).

### Confirm containment

- [ ] No successful calls from the execution role or tool roles after the quarantine time
- [ ] No new tool invocations or outbound messages
- [ ] No new access keys, roles, functions or schedules created by the agent
- [ ] No other agent shares the role, memory or knowledge base

## Scenario playbooks

Pick the closest match. Real incidents often combine two, such as an injection that leads to data leakage.

### A. Prompt injection

**Looks like:** the agent ignores its instructions, or acts on text found in a document, email, web page or tool result.

1. Find the first bad action in the trace and work back to the input that caused it.
2. Classify it. Direct injection came from the user; indirect injection came from retrieved or tool content.
3. Direct: block the caller. Indirect: remove the source and search for the same text in other sources.
4. List every tool call made after the injected text entered the context.
5. Check whether the text was saved to agent memory, where it would persist into later sessions.

**Fix:** require approval for high-impact tools, separate untrusted content from instructions, and enforce a guardrail. A guardrail lowers the odds but does not replace least privilege.

### B. Stolen agent or model credentials

**Looks like:** calls from an unfamiliar IP address, user agent or Region, or models the agent never uses.

1. Go straight to containment Level 3 or 4.
2. List every action by that role or key since the last known-good time, in all Regions.
3. Look for persistence: new users, keys, roles, trust policy changes, functions and schedules.
4. Find the leak: code repository, container image, logs, prompt text or a tool that returned environment variables.

**Fix:** replace long-term keys with roles and rotate every secret the role could read.

### C. Tool misuse or excessive agency

**Looks like:** the agent deletes, sends, buys or changes something no one asked for. There may be no attacker.

1. Cut the tool at Level 1.
2. Build a list of affected records from the tool logs and CloudTrail.
3. Decide with the data owner which actions to reverse, and in what order.
4. Compare the granted permissions with those the task needed.

**Fix:** narrow the tool’s scope, validate arguments in code, and add limits on count, value and rate.

### D. Poisoned knowledge base or memory

**Looks like:** consistently wrong or manipulated answers across users, often after a sync.

1. Pause ingestion and preserve the current object versions.
2. Identify who or what wrote the content, using S3 data events.
3. Restore the source to a clean version, then re-sync and confirm the bad chunks are gone.
4. Delete affected memory records.
5. Review answers and actions produced while the content was live.

**Fix:** restrict write access to sources and review changes before ingestion.

### E. Sensitive data leakage

**Looks like:** personal data, secrets or another customer’s data in an output, log or outbound tool call.

1. Establish what left, who received it and whether it can be recalled.
2. Engage legal and privacy immediately. Notification clocks may already be running.
3. Check whether the agent used its own broad permissions instead of the user’s.
4. Check for reused session IDs across users.
5. Find copies in invocation logs, traces and memory. Restrict access, and delete only after legal agrees.

**Fix:** enforce the user’s authorization in the tool or data layer, never in the prompt.

### F. Cost abuse or runaway loop

**Looks like:** a spike in tokens, invocations or session length.

1. Compare callers. One unfamiliar identity suggests theft (go to B); one known agent repeating itself suggests a loop.
2. For a loop, stop the session and disable whatever triggers it.
3. Estimate spend from token counts, because billing data lags.

**Fix:** set limits on steps, tokens and session time, and add budget actions.

## Eradicate and recover

Bring the agent back in stages, and only after the root cause is fixed and tested against the original attack.

1. Remove attacker persistence and poisoned content.
2. Rebuild the agent from version control, not from the running copy.
3. Rotate every secret the agent could read.
4. Reduce the execution role to the permissions the task needs.
5. Replay the attack input and close variants in a test account.
6. **Before lifting the quarantine, revoke older sessions on the role** with [policies/revoke-older-sessions.json](policies/revoke-older-sessions.json). Otherwise, stolen temporary credentials that have not expired work again once the deny is removed.
7. Remove the quarantine policy and restore the saved tool concurrency.
8. Restore read-only tools first, then write tools with human approval, then normal operation.

### Gate for return to service

- [ ] Root cause is documented and fixed
- [ ] The replayed attack causes no unauthorized action
- [ ] Logging and alerts fired during the replay
- [ ] Agent owner and incident commander both approve
- [ ] Heightened monitoring is set for 14 days (proposed)

## Communicate and close

Send updates every hour on a SEV1 and every four hours on a SEV2, even when nothing has changed. Use a channel the agent cannot read or post to.

**Status update template**

> **\[SEV#\] \[Agent name\]: \[contained / not contained\]** at \[UTC time\]
>
> **What happened:** \[one sentence\]
>
> **Impact:** \[systems, records and users; confirmed or suspected\]
>
> **Done so far:** \[actions\]
>
> **Next:** \[action, owner, time\]
>
> **Decision needed:** \[decision and by whom, or none\]

Legal decides on regulator, customer and partner notices. Open an AWS Support case if AWS resources were used in abuse or you need service-side help.

Hold the post-incident review within five business days. Answer these questions:

- Which input caused the action, and why did the agent have permission to do it?
- How long from first bad action to detection, and from detection to containment?
- Which evidence was missing?
- Which control would have stopped this without relying on the model to behave?
- Which other agents have the same weakness?

## Readiness checklist

The runbook fails without logging, because prompts and tool calls that were never recorded cannot be recovered. Do the first group before anything else.

**Visibility**

- [ ] Model invocation logging is on in every Region in use, with access restricted
- [ ] CloudTrail data events are on for the agent resource types in the appendix
- [ ] Agent tracing is on, and tools log their arguments, caller and session ID
- [ ] GuardDuty AI Protection is on, with its findings routed to on-call
- [ ] An SCP prevents workload accounts from disabling these logs

**Control**

- [ ] Each agent has its own execution role, with a permissions boundary
- [ ] High-impact tools require human approval enforced in code
- [ ] A prompt attack guardrail is enforced across the organization
- [ ] Knowledge base buckets use versioning and restricted writes
- [ ] Budgets and token limits exist per agent

**Practice**

- [ ] The quarantine policy and isolation SCP are pre-approved and tested
- [ ] The break-glass role is tested quarterly
- [ ] A tabletop exercise covers scenario A or B twice a year

## Appendix: queries and log settings

These are also saved as files in [queries/](queries). Test them in your environment before an incident. The Athena query assumes a CloudTrail table with the standard AWS schema, named `cloudtrail_logs`.

**Everything the execution role did (Athena)**

```sql
SELECT eventtime, eventsource, eventname, awsregion,
       sourceipaddress, useragent, errorcode, requestparameters
FROM cloudtrail_logs
WHERE useridentity.sessioncontext.sessionissuer.arn = 'EXECUTION_ROLE_ARN'
  AND eventtime BETWEEN '2026-01-01T00:00:00Z' AND '2026-01-02T00:00:00Z'
ORDER BY eventtime;
```

**Who is calling models, and how much (CloudWatch Logs Insights, invocation log group)**

```text
stats count(*) as calls,
      sum(input.inputTokenCount) as inputTokens,
      sum(output.outputTokenCount) as outputTokens
  by identity.arn, modelId
| sort inputTokens desc
```

**Find a known injection string (same log group)**

```text
fields @timestamp, identity.arn, modelId, requestId
| filter @message like /SUSPICIOUS TEXT/
| sort @timestamp asc
```

**Configuration tampering (Athena)**

```sql
SELECT eventtime, useridentity.arn, eventsource, eventname, requestparameters
FROM cloudtrail_logs
WHERE eventname IN ('UpdateAgent', 'UpdateAgentAlias', 'UpdateAgentActionGroup',
                    'UpdateGuardrail', 'DeleteGuardrail',
                    'UpdateAgentRuntime', 'UpdateGatewayTarget',
                    'DeleteModelInvocationLoggingConfiguration')
ORDER BY eventtime DESC;
```

For streaming calls, CloudTrail records [an extra completion event](https://docs.aws.amazon.com/bedrock/latest/userguide/logging-using-cloudtrail.html). Filter on `eventtype = 'AwsApiCall'` when counting invocations.

**CloudTrail data event types to enable**

| Platform | Resource types |
| --- | --- |
| Bedrock | `AWS::Bedrock::AgentAlias`, `InlineAgent`, `KnowledgeBase`, `FlowAlias`, `Guardrail` |
| AgentCore | `AWS::BedrockAgentCore::Runtime`, `RuntimeEndpoint`, `Gateway`, `Memory`, `WorkloadIdentity`, `CodeInterpreter`, `BrowserCustom` |
| Supporting services | `AWS::Lambda::Function` and `AWS::S3::Object` for tools and knowledge sources |

Each short name takes the prefix of the first entry in its row. Data events carry extra charges. The [CloudTrail data event list](https://docs.aws.amazon.com/awscloudtrail/latest/userguide/logging-data-events-with-cloudtrail.html) has the full set.
