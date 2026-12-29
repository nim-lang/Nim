discard """
  output: "ok"
"""

# a failing `static` evaluation inside `compiles` returned a node without a
# type, a type conversion of it crashed the compiler

proc f(x: int): int =
  raiseAssert "cannot be used at compile time"

proc g(x: int): int =
  var p: ptr int = nil
  result = p[] + x

type
  D = distinct int

doAssert not compiles(static(f(12)))
doAssert not compiles(static(g(12)))
doAssert not compiles(D(static(f(12))))
doAssert compiles(static(12))
echo "ok"
