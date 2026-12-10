## What the kernel derives from a `KernelConf` when it sets up and runs the
## node. Every value of a `KernelConf` is explicit, so no network preset and no
## default is applied here: this only checks the values and derives what
## follows from them, each time it is needed.

{.push raises: [].}

import
  std/[sequtils, strutils],
  results,
  chronicles,
  chronos,
  stint,
  libp2p/crypto/crypto,
  libp2p/crypto/curve25519,
  libp2p/multiaddress,
  libp2p/peerinfo,
  libp2p/protocols/kademlia/types,
  libp2p/protocols/service_discovery/types as sd_types,
  libp2p_mix/curve25519 as mix_curve25519
import mix_rln_spam_protection/[constants, module_api]
import
  logos_delivery/conf/kernel_conf,
  logos_delivery/waku/factory/waku_conf,
  logos_delivery/waku/discovery/waku_kademlia,
  logos_delivery/waku/net/net_config,
  logos_delivery/waku/common/rate_limit/setting,
  logos_delivery/waku/waku_core/message/default_values,
  logos_delivery/waku/waku_core/topics/sharding,
  logos_delivery/waku/waku_enr/capabilities,
  tools/confutils/entry_nodes

export kernel_conf, waku_conf

logScope:
  topics = "waku kernel conf"

const
  DefaultKadServiceLookupInterval* = chronos.seconds(60)
  DefaultKadRandomLookupInterval* = ZeroDuration
    ## Off: a random walk only finds peers that run the DHT themselves.
  RecommendedMaxConnections = 150
  DefaultRelayServiceRatio = "50:50"
  DefaultRetentionPolicy = "time:" & $2.days.seconds
  ValidRetentionPolicyTypes = ["time", "size"]

type EntryNodes* = object
  enrTreeUrls*: seq[string]
  bootstrapEnrs*: seq[string]
  staticNodes*: seq[string]

func mixRlnConfig*(
    registryId, rlnIdentifierHex, metadataTopic: string
): Result[ModuleRlnConfig, string] =
  if metadataTopic.len == 0:
    return err("Mix RLN coordination topic is required")
  return ok(
    ModuleRlnConfig(
      registryId: registryId,
      rlnIdentifierHex: rlnIdentifierHex,
      epochSeconds: uint64(EpochDurationSeconds),
      maxEpochGap: uint64(MaxEpochGap),
      metadataTopic: metadataTopic,
    )
  )

func shifted(port: Port, portsShift: uint16): Port =
  ## An auto-assigned port (0) stays as is.
  if port == Port(0):
    return port
  return Port(port.uint16 + portsShift)

func optString(s: string): Opt[string] =
  if s == "":
    return Opt.none(string)
  return Opt.some(s)

proc resolveNodeKey*(n: NodeConf, rng: crypto.Rng): Result[crypto.PrivateKey, string] =
  if n.nodeKey.isSome():
    return ok(n.nodeKey.get())
  notice "No node key provided, generated a new one; identity will not persist across restarts"
  let key = crypto.PrivateKey.random(Secp256k1, rng).valueOr:
    return err("could not generate a node key: " & $error)
  return ok(key)

func shardingConf*(k: KernelConf): ShardingConf =
  let sharding = k.networkConf.sharding
  if sharding.kind == AutoSharding:
    return ShardingConf.autoSharding(toSeq(sharding.shards))
  return ShardingConf(kind: StaticSharding)

proc subscribeShards*(k: KernelConf): Result[seq[uint16], string] =
  ## Every shard of the network unless the node names some. With autosharding,
  ## the shards of the content topics are added, so relay, metadata and the ENR
  ## all advertise the same set.
  let sharding = k.shardingConf()
  var shards = k.nodeConf.subscriptions.shards
  if shards.len == 0 and sharding.kind == AutoSharding:
    shards = toSeq(sharding.shards)
  if sharding.kind != AutoSharding or sharding.shards.len == 0:
    return ok(shards)
  let autoSharding = Sharding.init(k.networkConf.clusterId, sharding.shards)
  for contentTopic in k.nodeConf.subscriptions.contentTopics:
    let shard = autoSharding.getShard(contentTopic).valueOr:
      return err(
        "could not get the autoshard of content topic: " & contentTopic & ": " & error
      )
    if shard.shardId notin shards:
      shards.add(shard.shardId)
  return ok(shards)

proc entryNodes*(k: KernelConf): Result[EntryNodes, string] =
  let (enrTreeUrls, bootstrapEnrs, staticNodes) = processEntryNodes(
    k.networkConf.entryNodes
  ).valueOr:
    return err("Failed to process entry nodes: " & error)
  return ok(
    EntryNodes(
      enrTreeUrls: enrTreeUrls, bootstrapEnrs: bootstrapEnrs, staticNodes: staticNodes
    )
  )

proc staticNodes*(k: KernelConf): Result[seq[string], string] =
  return ok((?k.entryNodes()).staticNodes)

proc validateMaxMessageSize(net: NetworkConf): Result[void, string] =
  ## Protocols read up to this size plus a safety buffer as an int.
  if net.maxMessageSizeBytes > uint64(int.high - DefaultSafetyBufferProtocolOverhead):
    return err("max message size out of range: " & $net.maxMessageSizeBytes)
  return ok()

proc discv5Conf*(k: KernelConf): Result[Opt[Discv5Conf], string] =
  if not k.networkConf.discovery.discv5:
    return ok(Opt.none(Discv5Conf))
  let bootstrapEnrs = (?k.entryNodes()).bootstrapEnrs
  let d = k.nodeConf.discovery
  return ok(
    Opt.some(
      Discv5Conf(
        bootstrapNodes: bootstrapEnrs & k.networkConf.discovery.discv5BootstrapNodes,
        bitsPerHop: d.discv5BitsPerHop,
        bucketIpLimit: d.discv5BucketIpLimit,
        enrAutoUpdate: d.discv5EnrAutoUpdate,
        tableIpLimit: d.discv5TableIpLimit,
        udpPort: d.discv5UdpPort.shifted(k.nodeConf.transport.portsShift),
      )
    )
  )

proc dnsDiscoveryConf*(k: KernelConf): Result[Opt[DnsDiscoveryConf], string] =
  ## The last `enrtree:` entry node wins.
  let enrTreeUrls = (?k.entryNodes()).enrTreeUrls
  if enrTreeUrls.len == 0:
    return ok(Opt.none(DnsDiscoveryConf))
  let url = enrTreeUrls[^1]
  if isEmptyOrWhitespace(url):
    return err("dnsDiscovery.enrTreeUrl cannot be an empty string")
  return ok(Opt.some(DnsDiscoveryConf(enrTreeUrl: url)))

func metricsServerConf*(k: KernelConf): Opt[MetricsServerConf] =
  let metrics = k.nodeConf.metrics
  if not metrics.enabled:
    return Opt.none(MetricsServerConf)
  return Opt.some(
    MetricsServerConf(
      httpAddress: metrics.address,
      httpPort: Port(metrics.port).shifted(k.nodeConf.transport.portsShift),
      logging: metrics.logging,
    )
  )

func restServerConf*(k: KernelConf): Opt[RestServerConf] =
  let rest = k.nodeConf.rest
  if not rest.enabled:
    return Opt.none(RestServerConf)
  return Opt.some(
    RestServerConf(
      allowOrigin: rest.allowOrigin,
      listenAddress: rest.address,
      port: Port(rest.port).shifted(k.nodeConf.transport.portsShift),
      admin: rest.admin,
      relayCacheCapacity: rest.relayCacheCapacity,
      messagingCacheCapacity: rest.messagingCacheCapacity,
    )
  )

func validateRest(n: NodeConf): Result[void, string] =
  let rest = n.rest
  if not rest.enabled:
    return ok()
  # A capacity of 0 drops every message, and relay cache eviction crashes on it.
  if rest.relayCacheCapacity == 0:
    return err("restServer.relayCacheCapacity must be at least 1")
  if rest.messagingCacheCapacity == 0:
    return err("restServer.messagingCacheCapacity must be at least 1")
  return ok()

func rlnCreds(rln: kernel_conf.RlnConf): Result[Opt[RlnCreds], string] =
  if rln.credPath != "" and rln.credPassword != "":
    return ok(Opt.some(RlnCreds(path: rln.credPath, password: rln.credPassword)))
  if rln.credPath != "":
    return err("RLN Relay Credential Password is not specified but path is")
  if rln.credPassword != "":
    return err("RLN Relay Credential Path is not specified but password is")
  return ok(Opt.none(RlnCreds))

func usesOnchainRln*(k: KernelConf): bool =
  ## Without a contract address and credentials the on-chain backend is not
  ## chosen: RLN is left to a plugin the host registers over FFI.
  let (net, node) = (k.networkConf.rln, k.nodeConf.rln)
  return
    net.enabled.get(false) and not (
      net.ethContractAddress == "" and node.credPath == ""
    )

func rlnEvmConf*(k: KernelConf): Result[Opt[RlnEvmConf], string] =
  if not k.usesOnchainRln():
    return ok(Opt.none(RlnEvmConf))
  let (net, node) = (k.networkConf.rln, k.nodeConf.rln)
  let creds = ?rlnCreds(node)
  if net.chainId == 0.u256:
    return err("RLN Relay Chain Id is not specified")
  if node.ethClientUrls.len == 0:
    return err("rlnRelay.ethClientUrls is not specified")
  if net.ethContractAddress == "":
    return err("rlnRelay.ethContractAddress is not specified")
  return ok(
    Opt.some(
      RlnEvmConf(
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

func splitRetentionPolicies(policy: string): seq[string] =
  return policy
    .multiReplace((" ", ""), ("\t", ""))
    .split(";")
    .mapIt(it.strip())
    .filterIt(it.len > 0)

proc validateRetentionPolicies(policies: seq[string]): Result[void, string] =
  var seen: seq[string]
  for policy in policies:
    let parts = policy.split(":", 1)
    if parts.len != 2 or parts[1] == "":
      return err(
        "invalid retention policy format: '" & policy & "', expected '<type>:<value>'"
      )
    let policyType = parts[0].toLowerAscii()
    if policyType notin ValidRetentionPolicyTypes:
      return err(
        "unknown retention policy type: '" & policyType &
          "', valid types are: time, size"
      )
    if policyType in seen:
      return err("duplicated retention policy type: '" & policyType & "'")
    seen.add(policyType)
  return ok()

proc retentionPolicies*(k: KernelConf): Result[seq[string], string] =
  ## The archive's retention policies; the default one when none is set.
  if k.nodeConf.archive.messageDbUrl == "":
    return err("store.dbUrl is not specified")
  let policies = splitRetentionPolicies(k.nodeConf.archive.messageRetentionPolicy)
  if policies.len == 0:
    return ok(@[DefaultRetentionPolicy])
  validateRetentionPolicies(policies).isOkOr:
    return err("invalid retention policies: " & error)
  return ok(policies)

func mixRlnConf*(k: KernelConf): Result[Opt[ModuleRlnConfig], string] =
  let (mix, net) = (k.protocolsConf.mix, k.networkConf.mix)
  if mix.rlnRegistryId.len == 0:
    return ok(Opt.none(ModuleRlnConfig))
  let rlnConfig =
    ?mixRlnConfig(mix.rlnRegistryId, net.rlnIdentifierHex, net.rlnMetadataTopic)
  if not mix.enabled:
    return err("Mix-RLN requires Mix to be enabled")
  return ok(Opt.some(rlnConfig))

proc resolveMixKey*(k: KernelConf): Result[Curve25519Key, string] =
  let mix = k.protocolsConf.mix
  if mix.mixKey.isNone():
    let keys = mix_curve25519.generateKeyPair().valueOr:
      return err("could not generate a mix key pair: " & $error)
    return ok(keys.privateKey)
  if k.networkConf.mix.keyRotation:
    warn "Ignoring the configured mix key: with mix key rotation, the node generates each mix key"
  return ok(intoCurve25519Key(ncrutils.fromHex(mix.mixKey.get())))

func webSocketParams*(k: KernelConf): Result[Opt[WebSocketParams], string] =
  ## Secure websocket turns websocket on.
  let ws = k.nodeConf.transport.websocket
  if not ws.enabled and not ws.secure:
    return ok(Opt.none(WebSocketParams))
  let port = ws.port.shifted(k.nodeConf.transport.portsShift)
  if not ws.secure:
    return ok(
      Opt.some(WebSocketParams(port: port, secureConf: Opt.none(WebSocketSecureConf)))
    )
  if ws.secureKeyPath == "":
    return err("WebSocketSecure enabled but key path is not specified")
  if ws.secureCertPath == "":
    return err("WebSocketSecure enabled but cert path is not specified")
  return ok(
    Opt.some(
      WebSocketParams(
        port: port,
        secureConf: Opt.some(
          WebSocketSecureConf(keyPath: ws.secureKeyPath, certPath: ws.secureCertPath)
        ),
      )
    )
  )

func quicConf*(k: KernelConf): Opt[QuicConf] =
  ## An unset QUIC port follows the TCP port: QUIC is UDP, so they don't clash.
  let t = k.nodeConf.transport
  if not t.quic:
    return Opt.none(QuicConf)
  return Opt.some(QuicConf(port: t.quicPort.get(t.tcpPort).shifted(t.portsShift)))

proc rateLimit*(k: KernelConf): Result[ProtocolRateLimitSettings, string] =
  let settings = ProtocolRateLimitSettings.parse(
    withDefaultRateLimits(k.nodeConf.rateLimits)
  ).valueOr:
    return err("Invalid rate limits settings: " & $error)
  return ok(settings)

func kadInterval(sec: uint32, default: Duration): Duration =
  if sec > 0:
    return chronos.seconds(sec.int64)
  return default

func wakuFlags*(k: KernelConf): CapabilitiesBitfield =
  let p = k.protocolsConf
  return CapabilitiesBitfield.init(
    lightpush = p.lightpush.enabled and p.relay,
    filter = p.filter.enabled,
    store = p.store.enabled,
    relay = p.relay,
    sync = p.store.enabled and p.store.sync.enabled,
    # A node without relay (Edge) mounts mix to send through it and is no hop.
    mix = p.mix.enabled and p.relay,
  )

proc kademliaConf*(k: KernelConf): Result[Opt[KademliaDiscoveryConf], string] =
  if not k.networkConf.discovery.kademlia or k.nodeConf.discovery.kademliaInPlugin:
    return ok(Opt.none(KademliaDiscoveryConf))
  var nodes: seq[(PeerId, seq[MultiAddress])]
  for node in k.networkConf.discovery.kadBootstrapNodes:
    let (peerId, ma) = parseFullAddress(node).valueOr:
      return err("Failed to parse kademlia bootstrap node: " & $error)
    nodes.add((peerId, @[ma]))
  let d = k.nodeConf.discovery
  return ok(
    Opt.some(
      KademliaDiscoveryConf(
        clusterId: k.networkConf.clusterId,
        bootstrapNodes: nodes,
        randomLookupInterval:
          kadInterval(d.kademliaRandomLookupIntervalSec, DefaultKadRandomLookupInterval),
        serviceLookupInterval: kadInterval(
          d.kademliaServiceLookupIntervalSec, DefaultKadServiceLookupInterval
        ),
        kadDhtConfig: KadDHTConfig.new(),
        discoConfig: sd_types.ServiceDiscoveryConfig.new(),
        # A node that serves nothing consumes discovery rather than providing it.
        clientMode: not k.wakuFlags().isServiceNode(),
        xprPublishing: true,
      )
    )
  )

proc externalDiscoveryConf*(k: KernelConf): Result[Opt[ExternalDiscoveryConf], string] =
  ## One malformed bootstrap node does not sink the rest; losing all of them
  ## would make the host read this node as a seed, so that is an error.
  if not k.networkConf.discovery.kademlia or not k.nodeConf.discovery.kademliaInPlugin:
    return ok(Opt.none(ExternalDiscoveryConf))
  let supplied = k.networkConf.discovery.kadBootstrapNodes
  var nodes: seq[string]
  for node in supplied:
    discard parseFullAddress(node).valueOr:
      notice "Ignoring unparseable plugin discovery bootstrap node",
        node = node, error = $error
      continue
    if node notin nodes:
      nodes.add(node)
  if supplied.len > 0 and nodes.len == 0:
    return err(
      "No usable plugin discovery bootstrap node among the configured: " & $supplied.len
    )
  let d = k.nodeConf.discovery
  return ok(
    Opt.some(
      ExternalDiscoveryConf(
        serviceLookupInterval: kadInterval(
          d.kademliaServiceLookupIntervalSec, DefaultKadServiceLookupInterval
        ),
        randomLookupInterval:
          kadInterval(d.kademliaRandomLookupIntervalSec, DefaultKadRandomLookupInterval),
        bootstrapNodes: nodes,
      )
    )
  )

func natStrategy(t: TransportConf): Result[NatStrategy, string] =
  case t.nat
  of NatExtIp:
    let ip = t.natExtIp.valueOr:
      return err("NAT strategy extip needs natExtIp")
    return ok(NatStrategy(kind: NatExtIp, extIp: ip))
  of NatNone:
    return ok(NatStrategy(kind: NatNone))
  of NatAny:
    return ok(NatStrategy(kind: NatAny))
  of NatUpnp:
    return ok(NatStrategy(kind: NatUpnp))
  of NatPmp:
    return ok(NatStrategy(kind: NatPmp))

proc endpointConf*(k: KernelConf): Result[EndpointConf, string] =
  ## A zero NAT discovery timeout is refused here: the NAT service refuses it
  ## too, but naming no setting.
  let t = k.nodeConf.transport
  if t.natDiscoveryTimeoutMs == 0:
    return err("natDiscoveryTimeoutMs must be greater than 0")
  var extMultiAddrs: seq[MultiAddress]
  for address in t.extMultiAddrs:
    let ma = MultiAddress.init(address).valueOr:
      return err("Invalid multiaddress provided: " & address)
    extMultiAddrs.add(ma)
  return ok(
    EndpointConf(
      natStrategy: ?natStrategy(t),
      natDiscoveryTimeoutMs: t.natDiscoveryTimeoutMs,
      p2pTcpPort: t.tcpPort.shifted(t.portsShift),
      dns4DomainName: optString(t.dns4DomainName),
      p2pListenAddress: t.address,
      extMultiAddrs: extMultiAddrs,
      extMultiAddrsOnly: t.extMultiAddrsOnly,
    )
  )

func lightPushService*(k: KernelConf): bool =
  ## Lightpush is served over relay.
  return k.protocolsConf.lightpush.enabled and k.protocolsConf.relay

func relayServiceRatio*(k: KernelConf): string =
  if k.nodeConf.peerManager.relayServiceRatio != "":
    return k.nodeConf.peerManager.relayServiceRatio
  return DefaultRelayServiceRatio

func storeNode*(k: KernelConf): Opt[string] =
  return optString(k.protocolsConf.store.storeNode)

func lightpushNode*(k: KernelConf): Opt[string] =
  return optString(k.protocolsConf.lightpush.lightpushNode)

func filterNode*(k: KernelConf): Opt[string] =
  return optString(k.protocolsConf.filter.filterNode)

func peerExchangeNode*(k: KernelConf): Opt[string] =
  return optString(k.nodeConf.discovery.peerExchangeNode)

func configuredStoreNodes*(k: KernelConf): seq[string] =
  ## The preset store nodes, and then the `--storenode` node.
  ## The `--storenode` node can also be a preset store node. Then the list
  ## has it one time only.
  let presetStoreNodes = k.networkConf.storeNodes
  let storenode = k.storeNode().valueOr:
    return presetStoreNodes
  if storenode in presetStoreNodes:
    return presetStoreNodes
  return presetStoreNodes & storenode

proc validateNodeKey(k: KernelConf): Result[void, string] =
  if k.nodeConf.nodeKey.isSome():
    k.nodeConf.nodeKey.get().getPublicKey().isOkOr:
      return err("nodekey param is invalid")
  return ok()

proc validateNoEmptyStrings(k: KernelConf): Result[void, string] =
  let endpoint = ?k.endpointConf()
  if endpoint.dns4DomainName.isSome() and
      isEmptyOrWhiteSpace(endpoint.dns4DomainName.get()):
    return err("dns4-domain-name is an empty string, set it to none(string) instead")

  if isEmptyOrWhiteSpace(k.relayServiceRatio()):
    return err("relay-service-ratio is an empty string")

  for sn in ?k.staticNodes():
    if isEmptyOrWhiteSpace(sn):
      return err("staticnode contain an empty string")

  if k.storeNode().isSome() and isEmptyOrWhiteSpace(k.storeNode().get()):
    return err("storenode is an empty string, set it to none(string) instead")

  if k.lightpushNode().isSome() and isEmptyOrWhiteSpace(k.lightpushNode().get()):
    return err("lightpushnode is an empty string, set it to none(string) instead")

  if k.peerExchangeNode().isSome() and isEmptyOrWhiteSpace(k.peerExchangeNode().get()):
    return err("peer-exchange-node is an empty string, set it to none(string) instead")

  if k.filterNode().isSome() and isEmptyOrWhiteSpace(k.filterNode().get()):
    return err("filternode is an empty string, set it to none(string) instead")

  # TODO: rln relay config should validate itself
  let rlnEvm = ?k.rlnEvmConf()
  if rlnEvm.isSome():
    let rlnEvmConf = rlnEvm.get()

    if rlnEvmConf.ethClientUrls.len == 0:
      return err("rln-relay-eth-client-address is empty")
    if isEmptyOrWhiteSpace(rlnEvmConf.ethContractAddress):
      return err("rln-relay-eth-contract-address is an empty string")

    if rlnEvmConf.creds.isSome():
      let creds = rlnEvmConf.creds.get()
      if isEmptyOrWhiteSpace(creds.path):
        return err ("rln-relay-cred-path is an empty string")
      if isEmptyOrWhiteSpace(creds.password):
        return err ("rln-relay-cred-password is an empty string")

  return ok()

proc validateExtMultiAddrsOnly(k: KernelConf): Result[void, string] =
  ## --ext-multiaddr-only announces only the --ext-multiaddr list.
  ## The list must exist and every entry needs a real port. For example,
  ## --ext-multiaddr-only alone, or --ext-multiaddr=/ip4/1.2.3.4/tcp/0,
  ## fails here. NetConfig.init repeats the check without the flag names.
  let endpoint = ?k.endpointConf()
  if not endpoint.extMultiAddrsOnly:
    return ok()
  if endpoint.extMultiAddrs.len == 0:
    return err("ext-multiaddr-only requires at least one ext-multiaddr")
  for ma in endpoint.extMultiAddrs:
    if ma.hasZeroPort():
      return err("ext-multiaddr-only requires concrete ports, got: " & $ma)
  return ok()

proc validateExtraListenShards(
    k: KernelConf, subscribeShards: seq[uint16]
): Result[void, string] =
  let extraListenShards = k.networkConf.extraListenShards
  if extraListenShards.len == 0:
    return ok()
  if k.shardingConf().kind != AutoSharding:
    return err("extra-listen-shard needs auto-sharding")
  var shards = subscribeShards
  for shard in extraListenShards:
    if shard notin shards:
      shards.add(shard)
  if shards.len > MaxAllowedSubscribedShard:
    return err(
      "too many shards with extra-listen-shard: " & $shards.len &
        ", the maximum supported is " & $MaxAllowedSubscribedShard
    )
  return ok()

proc validateStoreSyncShards(
    k: KernelConf, subscribeShards: seq[uint16]
): Result[void, string] =
  ## Store sync peers match only on equal shard sets, so a node without
  ## shards would start but never sync with any peer that lists shards.
  let store = k.protocolsConf.store
  if store.enabled and store.sync.enabled and subscribeShards.len == 0:
    return err(
      "store-sync requires at least one shard: pass --shard, --preset or --num-shards-in-network"
    )
  return ok()

proc validateKernel*(k: KernelConf): Result[void, string] =
  ## Checks that the kernel can derive everything it needs from `k`.
  discard ?k.entryNodes()
  let subscribeShards = ?k.subscribeShards()
  if k.protocolsConf.store.enabled:
    discard ?k.retentionPolicies()
  discard ?k.mixRlnConf()
  discard ?k.kademliaConf()
  discard ?k.webSocketParams()
  ?k.nodeConf.validateRest()
  discard ?k.rlnEvmConf()
  discard ?k.dnsDiscoveryConf()
  discard ?k.externalDiscoveryConf()
  ?k.networkConf.validateMaxMessageSize()
  discard ?k.endpointConf()
  discard ?k.rateLimit()
  ?k.validateNodeKey()
  ?k.shardingConf().validateShards(subscribeShards)
  ?k.validateExtraListenShards(subscribeShards)
  ?k.validateStoreSyncShards(subscribeShards)
  ?k.validateNoEmptyStrings()
  ?k.validateExtMultiAddrsOnly()
  return ok()

proc logConf*(k: KernelConf) =
  let (p, net) = (k.protocolsConf, k.networkConf)
  info "Configuration: Enabled protocols",
    relay = p.relay,
    rlnRelay = k.usesOnchainRln(),
    store = p.store.enabled,
    filter = p.filter.enabled,
    lightPush = k.lightPushService(),
    peerExchange = k.nodeConf.discovery.peerExchange,
    rendezvous = net.discovery.rendezvous

  info "Configuration. Network", cluster = net.clusterId

  let subscribeShards = k.subscribeShards().valueOr:
    @[]
  info "Sharding configuration: ",
    shardingConf = $k.shardingConf(), subscribeShards = $ShardIds.init(subscribeShards)
  for shard in subscribeShards:
    debug "Configuration. Active Relay Shards", shard = shard

  let discv5 = k.discv5Conf().valueOr:
    Opt.none(Discv5Conf)
  if discv5.isSome():
    for i in discv5.get().bootstrapNodes:
      debug "Configuration. Bootstrap nodes", node = i.string

  let maxConnections = k.nodeConf.peerManager.maxConnections
  if maxConnections < RecommendedMaxConnections:
    warn "max-connections less than DefaultMaxConnections; we suggest using DefaultMaxConnections or more for better connectivity",
      provided = maxConnections, recommended = RecommendedMaxConnections

  let rlnEvm = k.rlnEvmConf().valueOr:
    Opt.none(RlnEvmConf)
  if rlnEvm.isSome() and rlnEvm.get().dynamic:
    let rlnEvmConf = rlnEvm.get()
    info "Configuration. Validation",
      mechanism = "onchain rln",
      contract = rlnEvmConf.ethContractAddress.string,
      maxMessageSize = net.maxMessageSizeBytes,
      rlnEpochSizeSec = rlnEvmConf.epochSizeSec,
      rlnRelayUserMessageLimit = rlnEvmConf.userMessageLimit

{.pop.}
