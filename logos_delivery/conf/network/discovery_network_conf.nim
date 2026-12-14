## How the network's nodes find each other.

{.push raises: [].}

import results

type DiscoveryNetworkConf* = object
  discv5*: bool = true
  kademlia*: bool
  rendezvous*: Opt[bool] ## Unset: on for a relay node without Kademlia.
  kadBootstrapNodes*: seq[string]
    ## Kademlia hosts, on their own port and peer ids, so not entry nodes.
  discv5BootstrapNodes*: seq[string] ## ENRs, on top of those of the entry nodes.

{.pop.}
