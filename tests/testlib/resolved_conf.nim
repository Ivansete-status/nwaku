{.push raises: [].}

import
  results,
  chronos,
  libp2p/crypto/crypto,
  libp2p/protocols/connectivity/relay/relay,
  eth/p2p/discoveryv5/enr
import
  logos_delivery/waku/[waku_node, net/net_config, waku_core/peers],
  logos_delivery/waku/factory/[node_factory, internal_config],
  logos_delivery/waku/discovery/self_advertisement,
  logos_delivery/conf/kernel_conf,
  logos_delivery/waku/factory/node_setup,
  logos_delivery/waku/factory/[waku_conf, waku_conf_bridge],
  tools/confutils/cli_args

export kernel_conf, node_setup

type Resolved* = object
  ## A `KernelConf` and what the kernel derives from it, for tests that check both.
  kernel*: KernelConf
  setup*: NodeSetup

proc resolveAll*(k: KernelConf): Result[Resolved, string] =
  let setup = ?NodeSetup.init(k)
  return ok(Resolved(kernel: k, setup: setup))

proc resolveAll*(n: NodeCliConf): Result[Resolved, string] =
  ## Temporary: goes through the builders until the front-ends map to `KernelConf`.
  let w = n.toWakuConf().valueOr:
    return err("could not build the config: " & error)
  ?w.validate()
  return ok(Resolved(kernel: w.toKernelConf(), setup: w.toNodeSetup()))

# Test shortcuts that pass both halves of a `Resolved` to the kernel.

proc setupNode*(
    r: Resolved, rng: crypto.Rng = crypto.newRng(), relay: Relay
): Future[Result[WakuNode, string]] =
  return setupNode(r.kernel, r.setup, rng, relay)

proc startNode*(
    node: WakuNode, r: Resolved, dynamicBootstrapNodes: seq[RemotePeerInfo] = @[]
): Future[Result[void, string]] =
  return startNode(node, r.kernel, r.setup, dynamicBootstrapNodes)

proc enrConfiguration*(
    r: Resolved, netConfig: NetConfig, seqNum: uint64 = 1
): Result[enr.Record, string] =
  return enrConfiguration(r.kernel, r.setup, netConfig, seqNum)

func advertisesMix*(r: Resolved): bool =
  return r.setup.advertisesMix()

proc selfAdvertisementData*(r: Resolved, shards: seq[uint16]): seq[byte] =
  return selfAdvertisementData(r.kernel.networkConf.clusterId, r.setup, shards)

proc deliveryAdvertPart*(r: Resolved, shards: seq[uint16]): GetSelfAdvert =
  return deliveryAdvertPart(r.kernel.networkConf.clusterId, r.setup, shards)
