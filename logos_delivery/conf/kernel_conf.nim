## The kernel config: the network, the protocols this node runs and its own
## settings.

{.push raises: [].}

import std/strutils, results
import
  std/sequtils,
  chronos,
  stint,
  libp2p/protocols/kademlia/types,
  libp2p/protocols/service_discovery/types as sd_types,
  mix_rln_spam_protection/module_api
import
  logos_delivery/waku/factory/[waku_conf, waku_conf_parts, networks_config],
  logos_delivery/waku/discovery/waku_kademlia,
  logos_delivery/waku/waku_core/topics/sharding,
  logos_delivery/waku/waku_enr/capabilities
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

func configuredStoreNodes*(self: KernelConf): seq[string] =
  ## The network's store nodes, and then the node's own store node, once.
  let (preset, own) = (self.networkConf.storeNodes, self.protocolsConf.store.storeNode)
  if own == "" or own in preset:
    return preset
  return preset & own

proc subscribeShards*(self: KernelConf): Result[seq[uint16], string] =
  ## Every shard of the network unless the node names some, plus the shards of
  ## the content topics.
  let sharding = self.networkConf.sharding
  var shards = self.nodeConf.subscriptions.shards
  if shards.len == 0 and sharding.kind == AutoSharding:
    shards = toSeq(sharding.shards)
  return resolveSubscribeShards(
    sharding, self.networkConf.clusterId, shards,
    self.nodeConf.subscriptions.contentTopics,
  )

proc checkExtraListenShards*(
    self: KernelConf, subscribeShards: seq[uint16]
): Result[void, string] =
  let extra = self.networkConf.extraListenShards
  var shards = subscribeShards
  for shard in extra:
    if shard notin shards:
      shards.add(shard)
  if shards.len > MaxAllowedSubscribedShard:
    return err(
      "too many shards with extra-listen-shard, the maximum supported is: " &
        $MaxAllowedSubscribedShard & ": " & $shards.len
    )
  return ok()

proc discv5Conf*(self: KernelConf, bootstrapEnrs: seq[string]): Opt[Discv5Conf] =
  if not self.networkConf.discovery.discv5:
    return Opt.none(Discv5Conf)
  let d = self.nodeConf.discovery
  return Opt.some(
    Discv5Conf(
      bootstrapNodes: bootstrapEnrs & self.networkConf.discovery.discv5BootstrapNodes,
      enrAutoUpdate: d.discv5EnrAutoUpdate,
      udpPort: d.discv5UdpPort,
    )
  )

proc kademliaConf*(
    self: KernelConf, flags: CapabilitiesBitfield
): Result[Opt[KademliaDiscoveryConf], string] =
  if not self.networkConf.discovery.kademlia or self.nodeConf.discovery.kademliaInPlugin:
    return ok(Opt.none(KademliaDiscoveryConf))
  let nodes = ?parseKadBootstrapNodes(self.networkConf.discovery.kadBootstrapNodes)
  let (random, service) = lookupIntervals(self.nodeConf.discovery)
  return ok(
    Opt.some(
      KademliaDiscoveryConf(
        clusterId: self.networkConf.clusterId,
        bootstrapNodes: nodes,
        randomLookupInterval: random,
        serviceLookupInterval: service,
        kadDhtConfig: KadDHTConfig.new(),
        discoConfig: sd_types.ServiceDiscoveryConfig.new(),
        # A node that serves nothing consumes discovery rather than providing it.
        clientMode: not flags.isServiceNode(),
        xprPublishing: true,
      )
    )
  )

proc externalDiscoveryConf*(
    self: KernelConf
): Result[Opt[ExternalDiscoveryConf], string] =
  if not self.networkConf.discovery.kademlia or
      not self.nodeConf.discovery.kademliaInPlugin:
    return ok(Opt.none(ExternalDiscoveryConf))
  let nodes = ?pluginBootstrapNodes(self.networkConf.discovery.kadBootstrapNodes)
  let (random, service) = lookupIntervals(self.nodeConf.discovery)
  return ok(
    Opt.some(
      ExternalDiscoveryConf(
        serviceLookupInterval: service,
        randomLookupInterval: random,
        bootstrapNodes: nodes,
      )
    )
  )

proc storeServiceConf*(self: KernelConf): Result[Opt[StoreServiceConf], string] =
  let (store, archive) = (self.protocolsConf.store, self.nodeConf.archive)
  if not store.enabled:
    return ok(Opt.none(StoreServiceConf))
  if archive.messageDbUrl == "":
    return err("store.dbUrl is not specified")
  let policies = parseRetentionPolicies(archive.messageRetentionPolicy).valueOr:
    return err("invalid retention policies: " & error)
  return ok(
    Opt.some(
      StoreServiceConf(
        dbMigration: archive.messageDbMigration,
        dbURl: archive.messageDbUrl,
        dbVacuum: archive.messageDbVacuum,
        maxNumDbConnections: archive.maxNumDbConnections,
        retentionPolicies: policies,
        storeSyncConf: store.sync,
      )
    )
  )

func rlnEnabled*(self: KernelConf): Opt[bool] =
  ## A network that requires RLN turns it on for its relay nodes only.
  let rln = self.networkConf.rln
  if rln.enabled.isNone() and rln.required and self.protocolsConf.relay:
    return Opt.some(true)
  return rln.enabled

func rlnEvmConf*(self: KernelConf): Result[Opt[waku_conf.RlnConf], string] =
  ## Without a contract address and credentials the on-chain backend is not
  ## chosen: RLN is left to a plugin the host registers over FFI.
  let (net, node) = (self.networkConf.rln, self.nodeConf.rln)
  if not self.rlnEnabled().get(false):
    return ok(Opt.none(waku_conf.RlnConf))
  if net.ethContractAddress == "" and node.credPath == "":
    return ok(Opt.none(waku_conf.RlnConf))
  let creds = ?rlnCreds(node.credPath, node.credPassword)
  if net.chainId == 0.u256:
    return err("RLN Relay Chain Id is not specified")
  if node.ethClientUrls.len == 0:
    return err("rlnRelay.ethClientUrls is not specified")
  if net.ethContractAddress == "":
    return err("rlnRelay.ethContractAddress is not specified")
  return ok(
    Opt.some(
      waku_conf.RlnConf(
        chainId: net.chainId,
        credIndex: node.credIndex,
        creds: creds,
        dynamic: net.dynamic,
        ethClientUrls: node.ethClientUrls,
        ethContractAddress: net.ethContractAddress,
        epochSizeSec: net.epochSizeSec,
        userMessageLimit: node.userMessageLimit.get(net.userMessageLimit),
      )
    )
  )

proc mixConf*(self: KernelConf): Result[Opt[waku_conf.MixConf], string] =
  let (mix, net) = (self.protocolsConf.mix, self.networkConf.mix)
  let rlnConfig =
    if mix.rlnRegistryId.len > 0:
      Opt.some(
        ?mixRlnConfig(mix.rlnRegistryId, net.rlnIdentifierHex, net.rlnMetadataTopic)
      )
    else:
      Opt.none(ModuleRlnConfig)
  if not mix.enabled:
    if rlnConfig.isSome():
      return err("Mix-RLN requires Mix to be enabled")
    return ok(Opt.none(waku_conf.MixConf))
  return ok(
    Opt.some(
      waku_conf.MixConf(
        mixKey: ?mixKey(mix.mixKey, net.keyRotation),
        # A rotating node takes mix keys from discovery only.
        mixnodes:
          if net.keyRotation:
            @[]
          else:
            net.nodes,
        allowAllAddresses: mix.allowAllAddresses,
        keyRotation: net.keyRotation,
        mixRlnConfig: rlnConfig,
      )
    )
  )

{.pop.}
