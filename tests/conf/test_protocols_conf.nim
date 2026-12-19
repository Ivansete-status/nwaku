{.used.}

## The named protocol sets of `ProtocolsConf`.

import results, testutils/unittests
import
  tools/confutils/cli_args,
  logos_delivery/api/conf/modes,
  logos_delivery/conf/kernel_conf,
  logos_delivery/conf/adaptors/node_conf_adaptor

func services(p: ProtocolsConf): (bool, bool, bool, bool, bool) =
  return
    (p.relay, p.lightpush.enabled, p.filter.enabled, p.store.enabled, p.mix.enabled)

suite "ProtocolsConf - named sets":
  test "an edge node serves nothing":
    check ProtocolsConf.edge().services() == (false, false, false, false, false)

  test "a core node serves relay, lightpush and filter":
    let core = ProtocolsConf.core()
    check:
      core.services() == (true, true, true, false, false)
      core.lightpushService()

  test "a store node is a core node that serves store":
    check ProtocolsConf.storeNode().services() == (true, true, true, true, false)

  test "all runs every service, mix too":
    check ProtocolsConf.all().services() == (true, true, true, true, true)

  test "a mode gives the set the CLI mapping gives for it":
    for mode in LogosDeliveryMode:
      var cli = defaultKernelConf(ModeProtocolFlags()).expect("the default flags")
      cli.applyMode(mode)
      let mapped = KernelConf.init(cli).expect("the mapped config").protocolsConf
      check ProtocolsConf.init(mode).services() == mapped.services()
