{.push raises: [].}

import std/strutils, results

import logos_delivery/api/conf/modes
import logos_delivery/api/conf/messaging_conf
import logos_delivery/api/conf/channels_conf

export modes, messaging_conf, channels_conf

type LogosDeliveryConf* = object
  ## Aggregates the per-layer config objects. A layer is mounted iff its config
  ## is present.
  kernelFlags*: KernelFlags
  messagingConf*: Opt[MessagingClientConf]
  channelsConf*: Opt[ReliableChannelManagerConf]

proc init*(T: type LogosDeliveryConf, kernelFlags: KernelFlags): LogosDeliveryConf =
  return LogosDeliveryConf(kernelFlags: kernelFlags)

proc init*(
    T: type LogosDeliveryConf,
    kernelFlags: KernelFlags,
    messagingConf: MessagingClientConf,
    channelsConf: Opt[ReliableChannelManagerConf],
): ConfResult[LogosDeliveryConf] =
  ## A node with the Messaging API. An anonymity level above `None` mounts mix,
  ## because the send path can use only a mix that the node mounts. Without a
  ## level the node takes `presetAnonymityLevel(preset)`, unless it sets
  ## `mix=false`: then the level is `None`.
  var kernel = kernelFlags
  kernel.setSome("mix", messagingConf.mix)
  let mixOff = kernel.value("mix").get("").strip().toLowerAscii() == "false"
  var messaging = messagingConf
  let anonymityLevel =
    if messagingConf.anonymityLevel.isSome():
      messagingConf.anonymityLevel.get()
    elif mixOff:
      AnonymityLevel.None
    else:
      presetAnonymityLevel(kernel.value("preset").get(""))
  messaging.anonymityLevel = Opt.some(anonymityLevel)
  if anonymityLevel != AnonymityLevel.None:
    if mixOff:
      return
        err("anonymityLevel=" & $anonymityLevel & " needs mix, but mix=false was set")
    kernel.set("mix", true)
  kernel.setSome("mixkey", messagingConf.mixKey)
  kernel.setSome("mixnode", messagingConf.mixNodes)
  kernel.setSome("mix-rln-registry-id", messagingConf.mixRlnRegistryId)
  kernel.setSome("mix-rln-identifier-hex", messagingConf.mixRlnIdentifierHex)
  kernel.setSome("mix-rln-metadata-topic", messagingConf.mixRlnMetadataTopic)
  kernel.setSome("mix-allow-all-addresses", messagingConf.mixAllowAllAddresses)
  kernel.setSome("mix-key-rotation", messagingConf.mixKeyRotation)
  return ok(
    LogosDeliveryConf(
      kernelFlags: kernel,
      messagingConf: Opt.some(messaging),
      channelsConf: channelsConf,
    )
  )

proc init*(
    T: type LogosDeliveryConf,
    entryLayer: EntryLayer = EntryLayer.channels,
    mode: LogosDeliveryMode,
    preset: string,
    messagingOverrides: MessagingClientConf,
    channelsOverrides: ReliableChannelManagerConf,
): ConfResult[LogosDeliveryConf] =
  ## Structured (preset + overrides) entry: `mode` and `preset` shape the kernel
  ## conf for every layer, `kernel` included - it just yields no upper layers.
  ## `init(kernelConf)` is the raw entry that takes a caller's config as-is.
  let merged = merge(?resolvePreset(preset), messagingOverrides)
  let kernelFlags = merged.toKernelFlags(mode, preset)
  if entryLayer == EntryLayer.kernel:
    return ok(LogosDeliveryConf.init(kernelFlags))
  return LogosDeliveryConf.init(
    kernelFlags,
    merged,
    if entryLayer == EntryLayer.channels:
      Opt.some(channelsOverrides)
    else:
      Opt.none(ReliableChannelManagerConf),
  )

{.pop.}
