## The kernel config: the network, the protocols this node runs and its own
## settings.

{.push raises: [].}

import
  std/[sequtils, strutils],
  results,
  chronicles,
  chronos,
  libp2p/multiaddress,
  stint,
  libp2p/protocols/kademlia/types,
  libp2p/protocols/service_discovery/types as sd_types,
  mix_rln_spam_protection/module_api
import
  logos_delivery/waku/factory/[waku_conf, waku_conf_parts, networks_config],
  logos_delivery/waku/discovery/waku_kademlia,
  logos_delivery/waku/waku_core/topics/[sharding, shard_ids],
  logos_delivery/waku/waku_enr,
  logos_delivery/waku/net/net_config,
  tools/confutils/entry_nodes
import ./network/network_conf, ./protocols/protocols_conf, ./node/node_conf

export network_conf, protocols_conf, node_conf

logScope:
  topics = "waku node setup"

const RecommendedMaxConnections = 150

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

proc entryNodes(
    self: KernelConf
): Result[tuple[enrTreeUrls, bootstrapEnrs, staticNodes: seq[string]], string] =
  let (enrTreeUrls, bootstrapEnrs, staticNodes) = processEntryNodes(
    self.networkConf.entryNodes
  ).valueOr:
    return err("Failed to process entry nodes: " & error)
  return ok((enrTreeUrls, bootstrapEnrs, staticNodes))

proc staticNodes*(self: KernelConf): Result[seq[string], string] =
  ## The multiaddresses of the entry nodes, `enr:` ones included.
  let nodes = self.entryNodes().valueOr:
    return err("could not derive the static nodes: " & error)
  return ok(nodes.staticNodes)

proc discv5Conf*(self: KernelConf): Result[Opt[Discv5Conf], string] =
  if not self.networkConf.discovery.discv5:
    return ok(Opt.none(Discv5Conf))
  let nodes = self.entryNodes().valueOr:
    return err("could not derive the discv5 bootstrap nodes: " & error)
  let d = self.nodeConf.discovery
  return ok(
    Opt.some(
      Discv5Conf(
        bootstrapNodes:
          nodes.bootstrapEnrs & self.networkConf.discovery.discv5BootstrapNodes,
        enrAutoUpdate: d.discv5EnrAutoUpdate,
        udpPort: d.discv5UdpPort,
      )
    )
  )

proc dnsDiscoveryConf*(self: KernelConf): Result[Opt[DnsDiscoveryConf], string] =
  ## The node's own URL wins, else the last `enrtree:` entry node.
  let nodes = self.entryNodes().valueOr:
    return err("could not derive the DNS discovery URL: " & error)
  let enrTreeUrls = nodes.enrTreeUrls
  let nodeUrl = self.nodeConf.discovery.enrTreeUrl
  if nodeUrl == "" and enrTreeUrls.len == 0:
    return ok(Opt.none(DnsDiscoveryConf))
  let url =
    if nodeUrl != "":
      nodeUrl
    else:
      enrTreeUrls[^1]
  if isEmptyOrWhitespace(url):
    return err("dnsDiscovery.enrTreeUrl cannot be an empty string")
  return ok(Opt.some(DnsDiscoveryConf(enrTreeUrl: url)))

func rendezvousEnabled*(self: KernelConf): bool =
  let discovery = self.networkConf.discovery
  return discovery.rendezvous.get(self.protocolsConf.relay and not discovery.kademlia)

func wakuFlags*(self: KernelConf): CapabilitiesBitfield =
  ## The capabilities the node advertises.
  let (p, store) = (self.protocolsConf, self.protocolsConf.store)
  return CapabilitiesBitfield.init(
    lightpush = p.lightpushService(),
    filter = p.filter.enabled,
    store = store.enabled,
    relay = p.relay,
    sync = store.enabled and store.sync.isSome(),
    # Advertise Mix only with relay: a node without relay (Edge) mounts mix to
    # send through it and is no hop.
    mix = p.mix.enabled and p.relay,
  )

func discv5UdpPort*(self: KernelConf): Opt[Port] =
  ## The discv5 port the node announces; unset without discv5.
  if not self.networkConf.discovery.discv5:
    return Opt.none(Port)
  return Opt.some(self.nodeConf.discovery.discv5UdpPort)

proc tryBuildEnrRecord(
    conf: KernelConf,
    netConfig: NetConfig,
    multiaddrs: seq[MultiAddress],
    seqNum: uint64,
): Result[enr.Record, string] =
  let nodeKey = conf.nodeConf.nodeKey.valueOr:
    return err("could not build the ENR: the node key is not set")
  let shards = conf.subscribeShards().valueOr:
    return err("could not build the ENR: " & error)
  var enrBuilder = EnrBuilder.init(nodeKey, seqNum)

  enrBuilder.withIpAddressAndPorts(
    netConfig.enrIp, netConfig.enrPort, netConfig.discv5UdpPort
  )

  if netConfig.wakuFlags.isSome():
    enrBuilder.withWakuCapabilities(netConfig.wakuFlags.get())

  if multiaddrs.len > 0:
    enrBuilder.withMultiaddrs(multiaddrs)

  enrBuilder.withWakuRelaySharding(
    RelayShards(clusterId: conf.networkConf.clusterId, shardIds: shards)
  ).isOkOr:
    return err("could not initialize ENR with shards")

  let record = enrBuilder.build().valueOr:
    return err($error)

  return ok(record)

proc enrRecord*(
    conf: KernelConf, netConfig: NetConfig, seqNum: uint64 = 1
): Result[enr.Record, string] =
  ## The node's signed ENR for its config and addresses.
  ## A record the node already published carries a higher `seqNum`, and a
  ## lower one is ignored by every peer that cached it.
  for retained in countdown(netConfig.enrMultiaddrs.len, 0):
    let multiaddrs = netConfig.enrMultiaddrs[0 ..< retained]
    let record = tryBuildEnrRecord(conf, netConfig, multiaddrs, seqNum).valueOr:
      if retained > 0:
        debug "Failed to create enr record, retrying with fewer multiaddrs",
          error = error,
          totalMultiaddrs = netConfig.enrMultiaddrs.len,
          retainedMultiaddrs = retained - 1,
          removedMultiaddr = multiaddrs[^1]
        continue

      error "failed to create enr record", error = error
      return err($error)

    if retained < netConfig.enrMultiaddrs.len:
      debug "Created enr record after trimming multiaddrs",
        totalMultiaddrs = netConfig.enrMultiaddrs.len, retainedMultiaddrs = retained

    return ok(record)

  return err("failed to create enr record")

proc kademliaConf*(self: KernelConf): Result[Opt[KademliaDiscoveryConf], string] =
  if not self.networkConf.discovery.kademlia or self.nodeConf.discovery.kademliaInPlugin:
    return ok(Opt.none(KademliaDiscoveryConf))
  let nodes = parseKadBootstrapNodes(self.networkConf.discovery.kadBootstrapNodes).valueOr:
    return err("invalid kademlia bootstrap nodes: " & error)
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
        clientMode: not self.wakuFlags().isServiceNode(),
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

func rlnEvmConf*(self: KernelConf): Result[Opt[waku_conf.RlnEvmConf], string] =
  ## Without a contract address and credentials the on-chain backend is not
  ## chosen: RLN is left to a plugin the host registers over FFI.
  let (net, node) = (self.networkConf.rln, self.nodeConf.rln)
  if not self.rlnEnabled().get(false):
    return ok(Opt.none(waku_conf.RlnEvmConf))
  if net.ethContractAddress == "" and node.credPath == "":
    return ok(Opt.none(waku_conf.RlnEvmConf))
  let creds = ?rlnCreds(node.credPath, node.credPassword)
  if net.chainId == 0.u256:
    return err("RLN Relay Chain Id is not specified")
  if node.ethClientUrls.len == 0:
    return err("rlnRelay.ethClientUrls is not specified")
  if net.ethContractAddress == "":
    return err("rlnRelay.ethContractAddress is not specified")
  return ok(
    Opt.some(
      waku_conf.RlnEvmConf(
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

proc mixRlnConf*(self: KernelConf): Result[Opt[ModuleRlnConfig], string] =
  let (mix, net) = (self.protocolsConf.mix, self.networkConf.mix)
  if mix.rlnRegistryId.len == 0:
    return ok(Opt.none(ModuleRlnConfig))
  let rlnConfig = mixRlnConfig(
    mix.rlnRegistryId, net.rlnIdentifierHex, net.rlnMetadataTopic
  ).valueOr:
    return err("invalid Mix RLN config: " & error)
  if not mix.enabled:
    return err("Mix-RLN requires Mix to be enabled")
  return ok(Opt.some(rlnConfig))

proc mixMountConf*(self: KernelConf): Result[Opt[waku_conf.MixMountConf], string] =
  ## Generates a new mix key on each call when none is configured.
  let (mix, net) = (self.protocolsConf.mix, self.networkConf.mix)
  let rlnConfig = self.mixRlnConf().valueOr:
    return err("could not derive the mix config: " & error)
  if not mix.enabled:
    return ok(Opt.none(waku_conf.MixMountConf))
  let key = mixKey(mix.mixKey, net.keyRotation).valueOr:
    return err("could not derive the mix key: " & error)
  return ok(
    Opt.some(
      waku_conf.MixMountConf(
        mixKey: key,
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

proc checkSubscriptions(self: KernelConf): Result[void, string] =
  let shards = self.subscribeShards().valueOr:
    return err("could not derive the subscribed shards: " & error)
  self.networkConf.sharding.validateShards(shards).isOkOr:
    return err("invalid subscribed shards: " & error)
  self.checkExtraListenShards(shards).isOkOr:
    return err("invalid extra listen shards: " & error)
  # Store sync peers match only on equal shard sets, so a node without shards
  # would start but never sync with any peer that lists shards.
  if self.protocolsConf.store.enabled and self.protocolsConf.store.sync.isSome() and
      shards.len == 0:
    return err(
      "store-sync requires at least one shard: pass --shard, --preset or --num-shards-in-network"
    )
  return ok()

proc checkDerived(self: KernelConf): Result[void, string] =
  ## Every value the kernel derives from this config can be derived.
  self.entryNodes().isOkOr:
    return err("invalid entry nodes: " & error)
  self.checkSubscriptions().isOkOr:
    return err("invalid shard subscriptions: " & error)
  self.storeServiceConf().isOkOr:
    return err("invalid store config: " & error)
  self.mixRlnConf().isOkOr:
    return err("invalid mix config: " & error)
  self.nodeConf.transport.endpointConf().isOkOr:
    return err("invalid endpoint config: " & error)
  self.nodeConf.rateLimit().isOkOr:
    return err("invalid rate limits: " & error)
  self.dnsDiscoveryConf().isOkOr:
    return err("invalid DNS discovery config: " & error)
  self.kademliaConf().isOkOr:
    return err("invalid kademlia config: " & error)
  self.externalDiscoveryConf().isOkOr:
    return err("invalid external discovery config: " & error)
  self.rlnEvmConf().isOkOr:
    return err("invalid RLN config: " & error)
  return ok()

proc validate*(self: KernelConf): Result[void, string] =
  ## Checks what each part alone cannot, and that the kernel can derive every
  ## value it reads from this config.
  self.checkShards().isOkOr:
    return err("invalid sharding: " & error)
  self.nodeConf.transport.validate().isOkOr:
    return err("invalid transport config: " & error)
  self.checkNoEmptyStrings().isOkOr:
    return err("empty config value: " & error)
  checkMaxMessageSize(self.networkConf.maxMessageSizeBytes).isOkOr:
    return err("invalid network config: " & error)
  self.checkDerived().isOkOr:
    return err("invalid derived config: " & error)
  return ok()

proc logConf*(self: KernelConf) =
  let subscribeShards = self.subscribeShards().get(@[])
  let rlnEvmConf = self.rlnEvmConf().get(Opt.none(waku_conf.RlnEvmConf))
  info "Sharding configuration: ",
    shardingConf = $self.networkConf.sharding,
    subscribeShards = $ShardIds.init(subscribeShards)

  let maxConnections = self.nodeConf.peerManager.maxConnections
  if maxConnections < RecommendedMaxConnections:
    warn "max-connections less than DefaultMaxConnections; we suggest using DefaultMaxConnections or more for better connectivity",
      provided = maxConnections, recommended = RecommendedMaxConnections

  info "Configuration: Enabled protocols",
    relay = self.protocolsConf.relay,
    rlnRelay = rlnEvmConf.isSome(),
    store = self.protocolsConf.store.enabled,
    filter = self.protocolsConf.filter.enabled,
    lightPush = self.protocolsConf.lightpushService(),
    peerExchange = self.nodeConf.discovery.peerExchange,
    rendezvous = self.rendezvousEnabled()

  info "Configuration. Network", cluster = self.networkConf.clusterId

  for shard in subscribeShards:
    debug "Configuration. Active Relay Shards", shard = shard

  let discv5Conf = self.discv5Conf().get(Opt.none(Discv5Conf))
  if discv5Conf.isSome():
    for i in discv5Conf.get().bootstrapNodes:
      debug "Configuration. Bootstrap nodes", node = i.string

  if rlnEvmConf.isSome() and rlnEvmConf.get().dynamic:
    let conf = rlnEvmConf.get()
    info "Configuration. Validation",
      mechanism = "onchain rln",
      contract = conf.ethContractAddress.string,
      maxMessageSize = self.networkConf.maxMessageSizeBytes,
      rlnEpochSizeSec = conf.epochSizeSec,
      rlnRelayUserMessageLimit = conf.userMessageLimit

{.pop.}
