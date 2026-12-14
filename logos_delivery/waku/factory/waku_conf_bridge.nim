## Temporary: the conf builders still produce a `WakuConf`, while the kernel
## reads `KernelConf` and `NodeSetup`. This maps the one onto the other, and
## keeps the `WakuConf` entry points of the kernel. Removed with the builders.

{.push raises: [].}

import
  results,
  chronos,
  libp2p/crypto/crypto,
  libp2p/protocols/connectivity/relay/relay,
  eth/p2p/discoveryv5/enr
import
  ../waku_node,
  ../net/net_config,
  ../waku_core/peers,
  ../discovery/self_advertisement,
  logos_delivery/conf/kernel_conf,
  ./[waku_conf, node_setup, node_factory, internal_config, waku_state_info]

func toKernelConf*(w: WakuConf): KernelConf =
  ## The `KernelConf` fields the kernel reads; the rest is in `toNodeSetup`.
  var k = KernelConf()
  k.networkConf.clusterId = w.clusterId
  k.networkConf.sharding = w.shardingConf
  k.networkConf.maxMessageSizeBytes = w.maxMessageSizeBytes
  k.networkConf.protectedShards = w.protectedShards
  k.networkConf.extraListenShards = w.extraListenShards
  k.networkConf.storeNodes = w.presetStoreNodes
  k.networkConf.rln.validation = not w.rlnDisableValidation
  k.networkConf.mix.enabled = w.presetMix
  k.protocolsConf.relay = w.relay
  k.protocolsConf.filter.enabled = w.filterService
  k.protocolsConf.filter.filterNode = w.remoteFilterNode.get("")
  k.protocolsConf.lightpush.lightpushNode = w.remoteLightPushNode.get("")
  k.protocolsConf.store.storeNode = w.remoteStoreNode.get("")
  k.protocolsConf.store.configuredStoreNodesOnly = w.configuredStoreNodesOnly
  k.nodeConf.transport.websocket = w.webSocketConf
  k.nodeConf.transport.dnsNameServers = w.dnsAddrsNameServers
  k.nodeConf.transport.circuitRelayClient = w.circuitRelayClient
  k.nodeConf.peerManager.maxConnections = w.maxConnections
  k.nodeConf.peerManager.relayServiceRatio = w.relayServiceRatio
  k.nodeConf.peerManager.colocationLimit = w.colocationLimit
  k.nodeConf.peerManager.relayShardedPeerManagement = w.relayShardedPeerManagement
  k.nodeConf.peerManager.peerPersistence = w.peerPersistence
  k.nodeConf.subscriptions.contentTopics = w.contentTopics
  k.nodeConf.discovery.peerExchange = w.peerExchangeService
  k.nodeConf.discovery.peerExchangeNode = w.remotePeerExchangeNode.get("")
  k.nodeConf.storagePath = w.localStoragePath
  k.nodeConf.rest = w.restServerConf
  k.nodeConf.metrics = w.metricsServerConf
  k.nodeConf.log = LogConf(level: w.logLevel, format: w.logFormat, output: w.logOutput)
  return k

func toNodeSetup*(w: WakuConf): NodeSetup =
  return NodeSetup(
    nodeKey: w.nodeKey,
    subscribeShards: w.subscribeShards,
    wakuFlags: w.wakuFlags,
    staticNodes: w.staticNodes,
    endpointConf: w.endpointConf,
    quicConf: w.quicConf,
    rateLimit: w.rateLimit,
    discv5Conf: w.discv5Conf,
    dnsDiscoveryConf: w.dnsDiscoveryConf,
    kademliaDiscoveryConf: w.kademliaDiscoveryConf,
    externalDiscoveryConf: w.externalDiscoveryConf,
    storeServiceConf: w.storeServiceConf,
    rlnEvmConf: w.rlnEvmConf,
    rlnRelay: w.rlnRelay,
    mixConf: w.mixConf,
    lightPush: w.lightPush,
    rendezvous: w.rendezvous,
  )

proc setupNode*(
    w: WakuConf, rng: crypto.Rng = crypto.newRng(), relay: Relay
): Future[Result[WakuNode, string]] =
  return setupNode(w.toKernelConf(), w.toNodeSetup(), rng, relay)

proc startNode*(
    node: WakuNode, w: WakuConf, dynamicBootstrapNodes: seq[RemotePeerInfo] = @[]
): Future[Result[void, string]] =
  return startNode(node, w.toKernelConf(), w.toNodeSetup(), dynamicBootstrapNodes)

proc enrConfiguration*(
    w: WakuConf, netConfig: NetConfig, seqNum: uint64 = 1
): Result[enr.Record, string] =
  return enrConfiguration(w.toKernelConf(), w.toNodeSetup(), netConfig, seqNum)

func advertisesMix*(w: WakuConf): bool =
  return w.toNodeSetup().advertisesMix()

proc selfAdvertisementData*(w: WakuConf, shards: seq[uint16]): seq[byte] =
  return selfAdvertisementData(w.clusterId, w.toNodeSetup(), shards)

proc deliveryAdvertPart*(w: WakuConf, shards: seq[uint16]): GetSelfAdvert =
  return deliveryAdvertPart(w.clusterId, w.toNodeSetup(), shards)

proc init*(T: typedesc[WakuStateInfo], node: WakuNode, w: WakuConf): T =
  return WakuStateInfo.init(node, w.toKernelConf())

{.pop.}
