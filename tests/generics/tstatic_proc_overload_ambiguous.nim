discard """
  targets: "c cpp js"
  errormsg: "cannot instantiate Fixed"
"""

import mstatic_proc_left, mstatic_proc_right

type Fixed[F: static[proc (a, b: int): int]] = object
discard Fixed[op]()
