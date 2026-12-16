{.push raises: [].}

import results

import logos_delivery/api/conf/modes
import logos_delivery/api/conf/kernel_conf
import logos_delivery/conf/kernel_conf as layer_kernel_conf
import logos_delivery/conf/messaging_conf as layer_messaging_conf
import logos_delivery/conf/adaptors/node_conf_adaptor

export modes, kernel_conf, layer_kernel_conf, layer_messaging_conf, node_conf_adaptor

type LogosDeliveryConf* = object
  ## Aggregates the per-layer config objects. A layer is mounted iff its config
  ## is present.
  kernelConf*: KernelConf
  messagingConf*: Opt[MessagingConf]

proc init*(T: type LogosDeliveryConf, kernelConf: KernelConf): LogosDeliveryConf =
  return LogosDeliveryConf(kernelConf: kernelConf)

proc init*(
    T: type LogosDeliveryConf, kernelConf: NodeCliConf
): ConfResult[LogosDeliveryConf] =
  ## A kernel-only node, from `kernelConf` as-is.
  let kernel = KernelConf.init(kernelConf).valueOr:
    return err("invalid kernel-only config: " & error)
  return ok(LogosDeliveryConf.init(kernel))

proc init*(
    T: type LogosDeliveryConf, cli: NodeCliConf, messaging: MessagingConf
): ConfResult[LogosDeliveryConf] =
  ## A node with the Messaging API, from `cli` as-is: no mode is applied.
  ## Start `messaging` from `MessagingConf.init(cli)`.
  # An anonymity level above `None` mounts mix: the send path can use only a
  # mix that the node mounts.
  var kernelCli = cli
  if messaging.anonymityLevel != AnonymityLevel.None:
    if cli.mix == Opt.some(false):
      return err(
        "invalid messaging config: the anonymity level needs mix, but mix=false was set: " &
          $messaging.anonymityLevel
      )
    kernelCli.mix = Opt.some(true)
  let kernel = KernelConf.init(kernelCli).valueOr:
    return err("invalid kernel config of a messaging node: " & error)
  return ok(LogosDeliveryConf(kernelConf: kernel, messagingConf: Opt.some(messaging)))

proc init*(
    T: type LogosDeliveryConf,
    cli: NodeCliConf,
    mode: LogosDeliveryMode,
    messaging = Opt.none(MessagingConf),
): ConfResult[LogosDeliveryConf] =
  ## A node with the Messaging API: `mode` shapes the protocol flags of `cli`.
  ## Without `messaging` the node takes `MessagingConf.init(cli)`.
  var expanded = cli
  applyMode(expanded, mode)
  applyModeFlags(expanded, DefaultKernelModeFlags)
  let messagingConf =
    if messaging.isSome():
      messaging.get()
    else:
      MessagingConf.init(expanded).valueOr:
        return err("invalid default messaging config: " & error)
  return LogosDeliveryConf.init(expanded, messagingConf)

{.pop.}
