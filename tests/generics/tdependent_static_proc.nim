discard """
  targets: "c cpp js"
"""

type Ops[T; F: static[proc(a, b: T): T {.nimcall.}]] = object

proc dependentStaticSum(a, b: int): int {.nimcall.} = a + b
proc dependentStaticProduct(a, b: int): int {.nimcall.} = a * b
proc dependentStaticJoin(a, b: string): string {.nimcall.} = a & b

let sumOps = Ops[int, dependentStaticSum]()
let productOps = Ops[int, dependentStaticProduct]()
let stringOps = Ops[string, dependentStaticJoin]()
let sum = sumOps.F
let product = productOps.F
let join = stringOps.F

doAssert sum(3, 4) == 7
doAssert product(3, 4) == 12
doAssert join("a", "b") == "ab"
doAssert not (typeof(sumOps) is typeof(productOps))
doAssert not compiles(Ops[int, dependentStaticJoin]())
