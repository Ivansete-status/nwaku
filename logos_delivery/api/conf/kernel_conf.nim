## The kernel config of the API: `KernelFlags`, the given flags of a front-end,
## which the node resolves into a `KernelConf`.

import tools/confutils/cli_args
import logos_delivery/conf/adaptors/kernel_flags_adaptor

export cli_args, kernel_flags_adaptor
