discard """
  targets: "c cpp js"
  errormsg: "cannot instantiate Fixed"
"""

type Fixed[F: static[proc (a, b: float): float]] = object
proc op(a, b: int): int = a + b
proc op(a, b: string): string = a & b

discard Fixed[op]()
