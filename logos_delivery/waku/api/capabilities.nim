## Waku layer API — what the running kernel can do, for the layers above it.
{.push raises: [].}

import logos_delivery/waku/waku
import logos_delivery/waku/node/waku_node

type KernelCapabilities* = object
  relay*: bool ## Publishes and receives through the gossipsub mesh.
  lightpushClient*: bool ## Pushes messages through a lightpush service peer.
  filterClient*: bool ## Receives messages through a filter service peer.
  storeClient*: bool ## Queries store service peers.
  mix*: bool ## Sends through the mixnet.

func capabilities*(self: Waku): KernelCapabilities =
  ## The protocols the node mounted.
  let node = self.node
  return KernelCapabilities(
    relay: not node.wakuRelay.isNil(),
    lightpushClient: not node.wakuLightpushClient.isNil(),
    filterClient: not node.wakuFilterClient.isNil(),
    storeClient: not node.wakuStoreClient.isNil(),
    mix: not node.wakuMix.isNil(),
  )

{.pop.}
