import std/macros

# a top-level `when nimvm` branch shares the module scope: libraries keep
# exported compile-time state there for their macros (nimterop's `gStateCT`)
when nimvm:
  var gStateCT* {.compileTime, used.} = 1
else:
  var gState*: int

macro readState(): untyped =
  inc gStateCT
  result = newLit(gStateCT)

doAssert readState() == 2
gState = 3
doAssert gState == 3
