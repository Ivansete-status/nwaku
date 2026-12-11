## Parses one flag value, given as text on the command line, in an env var,
## a TOML file or the library JSON, into the type of the field it sets.

{.push raises: [].}

import
  std/[net, strutils],
  results,
  regex,
  confutils,
  confutils/std/net,
  nimcrypto/utils as ncrutils,
  secp256k1,
  libp2p/crypto/crypto,
  libp2p/crypto/secp
import
  logos_delivery/waku/factory/networks_config,
  logos_delivery/waku/factory/waku_conf,
  logos_delivery/waku/waku_core/topics/pubsub_topic,
  logos_delivery/waku/waku_mix

export results

proc parseFlagValue*(T: type crypto.PrivateKey, s: string): Result[T, string] =
  let bytes =
    try:
      ncrutils.fromHex(s)
    except CatchableError:
      return err("invalid private key: not hex")
  let key = secp.SkPrivateKey.init(bytes).valueOr:
    return err("invalid private key: " & $error)
  return ok(crypto.PrivateKey(scheme: Secp256k1, skkey: key))

proc parseFlagValue*(T: type MixNodePubInfo, s: string): Result[T, string] =
  return parseMixNode(s)

proc parseFlagValue*(T: type ProtectedShard, s: string): Result[T, string] =
  let elements = s.split(":")
  if elements.len != 2:
    return err("invalid protected shard, expected shard:publickey: " & s)
  let publicKey = secp256k1.SkPublicKey.fromHex(elements[1]).valueOr:
    return err("invalid protected shard public key: " & elements[1])
  try:
    return ok(ProtectedShard(shard: uint16(parseUInt(elements[0])), key: publicKey))
  except ValueError:
    discard
  # TODO: Remove when removing protected-topic configuration
  let shard = RelayShard.parse(elements[0]).valueOr:
    return err(
      "invalid protected shard, the shard is a number or /waku/2/rs/<cluster-id>/<shard-id>: " &
        elements[0]
    )
  return ok(ProtectedShard(shard: shard.shardId, key: publicKey))

proc parseFlagValue*[T](_: typedesc[T], s: string): Result[T, string] =
  mixin parseCmdArg
  ## A value of a type that confutils parses. A string is kept as given.
  when T is string:
    return ok(s)
  else:
    when T is Port:
      # Port 0 auto-assigns a port; confutils accepts 1..65535 only.
      if s.strip() == "0":
        return ok(Port(0))
    try:
      return ok(parseCmdArg(T, s.strip()))
    except CatchableError as e:
      return err(e.msg)

proc checkEthRpcUrl*(s: string): Result[string, string] =
  ## An HTTP(S) RPC URL; a websocket one is refused.
  let httpPattern =
    re2"^(https?):\/\/(([^\s:@]*(?:%[0-9A-Fa-f]{2})*):([^\s:@]*(?:%[0-9A-Fa-f]{2})*)@)?((?:[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?\.)*[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?|(?:(?:25[0-5]|2[0-4][0-9]|[01]?[0-9][0-9]?)\.){3}(?:25[0-5]|2[0-4][0-9]|[01]?[0-9][0-9]?)|\[[0-9a-fA-F:]+\])(?::([0-9]{1,5}))?(\/[^\s?#]*)?(\?[^\s#]*)?(#[^\s]*)?$"
  let wsPattern =
    re2"^(wss?):\/\/([\w-]+(\.[\w-]+)+)(:[0-9]{1,5})?(\/[\w.,@?^=%&:\/~+#-]*)?$"
  if regex.match(s, wsPattern):
    return err("Websocket RPC URL is not supported, Please use an HTTP URL: " & s)
  if not regex.match(s, httpPattern):
    return err("Invalid HTTP RPC URL: " & s)
  return ok(s)

type EthRpcUrl* = distinct string ## An HTTP(S) Ethereum RPC endpoint.

proc parseCmdArg*(T: type EthRpcUrl, s: string): T {.raises: [ValueError].} =
  let url = checkEthRpcUrl(s).valueOr:
    raise newException(ValueError, error)
  return EthRpcUrl(url)

proc parseFlagValue*(T: type EthRpcUrl, s: string): Result[T, string] =
  return ok(EthRpcUrl(?checkEthRpcUrl(s)))

{.pop.}
