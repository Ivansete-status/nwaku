{.used.}

## What the kernel derives from a `KernelConf`.

import
  std/sequtils,
  libp2p/crypto/[crypto, secp],
  libp2p/multiaddress,
  nimcrypto/utils,
  results,
  testutils/unittests
import logos_delivery/conf/kernel_conf, logos_delivery/waku/waku_enr/capabilities

proc validated(k: KernelConf): KernelConf =
  var conf = k
  conf.nodeConf.ensureNodeKey(crypto.newRng()).isOkOr:
    raiseAssert "ensureNodeKey failed: " & error
  conf.validate().isOkOr:
    raiseAssert "validate failed: " & error
  return conf

suite "KernelConf - node key":
  test "a node key is generated when none is given":
    check getPublicKey(validated(KernelConf()).nodeConf.nodeKey.get()).isOk()

  test "the given node key is used":
    let key = block:
      let sk = SkPrivateKey
        .init(
          utils.fromHex(
            "0011223344556677889900aabbccddeeff0011223344556677889900aabbccddeeff"
          )
        )
        .tryGet()
      crypto.PrivateKey(scheme: Secp256k1, skkey: sk)
    var k = KernelConf()
    k.nodeConf.nodeKey = Opt.some(key)
    check validated(k).nodeConf.nodeKey.get().getRawBytes().get() ==
      key.getRawBytes().get()

suite "KernelConf - capabilities":
  test "relay and lightpush set their flags":
    var k = KernelConf()
    k.protocolsConf.relay = true
    k.protocolsConf.lightpush.enabled = true
    let conf = validated(k)
    check:
      conf.protocolsConf.lightpushService()
      conf.wakuFlags().supportsCapability(Capabilities.Relay)
      conf.wakuFlags().supportsCapability(Capabilities.Lightpush)

  test "lightpush is served over relay only":
    var k = KernelConf()
    k.protocolsConf.lightpush.enabled = true
    check not validated(k).protocolsConf.lightpushService()

  test "store sync sets the Sync capability":
    var k = KernelConf()
    k.protocolsConf.store = StoreConf(
      enabled: true,
      sync:
        Opt.some(StoreSyncConf(intervalSec: 300, rangeSec: 3600, relayJitterSec: 20)),
    )
    k.nodeConf.subscriptions.shards = @[0'u16]
    let conf = validated(k)
    check:
      conf.storeServiceConf().get().isSome()
      conf.wakuFlags().supportsCapability(Capabilities.Store)
      conf.wakuFlags().supportsCapability(Capabilities.Sync)

suite "KernelConf - endpoint":
  test "valid external multiaddresses are kept":
    let addrs =
      @["/ip4/127.0.0.1/udp/9090/quic", "/ip6/::1/tcp/3217", "/dns4/foo.com/tcp/80"]
    var k = KernelConf()
    k.nodeConf.transport.extMultiAddrs = addrs
    let kept =
      validated(k).nodeConf.transport.endpointConf().get().extMultiAddrs.mapIt($it)
    check kept.len == addrs.len
    for a in addrs:
      check a in kept
