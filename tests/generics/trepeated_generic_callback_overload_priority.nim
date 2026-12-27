discard """
  targets: "c cpp js"
"""
proc genericStep[T](x:T):T = x+1
proc use(a,b:proc(x:int):int {.nimcall.}):int = b(a(40))
proc use(a,b:proc(x:int):int {.closure.}):int = 99
doAssert use(genericStep,genericStep)==42
