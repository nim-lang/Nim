discard """
  action: run
"""

# bug #27024: a `nil` default for a `T | typeof(nil)` parameter binds the
# type class to `typeof(nil)`, as an explicit `nil` argument does
block:
  template doIt(a: int, b: int | typeof(nil) = nil): int = a
  doAssert doIt(1) == 1
  doAssert doIt(1, 2) == 1
  doAssert doIt(1, nil) == 1

block:
  type SomeObject = object
  template withObject(a: int, b: SomeObject | typeof(nil) = nil): int = a
  doAssert withObject(4) == 4
  doAssert withObject(4, SomeObject()) == 4

block:
  template withRef(a: int, b: ref int | typeof(nil) = nil): int = a
  doAssert withRef(3) == 3

block:
  template generic[T](a: T, b: T | typeof(nil) = nil): T = a
  doAssert generic(7) == 7
  doAssert generic(7, 8) == 7

block: # procs instantiate the parameter as `typeof(nil)`
  proc p(a: int, b: int | typeof(nil) = nil): string = $typeof(b)
  doAssert p(1) == "typeof(nil)"
  doAssert p(1, 2) == "int"
  doAssert p(1, nil) == "typeof(nil)"

block: # constrained generic parameter
  proc q[T: int | typeof(nil)](a: int, b: T = nil): string = $typeof(b)
  doAssert q(1) == "typeof(nil)"
  doAssert q(1, 3) == "int"

block: # the `nil` default doesn't make an overload a better match
  proc h(a: int): string = "one"
  template h(a: int, b: int | typeof(nil) = nil): string = "two"
  doAssert not compiles(h(1))
  doAssert h(1, 2) == "two"

block: # a `nil` default the type class doesn't accept is rejected
  template t(b: int | float = nil) = discard
  doAssert not compiles(t())

block: # explicit instantiations are unchanged
  proc f[T](x: T = nil): string = $typeof(x)
  doAssert f[int]() == "int"
  doAssert f[ref int]() == "ref int"
