discard """
  targets: "c cpp js"
"""
proc ident[T](x:T):T = x
proc use(x:int, a,b:proc(x:int):int {.nimcall.}):int = b(a(x))
doAssert use(42, ident, ident) == 42
