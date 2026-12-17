{.used.}

## The builders and the `KernelConf` mapping must give the node the same
## derived values for the same flags, before the front-ends switch over.

import
  std/[net, strutils],
  results,
  chronos,
  confutils,
  testutils/unittests,
  libp2p/crypto/crypto
import
  logos_delivery/api/conf/modes,
  logos_delivery/waku/factory/waku_conf,
  logos_delivery/conf/kernel_conf,
  logos_delivery/waku/persistency/persistency,
  logos_delivery/conf/adaptors/node_conf_adaptor,
  tools/confutils/cli_args

const
  NodeKey = "--nodekey=f157b19b13e9ee818acfc9d3d7eec6b81f70c0a978dec19def261172acbe26e6"
  Presets = ["", "logos.dev", "logos.test", "status.prod", "status.staging"]
  FlagSets = [
    newSeq[string](),
    @["--store=true", "--store-sync=true"],
    @["--relay=false", "--lightpush=true", "--filter=true"],
    @["--mix=true"],
    @["--peer-exchange=false", "--rendezvous=false", "--discv5-discovery=false"],
    @["--websocket-support=true", "--rest=true", "--metrics-server=true"],
    @["--shard=0", "--max-msg-size=512KiB", "--ext-multiaddr=/ip4/1.2.3.4/tcp/60000"],
  ]

proc testNodeConf(
    preset: string, mode: LogosDeliveryMode, flags: seq[string]
): NodeCliConf =
  var cmdLine = @[NodeKey, "--nat=none", "--tcp-port=0", "--discv5-udp-port=0"]
  if preset != "":
    cmdLine.add("--preset=" & preset)
  var n = NodeCliConf.load(version = "", cmdLine = cmdLine & flags)
  n.applyMode(mode)
  n.listenAddress = parseIpAddress("0.0.0.0")
  n.localStoragePath = InMemoryStoragePath
  return n

proc viaBuilders(n: NodeCliConf): Result[string, string] =
  let w = n.toWakuConf().valueOr:
    return err("could not build the config: " & error)
  w.validate().isOkOr:
    return err("invalid built config: " & error)
  return ok(
    $(
      w.nodeKey, w.subscribeShards, w.wakuFlags, w.staticNodes, w.endpointConf,
      w.quicConf, w.rateLimit, w.discv5Conf, w.dnsDiscoveryConf,
      w.kademliaDiscoveryConf, w.externalDiscoveryConf, w.storeServiceConf,
      w.rlnEvmConf, w.rlnRelay, w.mixConf, w.lightPush, w.rendezvous,
    )
  )

proc viaMapping(n: NodeCliConf): Result[string, string] =
  var k = KernelConf.init(n).valueOr:
    return err("could not map the config: " & error)
  k.nodeConf.ensureNodeKey(crypto.newRng()).isOkOr:
    return err("could not set the node key: " & error)
  k.validate().isOkOr:
    return err("invalid mapped config: " & error)
  return ok(
    $(
      k.nodeConf.nodeKey.get(),
      k.subscribeShards().get(),
      k.wakuFlags(),
      k.staticNodes().get(),
      k.nodeConf.transport.endpointConf().get(),
      k.nodeConf.transport.quicConf(),
      k.nodeConf.rateLimit().get(),
      k.discv5Conf().get(),
      k.dnsDiscoveryConf().get(),
      k.kademliaConf().get(),
      k.externalDiscoveryConf().get(),
      k.storeServiceConf().get(),
      k.rlnEvmConf().get(),
      k.rlnEnabled(),
      k.mixConf().get(),
      k.protocolsConf.lightpushService(),
      k.rendezvousEnabled(),
    )
  )

suite "Config equivalence: builders and KernelConf mapping":
  for preset in Presets:
    for mode in [LogosDeliveryMode.Edge, LogosDeliveryMode.Core]:
      for flags in FlagSets:
        test "preset '" & preset & "', " & $mode & ", " & flags.join(" "):
          let
            n = testNodeConf(preset, mode, flags)
            old = n.viaBuilders()
            new = n.viaMapping()

          check old.isOk() == new.isOk()
          if old.isOk() and new.isOk():
            check $old.get() == $new.get()
