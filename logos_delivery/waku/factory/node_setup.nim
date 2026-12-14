## What the kernel derives from a `KernelConf` once, before it builds the node:
## the identity, the shards, the capabilities and each protocol's settings.
## Everything else the kernel reads from the `KernelConf` itself.

{.push raises: [].}

import
  std/strutils,
  results,
  chronicles,
  chronos,
  libp2p/crypto/crypto,
  libp2p/multiaddress,
  libp2p/protocols/kademlia/types,
  libp2p/protocols/service_discovery/types as sd_types
import
  logos_delivery/conf/kernel_conf,
  ./[waku_conf, waku_conf_parts, networks_config],
  ../discovery/waku_kademlia,
  ../common/rate_limit/setting,
  ../waku_core/topics/sharding,
  ../waku_enr/capabilities,
  tools/confutils/entry_nodes

export kernel_conf, waku_conf

logScope:
  topics = "waku node setup"

const RecommendedMaxConnections = 150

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

proc init*(
    T: typedesc[NodeSetup], conf: KernelConf, rng: crypto.Rng = crypto.newRng()
): Result[NodeSetup, string] =
  ## Checks `conf` and derives what the kernel needs from it once.
  conf.validate().isOkOr:
    return err("invalid kernel config: " & error)
  template net(): untyped =
    conf.networkConf

  let (p, n, t) = (conf.protocolsConf, conf.nodeConf, conf.nodeConf.transport)
  let (enrTreeUrls, bootstrapEnrs, staticNodes) = processEntryNodes(net.entryNodes).valueOr:
    return err("Failed to process entry nodes: " & error)

  let subscribeShards = ?conf.subscribeShards()
  ?net.sharding.validateShards(subscribeShards)
  ?conf.checkExtraListenShards(subscribeShards)

  let store = ?conf.storeServiceConf()
  # Store sync peers match only on equal shard sets, so a node without shards
  # would start but never sync with any peer that lists shards.
  if store.isSome() and store.get().storeSyncConf.isSome() and subscribeShards.len == 0:
    return err(
      "store-sync requires at least one shard: pass --shard, --preset or --num-shards-in-network"
    )
  let mix = ?conf.mixConf()
  let flags =
    wakuCapabilities(p.relay, p.lightpush.enabled, p.filter.enabled, store, mix)
  let endpoint = ?t.endpointConf()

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
      discv5Conf: conf.discv5Conf(bootstrapEnrs),
      dnsDiscoveryConf: ?dnsDiscoveryConf(enrTreeUrls, n.discovery.enrTreeUrl),
      kademliaDiscoveryConf: ?conf.kademliaConf(flags),
      externalDiscoveryConf: ?conf.externalDiscoveryConf(),
      storeServiceConf: store,
      rlnEvmConf: ?conf.rlnEvmConf(),
      rlnRelay: conf.rlnEnabled(),
      mixConf: mix,
      lightPush: p.lightpush.enabled and p.relay,
      rendezvous: net.discovery.rendezvous.get(p.relay and not net.discovery.kademlia),
    )
  )

proc logConf*(self: NodeSetup, conf: KernelConf) =
  info "Sharding configuration: ",
    shardingConf = $conf.networkConf.sharding,
    subscribeShards = $ShardIds.init(self.subscribeShards)

  let maxConnections = conf.nodeConf.peerManager.maxConnections
  if maxConnections < RecommendedMaxConnections:
    warn "max-connections less than DefaultMaxConnections; we suggest using DefaultMaxConnections or more for better connectivity",
      provided = maxConnections, recommended = RecommendedMaxConnections

  info "Configuration: Enabled protocols",
    relay = conf.protocolsConf.relay,
    rlnRelay = self.rlnEvmConf.isSome(),
    store = self.storeServiceConf.isSome(),
    filter = conf.protocolsConf.filter.enabled,
    lightPush = self.lightPush,
    peerExchange = conf.nodeConf.discovery.peerExchange,
    rendezvous = self.rendezvous

  info "Configuration. Network", cluster = conf.networkConf.clusterId

  for shard in self.subscribeShards:
    debug "Configuration. Active Relay Shards", shard = shard

  if self.discv5Conf.isSome():
    for i in self.discv5Conf.get().bootstrapNodes:
      debug "Configuration. Bootstrap nodes", node = i.string

  if self.rlnEvmConf.isSome() and self.rlnEvmConf.get().dynamic:
    let rlnEvmConf = self.rlnEvmConf.get()
    info "Configuration. Validation",
      mechanism = "onchain rln",
      contract = rlnEvmConf.ethContractAddress.string,
      maxMessageSize = conf.networkConf.maxMessageSizeBytes,
      rlnEpochSizeSec = rlnEvmConf.epochSizeSec,
      rlnRelayUserMessageLimit = rlnEvmConf.userMessageLimit

{.pop.}
