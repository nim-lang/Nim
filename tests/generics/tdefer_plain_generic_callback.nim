discard """
  targets: "c cpp js"
"""

proc identity[T](x: T): T = x
proc invoke[T](f: proc(x: T): T {.nimcall.}; sample: T): T = f(sample)

doAssert invoke(identity, 7) == 7
doAssert invoke(f = identity, sample = "nim") == "nim"
