## The shards and content topics this node subscribes to.

{.push raises: [].}

type SubscriptionsConf* = object
  shards*: seq[uint16] ## Empty: every shard of the network.
  contentTopics*: seq[string]

{.pop.}
