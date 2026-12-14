## What the kernel derives from a `KernelConf` once, before it builds the node:
## the identity, the shards, the capabilities and each protocol's settings.
## Everything else the kernel reads from the `KernelConf` itself.

{.push raises: [].}

import
  std/[sequtils, strutils],
  results,
  chronicles,
  chronos,
  stint,
  libp2p/crypto/crypto,
  libp2p/multiaddress,
  libp2p/protocols/kademlia/types,
  libp2p/protocols/service_discovery/types as sd_types,
  mix_rln_spam_protection/module_api
import
  logos_delivery/conf/kernel_conf,
  ./[waku_conf, waku_conf_parts, networks_config],
  ../discovery/waku_kademlia,
  ../net/net_config,
  ../common/rate_limit/setting,
  ../waku_core/topics/sharding,
  ../waku_enr/capabilities,
  tools/confutils/entry_nodes

export kernel_conf, waku_conf

logScope:
  topics = "waku node setup"

const
  RecommendedMaxConnections = 150
  DefaultKadServiceLookupInterval* = chronos.seconds(60)

type NodeSetup* = object
  nodeKey*: crypto.PrivateKey
  subscribeShards*: seq[uint16]
  wakuFlags*: CapabilitiesBitfield
  staticNodes*: seq[string]
  endpointConf*: EndpointConf
  quicConf*: Opt[QuicConf]
  rateLimit*: ProtocolRateLimitSettings
  discv5Conf*: Opt[Discv5Conf]
  dnsDiscoveryConf*: Opt[DnsDiscoveryConf]
  kademliaDiscoveryConf*: Opt[KademliaDiscoveryConf]
  externalDiscoveryConf*: Opt[ExternalDiscoveryConf]
  storeServiceConf*: Opt[StoreServiceConf]
  rlnEvmConf*: Opt[waku_conf.RlnConf]
  rlnRelay*: Opt[bool]
    ## `false` mounts no RLN backend at all, the host's plugin included;
    ## `true` requires one.
  mixConf*: Opt[waku_conf.MixConf]
  lightPush*: bool ## Lightpush is served over relay.
  rendezvous*: bool

func optString*(s: string): Opt[string] =
  if s == "":
    return Opt.none(string)
  return Opt.some(s)

func configuredStoreNodes*(k: KernelConf): seq[string] =
  ## The network's store nodes, and then the node's own store node, once.
  let (preset, own) = (k.networkConf.storeNodes, k.protocolsConf.store.storeNode)
  if own == "" or own in preset:
    return preset
  return preset & own

proc endpointConf(t: TransportConf): Result[EndpointConf, string] =
  var extMultiAddrs: seq[MultiAddress]
  for address in t.extMultiAddrs:
    let ma = MultiAddress.init(address).valueOr:
      return err("Invalid multiaddress provided: " & address)
    extMultiAddrs.add(ma)
  return ok(
    EndpointConf(
      natStrategy: t.nat,
      p2pTcpPort: t.tcpPort,
      dns4DomainName: optString(t.dns4DomainName),
      p2pListenAddress: t.address,
      extMultiAddrs: extMultiAddrs,
      extMultiAddrsOnly: t.extMultiAddrsOnly,
    )
  )

func quicConf(t: TransportConf): Opt[QuicConf] =
  ## An unset QUIC port follows the TCP port: QUIC is UDP, so they don't clash.
  if not t.quic:
    return Opt.none(QuicConf)
  return Opt.some(QuicConf(port: t.quicPort.get(t.tcpPort)))

proc discv5Conf(k: KernelConf, bootstrapEnrs: seq[string]): Opt[Discv5Conf] =
  if not k.networkConf.discovery.discv5:
    return Opt.none(Discv5Conf)
  let d = k.nodeConf.discovery
  return Opt.some(
    Discv5Conf(
      bootstrapNodes: bootstrapEnrs & k.networkConf.discovery.discv5BootstrapNodes,
      enrAutoUpdate: d.discv5EnrAutoUpdate,
      udpPort: d.discv5UdpPort,
    )
  )

proc dnsDiscoveryConf(
    enrTreeUrls: seq[string], nodeUrl: string
): Result[Opt[DnsDiscoveryConf], string] =
  ## The node's own URL wins, else the last `enrtree:` entry node.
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

func lookupIntervals(d: DiscoveryNodeConf): (Duration, Duration) =
  ## (random, service). A random interval of 0 turns random lookups off; a
  ## service interval of 0 keeps the default.
  let service =
    if d.kademliaServiceLookupIntervalSec > 0:
      chronos.seconds(int64(d.kademliaServiceLookupIntervalSec))
    else:
      DefaultKadServiceLookupInterval
  return (chronos.seconds(int64(d.kademliaRandomLookupIntervalSec)), service)

proc kademliaConf(
    k: KernelConf, flags: CapabilitiesBitfield
): Result[Opt[KademliaDiscoveryConf], string] =
  if not k.networkConf.discovery.kademlia or k.nodeConf.discovery.kademliaInPlugin:
    return ok(Opt.none(KademliaDiscoveryConf))
  let nodes = ?parseKadBootstrapNodes(k.networkConf.discovery.kadBootstrapNodes)
  let (random, service) = lookupIntervals(k.nodeConf.discovery)
  return ok(
    Opt.some(
      KademliaDiscoveryConf(
        clusterId: k.networkConf.clusterId,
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

proc externalDiscoveryConf(k: KernelConf): Result[Opt[ExternalDiscoveryConf], string] =
  if not k.networkConf.discovery.kademlia or not k.nodeConf.discovery.kademliaInPlugin:
    return ok(Opt.none(ExternalDiscoveryConf))
  let nodes = ?pluginBootstrapNodes(k.networkConf.discovery.kadBootstrapNodes)
  let (random, service) = lookupIntervals(k.nodeConf.discovery)
  return ok(
    Opt.some(
      ExternalDiscoveryConf(
        serviceLookupInterval: service,
        randomLookupInterval: random,
        bootstrapNodes: nodes,
      )
    )
  )

proc storeServiceConf(k: KernelConf): Result[Opt[StoreServiceConf], string] =
  let (store, archive) = (k.protocolsConf.store, k.nodeConf.archive)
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

func rlnEnabled*(k: KernelConf): Opt[bool] =
  ## A network that requires RLN turns it on for its relay nodes only.
  let rln = k.networkConf.rln
  if rln.enabled.isNone() and rln.required and k.protocolsConf.relay:
    return Opt.some(true)
  return rln.enabled

func rlnEvmConf(k: KernelConf): Result[Opt[waku_conf.RlnConf], string] =
  ## Without a contract address and credentials the on-chain backend is not
  ## chosen: RLN is left to a plugin the host registers over FFI.
  let (net, node) = (k.networkConf.rln, k.nodeConf.rln)
  if not k.rlnEnabled().get(false):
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

proc mixConf(k: KernelConf): Result[Opt[waku_conf.MixConf], string] =
  let (mix, net) = (k.protocolsConf.mix, k.networkConf.mix)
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

proc subscribeShards(k: KernelConf): Result[seq[uint16], string] =
  ## Every shard of the network unless the node names some, plus the shards of
  ## the content topics.
  let sharding = k.networkConf.sharding
  var shards = k.nodeConf.subscriptions.shards
  if shards.len == 0 and sharding.kind == AutoSharding:
    shards = toSeq(sharding.shards)
  return resolveSubscribeShards(
    sharding, k.networkConf.clusterId, shards, k.nodeConf.subscriptions.contentTopics
  )

proc rateLimit(n: NodeConf): Result[ProtocolRateLimitSettings, string] =
  let settings = ProtocolRateLimitSettings.parse(withDefaultRateLimits(n.rateLimits)).valueOr:
    return err("Invalid rate limits settings: " & $error)
  return ok(settings)

proc checkExtMultiAddrsOnly(e: EndpointConf): Result[void, string] =
  ## --ext-multiaddr-only announces only the --ext-multiaddr list. The list
  ## must exist and every entry needs a real port.
  if not e.extMultiAddrsOnly:
    return ok()
  if e.extMultiAddrs.len == 0:
    return err("ext-multiaddr-only requires at least one ext-multiaddr")
  for ma in e.extMultiAddrs:
    if ma.hasZeroPort():
      return err("ext-multiaddr-only requires concrete ports, got: " & $ma)
  return ok()

proc checkExtraListenShards(
    k: KernelConf, subscribeShards: seq[uint16]
): Result[void, string] =
  let extra = k.networkConf.extraListenShards
  if extra.len == 0:
    return ok()
  if k.networkConf.sharding.kind != AutoSharding:
    return err("extra-listen-shard needs auto-sharding")
  var shards = subscribeShards
  for shard in extra:
    if shard notin shards:
      shards.add(shard)
  if shards.len > MaxAllowedSubscribedShard:
    return err(
      "too many shards with extra-listen-shard, the maximum supported is " &
        $MaxAllowedSubscribedShard & ": " & $shards.len
    )
  return ok()

proc checkNoEmptyStrings(
    k: KernelConf, staticNodes: seq[string]
): Result[void, string] =
  if isEmptyOrWhiteSpace(k.nodeConf.peerManager.relayServiceRatio):
    return err("relay-service-ratio is an empty string")
  for node in staticNodes:
    if isEmptyOrWhiteSpace(node):
      return err("staticnode contain an empty string")
  return ok()

proc resolve*(
    k: KernelConf, rng: crypto.Rng = crypto.newRng()
): Result[NodeSetup, string] =
  ## Checks `k` and derives what the kernel needs from it once.
  k.validate().isOkOr:
    return err("invalid kernel config: " & error)
  template net(): untyped =
    k.networkConf

  let (p, n, t) = (k.protocolsConf, k.nodeConf, k.nodeConf.transport)
  let (enrTreeUrls, bootstrapEnrs, staticNodes) = processEntryNodes(net.entryNodes).valueOr:
    return err("Failed to process entry nodes: " & error)

  let subscribeShards = ?k.subscribeShards()
  ?net.sharding.validateShards(subscribeShards)
  ?k.checkExtraListenShards(subscribeShards)
  ?k.checkNoEmptyStrings(staticNodes)
  discard ?checkMaxMessageSize(net.maxMessageSizeBytes)
  info "Sharding configuration: ",
    shardingConf = $net.sharding, subscribeShards = $ShardIds.init(subscribeShards)

  if n.peerManager.maxConnections < RecommendedMaxConnections:
    warn "max-connections less than DefaultMaxConnections; we suggest using DefaultMaxConnections or more for better connectivity",
      provided = n.peerManager.maxConnections, recommended = RecommendedMaxConnections

  let store = ?k.storeServiceConf()
  # Store sync peers match only on equal shard sets, so a node without shards
  # would start but never sync with any peer that lists shards.
  if store.isSome() and store.get().storeSyncConf.isSome() and subscribeShards.len == 0:
    return err(
      "store-sync requires at least one shard: pass --shard, --preset or --num-shards-in-network"
    )
  let mix = ?k.mixConf()
  let flags =
    wakuCapabilities(p.relay, p.lightpush.enabled, p.filter.enabled, store, mix)
  let endpoint = ?t.endpointConf()
  ?endpoint.checkExtMultiAddrsOnly()

  let nodeKey = ?nodeKey(n.nodeKey, rng)
  nodeKey.getPublicKey().isOkOr:
    return err("nodekey param is invalid")

  return ok(
    NodeSetup(
      nodeKey: nodeKey,
      subscribeShards: subscribeShards,
      wakuFlags: flags,
      staticNodes: staticNodes,
      endpointConf: endpoint,
      quicConf: t.quicConf(),
      rateLimit: ?n.rateLimit(),
      discv5Conf: k.discv5Conf(bootstrapEnrs),
      dnsDiscoveryConf: ?dnsDiscoveryConf(enrTreeUrls, n.discovery.enrTreeUrl),
      kademliaDiscoveryConf: ?k.kademliaConf(flags),
      externalDiscoveryConf: ?k.externalDiscoveryConf(),
      storeServiceConf: store,
      rlnEvmConf: ?k.rlnEvmConf(),
      rlnRelay: k.rlnEnabled(),
      mixConf: mix,
      lightPush: p.lightpush.enabled and p.relay,
      rendezvous: net.discovery.rendezvous.get(p.relay and not net.discovery.kademlia),
    )
  )

proc logConf*(k: KernelConf, s: NodeSetup) =
  info "Configuration: Enabled protocols",
    relay = k.protocolsConf.relay,
    rlnRelay = s.rlnEvmConf.isSome(),
    store = s.storeServiceConf.isSome(),
    filter = k.protocolsConf.filter.enabled,
    lightPush = s.lightPush,
    peerExchange = k.nodeConf.discovery.peerExchange,
    rendezvous = s.rendezvous

  info "Configuration. Network", cluster = k.networkConf.clusterId

  for shard in s.subscribeShards:
    debug "Configuration. Active Relay Shards", shard = shard

  if s.discv5Conf.isSome():
    for i in s.discv5Conf.get().bootstrapNodes:
      debug "Configuration. Bootstrap nodes", node = i.string

  if s.rlnEvmConf.isSome() and s.rlnEvmConf.get().dynamic:
    let rlnEvmConf = s.rlnEvmConf.get()
    info "Configuration. Validation",
      mechanism = "onchain rln",
      contract = rlnEvmConf.ethContractAddress.string,
      maxMessageSize = k.networkConf.maxMessageSizeBytes,
      rlnEpochSizeSec = rlnEvmConf.epochSizeSec,
      rlnRelayUserMessageLimit = rlnEvmConf.userMessageLimit

{.pop.}
