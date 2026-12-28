discard """
  targets: "c cpp js"
"""
proc step[T](x:T):T = x + 1
proc use[T](x:T,a,b:proc(x:T):T):T = b(a(x))
doAssert use(40,b=step,a=step)==42
