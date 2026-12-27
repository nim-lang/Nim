discard """
  targets: "c cpp js"
"""

type Callback[T] = proc(x: T): T {.nimcall.}
proc identity[T](x: T): T = x
proc both[T](anchor: T; f, g: Callback[T]): T = g(f(anchor))
doAssert both(42, identity, identity) == 42
doAssert both("nim", identity, identity) == "nim"
doAssert both(anchor=7, g=identity, f=identity) == 7
