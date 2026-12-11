## CLI configuration of logosdeliverynode, and the confutils value parsers
## that the tools reading the node's env vars and config file share.

import
  std/[os, strutils, strformat, tables],
  results,
  chronicles,
  confutils,
  confutils/defs,
  confutils/std/net,
  confutils/toml/defs as confTomlDefs,
  toml_serialization/std/net as confTomlNet,
  libp2p/crypto/crypto,
  libp2p/crypto/secp,
  nimcrypto/utils,
  secp256k1,
  json

import
  logos_delivery/api/conf/modes,
  logos_delivery/api/conf/messaging_node_conf,
  logos_delivery/waku/factory/[networks_config, preset_registry, waku_conf],
  logos_delivery/conf/kernel_conf,
  logos_delivery/waku/[waku_core/topics/pubsub_topic, waku_mix],
  logos_delivery/waku/waku_core/message/default_values,
  logos_delivery/conf/flags/flag_sources

import ./envvar as confEnvvarDefs, ./envvar_net as confEnvvarNet

export
  confTomlDefs, confTomlNet, confEnvvarDefs, confEnvvarNet, ProtectedShard,
  DefaultMaxWakuMessageSizeStr, DefaultAgentString, modes, messaging_node_conf,
  flag_sources

logScope:
  topics = "waku cli args"

# Git version in git describe format (defined at compile time)
const git_version* {.strdefine.} = "n/a"

const NodeEnvvarPrefix* = "logos_delivery_node"
  ## `--tcp-port` reads `LOGOS_DELIVERY_NODE_TCP_PORT`.

const DefaultRlnRelayUserMessageLimit* = 1'u64

type ConfResult*[T] = Result[T, string]

## Parsing

# NOTE: Keys are different in nim-libp2p
proc parseCmdArg*(T: type crypto.PrivateKey, p: string): T =
  try:
    let key = SkPrivateKey.init(utils.fromHex(p)).tryGet()
    crypto.PrivateKey(scheme: Secp256k1, skkey: key)
  except CatchableError:
    raise newException(ValueError, "Invalid private key")

proc parseCmdArg*[T](_: type seq[T], s: string): seq[T] {.raises: [ValueError].} =
  var
    inputSeq: JsonNode
    res: seq[T] = @[]

  try:
    inputSeq = s.parseJson()
  except Exception:
    raise newException(ValueError, fmt"Could not parse sequence: {s}")

  for entry in inputSeq:
    let formattedString = ($entry).strip(chars = {'\"'})
    res.add(parseCmdArg(T, formattedString))

  return res

proc completeCmdArg*(T: type crypto.PrivateKey, val: string): seq[string] =
  return @[]

# TODO: Remove when removing protected-topic configuration
proc isNumber(x: string): bool =
  try:
    discard parseInt(x)
    result = true
  except ValueError:
    result = false

proc parseCmdArg*(T: type MixNodePubInfo, p: string): T =
  return parseMixNode(p).valueOr:
    raise newException(ValueError, error)

proc parseCmdArg*(T: type ProtectedShard, p: string): T =
  let elements = p.split(":")
  if elements.len != 2:
    raise newException(
      ValueError, "Invalid format for protected shard expected shard:publickey"
    )
  let publicKey = secp256k1.SkPublicKey.fromHex(elements[1]).valueOr:
    raise newException(ValueError, "Invalid public key")

  if isNumber(elements[0]):
    return ProtectedShard(shard: uint16.parseCmdArg(elements[0]), key: publicKey)

  # TODO: Remove when removing protected-topic configuration
  let shard = RelayShard.parse(elements[0]).valueOr:
    raise newException(
      ValueError,
      "Invalid pubsub topic. Pubsub topics must be in the format /waku/2/rs/<cluster-id>/<shard-id>",
    )
  return ProtectedShard(shard: shard.shardId, key: publicKey)

proc completeCmdArg*(T: type ProtectedShard, val: string): seq[string] =
  return @[]

proc completeCmdArg*(T: type IpAddress, val: string): seq[string] =
  return @[]

proc completeCmdArg*(T: type Port, val: string): seq[string] =
  return @[]

proc completeCmdArg*(T: type EthRpcUrl, val: string): seq[string] =
  return @[]

## Load

proc readValue*(
    r: var TomlReader, value: var crypto.PrivateKey
) {.raises: [SerializationError].} =
  try:
    value = parseCmdArg(crypto.PrivateKey, r.readValue(string))
  except CatchableError:
    raise newException(SerializationError, getCurrentExceptionMsg())

proc readValue*(
    r: var EnvvarReader, value: var crypto.PrivateKey
) {.raises: [SerializationError].} =
  try:
    value = parseCmdArg(crypto.PrivateKey, r.readValue(string))
  except CatchableError:
    raise newException(SerializationError, getCurrentExceptionMsg())

proc readValue*(
    r: var TomlReader, value: var MixNodePubInfo
) {.raises: [SerializationError].} =
  try:
    value = parseCmdArg(MixNodePubInfo, r.readValue(string))
  except CatchableError:
    raise newException(SerializationError, getCurrentExceptionMsg())

proc readValue*(
    r: var EnvvarReader, value: var MixNodePubInfo
) {.raises: [SerializationError].} =
  try:
    value = parseCmdArg(MixNodePubInfo, r.readValue(string))
  except CatchableError:
    raise newException(SerializationError, getCurrentExceptionMsg())

proc readValue*(
    r: var TomlReader, value: var ProtectedShard
) {.raises: [SerializationError].} =
  try:
    value = parseCmdArg(ProtectedShard, r.readValue(string))
  except CatchableError:
    raise newException(SerializationError, getCurrentExceptionMsg())

proc readValue*(
    r: var EnvvarReader, value: var ProtectedShard
) {.raises: [SerializationError].} =
  try:
    value = parseCmdArg(ProtectedShard, r.readValue(string))
  except CatchableError:
    raise newException(SerializationError, getCurrentExceptionMsg())

proc readValue*(
    r: var TomlReader, value: var EthRpcUrl
) {.raises: [SerializationError].} =
  try:
    value = parseCmdArg(EthRpcUrl, r.readValue(string))
  except CatchableError:
    raise newException(SerializationError, getCurrentExceptionMsg())

proc readValue*(
    r: var EnvvarReader, value: var EthRpcUrl
) {.raises: [SerializationError].} =
  try:
    value = parseCmdArg(EthRpcUrl, r.readValue(string))
  except CatchableError:
    raise newException(SerializationError, getCurrentExceptionMsg())

proc readValue*[T](
    r: var TomlReader, value: var Opt[T]
) {.gcsafe, raises: [SerializationError, IOError].} =
  mixin readValue
  value = Opt.some(r.readValue(T))

type LogosDeliveryNodeConf* = object
  ## The node command line: the kernel flags, plus the layer to run, the mode
  ## and the Messaging API flags.
  entryLayer*: EntryLayer
    ## The top API layer to run, never guessed from the other flags.
  mode*: Opt[LogosDeliveryMode] ## Messaging only: the kernel entry layer takes no mode.
  messaging*: MessagingNodeConf ## Needs the `messaging` or `channels` entry layer.
  kernel*: KernelFlags

proc noValue(it: var KernelConf, values: seq[string]): Result[void, string] =
  return ok()

func nodeFlag(name, typeName, defaultText, help: string, isBool = false): ConfFlag =
  ConfFlag(
    name: name,
    help: help,
    isBool: isBool,
    typeName: typeName,
    defaultText: defaultText,
    setter: noValue,
  )

proc nodeFlags(): seq[ConfFlag] =
  ## The flags of the node app, outside the kernel.
  return
    @[
      nodeFlag(
        "entry-layer", "EntryLayer", "kernel",
        "Top API layer to run: kernel (transport only), messaging, or channels (messaging + reliable channels).",
      ),
      nodeFlag(
        "mode", "LogosDeliveryMode", "",
        "Node operating mode: Edge (client-only) or Core (full service node). Applies to --entry-layer=messaging|channels; rejected for --entry-layer=kernel. Default is Core.",
      ),
      nodeFlag(
        "reliability",
        "bool",
        "",
        "Confirm each send against a Store node: true|false. Default is the value of the network preset, or true without a preset.",
        isBool = true,
      ),
      nodeFlag(
        "anonymity-level", "AnonymityLevel", "",
        "Sender anonymity level: None, Preferred or Required. A level above None mounts mix. Default is Preferred on a preset that runs mix (logos.dev, logos.test), else None. None with --mix=false.",
      ),
      nodeFlag("help", "bool", "", "Show this help and exit.", isBool = true),
      nodeFlag("version", "bool", "", "Show the version and exit.", isBool = true),
    ] & kernelFlags()

proc parseEnumFlag[T: enum](name, value: string): Result[T, string] =
  for v in T:
    if ($v).toLowerAscii() == value.strip().toLowerAscii():
      return ok(v)
  return err("invalid --" & name & ": " & value)

proc takeValue(given: var FlagValues, name: string): Opt[string] =
  let values = given.getOrDefault(name)
  given.del(name)
  if values.len == 0:
    return Opt.none(string)
  return Opt.some(values[^1])

proc toNodeConf(given: FlagValues): ConfResult[LogosDeliveryNodeConf] =
  var kernel = given
  var conf = LogosDeliveryNodeConf(entryLayer: EntryLayer.kernel)
  for value in kernel.takeValue("entry-layer"):
    conf.entryLayer = ?parseEnumFlag[EntryLayer]("entry-layer", value)
  for value in kernel.takeValue("mode"):
    conf.mode = Opt.some(?parseEnumFlag[LogosDeliveryMode]("mode", value))
  for value in kernel.takeValue("reliability"):
    conf.messaging.reliabilityEnabled = Opt.some(?parseFlagValue(bool, value))
  for value in kernel.takeValue("anonymity-level"):
    conf.messaging.anonymityLevel =
      Opt.some(?parseEnumFlag[AnonymityLevel]("anonymity-level", value))
  conf.kernel = KernelFlags(values: kernel)
  return ok(conf)

proc defaultLogosDeliveryNodeConf*(): ConfResult[LogosDeliveryNodeConf] =
  ## A kernel-only node with the defaults.
  return ok(LogosDeliveryNodeConf(entryLayer: EntryLayer.kernel))

proc helpText*(): string =
  var text =
    "Usage: logosdeliverynode [OPTIONS]...\n\nThe following options are available:\n\n"
  for flag in nodeFlags():
    if flag.hidden or flag.obsolete != "":
      continue
    let value =
      if flag.isBool:
        ""
      else:
        "=" & flag.typeName
    text.add(" --" & flag.name & value & "\n")
    text.add("     " & flag.help)
    if flag.defaultText != "":
      text.add(" [=" & flag.defaultText & "]")
    text.add("\n")
  return text

proc load*(
    T: type LogosDeliveryNodeConf, cmdLine: seq[string], env = true
): ConfResult[T] =
  ## The command line, then the env vars, then the `--config-file`.
  let flags = nodeFlags()
  var given = ?flags.fromArgs(cmdLine)
  if env:
    var fromEnv = ?flags.fromEnv(NodeEnvvarPrefix)
    fromEnv.override(given)
    given = fromEnv
  let configFile = given.getOrDefault("config-file")
  if configFile.len > 0:
    var fromFile = ?flags.fromToml(configFile[^1])
    fromFile.override(given)
    given = fromFile
  return toNodeConf(given)

proc load*(T: type LogosDeliveryNodeConf, version = ""): ConfResult[T] =
  ## The process's command line. `--help` and `--version` print and exit.
  let args = commandLineParams()
  if "--help" in args or "-h" in args:
    echo helpText()
    quit(QuitSuccess)
  if "--version" in args:
    echo version
    quit(QuitSuccess)
  return LogosDeliveryNodeConf.load(args)

proc toNetworkPresetConf*(
    preset: string, clusterId: Opt[uint16]
): ConfResult[Opt[NetworkPresetConf]] =
  var lcPreset = toLowerAscii(preset)
  if clusterId.isSome() and clusterId.get() == 1:
    warn(
      "TWN - The Waku Network configuration will not be applied when `--cluster-id=1` is passed in future releases. Use `--preset=twn` instead."
    )
    lcPreset = "twn"

  return lookupPreset(lcPreset)
