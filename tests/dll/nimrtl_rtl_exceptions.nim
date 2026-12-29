discard """
  cmd: "nim $target --hints:on --define:useNimRtl $options $file"
  output: "ok"
"""

# `.rtl` procs carry `importc` under `-d:useNimRtl` while keeping their real
# Nim bodies. They must still be effect-tracked and callers must emit goto
# exception checks (`*nimErr_`) and destructor cleanups after calling them.

import std/strutils

var destroyed = false

type
  Guard = object
    active: bool

proc `=destroy`(g: Guard) =
  if g.active:
    destroyed = true

proc parseDirect(): bool =
  var reached = false
  try:
    discard parseInt("not_a_number")
    reached = true
  except ValueError:
    return not reached
  false

proc parseReturnInTry(): int =
  try:
    return parseInt("not_a_number")
  except ValueError:
    return -42

proc parseWithGuard(): int =
  let g = Guard(active: true)
  result = parseInt("not_a_number")
  discard g

doAssert parseDirect()
doAssert parseReturnInTry() == -42

var caughtGuarded = false
try:
  discard parseWithGuard()
except ValueError:
  caughtGuarded = true
doAssert caughtGuarded
doAssert destroyed

when compileOption("boundChecks") and not compileOption("panics"):
  proc wrapRtlDefect(s: var string) =
    {.warning[Deprecated]: off.}:
      delete(s, -1, 0)

  proc testDefectDirect(): bool =
    var reached = false
    try:
      var s = "abc"
      {.warning[Deprecated]: off.}:
        delete(s, -1, 0)
      reached = true
    except IndexDefect:
      return not reached
    false

  proc testDefectWrapped(): bool =
    var reached = false
    try:
      var s = "abc"
      wrapRtlDefect(s)
      reached = true
    except IndexDefect:
      return not reached
    false

  doAssert testDefectDirect()
  doAssert testDefectWrapped()

echo "ok"
