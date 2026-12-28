discard """
  targets: "c cpp js"
"""

type
  Sig[T] = proc(a,b:T): T {.nimcall.}
  Ops[T; F: static[Sig[T]]] = object

proc dependentAliasAdditionUnique(a,b:int):int {.nimcall.} = a+b
proc dependentAliasMultiplicationUnique(a,b:int):int {.nimcall.} = a*b
proc dependentAliasJoinUnique(a,b:string):string {.nimcall.} = a&b
let a = Ops[int,dependentAliasAdditionUnique]()
let b = Ops[int,dependentAliasMultiplicationUnique]()
let c = Ops[string,dependentAliasJoinUnique]()
let f = a.F
let g = b.F
let h = c.F
doAssert f(3,4) == 7
doAssert g(3,4) == 12
doAssert h("a","b") == "ab"
doAssert not (typeof(a) is typeof(b))
doAssert not compiles(Ops[int,dependentAliasJoinUnique]())
