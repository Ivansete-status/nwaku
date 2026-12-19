## How this node is reached: listen address, ports, NAT and announced addresses.

{.push raises: [].}

import std/net, results, chronos, libp2p/multiaddress, libp2p/nameresolving/nameresolver
from logos_delivery/waku/factory/waku_conf import EndpointConf, QuicConf
import logos_delivery/waku/net/[nat_strategy, net_config]
import logos_delivery/waku/waku_enr/capabilities
import logos_delivery/waku/common/system_resolver
import ./websocket_conf

export net, nat_strategy, websocket_conf

type TransportConf* = object
  address*: IpAddress = static parseIpAddress("0.0.0.0")
  tcpPort*: Port = Port(60000)
  quic*: bool = true
  quicPort*: Opt[Port] ## Unset: the TCP port.
  websocket*: Opt[WebSocketConf] ## Unset: no websocket.
  nat*: NatStrategy
  extMultiAddrs*: seq[string]
  extMultiAddrsOnly*: bool ## Announce `extMultiAddrs` only.
  dns4DomainName*: string
  dnsNameServers*: seq[IpAddress] ## Empty: the host's resolver.
  circuitRelayClient*: bool

proc validate*(self: TransportConf): Result[void, string] =
  ## --ext-multiaddr-only announces only the --ext-multiaddr list. The list
  ## must exist and every entry needs a real port.
  if not self.extMultiAddrsOnly:
    return ok()
  if self.extMultiAddrs.len == 0:
    return err("ext-multiaddr-only requires at least one ext-multiaddr")
  for address in self.extMultiAddrs:
    let ma = MultiAddress.init(address).valueOr:
      return err("Invalid multiaddress provided: " & address)
    if ma.hasZeroPort():
      return err("ext-multiaddr-only requires concrete ports, got: " & address)
  return ok()

func optString*(s: string): Opt[string] =
  if s == "":
    return Opt.none(string)
  return Opt.some(s)

proc endpointConf*(self: TransportConf): Result[EndpointConf, string] =
  var extMultiAddrs: seq[MultiAddress]
  for address in self.extMultiAddrs:
    let ma = MultiAddress.init(address).valueOr:
      return err("Invalid multiaddress provided: " & address)
    extMultiAddrs.add(ma)
  return ok(
    EndpointConf(
      natStrategy: self.nat,
      p2pTcpPort: self.tcpPort,
      dns4DomainName: optString(self.dns4DomainName),
      p2pListenAddress: self.address,
      extMultiAddrs: extMultiAddrs,
      extMultiAddrsOnly: self.extMultiAddrsOnly,
    )
  )

func quicConf*(self: TransportConf): Opt[QuicConf] =
  ## An unset QUIC port follows the TCP port: QUIC is UDP, so they don'self clash.
  if not self.quic:
    return Opt.none(QuicConf)
  return Opt.some(QuicConf(port: self.quicPort.get(self.tcpPort)))

proc dnsResolve*(
    domain: string, dnsAddrsNameServers: seq[IpAddress]
): Future[Result[string, string]] {.async.} =
  let dnsResolver = newNameResolver(dnsAddrsNameServers)

  # The flag is `--dns4-domain-name`: the answer goes into the ENR's IPv4 field.
  let resolved = await dnsResolver.resolveIp(domain, 0.Port, Domain.AF_INET)

  if resolved.len > 0:
    return ok(resolved[0].host) # Use only first answer
  else:
    return err("Could not resolve IP from DNS: empty response")

proc netConfig*(
    self: TransportConf,
    clusterId: uint16,
    discv5UdpPort: Opt[Port],
    wakuFlags: CapabilitiesBitfield,
): Future[NetConfigResult] {.async.} =
  ## The addresses this node listens on, announces and puts in its ENR.
  let conf = self.endpointConf().valueOr:
    return err("could not derive the endpoint config: " & error)
  let tcpBindPort = conf.p2pTcpPort

  let (quicEnabled, quicBindPort) =
    if self.quicConf().isSome():
      (true, Opt.some(self.quicConf().get().port))
    else:
      (false, Opt.none(Port))

  ## Only extip and the dns4 name vouch for an external IP here.
  ## NATService mappings arrive later through the mapper chain.
  var extIp =
    if conf.natStrategy.kind == NatExtIp:
      Opt.some(conf.natStrategy.extIp)
    else:
      Opt.none(IpAddress)

  let
    ## Port 0 is a placeholder; the rebuild at start passes the bound port.
    enrDiscv5UdpPort =
      if discv5UdpPort.isSome() and discv5UdpPort.get() != Port(0):
        discv5UdpPort
      else:
        Opt.none(Port)

    ## With extip or dns4 the operator vouches for the endpoint.
    ## Without a manual port config the external ports are the bind ports.
    extPort =
      if extIp.isSome() or conf.dns4DomainName.isSome():
        Opt.some(tcpBindPort)
      else:
        Opt.none(Port)

    extQuicPort =
      if extIp.isSome() or conf.dns4DomainName.isSome():
        quicBindPort
      else:
        Opt.none(Port)

  # Resolve and use DNS domain IP
  if conf.dns4DomainName.isSome() and extIp.isNone():
    try:
      let dns = (await dnsResolve(conf.dns4DomainName.get(), self.dnsNameServers)).valueOr:
        return err($error) # Pass error down the stack

      extIp = Opt.some(parseIpAddress(dns))
    except CatchableError:
      return
        err("Could not update extIp to resolved DNS IP: " & getCurrentExceptionMsg())

  let (wsEnabled, wsBindPort, wssEnabled) =
    if self.websocket.isSome():
      let wsConf = self.websocket.get()
      (true, Opt.some(wsConf.port), wsConf.secureConf.isSome)
    else:
      (false, Opt.none(Port), false)

  # Wrap in none because NetConfig does not have a default constructor
  # TODO: We could change bindIp in NetConfig to be something less restrictive
  # than IpAddress, which doesn't allow default construction
  let netConfigRes = NetConfig.init(
    clusterId = clusterId,
    bindIp = conf.p2pListenAddress,
    bindPort = tcpBindPort,
    extIp = extIp,
    extPort = extPort,
    extMultiAddrs = conf.extMultiAddrs,
    extMultiAddrsOnly = conf.extMultiAddrsOnly,
    wsBindPort = wsBindPort,
    wsEnabled = wsEnabled,
    wssEnabled = wssEnabled,
    quicBindPort = quicBindPort,
    quicEnabled = quicEnabled,
    extQuicPort = extQuicPort,
    dns4DomainName = conf.dns4DomainName,
    discv5UdpPort = enrDiscv5UdpPort,
    wakuFlags = Opt.some(wakuFlags),
  )

  return netConfigRes

{.pop.}
