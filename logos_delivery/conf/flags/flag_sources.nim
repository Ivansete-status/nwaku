## Reads the given flags from the command line, the env vars, a TOML config
## file and the library JSON. Each source keys its values by the flag's name.
## A source of a higher priority replaces a flag's values of a lower one.

{.push raises: [].}

import std/[json, os, strutils, tables], results, toml_serialization
import ./kernel_flags

export kernel_flags

proc add(given: var FlagValues, flag: ConfFlag, value: string) =
  given.mgetOrPut(flag.name, @[]).add(value)

proc fromArgs*(
    flags: openArray[ConfFlag], args: openArray[string]
): Result[FlagValues, string] =
  ## `--name=value`, `--name:value`, `--name value`, and `--name` alone for a
  ## bool flag. A repeated flag gives each of its values.
  var given: FlagValues
  var i = 0
  while i < args.len:
    let arg = args[i]
    inc i
    if not arg.startsWith("-"):
      return err("unexpected argument: " & arg)
    let body = arg.strip(trailing = false, chars = {'-'})
    let sep = body.find({'=', ':'})
    let key =
      if sep < 0:
        body
      else:
        body[0 ..< sep]
    let flag = flags.findFlag(key).valueOr:
      return err("unknown flag: --" & key)
    if sep >= 0:
      given.add(flag, body[sep + 1 .. ^1])
    elif flag.isBool:
      given.add(flag, "true")
    elif i < args.len:
      given.add(flag, args[i])
      inc i
    else:
      return err("missing value of: --" & key)
  return ok(given)

proc jsonScalarText(node: JsonNode): Result[string, string] =
  case node.kind
  of JString:
    return ok(node.getStr())
  of JInt:
    return ok($node.getInt())
  of JFloat:
    return ok($node.getFloat())
  of JBool:
    return ok($node.getBool())
  else:
    return err("expected a scalar JSON value, got: " & $node.kind)

proc envVarName*(prefix, flagName: string): string =
  ## `--tcp-port` with prefix `logos_delivery_node` reads
  ## `LOGOS_DELIVERY_NODE_TCP_PORT`.
  return (prefix & "_" & flagName).toUpperAscii().replace('-', '_')

proc fromEnv*(flags: openArray[ConfFlag], prefix: string): Result[FlagValues, string] =
  ## A list flag takes its values as a JSON array, e.g. `["a", "b"]`.
  var given: FlagValues
  for flag in flags:
    let name = envVarName(prefix, flag.name)
    let value = getEnv(name).strip()
    if value.len == 0:
      continue
    if not value.startsWith("["):
      given.add(flag, value)
      continue
    let items =
      try:
        parseJson(value)
      except CatchableError as e:
        return err("invalid JSON array in env var: " & name & ": " & e.msg)
    given[flag.name] = @[]
    for item in items:
      given.add(flag, ?jsonScalarText(item))
  return ok(given)

proc scalarText(value: TomlValueRef): Result[string, string] =
  case value.kind
  of TomlKind.String:
    return ok(value.stringVal)
  of TomlKind.Int:
    return ok($value.intVal)
  of TomlKind.Float:
    return ok($value.floatVal)
  of TomlKind.Bool:
    return ok($value.boolVal)
  else:
    return err("expected a scalar value, got: " & $value.kind)

proc fromToml*(flags: openArray[ConfFlag], path: string): Result[FlagValues, string] =
  let doc =
    try:
      Toml.loadFile(path, TomlValueRef)
    except CatchableError as e:
      return err("could not read the config file: " & path & ": " & e.msg)
  if doc.kind != TomlKind.Table:
    return err("config file is not a TOML table: " & path)
  var given: FlagValues
  for key, value in doc.tableVal:
    let flag = flags.findFlag(key).valueOr:
      return err("unknown key in config file: " & key)
    if value.kind == TomlKind.Array:
      given[flag.name] = @[]
      for item in value.arrayVal:
        given.add(flag, ?scalarText(item))
    else:
      given.add(flag, ?scalarText(value))
  return ok(given)

proc fromJson*(
    flags: openArray[ConfFlag], node: JsonNode, label = "configuration"
): Result[FlagValues, string] =
  ## A key is a flag's name or alias, in any case. `null` leaves it unset.
  if node.kind != JObject:
    return err(label & " must be a JSON object, got: " & $node.kind)
  var given: FlagValues
  var unknown: seq[string]
  for key, value in node:
    let flag = flags.findFlag(key).valueOr:
      unknown.add(key)
      continue
    if flag.name in given:
      return err("config option set twice: " & key)
    case value.kind
    of JNull:
      continue
    of JArray:
      given[flag.name] = @[]
      for item in value:
        given.add(flag, ?jsonScalarText(item))
    else:
      given.add(flag, ?jsonScalarText(value))
  if unknown.len > 0:
    return err("Unrecognized " & label & " option(s) found: " & unknown.join(", "))
  return ok(given)

proc fromArgs*(T: type KernelFlags, args: openArray[string]): Result[T, string] =
  ## The kernel flags of a command line.
  return ok(KernelFlags(values: ?kernelFlags().fromArgs(args)))

proc override*(low: var FlagValues, high: FlagValues) =
  ## The flags of `high` replace those of `low`.
  for name, values in high:
    low[name] = values

{.pop.}
