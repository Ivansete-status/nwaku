{.used.}

import std/[net, strutils], results, confutils/defs, testutils/unittests
import libp2p/crypto/crypto
import
  logos_delivery/api/conf/[flat_kernel_conf, kernel_conf_from_flat],
  logos_delivery/conf/kernel_conf

const Key = "0000000000000000000000000000000000000000000000000000000000000001"

func samples(_: type bool): seq[bool] =
  @[true, false]

func samples(_: type string): seq[string] =
  @["1"]

func samples[T: SomeInteger | Port](_: type T): seq[T] =
  @[T(1), T(2)]

func samples[T: enum](_: type T): seq[T] =
  @[T.low, T.high]

func samples(_: type IpAddress): seq[IpAddress] =
  @[static parseIpAddress("1.2.3.4")]

func samples(_: type EthRpcUrl): seq[EthRpcUrl] =
  @[EthRpcUrl("http://1.2.3.4")]

proc samples(_: type PrivateKey): seq[PrivateKey] =
  @[parseCmdArg(PrivateKey, Key)]

proc samples(_: type ProtectedShard): seq[ProtectedShard] =
  @[
    parseCmdArg(
      ProtectedShard,
      "1:02" & "79be667ef9dcbbac55a06295ce870b07029bfcdb2dce28d959f2815b16f81798",
    )
  ]

proc samples(_: type MixNodePubInfo): seq[MixNodePubInfo] =
  @[
    parseCmdArg(
      MixNodePubInfo,
      "/ip4/1.2.3.4/tcp/1/p2p/16Uiu2HAmPLe7Mzm8TsYUubgCAW1aJoeFScxrLj8ppHFivPo97bUZ:" &
        Key,
    )
  ]

func samples(_: type InputFile): seq[InputFile] =
  ## `config-file` is read while the options load, before the mapping.
  @[]

proc samples[U](_: type Opt[U]): seq[Opt[U]] =
  var res: seq[Opt[U]]
  for value in samples(U):
    res.add(Opt.some(value))
  return res

proc samples[U](_: type seq[U]): seq[seq[U]] =
  return @[samples(U)]

proc defaults(): FlatKernelConf =
  return defaultKernelConf(ModeProtocolFlags()).expect("the defaults")

proc allFeaturesOn(): FlatKernelConf =
  ## Most options of a feature have no effect while it is off.
  var opts = defaults()
  opts.websocketSecureSupport = true
  opts.websocketSecureKeyPath = "key"
  opts.websocketSecureCertPath = "cert"
  opts.rest = true
  opts.metricsServer = true
  opts.storeSync = true
  opts.rlnRelay = Opt.some(true)
  return opts

proc optionsWithEffect(start: FlatKernelConf): seq[string] =
  ## The options that change the `KernelConf` of `start`, or that it rejects.
  let base = KernelConf.init(start).expect("a base config")
  var opts = start
  var res: seq[string]
  for name, field in fieldPairs(opts):
    let original = field
    for value in samples(typeof(field)):
      field = value
      let conf = KernelConf.init(opts)
      if conf.isErr() or conf.get().repr != base.repr:
        res.add(name)
        break
    field = original
  return res

suite "FlatKernelConf - mapping to KernelConf":
  test "every option has an effect":
    let mapped = optionsWithEffect(allFeaturesOn()) & optionsWithEffect(defaults())
    var unmapped: seq[string]
    for name, _ in fieldPairs(defaults()):
      if name notin mapped and name != "configFile":
        unmapped.add(name)
    checkpoint("add these options to kernel_conf_from_flat.nim: " & unmapped.join(", "))
    check unmapped.len == 0
