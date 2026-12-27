discard """
  targets: "c cpp js"
"""
type Callback = proc(x:int):int
proc step[T](x:T):T = x+1
proc use(a,b:Callback):int = b(a(40))
doAssert use(step,step) == 42
