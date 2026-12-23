discard """
  targets: "cpp"
  matrix: "--mm:orc --exceptions:goto; --mm:orc"
"""

# Locals that are still declared at the top of their scope and assigned later,
# see t19443. This class has an accessible `operator=`, for one without see
# t19443_overwrite.
{.passC: "-DT19443_PUBLIC_ASSIGN".}

type
  Tracked {.importcpp, header: "t19443.h", cppNonPod, bycopy.} = object
    id: cint

{.push header: "t19443.h".}
proc initTracked(): Tracked {.importcpp: "Tracked()", constructor.}
proc initTracked(id: cint): Tracked {.importcpp: "Tracked(@)", constructor.}
proc initTracked(x: var Tracked): Tracked {.importcpp: "Tracked(@)", constructor.}
proc checkTracked(x: Tracked) {.importcpp: "checkTracked(@)", raises: [].}
proc liveTracked(): cint {.importcpp: "liveTracked()".}
proc errorsTracked(): cint {.importcpp: "errorsTracked()".}
proc defaultsTracked(): cint {.importcpp: "defaultsTracked()".}
{.pop.}

var log: seq[string]

proc `=destroy`(x: var Tracked) =
  checkTracked(x)
  {.cast(raises: []).}: log.add "d" & $x.id

proc arg(id: cint): cint =
  log.add "arg" & $id
  id

template expect(call: untyped; expected: openArray[string]) =
  log.setLen 0
  call
  doAssert log == @expected, $log
  doAssert liveTracked() == 0
  doAssert errorsTracked() == 0

# A `computedGoto` loop looks for its `case` among the statements of its body,
# so its variables are not declared in place.
proc computed() =
  var i = 0
  while true:
    {.computedGoto.}
    var a = initTracked(arg(cint i))
    case range[0..2](i)
    of 0: log.add "zero" & $a.id
    of 1: log.add "one" & $a.id
    of 2: break
    inc i

expect computed(), ["arg0", "zero0", "d0", "arg1", "one1", "d1", "arg2", "d2"]

# With `--exceptions:goto` a jump would cross the declarations.
proc raising(n: int) =
  var a = initTracked(1)
  if n == 1: raise newException(ValueError, "")
  log.add $a.id

proc catching(n: int) =
  try: raising(n)
  except ValueError: log.add "caught"
  var c = initTracked(arg(3))
  log.add $c.id

expect catching(0), ["1", "d1", "arg3", "3", "d3"]
expect catching(1), ["d1", "caught", "arg3", "3", "d3"]
