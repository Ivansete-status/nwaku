{.used.}

import std/strutils, testutils/unittests, results
import logos_delivery/conf/conf
import logos_delivery/waku/waku_core/message/default_values

suite "KernelConf - checks":
  test "a subscribed shard must be a network shard":
    let k = KernelConf(
      networkConf: NetworkConf(sharding: ShardingConf.autoSharding(numShards = 2)),
      nodeConf: NodeConf(subscriptions: SubscriptionsConf(shards: @[5'u16])),
    )
    check k.validate().isErr()

  test "the network may not repeat a shard":
    let k = KernelConf(
      networkConf: NetworkConf(
        sharding: ShardingConf.autoSharding(numShards = 2, shards = @[1'u16, 1'u16])
      )
    )
    check k.validate().isErr()

  test "a default KernelConf is valid":
    check KernelConf().validate().isOk()

  test "ext-multiaddr-only needs external multiaddresses":
    var k = KernelConf()
    k.nodeConf.transport.extMultiAddrsOnly = true
    check k.validate().isErr()

  test "ext-multiaddr-only refuses a zero port":
    var k = KernelConf()
    k.nodeConf.transport.extMultiAddrsOnly = true
    k.nodeConf.transport.extMultiAddrs = @["/ip4/203.0.113.9/tcp/0"]
    check k.validate().isErr()

  test "extra-listen-shard needs auto-sharding":
    var k = KernelConf()
    k.networkConf.sharding = ShardingConf(kind: StaticSharding)
    k.networkConf.extraListenShards = @[1'u16]
    check k.validate().isErr()

  test "an empty entry node fails":
    var k = KernelConf()
    k.networkConf.entryNodes = @[" "]
    check k.validate().isErr()

  test "a max message size whose read limit would overflow an int fails":
    var k = KernelConf()
    k.networkConf.maxMessageSizeBytes = uint64.high
    let res = k.validate()
    check:
      res.isErr()
      "max message size out of range" in res.error

  test "the largest max message size whose read limit fits an int is valid":
    var k = KernelConf()
    k.networkConf.maxMessageSizeBytes =
      uint64(int.high - DefaultSafetyBufferProtocolOverhead)
    check k.validate().isOk()

suite "NetworkConf - presets":
  test "twn requires RLN of its relay nodes":
    let net = NetworkConf.init(preset = "twn").get()
    check:
      net.clusterId == 1
      net.sharding.kind == AutoSharding
      net.sharding.shards.len == 8
      net.rln.required
      net.rln.enabled.isNone()
      not net.mix.enabled
      net.discovery.discv5

  test "logos.dev runs Mix with key rotation and Kademlia":
    let net = NetworkConf.init(preset = "logos.dev").get()
    check:
      net.clusterId == 3
      not net.rln.required
      net.mix.enabled
      net.mix.keyRotation
      net.discovery.kademlia
      not net.discovery.discv5

  test "logos.test runs Mix and Kademlia":
    let net = NetworkConf.init(preset = "logos.test").get()
    check:
      net.clusterId == 2
      net.mix.enabled
      net.discovery.kademlia
      net.discovery.kadBootstrapNodes.len > 0

  test "an alias names the same preset":
    check NetworkConf.init(preset = "logostest").get().clusterId ==
      NetworkConf.init(preset = "logos.test").get().clusterId

  test "an unknown preset fails":
    check NetworkConf.init(preset = "no.such.net").isErr()

  test "a preset is a value the caller may edit":
    var net = NetworkConf.init(preset = "logos.test").get()
    net.mix.enabled = false
    check NetworkConf.init(preset = "logos.test").get().mix.enabled
