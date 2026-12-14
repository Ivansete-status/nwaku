{.used.}

## What the kernel derives from a `KernelConf` with `resolve`.

import
  std/[sequtils, strutils],
  libp2p/crypto/[crypto, secp],
  libp2p/multiaddress,
  nimcrypto/utils,
  results,
  testutils/unittests
import
  logos_delivery/waku/factory/node_setup,
  logos_delivery/waku/waku_enr/capabilities,
  logos_delivery/waku/waku_core/message/default_values

proc setup(k: KernelConf): NodeSetup =
  return k.resolve().valueOr:
    raiseAssert "resolve failed: " & error

suite "NodeSetup - node key":
  test "a node key is generated when none is given":
    check getPublicKey(setup(KernelConf()).nodeKey).isOk()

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
    check setup(k).nodeKey.getRawBytes().get() == key.getRawBytes().get()

suite "NodeSetup - capabilities":
  test "relay and lightpush set their flags":
    var k = KernelConf()
    k.protocolsConf.relay = true
    k.protocolsConf.lightpush.enabled = true
    let s = setup(k)
    check:
      s.lightPush
      s.wakuFlags.supportsCapability(Capabilities.Relay)
      s.wakuFlags.supportsCapability(Capabilities.Lightpush)

  test "lightpush is served over relay only":
    var k = KernelConf()
    k.protocolsConf.lightpush.enabled = true
    check not setup(k).lightPush

  test "store sync sets the Sync capability":
    var k = KernelConf()
    k.protocolsConf.store = StoreConf(
      enabled: true,
      sync:
        Opt.some(StoreSyncConf(intervalSec: 300, rangeSec: 3600, relayJitterSec: 20)),
    )
    k.nodeConf.subscriptions.shards = @[0'u16]
    let s = setup(k)
    check:
      s.storeServiceConf.isSome()
      s.wakuFlags.supportsCapability(Capabilities.Store)
      s.wakuFlags.supportsCapability(Capabilities.Sync)

suite "NodeSetup - endpoint":
  test "valid external multiaddresses are kept":
    let addrs =
      @["/ip4/127.0.0.1/udp/9090/quic", "/ip6/::1/tcp/3217", "/dns4/foo.com/tcp/80"]
    var k = KernelConf()
    k.nodeConf.transport.extMultiAddrs = addrs
    let kept = setup(k).endpointConf.extMultiAddrs.mapIt($it)
    check kept.len == addrs.len
    for a in addrs:
      check a in kept

  test "ext-multiaddr-only needs external multiaddresses":
    var k = KernelConf()
    k.nodeConf.transport.extMultiAddrsOnly = true
    check k.resolve().isErr()

  test "ext-multiaddr-only refuses a zero port":
    var k = KernelConf()
    k.nodeConf.transport.extMultiAddrsOnly = true
    k.nodeConf.transport.extMultiAddrs = @["/ip4/203.0.113.9/tcp/0"]
    check k.resolve().isErr()

suite "NodeSetup - checks":
  test "a max message size whose read limit would overflow an int fails":
    var k = KernelConf()
    k.networkConf.maxMessageSizeBytes = uint64.high
    let res = k.resolve()
    check:
      res.isErr()
      "max message size out of range" in res.error

  test "the largest max message size whose read limit fits an int resolves":
    var k = KernelConf()
    k.networkConf.maxMessageSizeBytes =
      uint64(int.high - DefaultSafetyBufferProtocolOverhead)
    check k.resolve().isOk()
