discard """
  targets: "c cpp js"
"""
proc ident(x:auto):auto = x
proc use(a,b:proc(x:int):int):int = b(a(42))
doAssert use(ident,ident)==42
