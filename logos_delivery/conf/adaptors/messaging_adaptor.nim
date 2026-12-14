## `MessagingConf` from the `MessagingClientConf` that the CLI and the
## library config parse.

{.push raises: [].}

import results
import logos_delivery/api/conf/messaging_conf, ../messaging_conf

func init*(T: typedesc[MessagingConf], client: MessagingClientConf): MessagingConf =
  ## An unset field takes the value `MessagingClient` gives it.
  let defaults = MessagingConf()
  return MessagingConf(
    reliability: client.reliabilityEnabled.get(defaults.reliability),
    anonymityLevel: client.anonymityLevel.get(DefaultAnonymityLevel),
    rateLimit: client.rateLimitConfig(),
    backfill: client.backfillEnabled.get(defaults.backfill),
    backfillRequestTimeoutSec:
      client.backfillRequestTimeoutSeconds.get(defaults.backfillRequestTimeoutSec),
  )

{.pop.}
