discard """
  targets: "c cpp js"
"""
proc step[T](x:T):T = x + 1
proc use(a,b:proc(x:int):int):int = b(a(40))
doAssert use(b=step,a=step)==42
