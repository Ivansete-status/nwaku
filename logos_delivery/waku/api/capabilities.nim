## Waku layer API — what the kernel can serve to the layers above it.
{.push raises: [].}

import logos_delivery/waku/waku
import logos_delivery/waku/node/waku_node

type KernelCapabilities* = object
  relay*: bool ## Relay is mounted: the node publishes over gossipsub.
  lightpushClient*: bool
  filterClient*: bool
  storeClient*: bool ## The node can run store queries.
  mix*: bool

proc capabilities*(self: Waku): KernelCapabilities =
  let node = self.node
  return KernelCapabilities(
    relay: not node.wakuRelay.isNil(),
    lightpushClient: not node.wakuLightpushClient.isNil(),
    filterClient: not node.wakuFilterClient.isNil(),
    storeClient: not node.wakuStoreClient.isNil(),
    mix: not node.wakuMix.isNil(),
  )

{.pop.}
