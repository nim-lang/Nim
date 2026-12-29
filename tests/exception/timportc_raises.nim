discard """
  matrix: "; --panics:on; --mm:refc"
  output: "ok"
"""

# An `importc` proc with an explicit `{.raises.}` spec must emit goto-exception
# checks and destructor cleanups in its callers.

proc exportedRaiserImpl(): int {.exportc: "timportc_raises_impl", noinline.} =
  raise newException(ValueError, "from importc")

proc importedRaiser(): int {.importc: "timportc_raises_impl", raises: [ValueError].}

var destroyed = false

type
  Guard = object
    active: bool

proc `=destroy`(g: Guard) =
  if g.active:
    destroyed = true

proc testDirect(): bool =
  var reached = false
  try:
    discard importedRaiser()
    reached = true
  except ValueError:
    return not reached
  false

proc testReturnInTry(): int =
  try:
    return importedRaiser()
  except ValueError:
    return -7

proc callWithGuard(): int =
  let g = Guard(active: true)
  result = importedRaiser()
  discard g

doAssert testDirect()
doAssert testReturnInTry() == -7

var caught = false
try:
  discard callWithGuard()
except ValueError:
  caught = true
doAssert caught
doAssert destroyed

echo "ok"
