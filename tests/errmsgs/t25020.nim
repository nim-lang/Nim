discard """
  errormsg: "type mismatch"
  line: 13
"""

# bug #25020
proc stuff(x: int | uint) = discard
proc callThis(this: pointer) = discard
proc twice[T](x: int): int = x * 2

static: doAssert not compiles(callThis(twice))
callThis(stuff[int])
callThis(stuff)
