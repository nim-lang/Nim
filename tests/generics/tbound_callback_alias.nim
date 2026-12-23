discard """
  targets: "c cpp js"
"""

type Callback[T] = proc(x: T): T {.nimcall.}
proc identity[T](x: T): T = x
proc onlyStrings(x: string): string = x
proc invoke[T](sample: T; f: Callback[T]): T = f(sample)

doAssert invoke(7, identity) == 7
doAssert invoke("nim", identity) == "nim"
static:
  doAssert not compiles(invoke(7, onlyStrings))
