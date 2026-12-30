-- Athena: everything the execution role did. Set the role ARN and time range.
SELECT eventtime, eventsource, eventname, awsregion,
       sourceipaddress, useragent, errorcode, requestparameters
FROM cloudtrail_logs
WHERE useridentity.sessioncontext.sessionissuer.arn = 'EXECUTION_ROLE_ARN'
  AND eventtime BETWEEN '2026-01-01T00:00:00Z' AND '2026-01-02T00:00:00Z'
ORDER BY eventtime;
