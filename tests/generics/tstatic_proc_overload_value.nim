discard """
  targets: "c cpp js"
"""

type Ops[F: static[proc(a, b: int): int {.nimcall.}]] = object

proc overloadedStaticAdd(a, b: int): int {.nimcall.} = a + b
proc overloadedStaticAdd(a, b: string): string {.nimcall.} = a & b

let ops = Ops[overloadedStaticAdd]()
let operate = ops.F
doAssert operate(3, 4) == 7
