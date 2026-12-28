discard """
  targets: "c cpp js"
  matrix: "-d:normal; -d:reverse"
"""

proc ident[T](x: T): T = x
when defined(reverse):
  proc choose(a,b: proc(x: string): string; sample: string): string = b(a(sample))
  proc choose(a,b: proc(x: int): int; sample: bool): int = b(a(42))
else:
  proc choose(a,b: proc(x: int): int; sample: bool): int = b(a(42))
  proc choose(a,b: proc(x: string): string; sample: string): string = b(a(sample))
doAssert choose(ident,ident,"alpha") == "alpha"
doAssert choose(ident,ident,true) == 42
doAssert choose(ident,ident,"beta") == "beta"
static: doAssert not compiles(choose(ident,ident,1.5))
