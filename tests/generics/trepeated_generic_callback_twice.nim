discard """
  targets: "c cpp js"
"""
proc ident[T](x:T):T = x
proc use[T](x:T, a,b:proc(x:T):T):T = b(a(x))
doAssert use(42, ident, ident) == 42
doAssert use("hello", ident, ident) == "hello"
