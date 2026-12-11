## The node's flags: one table of the CLI flags, which are also the keys of
## the library JSON, the env vars and the TOML config file. Each flag sets a
## `KernelConf` field. A config is the base (the network preset, the mode and
## the defaults of the types) with the given flags applied on top: a flag that
## is not given leaves the base as it is.

{.push raises: [].}

import
  std/[net, strutils, tables],
  results,
  chronicles,
  stint,
  nimcrypto/utils as ncrutils,
  libp2p/crypto/crypto,
  libp2p/crypto/curve25519,
  secp256k1
import
  logos_delivery/waku/factory/[networks_config, preset_registry],
  logos_delivery/waku/common/utils/parse_size_units,
  logos_delivery/waku/waku_core/message/default_values,
  logos_delivery/waku/waku_core/topics/pubsub_topic,
  logos_delivery/waku/waku_mix/protocol,
  logos_delivery/api/conf/modes,
  ../kernel_conf,
  ../adaptors/preset_adaptor,
  ./flag_values

export results, flag_values

logScope:
  topics = "conf flags"

type
  FlagSetter* = proc(it: var KernelConf, values: seq[string]): Result[void, string] {.
    nimcall, gcsafe, raises: []
  .}

  ConfFlag* = object
    name*: string ## The CLI flag, also the key of the JSON, env and TOML config.
    alias*: string ## The field name that the library JSON also accepts.
    help*: string
    obsolete*: string ## Set: the flag is deprecated, for this reason.
    isBool*: bool ## A bool flag: `--name` alone means true.
    isList*: bool ## Takes any number of values; none gives an empty list.
    typeName*: string ## The type of the value, for the help.
    defaultText*: string ## The default, for the help.
    hidden*: bool ## Left out of the help.
    setter*: FlagSetter

  FlagValues* = OrderedTable[string, seq[string]]
    ## The given values of each given flag, by flag name.

proc setValue[T](field: var T, values: seq[string]): Result[void, string] =
  when T is Opt:
    field = Opt.some(?parseFlagValue(typeof(field.get()), values[^1]))
  elif T is seq:
    var parsed: T
    for v in values:
      parsed.add(?parseFlagValue(typeof(field[0]), v))
    field = parsed
  else:
    field = ?parseFlagValue(T, values[^1])
  return ok()

proc prependValues[T](field: var seq[T], values: seq[string]): Result[void, string] =
  ## The given entries come first, then the network's.
  var parsed: seq[T]
  for v in values:
    parsed.add(?parseFlagValue(T, v))
  field = parsed & field
  return ok()

template isListField(fieldExpr: untyped): bool =
  (
    proc(): bool =
      var it {.inject, used.}: KernelConf
      return typeof(fieldExpr) is seq
  )()

template isBoolField(fieldExpr: untyped): bool =
  (
    proc(): bool =
      var it {.inject, used.}: KernelConf
      return typeof(fieldExpr) is bool or typeof(fieldExpr) is Opt[bool]
  )()

template field(
    flagName, fieldAlias: string,
    fieldExpr: untyped,
    typeText, defaultValueText: string,
    isHidden: bool,
    helpText, obsoleteText: string,
): ConfFlag =
  ConfFlag(
    name: flagName,
    alias: fieldAlias,
    help: helpText,
    obsolete: obsoleteText,
    isBool: isBoolField(fieldExpr),
    isList: isListField(fieldExpr),
    typeName: typeText,
    defaultText: defaultValueText,
    hidden: isHidden,
    setter: proc(
        it {.inject.}: var KernelConf, values: seq[string]
    ): Result[void, string] {.nimcall, gcsafe, raises: [].} =
      setValue(fieldExpr, values),
  )

template prepend(
    flagName, fieldAlias: string,
    fieldExpr: untyped,
    typeText, defaultValueText: string,
    isHidden: bool,
    helpText, obsoleteText: string,
): ConfFlag =
  ConfFlag(
    name: flagName,
    alias: fieldAlias,
    help: helpText,
    obsolete: obsoleteText,
    isBool: false,
    isList: true,
    typeName: typeText,
    defaultText: defaultValueText,
    hidden: isHidden,
    setter: proc(
        it {.inject.}: var KernelConf, values: seq[string]
    ): Result[void, string] {.nimcall, gcsafe, raises: [].} =
      prependValues(fieldExpr, values),
  )

func custom(
    flagName, fieldAlias: string,
    isBool: bool,
    setter: FlagSetter,
    typeText, defaultValueText: string,
    isHidden: bool,
    helpText, obsoleteText: string,
    isList = false,
): ConfFlag =
  ConfFlag(
    name: flagName,
    alias: fieldAlias,
    help: helpText,
    obsolete: obsoleteText,
    isBool: isBool,
    isList: isList,
    typeName: typeText,
    defaultText: defaultValueText,
    hidden: isHidden,
    setter: setter,
  )

const
  DefaultRlnRelayUserMessageLimit = 1'u64
  DefaultRlnRelayEpochSizeSec = 1'u64
  DefaultRlnRelayEnabled = false
  DefaultMix = false
  DefaultKadEnabled = false
  DefaultPluginKadEnabled = false ## Named in the help text.

# Flags that set more than a field, or a field of another type.

proc setConfigFile(it: var KernelConf, values: seq[string]): Result[void, string] =
  discard values
  ok()

proc setEthClientUrls(it: var KernelConf, values: seq[string]): Result[void, string] =
  var urls: seq[string]
  for v in values:
    urls.add(?checkEthRpcUrl(v))
  it.nodeConf.rln.ethClientUrls = urls
  ok()

proc setRlnRelayChainId(it: var KernelConf, values: seq[string]): Result[void, string] =
  let chainId = ?parseFlagValue(uint, values[^1])
  if chainId != 0:
    it.networkConf.rln.chainId = chainId.u256
  ok()

proc setRlnRelayEthPrivateKey(
    it: var KernelConf, values: seq[string]
): Result[void, string] =
  discard values
  ok()

proc setRlnEpochSizeSec(it: var KernelConf, values: seq[string]): Result[void, string] =
  it.networkConf.rln.epochSizeSec = ?parseFlagValue(uint64, values[^1])
  ok()

proc setMaxMessageSize(it: var KernelConf, values: seq[string]): Result[void, string] =
  it.networkConf.maxMessageSizeBytes = parseMsgSize(values[^1]).valueOr:
    return err("invalid max message size: " & error)
  ok()

proc setPreset(it: var KernelConf, values: seq[string]): Result[void, string] =
  discard values
  ok()

proc setClusterId(it: var KernelConf, values: seq[string]): Result[void, string] =
  it.networkConf.clusterId = ?parseFlagValue(uint16, values[^1])
  ok()

proc setNat(it: var KernelConf, values: seq[string]): Result[void, string] =
  let nat = parseNatStrategy(values[^1]).valueOr:
    return err("Invalid NAT strategy: " & error)
  it.nodeConf.transport.nat = nat.kind
  it.nodeConf.transport.natExtIp =
    if nat.kind == NatExtIp:
      Opt.some(nat.extIp)
    else:
      Opt.none(IpAddress)
  ok()

proc setNatDiscoveryTimeoutMs(
    it: var KernelConf, values: seq[string]
): Result[void, string] =
  let ms = ?parseFlagValue(uint32, values[^1])
  # Zero means unset.
  it.nodeConf.transport.natDiscoveryTimeoutMs =
    if ms != 0: ms else: DefaultNatDiscoveryTimeoutMs
  ok()

proc setMaxPureLibp2pPeers(
    it: var KernelConf, values: seq[string]
): Result[void, string] =
  discard ?parseFlagValue(int, values[^1])
  ok()

proc setIsRelayClient(it: var KernelConf, values: seq[string]): Result[void, string] =
  if ?parseFlagValue(bool, values[^1]):
    it.nodeConf.transport.circuitRelayClient = true
  ok()

proc setRlnRelayDynamic(it: var KernelConf, values: seq[string]): Result[void, string] =
  it.networkConf.rln.dynamic = ?parseFlagValue(bool, values[^1])
  ok()

proc setRlnDisableValidation(
    it: var KernelConf, values: seq[string]
): Result[void, string] =
  it.networkConf.rln.validation = not ?parseFlagValue(bool, values[^1])
  ok()

proc setNumShardsInNetwork(
    it: var KernelConf, values: seq[string]
): Result[void, string] =
  let numShards = ?parseFlagValue(uint16, values[^1])
  if numShards != 0:
    it.networkConf.sharding = ShardingConf.autoSharding(numShards = numShards)
  ok()

proc setAutoshardingShards(
    it: var KernelConf, values: seq[string]
): Result[void, string] =
  if values.len == 0:
    return ok() # an empty list leaves the network's shards
  var shards: seq[uint16]
  for v in values:
    shards.add(?parseFlagValue(uint16, v))
  if ShardIds.init(shards).hasDuplicates():
    return err("autosharding-shards must not repeat a shard: " & $shards)
  it.networkConf.sharding = ShardingConf.autoSharding(shards)
  ok()

proc setDnsDiscovery(it: var KernelConf, values: seq[string]): Result[void, string] =
  discard values
  ok()

proc kernelFlags*(): seq[ConfFlag] =
  ## Every flag of the kernel, in the order they apply.
  @[
    custom(
      "config-file", "configFile", false, setConfigFile, "Opt[InputFile]", "", false,
      "Loads configuration from a TOML file (cmd-line parameters take precedence)", "",
    ),
    field(
      "log-level", "logLevel", it.nodeConf.log.level, "logging.LogLevel",
      "logging.LogLevel.INFO", false,
      "Sets the log level for process. Supported levels: TRACE, DEBUG, INFO, NOTICE, WARN, ERROR or FATAL",
      "",
    ),
    field(
      "log-format", "logFormat", it.nodeConf.log.format, "logging.LogFormat",
      "logging.LogFormat.TEXT", false,
      "Specifies what kind of logs should be written to stdout. Supported formats: TEXT, JSON",
      "",
    ),
    field(
      "log-output", "logOutput", it.nodeConf.log.output, "string", "\"\"", false,
      "Where logs are written: stdout, stderr or a file path (appended). Defaults to stdout",
      "",
    ),
    field(
      "rln-relay-cred-path", "rlnRelayCredPath", it.nodeConf.rln.credPath, "string",
      "\"\"", false,
      "The path for persisting rln-relay credential (requires --rln-relay)", "",
    ),
    custom(
      "rln-relay-eth-client-address",
      "ethClientUrls",
      false,
      setEthClientUrls,
      "seq[EthRpcUrl]",
      "@[EthRpcUrl(\"http://localhost:8540/\")]",
      false,
      "HTTP address of an Ethereum testnet client e.g., http://localhost:8540/. Argument may be repeated. (requires --rln-relay)",
      "",
      isList = true,
    ),
    field(
      "rln-relay-eth-contract-address", "rlnRelayEthContractAddress",
      it.networkConf.rln.ethContractAddress, "string", "\"\"", false,
      "Address of membership contract on an Ethereum testnet. (requires --rln-relay)",
      "",
    ),
    custom(
      "rln-relay-chain-id", "rlnRelayChainId", false, setRlnRelayChainId, "uint", "0",
      false,
      "Chain ID of the provided contract (optional, will fetch from RPC provider if not used) (requires --rln-relay)",
      "",
    ),
    field(
      "rln-relay-cred-password", "rlnRelayCredPassword", it.nodeConf.rln.credPassword,
      "string", "\"\"", false,
      "Password for encrypting RLN credentials (requires --rln-relay)", "",
    ),
    custom(
      "rln-relay-eth-private-key", "rlnRelayEthPrivateKey", false,
      setRlnRelayEthPrivateKey, "string", "\"\"", false,
      "Deprecated and ignored. Only the rlnkeystore tool uses it.",
      "ignored, set it on the rlnkeystore tool instead; removed in v0.42.0",
    ),
    field(
      "rln-relay-user-message-limit",
      "rlnRelayUserMessageLimit",
      it.nodeConf.rln.userMessageLimit,
      "Opt[uint64]",
      "Opt.none(uint64)",
      false,
      "Set a user message limit for the rln membership registration. Must be a positive integer. Default is " &
        $DefaultRlnRelayUserMessageLimit & ". (requires --rln-relay)",
      "",
    ),
    custom(
      "rln-relay-epoch-sec",
      "rlnEpochSizeSec",
      false,
      setRlnEpochSizeSec,
      "Opt[uint64]",
      "Opt.none(uint64)",
      false,
      "Epoch size in seconds used to rate limit RLN memberships. Default is " &
        $DefaultRlnRelayEpochSizeSec & " second. (requires --rln-relay)",
      "",
    ),
    custom(
      "max-msg-size",
      "maxMessageSize",
      false,
      setMaxMessageSize,
      "string",
      "\"\"",
      false,
      "Maximum message size. Accepted units: KiB, KB, and B. e.g. 1024KiB; 1500 B; etc. Default: " &
        DefaultMaxWakuMessageSizeStr & ", or the one of the preset.",
      "",
    ),
    field(
      "protected-shard", "protectedShards", it.networkConf.protectedShards,
      "seq[ProtectedShard]", "newSeq[ProtectedShard](0)", false,
      "Shards and its public keys to be used for message validation, shard:pubkey. Argument may be repeated.",
      "",
    ),
    custom(
      "preset", "preset", false, setPreset, "string", "\"\"", false,
      "Network preset to use. 'twn' is The RLN-protected Waku Network (cluster 1). 'logos.dev' is the Logos Dev Network (cluster 3). 'logos.test' is the Logos Test Network (cluster 2). 'status.prod' and 'status.staging' are the Status networks (cluster 16, RLN off, auto-sharding on shard 32, also receiving on 64). Overrides other values.",
      "",
    ),
    custom(
      "cluster-id",
      "clusterId",
      false,
      setClusterId,
      "Opt[uint16]",
      "Opt.none(uint16)",
      false,
      static(
        "Cluster id that the node is running in. Node in a different cluster id is disconnected. Default is " &
          $DefaultClusterId & "."
      ),
      "",
    ),
    field(
      "agent-string", "agentString", it.nodeConf.agentString, "string",
      "DefaultAgentString", false,
      "Node agent string which is used as identifier in network",
      "unused; removed in v0.42.0",
    ),
    field(
      "nodekey", "nodekey", it.nodeConf.nodeKey, "Opt[PrivateKey]", "", false,
      "P2P node private key as 64 char hex string.", "",
    ),
    field(
      "listen-address", "listenAddress", it.nodeConf.transport.address, "IpAddress",
      "defaultListenAddress()", false,
      "Listening address for LibP2P (and Discovery v5, if enabled) traffic.", "",
    ),
    field(
      "tcp-port", "tcpPort", it.nodeConf.transport.tcpPort, "Port",
      "60000, name: \"tcp-port\"", false, "TCP listening port.", "",
    ),
    field(
      "ports-shift", "portsShift", it.nodeConf.transport.portsShift, "uint16", "0",
      false, "Deprecated. Add a shift to all port numbers.",
      "set each port to 0 to auto-assign; removed in v0.42.0",
    ),
    custom(
      "nat",
      "nat",
      false,
      setNat,
      "string",
      "DefaultCLINat",
      false,
      "Specify method to use for determining public address. " &
        "Must be one of: any, none, upnp, pmp, extip:<IP>.",
      "",
    ),
    custom(
      "nat-discovery-timeout-ms", "natDiscoveryTimeoutMs", false,
      setNatDiscoveryTimeoutMs, "uint32", "defaultNatDiscoveryTimeoutMs()", false,
      "Time limit in milliseconds for NAT gateway discovery.",
      "unused; removed in v0.42.0",
    ),
    field(
      "ext-multiaddr", "extMultiAddrs", it.nodeConf.transport.extMultiAddrs,
      "seq[string]", "", false,
      "External multiaddresses to advertise to the network. Argument may be repeated.",
      "",
    ),
    field(
      "ext-multiaddr-only", "extMultiAddrsOnly",
      it.nodeConf.transport.extMultiAddrsOnly, "bool", "false", false,
      "Deprecated. Only announce external multiaddresses setup with --ext-multiaddr",
      "unused; removed in v0.42.0",
    ),
    field(
      "max-connections", "maxConnections", it.nodeConf.peerManager.maxConnections,
      "int", "150", false,
      "Maximum allowed number of libp2p connections. (Default: 150) that's recommended value for better connectivity",
      "",
    ),
    field(
      "relay-service-ratio", "relayServiceRatio",
      it.nodeConf.peerManager.relayServiceRatio, "string", "\"50:50\"", false,
      "This percentage ratio represents the relay peers to service peers. For example, 60:40, tells that 60% of the max-connections will be used for relay protocol and the other 40% of max-connections will be reserved for other service protocols (e.g., filter, lightpush, store, metadata, etc.)",
      "",
    ),
    field(
      "ip-colocation-limit", "colocationLimit", it.nodeConf.peerManager.colocationLimit,
      "int", "defaultColocationLimit()", false,
      "Max num allowed peers from the same IP. Set it to 0 to remove the limitation.",
      "",
    ),
    custom(
      "max-pure-libp2p-peers", "maxPureLibp2pPeers", false, setMaxPureLibp2pPeers,
      "Opt[int]", "Opt.none(int)", false, "Deprecated and ignored.",
      "unused, peers without waku metadata are kept; removed in v0.42.0",
    ),
    field(
      "peer-store-capacity", "peerStoreCapacity",
      it.nodeConf.peerManager.peerStoreCapacity, "Opt[int]", "", false,
      "Deprecated. Maximum stored peers in the peerstore.", "unused; removed in v0.42.0",
    ),
    field(
      "peer-persistence", "peerPersistence", it.nodeConf.peerManager.peerPersistence,
      "bool", "false, name: \"peer-persistence\"", false, "Enable peer persistence.", "",
    ),
    field(
      "dns-addrs-name-server", "dnsAddrsNameServers",
      it.nodeConf.transport.dnsNameServers, "seq[IpAddress]", "@[]", false,
      "DNS name server IPs to query for DNS multiaddrs resolution. Argument may be repeated. Defaults to the host's resolver.",
      "",
    ),
    field(
      "dns4-domain-name", "dns4DomainName", it.nodeConf.transport.dns4DomainName,
      "string", "\"\"", false,
      "The domain name resolving to the node's public IPv4 address", "",
    ),
    field(
      "circuit-relay-client", "circuitRelayClient",
      it.nodeConf.transport.circuitRelayClient, "bool", "false", false,
      """Set the node as a circuit-relay client.
  Set it to true for nodes that run behind a NAT or firewall and
  hence would have reachability issues.""",
      "",
    ),
    custom(
      "relay-client", "isRelayClient", true, setIsRelayClient, "bool", "false", false,
      "Deprecated. Use --circuit-relay-client instead.",
      "use --circuit-relay-client; removed in v0.42.0",
    ),
    field(
      "relay", "relay", it.protocolsConf.relay, "Opt[bool]", "Opt.none(bool)", false,
      "Enable relay protocol: true|false. Default is true.", "",
    ),
    field(
      "relay-peer-exchange", "relayPeerExchange",
      it.nodeConf.discovery.relayPeerExchange, "bool", "false", false,
      "Enable gossipsub peer exchange in relay protocol: true|false",
      "unused; removed in v0.42.0",
    ),
    field(
      "relay-shard-manager", "relayShardedPeerManagement",
      it.nodeConf.peerManager.relayShardedPeerManagement, "bool", "false", false,
      "Enable experimental shard aware peer manager for relay protocol: true|false", "",
    ),
    field(
      "rln-relay",
      "rlnRelay",
      it.networkConf.rln.enabled,
      "Opt[bool]",
      "Opt.none(bool)",
      false,
      "Enable spam protection through rln-relay: true|false. Default is " &
        $DefaultRlnRelayEnabled & ".",
      "",
    ),
    field(
      "rln-relay-membership-index", "rlnRelayCredIndex", it.nodeConf.rln.credIndex,
      "Opt[uint]", "", false,
      "The index of the onchain commitment to use (requires --rln-relay)", "",
    ),
    custom(
      "rln-relay-dynamic", "rlnRelayDynamic", true, setRlnRelayDynamic, "Opt[bool]",
      "Opt.none(bool)", false,
      "Deprecated. On-chain dynamic group management is the only RLN mode.",
      "not needed, on-chain RLN is the only mode; removed in v0.42.0",
    ),
    custom(
      "rln-disable-validation", "rlnDisableValidation", true, setRlnDisableValidation,
      "Opt[bool]", "Opt.none(bool)", false,
      "Disable validation RLN proofs of received messages: true|false. Default is the network preset's (true on logos.dev), else false.",
      "",
    ),
    prepend(
      "entry-node",
      "entryNodes",
      it.networkConf.entryNodes,
      "seq[string]",
      "",
      false,
      "Entry node address (enrtree:, enr:, or multiaddr). " &
        "Automatically classified and distributed to DNS discovery, discv5 bootstrap, " &
        "and static nodes. Argument may be repeated.",
      "",
    ),
    field(
      "staticnode", "staticnodes", it.nodeConf.peerManager.staticNodes, "seq[string]",
      "", false, "Deprecated. Use --entry-node, which accepts multiaddrs too.",
      "use --entry-node; removed in v0.42.0",
    ),
    custom(
      "num-shards-in-network", "numShardsInNetwork", false, setNumShardsInNetwork,
      "uint16", "0", false,
      "Enables autosharding and set number of shards in the cluster, set to `0` to use static sharding",
      "",
    ),
    custom(
      "autosharding-shards",
      "autoshardingShards",
      false,
      setAutoshardingShards,
      "seq[uint16]",
      "",
      false,
      "Shard ids auto-sharding uses instead of [0..NUM_SHARDS_IN_NETWORK-1]: a content topic that hashes to index i lands on the i-th value, so the order matters and must match the rest of the network. Sets the number of shards when NUM_SHARDS_IN_NETWORK is not given. Argument may be repeated.",
      "",
      isList = true,
    ),
    field(
      "shard", "shards", it.nodeConf.subscriptions.shards, "seq[uint16]", "", false,
      "Shards index to subscribe to [0..NUM_SHARDS_IN_NETWORK-1]. Argument may be repeated. Subscribes to all shards by default in auto-sharding, no shard for static sharding",
      "",
    ),
    field(
      "extra-listen-shard", "extraListenShards", it.networkConf.extraListenShards,
      "seq[uint16]", "", false,
      "Deprecated, removed once Status's shard migration ends (https://github.com/status-im/status-go/issues/7498). Shard to also receive every subscribed content topic on, without publishing there. Argument may be repeated.",
      "",
    ),
    field(
      "content-topic", "contentTopics", it.nodeConf.subscriptions.contentTopics,
      "seq[string]", "", false,
      "Default content topic to subscribe to. Argument may be repeated.", "",
    ),
    field(
      "store", "store", it.protocolsConf.store.enabled, "Opt[bool]", "Opt.none(bool)",
      false, "Enable/disable waku store protocol. Default is false.", "",
    ),
    field(
      "storenode", "storenode", it.protocolsConf.store.storeNode, "string",
      "\"\", name: \"storenode\"", false, "Peer multiaddress to query for storage", "",
    ),
    field(
      "configured-store-nodes-only", "configuredStoreNodesOnly",
      it.protocolsConf.store.configuredStoreNodesOnly, "bool", "false", false,
      "Query only the preset's store nodes and --storenode, never discovered store peers.",
      "",
    ),
    field(
      "store-message-retention-policy", "storeMessageRetentionPolicy",
      it.nodeConf.archive.messageRetentionPolicy, "string",
      "\"time:\" & $2.days.seconds", false,
      "Message store retention policy. Multiple policies may be provided as a semicolon-separated string and are applied as a union. Time retention policy: 'time:<seconds>'. Size retention policy: 'size:<xMB/xGB>'. Set to 'none' to disable. Example: 'time:3600;size:1GB'. (requires --store)",
      "",
    ),
    field(
      "store-message-db-url", "storeMessageDbUrl", it.nodeConf.archive.messageDbUrl,
      "string", "\"sqlite://store.sqlite3\"", false,
      "The database connection URL for persistent storage. (requires --store)", "",
    ),
    field(
      "store-message-db-vacuum", "storeMessageDbVacuum",
      it.nodeConf.archive.messageDbVacuum, "bool", "false", false,
      "Enable database vacuuming at start. Only supported by SQLite database engine. (requires --store)",
      "",
    ),
    field(
      "store-message-db-migration", "storeMessageDbMigration",
      it.nodeConf.archive.messageDbMigration, "bool", "true", false,
      "Enable database migration at start. (requires --store)",
      "migrations always run; removed in v0.42.0",
    ),
    field(
      "store-max-num-db-connections", "storeMaxNumDbConnections",
      it.nodeConf.archive.maxNumDbConnections, "int", "50", false,
      "Maximum number of simultaneous Postgres connections. (requires --store)", "",
    ),
    field(
      "store-resume", "storeResume", it.protocolsConf.store.resume, "bool", "false",
      false, "Enable store resume functionality (requires --store)",
      "use --store-sync; removed in v0.42.0",
    ),
    field(
      "store-sync", "storeSync", it.protocolsConf.store.sync.enabled, "bool", "false",
      false, "Enable store sync protocol: true|false (requires --store)", "",
    ),
    field(
      "store-sync-interval", "storeSyncInterval",
      it.protocolsConf.store.sync.intervalSec, "uint32",
      "300, # 5 minutes\n    name: \"store-sync-interval\"", false,
      "Interval between store sync attempts. In seconds. (requires --store-sync)", "",
    ),
    field(
      "store-sync-range", "storeSyncRange", it.protocolsConf.store.sync.rangeSec,
      "uint32", "3600, # 1 hour\n    name: \"store-sync-range\"", false,
      "Amount of time to sync. In seconds. (requires --store-sync)", "",
    ),
    field(
      "store-sync-relay-jitter", "storeSyncRelayJitter",
      it.protocolsConf.store.sync.relayJitterSec, "uint32", "20", true,
      "Time offset to account for message propagation jitter. In seconds. (requires --store-sync)",
      "",
    ),
    field(
      "filter", "filter", it.protocolsConf.filter.enabled, "Opt[bool]",
      "Opt.none(bool)", false, "Enable filter protocol: true|false. Default is true.",
      "",
    ),
    field(
      "filternode", "filternode", it.protocolsConf.filter.filterNode, "string", "\"\"",
      false, "Peer multiaddr to request content filtering of messages.", "",
    ),
    field(
      "filter-subscription-timeout", "filterSubscriptionTimeout",
      it.protocolsConf.filter.subscriptionTimeoutSec, "uint16",
      "300, # 5 minutes\n    name: \"filter-subscription-timeout\"", false,
      "Timeout in seconds for a filter subscription that is not pinged or refreshed. (requires --filter)",
      "unused, the default is kept; removed in v0.42.0",
    ),
    field(
      "filter-max-peers-to-serve", "filterMaxPeersToServe",
      it.protocolsConf.filter.maxPeersToServe, "uint32", "1000", false,
      "Maximum number of filter peers to serve at a time. (requires --filter)",
      "unused, the default is kept; removed in v0.42.0",
    ),
    field(
      "filter-max-criteria", "filterMaxCriteria", it.protocolsConf.filter.maxCriteria,
      "uint32", "1000", false,
      "Maximum number of pubsub and content topic combinations per peer at a time. (requires --filter)",
      "unused, the default is kept; removed in v0.42.0",
    ),
    field(
      "lightpush", "lightpush", it.protocolsConf.lightpush.enabled, "Opt[bool]",
      "Opt.none(bool)", false,
      "Enable lightpush protocol: true|false. Default is true.", "",
    ),
    field(
      "lightpushnode", "lightpushnode", it.protocolsConf.lightpush.lightpushNode,
      "string", "\"\"", false,
      "Peer multiaddr to request lightpush of published messages.", "",
    ),
    field(
      "rest", "rest", it.nodeConf.rest.enabled, "bool", "false, name: \"rest\"", false,
      "Enable Waku REST HTTP server: true|false", "",
    ),
    field(
      "rest-address", "restAddress", it.nodeConf.rest.address, "IpAddress",
      "IpAddress(family: IpAddressFamily.IPv4, address_v4: [127'u8, 0, 0, 1])", false,
      "Listening address of the REST HTTP server. (requires --rest)", "",
    ),
    field(
      "rest-port", "restPort", it.nodeConf.rest.port, "uint16", "8645", false,
      "Listening port of the REST HTTP server. (requires --rest)", "",
    ),
    field(
      "rest-relay-cache-capacity", "restRelayCacheCapacity",
      it.nodeConf.rest.relayCacheCapacity, "uint32", "50", false,
      "Capacity of the Relay REST API message cache. (requires --rest)", "",
    ),
    field(
      "rest-messaging-cache-capacity", "restMessagingCacheCapacity",
      it.nodeConf.rest.messagingCacheCapacity, "uint32",
      "DefaultCliRestMessagingCacheCapacity", false,
      "Capacity of the messaging REST API received-messages cache. The newest messages are kept until polled. (requires --rest)",
      "",
    ),
    field(
      "rest-admin", "restAdmin", it.nodeConf.rest.admin, "bool", "false", false,
      "Enable access to REST HTTP Admin API: true|false (requires --rest)", "",
    ),
    field(
      "rest-allow-origin",
      "restAllowOrigin",
      it.nodeConf.rest.allowOrigin,
      "seq[string]",
      "newSeq[string]()",
      false,
      "Allow cross-origin requests from the specified origin. " &
        "Argument may be repeated. Wildcards: * or ? allowed. " &
        "Ex.: \"localhost:*\" or \"127.0.0.1:8080\" (requires --rest)",
      "",
    ),
    field(
      "metrics-server", "metricsServer", it.nodeConf.metrics.enabled, "bool", "false",
      false, "Enable the metrics server: true|false", "",
    ),
    field(
      "metrics-server-address", "metricsServerAddress", it.nodeConf.metrics.address,
      "IpAddress",
      "IpAddress(family: IpAddressFamily.IPv4, address_v4: [127'u8, 0, 0, 1])", false,
      "Listening address of the metrics server. (requires --metrics-server)", "",
    ),
    field(
      "metrics-server-port", "metricsServerPort", it.nodeConf.metrics.port, "uint16",
      "8008", false,
      "Listening HTTP port of the metrics server. (requires --metrics-server)", "",
    ),
    field(
      "metrics-logging", "metricsLogging", it.nodeConf.metrics.logging, "bool", "true",
      false, "Deprecated. Enable metrics logging: true|false",
      "the metrics server covers it; removed in v0.42.0",
    ),
    custom(
      "dns-discovery", "dnsDiscovery", true, setDnsDiscovery, "bool", "false", false,
      "Deprecated and ignored. Set --dns-discovery-url instead.",
      "ignored, use --dns-discovery-url; removed in v0.42.0",
    ),
    field(
      "dns-discovery-url", "dnsDiscoveryUrl", it.nodeConf.discovery.enrTreeUrl,
      "string", "\"\"", false,
      "URL for DNS node list in format 'enrtree://<key>@<fqdn>', enables DNS Discovery",
      "",
    ),
    field(
      "discv5-discovery", "discv5Discovery", it.networkConf.discovery.discv5,
      "Opt[bool]", "Opt.none(bool)", false,
      "Enable discovering nodes via Node Discovery v5. Default is true.", "",
    ),
    field(
      "discv5-udp-port", "discv5UdpPort", it.nodeConf.discovery.discv5UdpPort, "Port",
      "9000", false,
      "Listening UDP port for Node Discovery v5. (requires --discv5-discovery)", "",
    ),
    prepend(
      "discv5-bootstrap-node", "discv5BootstrapNodes",
      it.networkConf.discovery.discv5BootstrapNodes, "seq[string]", "", false,
      "Text-encoded ENR for bootstrap node. Used when connecting to the network. Argument may be repeated. (requires --discv5-discovery)",
      "use --entry-node; removed in v0.42.0",
    ),
    field(
      "discv5-enr-auto-update",
      "discv5EnrAutoUpdate",
      it.nodeConf.discovery.discv5EnrAutoUpdate,
      "bool",
      "false",
      false,
      "Discovery can automatically update its ENR with the IP address " &
        "and UDP port as seen by other nodes it communicates with. " &
        "This option allows to enable/disable this functionality (requires --discv5-discovery)",
      "",
    ),
    field(
      "discv5-table-ip-limit", "discv5TableIpLimit",
      it.nodeConf.discovery.discv5TableIpLimit, "uint", "10", false,
      "Maximum amount of nodes with the same IP in discv5 routing tables (requires --discv5-discovery)",
      "tuning knob; removed in v0.42.0",
    ),
    field(
      "discv5-bucket-ip-limit", "discv5BucketIpLimit",
      it.nodeConf.discovery.discv5BucketIpLimit, "uint", "2", false,
      "Maximum amount of nodes with the same IP in discv5 routing table buckets (requires --discv5-discovery)",
      "tuning knob; removed in v0.42.0",
    ),
    field(
      "discv5-bits-per-hop", "discv5BitsPerHop", it.nodeConf.discovery.discv5BitsPerHop,
      "int", "1", false,
      "Kademlia's b variable, increase for less hops per lookup (requires --discv5-discovery)",
      "tuning knob; removed in v0.42.0",
    ),
    field(
      "peer-exchange", "peerExchange", it.nodeConf.discovery.peerExchange, "Opt[bool]",
      "Opt.none(bool)", false,
      "Enable waku peer exchange protocol (responder side): true|false. Default is true.",
      "",
    ),
    field(
      "peer-exchange-node", "peerExchangeNode", it.nodeConf.discovery.peerExchangeNode,
      "string", "\"\"", false,
      "Peer multiaddr to send peer exchange requests to. (enables peer exchange protocol requester side)",
      "",
    ),
    field(
      "rendezvous", "rendezvous", it.networkConf.discovery.rendezvous, "Opt[bool]",
      "Opt.none(bool)", false,
      "Enable waku rendezvous discovery server. Default is true on a relay node without service discovery (kademlia, in-process or plugin-hosted), false otherwise.",
      "",
    ),
    field(
      "mix",
      "mix",
      it.protocolsConf.mix.enabled,
      "Opt[bool]",
      "Opt.none(bool)",
      false,
      "Enable mix protocol: true|false. Default is true with an anonymity level above None (the default on the logos.dev and logos.test presets), else " &
        $DefaultMix & ".",
      "",
    ),
    field(
      "mixkey", "mixkey", it.protocolsConf.mix.mixKey, "Opt[string]", "", false,
      "ED25519 private key as 64 char hex string, without 0x. If not provided, a random key will be generated. (requires --mix)",
      "",
    ),
    prepend(
      "mixnode", "mixnodes", it.networkConf.mix.nodes, "seq[MixNodePubInfo]", "", false,
      "A mix node to seed the pool with, as multiaddr:mixPubKey. The multiaddress carries a /p2p/<peer id> on TCP or QUIC-v1 over IPv4 (directly or through a circuit relay), or names its host (dns4), which is resolved after the mount. Argument may be repeated. (requires --mix)",
      "",
    ),
    field(
      "mix-allow-all-addresses",
      "mixAllowAllAddresses",
      it.protocolsConf.mix.allowAllAddresses,
      "bool",
      "false",
      false,
      "By default, mix uses a mix node only at a public address. " &
        MixAllowAllAddressesHint &
        ". Set it on a node of a local simulation, a test or a private network. (requires --mix)",
      "",
    ),
    field(
      "mix-key-rotation", "mixKeyRotation", it.networkConf.mix.keyRotation, "Opt[bool]",
      "Opt.none(bool)", false,
      "Rotate the mix key on a timer, as the Mix Key Rotation spec describes. The node then ignores --mixkey and --mixnode, and takes mix keys from discovery only. Set it on every node of a network, or on none. Default is the network preset's (true on logos.dev), else false. (requires --mix)",
      "",
    ),
    field(
      "mix-rln-registry-id", "mixRlnRegistryId", it.protocolsConf.mix.rlnRegistryId,
      "string", "\"\"", false,
      "Shared RLN module registry for Mix per-hop proofs; empty disables the adapter.",
      "",
    ),
    field(
      "mix-rln-identifier-hex", "mixRlnIdentifierHex",
      it.networkConf.mix.rlnIdentifierHex, "string",
      "\"6d69782d726c6e2d7370616d2d70726f74656374696f6e2f7631000000000000\"", false,
      "Mix application RLN identifier (32-byte hex).", "",
    ),
    field(
      "mix-rln-metadata-topic", "mixRlnMetadataTopic",
      it.networkConf.mix.rlnMetadataTopic, "string", "\"\"", false,
      "Delivery content topic for Mix proof metadata; required with mix-rln-registry-id.",
      "",
    ),
    field(
      "enable-kad-discovery",
      "enableKadDiscovery",
      it.networkConf.discovery.kademlia,
      "Opt[bool]",
      "Opt.none(bool)",
      false,
      "Enable extended kademlia discovery. Can be enabled without bootstrap nodes for the first node in the network. Default is " &
        $DefaultKadEnabled & ".",
      "",
    ),
    prepend(
      "kad-bootstrap-node", "kadBootstrapNodes",
      it.networkConf.discovery.kadBootstrapNodes, "seq[string]", "", false,
      "Peer multiaddr for kademlia discovery bootstrap node (must include /p2p/<peerID>). Argument may be repeated. (requires --enable-kad-discovery or --plugin-kad-discovery)",
      "",
    ),
    field(
      "kad-random-lookup-interval", "kadRandomLookupIntervalSec",
      it.nodeConf.discovery.kademliaRandomLookupIntervalSec, "uint32", "0", false,
      "Interval seconds between random kademlia lookups. 0 (the default) disables them. (requires --enable-kad-discovery or --plugin-kad-discovery)",
      "",
    ),
    field(
      "kad-service-lookup-interval", "kadServiceLookupIntervalSec",
      it.nodeConf.discovery.kademliaServiceLookupIntervalSec, "uint32", "60", false,
      "Interval seconds between service-specific kademlia lookups. (requires --enable-kad-discovery or --plugin-kad-discovery)",
      "",
    ),
    field(
      "plugin-kad-discovery",
      "pluginKadDiscovery",
      it.nodeConf.discovery.kademliaInPlugin,
      "Opt[bool]",
      "Opt.none(bool)",
      false,
      "Run kademlia service discovery through an externally registered plugin " &
        "instead of in-process. Turns off in-process kademlia discovery. Default is " &
        $DefaultPluginKadEnabled & ".",
      "",
    ),
    field(
      "websocket-support", "websocketSupport", it.nodeConf.transport.websocket.enabled,
      "bool", "false, name: \"websocket-support\"", false,
      "Enable websocket: true|false", "",
    ),
    field(
      "websocket-port", "websocketPort", it.nodeConf.transport.websocket.port, "Port",
      "8000", false, "WebSocket listening port. (requires --websocket-support)", "",
    ),
    field(
      "websocket-secure-support", "websocketSecureSupport",
      it.nodeConf.transport.websocket.secure, "bool", "false", false,
      "Enable secure websocket: true|false (requires --websocket-support)", "",
    ),
    field(
      "websocket-secure-key-path", "websocketSecureKeyPath",
      it.nodeConf.transport.websocket.secureKeyPath, "string", "\"\"", false,
      "Secure websocket key path: '/path/to/key.txt' (requires --websocket-secure-support)",
      "",
    ),
    field(
      "websocket-secure-cert-path", "websocketSecureCertPath",
      it.nodeConf.transport.websocket.secureCertPath, "string", "\"\"", false,
      "Secure websocket certificate path: '/path/to/cert.txt' (requires --websocket-secure-support)",
      "",
    ),
    field(
      "quic-support", "quicSupport", it.nodeConf.transport.quic, "bool",
      "true, name: \"quic-support\"", false, "Enable QUIC transport: true|false", "",
    ),
    field(
      "quic-port", "quicPort", it.nodeConf.transport.quicPort, "Opt[Port]",
      "Opt.none(Port)", false,
      "QUIC (UDP) listening port. Default is the TCP port (--tcp-port). (requires --quic-support)",
      "",
    ),
    field(
      "rate-limit",
      "rateLimits",
      it.nodeConf.rateLimits,
      "seq[string]",
      "newSeq[string](0)",
      false,
      "Rate limit settings for different protocols, merged over the defaults filter:100/1s, lightpush:5/1s and px:5/1s." &
        " A protocol you do not set keeps its default, unless you give a global setting (no protocol), which then applies to every protocol you do not name." &
        " A volume of 0 disables the limit, e.g. lightpush:0/1s." &
        " Format: protocol:volume/period<unit>." &
        " Where 'protocol' can be one of: <store|storev3|lightpush|px|filter>; if not defined it means a global setting." &
        " 'volume' and 'period' must be integer values." &
        " 'unit' must be one of <h|m|s|ms> - hours, minutes, seconds, milliseconds respectively. " &
        "Argument may be repeated.",
      "",
    ),
    field(
      "local-storage-path", "localStoragePath", it.nodeConf.storagePath, "string",
      "\"./data\"", false, "Path to store local data.", "",
    ),
  ]

const
  DefaultEthClientUrl* = "http://localhost:8540/"
  RlnFlags = [
    "rln-relay", "rln-relay-eth-contract-address", "rln-relay-chain-id",
    "rln-relay-epoch-sec", "rln-relay-dynamic",
  ]

proc findFlag*(flags: openArray[ConfFlag], key: string): Opt[ConfFlag] =
  ## The flag of `key`, its name or its alias, in any case.
  let k = key.strip().toLowerAscii()
  for flag in flags:
    if flag.name == k or flag.alias.toLowerAscii() == k:
      return Opt.some(flag)
  return Opt.none(ConfFlag)

proc lastValue(given: FlagValues, name: string): Opt[string] =
  let values = given.getOrDefault(name)
  if values.len == 0:
    return Opt.none(string)
  return Opt.some(values[^1])

proc givenBool(given: FlagValues, name: string): Result[Opt[bool], string] =
  let value = given.lastValue(name).valueOr:
    return ok(Opt.none(bool))
  return ok(Opt.some(?parseFlagValue(bool, value)))

proc lookupNetworkPreset(given: FlagValues): Result[Opt[NetworkPresetConf], string] =
  var preset = given.lastValue("preset").get("").strip().toLowerAscii()
  let clusterId = given.lastValue("cluster-id")
  if clusterId.isSome() and ?parseFlagValue(uint16, clusterId.get()) == 1:
    warn(
      "TWN - The Waku Network configuration will not be applied when `--cluster-id=1` is passed in future releases. Use `--preset=twn` instead."
    )
    preset = "twn"
  let found = lookupPreset(preset).valueOr:
    return err("Error determining cluster from preset: " & $error)
  return ok(found)

proc baseKernelConf(
    preset: Opt[NetworkPresetConf], mode: LogosDeliveryMode
): Result[KernelConf, string] =
  ## The network preset, the mode and the defaults of the types, before any flag.
  var k = KernelConf(
    networkConf: NetworkConf(),
    protocolsConf: ProtocolsConf.init(mode),
    nodeConf: NodeConf(),
  )
  if preset.isSome():
    k.networkConf = ?preset.get().toNetworkConf()
  if mode == LogosDeliveryMode.Core and CoreModeMix.isSome():
    k.protocolsConf.mix.enabled = CoreModeMix.get()
  k.nodeConf.discovery.peerExchange = true # both modes serve peer exchange
  k.nodeConf.transport.nat = NatAny
  k.nodeConf.rln.ethClientUrls = @[DefaultEthClientUrl]
  return ok(k)

proc applyFlags(
    k: var KernelConf,
    flags: openArray[ConfFlag],
    given: FlagValues,
    only: openArray[string] = [],
): Result[void, string] =
  ## In table order, so that a flag that refines another comes after it.
  for flag in flags:
    if only.len > 0 and flag.name notin only:
      continue
    if flag.name notin given:
      continue
    let values = given.getOrDefault(flag.name)
    if values.len == 0 and not flag.isList:
      return err("missing value of: --" & flag.name)
    if flag.obsolete != "":
      warn "Deprecated flag", flag = flag.name, reason = flag.obsolete
    flag.setter(k, values).isOkOr:
      return err("invalid --" & flag.name & ": " & error)
  return ok()

proc resolveSharding(given: FlagValues): Result[void, string] =
  let numShards = given.lastValue("num-shards-in-network")
  let shards = given.getOrDefault("autosharding-shards")
  if numShards.isNone() or shards.len == 0:
    return ok()
  let count = ?parseFlagValue(uint16, numShards.get())
  if count != 0 and count.int != shards.len:
    return err(
      "autosharding-shards must hold num-shards-in-network: (" & $count &
        ") values, got: " & $shards.len
    )
  return ok()

proc resolveRln(
    k: var KernelConf,
    flags: openArray[ConfFlag],
    given: FlagValues,
    preset: Opt[NetworkPresetConf],
): Result[void, string] =
  ## The preset's RLN applies to a relay node only. A relay node keeps the RLN
  ## of a preset that mandates it.
  if preset.isNone() or not preset.get().rlnRelay:
    return ok()
  let p = preset.get()
  let rlnRelay = ?given.givenBool("rln-relay")
  let applies =
    k.protocolsConf.relay and
    not (p.rlnRelayEthContractAddress == "" and rlnRelay == Opt.some(false))
  if not applies:
    k.networkConf.rln = RlnNetworkConf(validation: k.networkConf.rln.validation)
    return k.applyFlags(flags, given, RlnFlags)
  k.networkConf.rln.enabled = Opt.some(rlnRelay.get(true))
  if not rlnRelay.get(true):
    if p.rlnRelayEthContractAddress == "":
      return ok() # RLN on a host's plugin: a node without one relays without RLN.
    return
      err("network preset mandates RLN relay: cannot relay with rln-relay disabled")
  let rln = k.networkConf.rln
  if "rln-relay-eth-contract-address" in given and
      given.lastValue("rln-relay-eth-contract-address").get() != "" and
      rln.ethContractAddress != p.rlnRelayEthContractAddress:
    return err(
      "network preset mandates its RLN contract: cannot relay with a different rln-relay-eth-contract-address"
    )
  if rln.chainId != p.rlnRelayChainId:
    return err(
      "network preset mandates its RLN chain id: cannot relay with a different rln-relay-chain-id"
    )
  if rln.dynamic != p.rlnRelayDynamic:
    return err(
      "network preset mandates its RLN membership mode: cannot relay with a different rln-relay-dynamic"
    )
  if rln.epochSizeSec != p.rlnEpochSizeSec:
    return err(
      "network preset mandates its RLN epoch size: cannot relay with a different rln-relay-epoch-sec"
    )
  return ok()

proc resolveKademlia(
    k: var KernelConf, given: FlagValues, preset: Opt[NetworkPresetConf]
): Result[void, string] =
  let plugin = k.nodeConf.discovery.kademliaInPlugin
  let enableKad = ?given.givenBool("enable-kad-discovery")
  if plugin and enableKad == Opt.some(true):
    return err(
      "In-process and plugin-hosted kademlia discovery are mutually exclusive: " &
        "pass enable-kad-discovery=false alongside plugin-kad-discovery"
    )
  let discovery = addr k.networkConf.discovery
  if plugin and preset.isSome() and not preset.get().enableKadDiscovery:
    discovery.kadBootstrapNodes.add(entryStaticNodes(preset.get().entryNodes))
  discovery.kademlia =
    if plugin:
      true
    elif enableKad.isSome():
      enableKad.get()
    elif preset.isSome():
      preset.get().enableKadDiscovery
    else:
      discovery.kadBootstrapNodes.len > 0
  return ok()

proc toKernelConf*(
    flags: openArray[ConfFlag], given: FlagValues, mode = LogosDeliveryMode.Core
): Result[KernelConf, string] =
  ## The base of the preset and `mode`, with the `given` flags on top.
  for name in given.keys:
    if flags.findFlag(name).isNone():
      return err("unknown flag: " & name)
  let preset = ?lookupNetworkPreset(given)
  var k = ?baseKernelConf(preset, mode)
  ?k.applyFlags(flags, given)
  ?resolveSharding(given)
  ?k.resolveRln(flags, given, preset)
  ?k.resolveKademlia(given, preset)
  return ok(k)

type KernelFlags* = object
  ## A kernel config before it is resolved: the mode and the given flags. The
  ## front-ends (CLI, JSON, `MessagingClientConf`) and the tests fill it; the
  ## node resolves it once, with `toKernelConf`.
  mode*: Opt[LogosDeliveryMode] ## Unset: Core.
  values*: FlagValues

func flagName(key: string): string =
  ## The flag of `key` (a name or an alias), or `key` itself: an unknown key
  ## fails `toKernelConf`.
  let flag = kernelFlags().findFlag(key).valueOr:
      return key
  return flag.name

func flagText(value: string): string =
  value

func flagText(value: bool | SomeInteger | IpAddress | enum): string =
  $value

func flagText(value: Port): string =
  $value.uint16

func flagText(value: EthRpcUrl): string =
  string(value)

func flagText(value: crypto.PrivateKey): string =
  let bytes = value.getRawBytes().valueOr:
    return ""
  return ncrutils.toHex(bytes, lowercase = true)

func flagText(value: MixNodePubInfo): string =
  value.multiAddr & ":" & ncrutils.toHex(value.pubKey.getBytes(), lowercase = true)

func flagText(value: ProtectedShard): string =
  $value.shard & ":" & value.key.toHex()

proc set*[T](flags: var KernelFlags, key: string, value: T) =
  ## Gives the flag `key` the `value`: each item of a seq, nothing for an
  ## unset `Opt`, which removes the flag.
  let name = flagName(key)
  when T is Opt:
    if value.isNone():
      flags.values.del(name)
    else:
      flags.set(name, value.get())
  elif T is seq:
    var texts: seq[string]
    for item in value:
      texts.add(flagText(item))
    flags.values[name] = texts
  else:
    flags.values[name] = @[flagText(value)]

proc setSome*[T](flags: var KernelFlags, key: string, value: Opt[T]) =
  ## Gives the flag `key` the `value`, if set; else leaves the flag as it is.
  if value.isSome():
    flags.set(key, value.get())

proc unset*(flags: var KernelFlags, key: string) =
  flags.values.del(flagName(key))

func isSet*(flags: KernelFlags, key: string): bool =
  flagName(key) in flags.values

func value*(flags: KernelFlags, key: string): Opt[string] =
  ## The last value of the flag `key`, if given.
  return flags.values.lastValue(flagName(key))

proc toKernelConf*(flags: KernelFlags): Result[KernelConf, string] =
  return
    kernelFlags().toKernelConf(flags.values, flags.mode.get(LogosDeliveryMode.Core))

{.pop.}
