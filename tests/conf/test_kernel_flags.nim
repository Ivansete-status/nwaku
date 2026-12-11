{.used.}

## The kernel flags: the readers of each source, and what a typed value
## gives once resolved.

import std/[json, os, net, strutils, tables], results, chronos, testutils/unittests
import libp2p/crypto/crypto
import
  logos_delivery/waku/factory/waku_conf,
  logos_delivery/waku/waku_mix,
  logos_delivery/api/conf/modes,
  logos_delivery/conf/adaptors/kernel_flags_adaptor,
  logos_delivery/conf/flags/flag_sources

const
  NodeKey = "f157b19b13e9ee818acfc9d3d7eec6b81f70c0a978dec19def261172acbe26e6"
  MixNode =
    "/ip4/203.0.113.9/tcp/30303/p2p/16Uiu2HAmTUbnxLGT9JvV6mu9oPyDjqHK4Phs1VDJNUgESgNSkuby:c288a425a6209c74ec07e2e8b6816e9b6995d1cd59b1ab482317c3dfb3ba200f"

suite "Kernel flags - typed values":
  test "a typed value resolves as its text does":
    var typed = KernelFlags()
    typed.set("nodekey", parseFlagValue(crypto.PrivateKey, NodeKey).get())
    typed.set("mixnode", @[parseMixNode(MixNode).get()])
    typed.set("tcp-port", Port(7000))
    typed.set("listen-address", parseIpAddress("127.0.0.1"))
    typed.set("rln-relay-eth-client-address", @[EthRpcUrl("http://e:1")])
    let given = KernelFlags
      .fromArgs(
        @[
          "--nodekey=" & NodeKey,
          "--mixnode=" & MixNode,
          "--tcp-port=7000",
          "--listen-address=127.0.0.1",
          "--rln-relay-eth-client-address=http://e:1",
        ]
      )
      .get()
    check:
      typed.values == given.values
      $typed.toKernelConf().get() == $given.toKernelConf().get()

  test "an unset Opt removes the flag, setSome leaves it":
    var flags = KernelFlags()
    flags.set("mix", true)
    flags.setSome("mix", Opt.none(bool))
    check flags.isSet("mix")
    flags.set("mix", Opt.none(bool))
    check not flags.isSet("mix")

  test "an empty list clears the field":
    var flags = KernelFlags()
    flags.set("dns-addrs-name-server", newSeq[string]())
    check flags.toKernelConf().get().nodeConf.transport.dnsNameServers.len == 0

  test "a scalar flag needs a value":
    var flags = KernelFlags()
    flags.values["tcp-port"] = @[]
    check flags.toKernelConf().isErr()

  test "an unknown flag fails the resolve":
    var flags = KernelFlags()
    flags.set("no-such-flag", true)
    check flags.toKernelConf().isErr()

  test "the mode is the base of the protocols":
    let edge = KernelFlags(mode: Opt.some(LogosDeliveryMode.Edge)).toKernelConf().get()
    let core = KernelFlags().toKernelConf().get()
    check:
      not edge.protocolsConf.relay
      core.protocolsConf.relay

suite "Flag table - sources":
  let flags = kernelFlags()

  test "argv forms":
    let given =
      flags.fromArgs(@["--relay", "--tcp-port", "1", "--shard:2", "--shard=3"]).get()
    check:
      given["relay"] == @["true"]
      given["tcp-port"] == @["1"]
      given["shard"] == @["2", "3"]

  test "unknown flag":
    check flags.fromArgs(@["--nope=1"]).isErr()

  test "an invalid value is an error, not an exit":
    let given = flags.fromArgs(@["--protected-shard=1:0x02"]).get()
    check flags.toKernelConf(given).isErr()

  test "env vars, lists as JSON arrays":
    putEnv("LOGOS_DELIVERY_NODE_TCP_PORT", "7")
    putEnv("LOGOS_DELIVERY_NODE_SHARD", "[1, 2]")
    defer:
      delEnv("LOGOS_DELIVERY_NODE_TCP_PORT")
      delEnv("LOGOS_DELIVERY_NODE_SHARD")
    let given = flags.fromEnv("logos_delivery_node").get()
    check:
      given["tcp-port"] == @["7"]
      given["shard"] == @["1", "2"]

  test "TOML file":
    let path = getTempDir() / "flag_parity.toml"
    writeFile(path, "tcp-port = 7\nrelay = false\nshard = [1, 2]\n")
    defer:
      removeFile(path)
    let given = flags.fromToml(path).get()
    check:
      given["tcp-port"] == @["7"]
      given["relay"] == @["false"]
      given["shard"] == @["1", "2"]

  test "JSON keys by name or alias, any case":
    let given = flags
      .fromJson(%*{"tcpPort": 7, "RELAY": false, "shard": [1, 2], "rest": nil})
      .get()
    check:
      given["tcp-port"] == @["7"]
      given["relay"] == @["false"]
      given["shard"] == @["1", "2"]
      "rest" notin given

  test "JSON unknown key":
    check flags.fromJson(%*{"bogus": 1}).isErr()

  test "a higher source replaces a flag's values":
    var low = flags.fromArgs(@["--shard=1", "--shard=2", "--relay=false"]).get()
    low.override(flags.fromArgs(@["--shard=3"]).get())
    check:
      low["shard"] == @["3"]
      low["relay"] == @["false"]
