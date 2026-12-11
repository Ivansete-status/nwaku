## Resolves the kernel flags of a front-end into the `WakuConf` that the node
## runs, and warns about a given flag that configures a feature that is off.

{.push raises: [].}

import results, chronicles
import logos_delivery/waku/factory/waku_conf, ../flags/kernel_flags, ./waku_conf_adaptor

export kernel_flags

logScope:
  topics = "conf flags"

func ignoredFlagWarnings*(flags: KernelFlags, conf: WakuConf): seq[string] =
  ## Given flags whose feature is off in `conf`, the effective config.
  let
    store = conf.storeServiceConf.isSome()
    storeSync = store and conf.storeServiceConf.get().storeSyncConf.isSome()
    filter = conf.filterServiceConf.isSome()
    rest = conf.restServerConf.isSome()
    metrics = conf.metricsServerConf.isSome()
    discv5 = conf.discv5Conf.isSome()
    webSocket = conf.webSocketConf.isSome()
    webSocketSecure = webSocket and conf.webSocketConf.get().secureConf.isSome()
    quic = conf.quicConf.isSome()
    mix = conf.mixConf.isSome()
    kad = conf.kademliaDiscoveryConf.isSome() or conf.externalDiscoveryConf.isSome()
    kadParent = "enable-kad-discovery or --plugin-kad-discovery"
    rln = conf.rlnEvmConf.isSome()

  let dependentFlags = [
    ("store-message-retention-policy", "store", store),
    ("store-message-db-url", "store", store),
    ("store-message-db-vacuum", "store", store),
    ("store-message-db-migration", "store", store),
    ("store-max-num-db-connections", "store", store),
    ("store-resume", "store", store),
    ("store-sync", "store", store),
    ("store-sync-interval", "store-sync", storeSync),
    ("store-sync-range", "store-sync", storeSync),
    ("store-sync-relay-jitter", "store-sync", storeSync),
    ("filter-subscription-timeout", "filter", filter),
    ("filter-max-peers-to-serve", "filter", filter),
    ("filter-max-criteria", "filter", filter),
    ("rest-address", "rest", rest),
    ("rest-port", "rest", rest),
    ("rest-relay-cache-capacity", "rest", rest),
    ("rest-messaging-cache-capacity", "rest", rest),
    ("rest-admin", "rest", rest),
    ("rest-allow-origin", "rest", rest),
    ("metrics-server-address", "metrics-server", metrics),
    ("metrics-server-port", "metrics-server", metrics),
    ("discv5-udp-port", "discv5-discovery", discv5),
    ("discv5-bootstrap-node", "discv5-discovery", discv5),
    ("discv5-enr-auto-update", "discv5-discovery", discv5),
    ("discv5-table-ip-limit", "discv5-discovery", discv5),
    ("discv5-bucket-ip-limit", "discv5-discovery", discv5),
    ("discv5-bits-per-hop", "discv5-discovery", discv5),
    ("websocket-port", "websocket-support", webSocket),
    ("websocket-secure-support", "websocket-support", webSocket),
    ("websocket-secure-key-path", "websocket-secure-support", webSocketSecure),
    ("websocket-secure-cert-path", "websocket-secure-support", webSocketSecure),
    ("quic-port", "quic-support", quic),
    ("mixkey", "mix", mix),
    ("mixnode", "mix", mix),
    ("mix-allow-all-addresses", "mix", mix),
    ("mix-key-rotation", "mix", mix),
    ("kad-bootstrap-node", kadParent, kad),
    ("kad-random-lookup-interval", kadParent, kad),
    ("kad-service-lookup-interval", kadParent, kad),
    ("rln-relay-cred-path", "rln-relay", rln),
    ("rln-relay-cred-password", "rln-relay", rln),
    ("rln-relay-eth-client-address", "rln-relay", rln),
    ("rln-relay-eth-contract-address", "rln-relay", rln),
    ("rln-relay-chain-id", "rln-relay", rln),
    ("rln-relay-user-message-limit", "rln-relay", rln),
    ("rln-relay-epoch-sec", "rln-relay", rln),
    ("rln-relay-membership-index", "rln-relay", rln),
  ]

  var warnings: seq[string]
  for (flag, parent, parentEnabled) in dependentFlags:
    if flags.isSet(flag) and not parentEnabled:
      warnings.add("--" & flag & " is ignored: --" & parent & " is not enabled")
  return warnings

proc toWakuConf*(flags: KernelFlags): Result[WakuConf, string] =
  let conf = ?(?flags.toKernelConf()).toWakuConf()
  for msg in ignoredFlagWarnings(flags, conf):
    warn "configuration flag ignored", detail = msg
  return ok(conf)

{.pop.}
