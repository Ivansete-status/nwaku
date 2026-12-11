## Leaf module for the app-level mode / entry-layer enums.
##
## These appear on `LogosDeliveryNodeConf` (in `tools/confutils/cli_args`), so
## they live in a module that imports nothing from the config/api layers.
## `logos_delivery_conf` re-exports them.

import results

type LogosDeliveryMode* {.pure.} = enum
  ## Drives the kernel-internal protocol mountings. The node CLI rejects a mode
  ## with `--entry-layer=kernel`.
  Edge # client-only node
  Core # full service node

type EntryLayer* {.pure.} = enum
  ## Selects which API layer `LogosDelivery` instantiates.
  kernel # transport kernel only; an explicit `mode` is rejected
  messaging # kernel + messaging client
  channels # kernel + messaging + reliable channels

const CoreModeMix* = Opt.none(bool)
  ## Whether Core mode turns Mix on by itself. Unset: Mix is off until a level
  ## above `None`, a preset or `mix=true` turns it on. `Opt.some(true)` makes
  ## every Core node a mix node, also at the kernel entry, which never reads an
  ## anonymity level.

type AnonymityLevel* {.pure.} = enum
  None ## Never use Mix. Send over the plain path, relay then lightpush.
  Preferred
    ## Try Mix first. Take the plain path at once when Mix cannot attempt the
    ## send, or when the message does not fit in one Mix message. Take it after
    ## the Mix window when Mix gets no answer.
    ## After a plain path attempt that may have sent the message, never use Mix again.
  Required
    ## Use Mix only. Never use the plain path. When Mix cannot attempt the send,
    ## keep trying for a short grace (`MixUnusableGrace`), then fail.
    ## A message that does not fit in one Mix message fails at once.

const DefaultAnonymityLevel* = AnonymityLevel.None
  ## The level of a node with the Messaging API that sets none and whose network
  ## preset runs no Mix, in both modes. A level above `None` mounts Mix.

const DefaultP2pReliability* = true

const PresetMixAnonymityLevel* = AnonymityLevel.Preferred
  ## The level of a node that sets none on a network preset that runs Mix
  ## (`NetworkPresetConf.mix`, the `logos.dev` and `logos.test` presets).
  ## An explicit `mix=false` without a level means `None` on any preset.
