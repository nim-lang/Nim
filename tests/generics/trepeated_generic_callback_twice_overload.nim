discard """
  targets: "c cpp js"
"""
proc step[T: SomeInteger](x:T):T = x+1
proc step(x:string):string = x & "!"
proc use(a,b:proc(x:int):int):int = b(a(40))
doAssert use(step,step) == 42
