## The kernel config: the network, the protocols this node runs and its own
## settings.

{.push raises: [].}

import std/strutils, results
import logos_delivery/waku/factory/waku_conf_parts
import ./network/network_conf, ./protocols/protocols_conf, ./node/node_conf

export network_conf, protocols_conf, node_conf

type KernelConf* = object
  networkConf*: NetworkConf
  protocolsConf*: ProtocolsConf
  nodeConf*: NodeConf

func checkShards(self: KernelConf): Result[void, string] =
  let sharding = self.networkConf.sharding
  if self.networkConf.extraListenShards.len > 0 and sharding.kind != AutoSharding:
    return err("extra-listen-shard needs auto-sharding")
  if sharding.kind == AutoSharding:
    if sharding.shards.hasDuplicates():
      return err("the network repeats a shard: " & $sharding.shards)
    for shard in self.nodeConf.subscriptions.shards:
      if shard notin sharding.shards:
        return err("subscribed shard is not a shard of the network: " & $shard)
  return ok()

func checkNoEmptyStrings(self: KernelConf): Result[void, string] =
  if isEmptyOrWhitespace(self.nodeConf.peerManager.relayServiceRatio):
    return err("relay-service-ratio is an empty string")
  for node in self.networkConf.entryNodes:
    if isEmptyOrWhitespace(node):
      return err("entry node is an empty string")
  return ok()

proc validate*(self: KernelConf): Result[void, string] =
  ## Checks what each part alone cannot. The values are checked one by one when
  ## the kernel reads them.
  self.checkShards().isOkOr:
    return err("invalid sharding: " & error)
  self.nodeConf.transport.validate().isOkOr:
    return err("invalid transport config: " & error)
  self.checkNoEmptyStrings().isOkOr:
    return err("empty config value: " & error)
  checkMaxMessageSize(self.networkConf.maxMessageSizeBytes).isOkOr:
    return err("invalid network config: " & error)
  return ok()

{.pop.}
