discard """
  targets: "c cpp js"
"""
func step[T](x:T):T = x + 1
proc use(a,b,c:proc(x:int):int):int = c(b(a(39)))
doAssert use(step,step,step) == 42
