## Node configuration for tests. The shipped defaults suit a deployed node, not
## a test process: nodes in one process share the working directory, so storage
## stays in memory, and no test node should look for a real NAT gateway, so NAT
## discovery is off. Override the returned configuration for anything else.

import std/net, results
import
  logos_delivery/api/conf/messaging_conf,
  logos_delivery/waku/persistency/persistency,
  tools/confutils/cli_args,
  logos_delivery/conf/adaptors/kernel_flags_adaptor

export cli_args, kernel_flags_adaptor

const TestClusterId* = 3'u16

proc defaultTestWakuNodeConf*(
    mode = LogosDeliveryMode.Core, numShards: uint16 = 1, rest = false
): KernelFlags =
  var conf = MessagingClientConf().toKernelFlags(mode)
  # Core mode can turn mix on (`CoreModeMix`). A test node mounts mix only when
  # its test asks for it, with `mix` or an anonymity level.
  conf.unset("mix")
  conf.set("listen-address", parseIpAddress("0.0.0.0"))
  conf.set("tcp-port", Port(0))
  conf.set("discv5-udp-port", Port(0))
  conf.set("cluster-id", TestClusterId)
  conf.set("num-shards-in-network", numShards)
  conf.set("nat", "none")
  conf.set("local-storage-path", InMemoryStoragePath)
  conf.set("rest", rest)
  conf.set("rest-address", parseIpAddress("127.0.0.1"))
  conf.set("rest-port", 0'u16) # bind to an ephemeral port
  return conf

proc testNodeConf*(
    kernel: KernelFlags, entryLayer = EntryLayer.channels, mode = LogosDeliveryMode.Core
): LogosDeliveryNodeConf =
  ## The command-line config of a test node around `kernel`. A kernel-only node
  ## has no mode.
  return LogosDeliveryNodeConf(
    entryLayer: entryLayer,
    mode:
      if entryLayer == EntryLayer.kernel:
        Opt.none(LogosDeliveryMode)
      else:
        Opt.some(mode),
    kernel: kernel,
  )

proc defaultTestNodeConf*(
    mode = LogosDeliveryMode.Core,
    numShards: uint16 = 1,
    entryLayer = EntryLayer.channels,
    rest = false,
): LogosDeliveryNodeConf =
  ## The command-line config of a test node.
  return testNodeConf(defaultTestWakuNodeConf(mode, numShards, rest), entryLayer, mode)

proc flagOf*[T](flags: KernelFlags, key: string, _: typedesc[T]): Opt[T] =
  ## The given value of the flag `key`, parsed.
  let value = flags.value(key).valueOr:
    return Opt.none(T)
  let parsed = parseFlagValue(T, value).valueOr:
    raiseAssert "invalid --" & key & ": " & error
  return Opt.some(parsed)
