## What every node of a network shares. A preset is a `NetworkConf` value
## (`NetworkConf.init(preset = name)`) that a caller may edit.

{.push raises: [].}

import results, chronicles
import
  logos_delivery/waku/factory/[networks_config, validator_signed, preset_registry],
  logos_delivery/waku/common/utils/parse_size_units,
  logos_delivery/waku/waku_core/message/default_values,
  logos_delivery/waku/waku_mix/protocol,
  tools/confutils/entry_nodes
import ./[discovery_network_conf, rln_network_conf, mix_network_conf]

export
  results, networks_config, ProtectedShard, discovery_network_conf, rln_network_conf,
  mix_network_conf

logScope:
  topics = "conf preset"

type NetworkConf* = object
  clusterId*: uint16
  sharding*: ShardingConf = ShardingConf(kind: StaticSharding)
  maxMessageSizeBytes*: uint64 = DefaultMaxWakuMessageSize
  protectedShards*: seq[ProtectedShard] = @[]
  extraListenShards*: seq[uint16]
    ## Deprecated: removed once Status's shard migration ends.
  entryNodes*: seq[string] ## `enrtree:`, `enr:` or multiaddr entries.
  storeNodes*: seq[string]
  discovery*: DiscoveryNetworkConf
  rln*: RlnNetworkConf
  mix*: MixNetworkConf

proc entryStaticNodes*(entryNodes: seq[string]): seq[string] =
  ## The multiaddrs that `entryNodes` dials, the ones of its ENRs included. A
  ## preset's entry nodes are checked when it is registered.
  let processed = processEntryNodes(entryNodes).valueOr:
    return @[]
  return processed[2]

proc presetMixNodes(self: NetworkPresetConf): seq[MixNodePubInfo] =
  ## A node that rotates its mix key ignores these: see `KernelConf.mixNodes`.
  var mixNodes: seq[MixNodePubInfo]
  for entry in self.mixnodes:
    let mixNode = parseMixNode(entry).valueOr:
      # A preset entry is compiled in: a malformed one is the node's own fault.
      error "Skipping a malformed mix node in the network conf",
        entry = entry, error = error
      continue
    mixNodes.add(mixNode)
  return mixNodes

proc init*(
    T: typedesc[NetworkConf], presetConf: NetworkPresetConf
): Result[NetworkConf, string] =
  let maxMessageSizeBytes = parseMsgSize(presetConf.maxMessageSize).valueOr:
    return err("invalid max message size in preset: " & error)

  var kadBootstrapNodes = presetConf.kadBootstrapNodes
  # Kademlia also bootstraps from the entry nodes, so that a preset whose entry
  # nodes are plain multiaddrs does not start with empty buckets.
  if presetConf.enableKadDiscovery:
    kadBootstrapNodes.add(entryStaticNodes(presetConf.entryNodes))

  return ok(
    NetworkConf(
      clusterId: presetConf.clusterId,
      sharding: presetConf.shardingConf,
      maxMessageSizeBytes: maxMessageSizeBytes,
      extraListenShards: presetConf.extraListenShards,
      entryNodes: presetConf.entryNodes,
      storeNodes: presetConf.storeNodes,
      discovery: DiscoveryNetworkConf(
        discv5: presetConf.discv5Discovery,
        kademlia: presetConf.enableKadDiscovery,
        rendezvous: presetConf.rendezvous,
        kadBootstrapNodes: kadBootstrapNodes,
        discv5BootstrapNodes: presetConf.discv5BootstrapNodes,
      ),
      rln:
        if presetConf.rlnRelay:
          RlnNetworkConf(
            required: true,
            validation: not presetConf.rlnDisableValidation,
            ethContractAddress: presetConf.rlnRelayEthContractAddress,
            chainId: presetConf.rlnRelayChainId,
            dynamic: presetConf.rlnRelayDynamic,
            epochSizeSec: presetConf.rlnEpochSizeSec,
            userMessageLimit: presetConf.rlnRelayUserMessageLimit,
          )
        else:
          RlnNetworkConf(validation: not presetConf.rlnDisableValidation),
      mix: MixNetworkConf(
        enabled: presetConf.mix,
        nodes: presetConf.presetMixNodes(),
        keyRotation: presetConf.mixKeyRotation,
      ),
    )
  )

proc init*(T: typedesc[NetworkConf], preset: string): Result[NetworkConf, string] =
  ## The network of the preset named `preset`, built-in or registered.
  let presetConf = (?lookupPreset(preset)).valueOr:
    return err("unknown network preset: " & preset)
  return NetworkConf.init(presetConf)

{.pop.}
