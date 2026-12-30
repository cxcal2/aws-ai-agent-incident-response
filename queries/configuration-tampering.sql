-- Athena: changes to agents, guardrails, gateways and invocation logging.
SELECT eventtime, useridentity.arn, eventsource, eventname, requestparameters
FROM cloudtrail_logs
WHERE eventname IN ('UpdateAgent', 'UpdateAgentAlias', 'UpdateAgentActionGroup',
                    'UpdateGuardrail', 'DeleteGuardrail',
                    'UpdateAgentRuntime', 'UpdateGatewayTarget',
                    'DeleteModelInvocationLoggingConfiguration')
ORDER BY eventtime DESC;
