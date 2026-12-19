import
  std/net,
  chronicles,
  chronos,
  libp2p/crypto/crypto,
  libp2p/multiaddress,
  libp2p/crypto/curve25519,
  libp2p/peerid,
  libp2p/extended_peer_record,
  libp2p/protocols/kademlia/types,
  libp2p/protocols/service_discovery/types as sd_types,
  mix_rln_spam_protection/module_api,
  secp256k1,
  results

import
  ../net/nat_strategy,
  ../rln/rln_evm/rln_evm,
  ../rln/rln_plugin,
  rest/rest_server_conf,
  ../discovery/waku_discv5,
  ../node/waku_metrics,
  ../waku_enr/capabilities,
  ../waku_mix
import
  logos_delivery/conf/node/websocket_conf, logos_delivery/conf/protocols/store_sync_conf

export websocket_conf, store_sync_conf
export
  RlnEvmConf, RlnCreds, RlnCommonConf, RestServerConf, Discv5Conf, MetricsServerConf
# Export only the NatStrategy type and its parse and render procs.
# The mapper machinery stays in net/nat_config.
export nat_strategy

const ServingCapabilities* =
  [Capabilities.Relay, Capabilities.Store, Capabilities.Filter, Capabilities.Lightpush]
  ## What makes a node worth discovering. Relay counts: relay-only nodes still
  ## need to find each other, they just serve the mesh rather than clients.

func isServiceNode*(flags: CapabilitiesBitfield): bool =
  ## A node offering none of these has nothing to advertise -- it is an edge
  ## node that only consumes discovery.
  for cap in ServingCapabilities:
    if flags.supportsCapability(cap):
      return true
  false

logScope:
  topics = "waku conf"

type QuicConf* = object
  port*: Port

# TODO: should be defined in validator_signed.nim and imported here
type ProtectedShard* {.requiresInit.} = object
  shard*: uint16
  key*: secp256k1.SkPublicKey

type DnsDiscoveryConf* {.requiresInit.} = object
  enrTreeUrl*: string

type ExternalDiscoveryConf* {.requiresInit.} = object
  ## Kademlia service discovery hosted by an external provider
  ## (logos-libp2p-module via glue in logos-delivery-module) instead of
  ## in-process. The plugin is registered at runtime by an external entity;
  ## until then the backend stays inert. The per-request timeout is not
  ## configured here -- it belongs to the registered plugin.
  ##
  ## Lookup intervals are the same knobs the in-process backend uses: the two
  ## are alternative hosts for one protocol, so they are tuned alike.
  serviceLookupInterval*: Duration
  randomLookupInterval*: Duration
  bootstrapNodes*: seq[string]
    ## Peers the provider's DHT bootstraps from, as /p2p/ multiaddrs: the
    ## preset's entry nodes plus any --kad-bootstrap-node. Handed to the host
    ## through GetDiscoveryRequirements; the node itself never dials them.

type MixMountConf* = ref object
  ## The values the kernel mounts mix with, derived from `KernelConf.mixMountConf`.
  mixKey*: Curve25519Key
  mixnodes*: seq[MixNodePubInfo]
  allowAllAddresses*: bool
    ## Lets mix paths use a mix node at a private, a loopback or a circuit relay address.
  keyRotation*: bool
    ## Rotates the mix key on a timer. `mixKey` and `mixnodes` are then unused.
    ## See: https://lip.logos.co/anoncomms/raw/mix-key-rotation.html
  mixRlnConfig*: Opt[ModuleRlnConfig]

type StoreServiceConf* = object
  dbMigration*: bool
  dbURl*: string
  dbVacuum*: bool
  maxNumDbConnections*: int
  retentionPolicies*: seq[string]
  storeSyncConf*: Opt[StoreSyncConf]

type EndpointConf* = object
  natStrategy*: NatStrategy
  p2pTcpPort*: Port
  dns4DomainName*: Opt[string]
  p2pListenAddress*: IpAddress
  extMultiAddrs*: seq[MultiAddress]
  extMultiAddrsOnly*: bool
