{.used.}

import testutils/unittests, results
import logos_delivery/conf/conf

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

suite "NetworkConf - presets":
  test "twn requires RLN of its relay nodes":
    let net = NetworkConf.preset("twn").get()
    check:
      net.clusterId == 1
      net.sharding.kind == AutoSharding
      net.sharding.shards.len == 8
      net.rln.required
      net.rln.enabled.isNone()
      not net.mix.enabled
      net.discovery.discv5

  test "logos.dev runs Mix with key rotation and Kademlia":
    let net = NetworkConf.preset("logos.dev").get()
    check:
      net.clusterId == 3
      not net.rln.required
      net.mix.enabled
      net.mix.keyRotation
      net.discovery.kademlia
      not net.discovery.discv5

  test "logos.test runs Mix and Kademlia":
    let net = NetworkConf.preset("logos.test").get()
    check:
      net.clusterId == 2
      net.mix.enabled
      net.discovery.kademlia
      net.discovery.kadBootstrapNodes.len > 0

  test "an alias names the same preset":
    check NetworkConf.preset("logostest").get().clusterId ==
      NetworkConf.preset("logos.test").get().clusterId

  test "an unknown preset fails":
    check NetworkConf.preset("no.such.net").isErr()

  test "a preset is a value the caller may edit":
    var net = NetworkConf.preset("logos.test").get()
    net.mix.enabled = false
    check NetworkConf.preset("logos.test").get().mix.enabled
