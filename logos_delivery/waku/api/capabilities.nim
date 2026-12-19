## Waku layer API — what the running kernel can do, for the layers above it.
{.push raises: [].}

import logos_delivery/waku/waku
import logos_delivery/waku/node/waku_node

type KernelCapability* {.pure.} = enum
  ## What a node may or may not mount. The lightpush, filter and store clients
  ## are always mounted, so they are not listed.
  Relay ## Publishes and receives through the gossipsub mesh.
  Mix ## Sends through the mixnet.

func capabilities*(self: Waku): set[KernelCapability] =
  ## The protocols the node mounted.
  var caps: set[KernelCapability]
  if not self.node.wakuRelay.isNil():
    caps.incl(KernelCapability.Relay)
  if not self.node.wakuMix.isNil():
    caps.incl(KernelCapability.Mix)
  return caps

type ReceivePath* {.pure.} = enum
  Relay ## The node's own relay mesh.
  Filter ## Filter service peers, on a node without relay.

func receivePath*(self: set[KernelCapability]): ReceivePath =
  ## The path the node receives through: relay when it relays, else filter.
  if KernelCapability.Relay in self:
    return ReceivePath.Relay
  return ReceivePath.Filter

{.pop.}
