discard """
  action: run
"""

# bug #27024: a `nil` default for a `T | typeof(nil)` parameter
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

block: # the `nil` default doesn't make an overload a better match
  proc h(a: int): string = "one"
  template h(a: int, b: int | typeof(nil) = nil): string = "two"
  doAssert not compiles(h(1))
  doAssert h(1, 2) == "two"

block: # a `nil` default the type class doesn't accept is still rejected
  template t(b: int | float = nil) = discard
  doAssert not compiles(t())

block: # other `nil` defaults of generics are unchanged
  proc f[T](x: T = nil): string = $typeof(x)
  doAssert f[int]() == "int"
  doAssert f[ref int]() == "ref int"

block: # rejected without crashing the compiler's error message
  proc q[T: int | typeof(nil)](a: int, b: T = nil): int = a
  doAssert not compiles(q(1))
  doAssert q(1, 3) == 1
