discard """
  targets: "cpp"
  matrix: "--mm:orc; --mm:arc; --mm:refc"
"""

# A variable of an imported C++ class that is captured by a closure, or that
# belongs to a closure iterator, lives in an environment on the heap. It was never
# constructed: `=destroy` and `operator=` ran on zeroed memory. See bug #19443.
{.passC: "-DT19443_PUBLIC_ASSIGN -DT19443_CAPTURED".}

import std/macros

type
  Tracked {.importcpp, header: "t19443.h", cppNonPod, bycopy.} = object
    id: cint

{.push header: "t19443.h".}
proc initTracked(): Tracked {.importcpp: "Tracked()", constructor.}
proc initTracked(id: cint): Tracked {.importcpp: "Tracked(@)", constructor.}
proc checkTracked(x: Tracked) {.importcpp: "checkTracked(@)", raises: [].}
proc liveTracked(): cint {.importcpp: "liveTracked()".}
proc errorsTracked(): cint {.importcpp: "errorsTracked()".}
proc defaultsTracked(): cint {.importcpp: "defaultsTracked()".}
{.pop.}

var log: seq[string]

proc `=destroy`(x: var Tracked) =
  checkTracked(x)
  {.cast(raises: []).}: log.add "d" & $x.id

template check(call: untyped) =
  # with refc the hooks run whenever the collector finds the environment
  call
  GC_fullCollect()
  doAssert errorsTracked() == 0, $errorsTracked()

proc captured() =
  var x = initTracked(3)
  let f = proc () = log.add "x" & $x.id
  f()

check captured()
doAssert "x3" in log

# the variable is not reached
proc early(n: int) =
  let first = proc () = log.add "first" & $n
  first()
  if n == 0: return
  var x = initTracked(3)
  let f = proc () = log.add "x" & $x.id
  f()

check early(0)
check early(1)

proc loop() =
  for i in 1..3:
    var x = initTracked(cint i)
    let f = proc () = log.add "loop" & $x.id
    f()

check loop()
doAssert "loop3" in log

# closure iterators, run to the end or abandoned
proc iterate(stopEarly: bool) =
  iterator it(): cint {.closure.} =
    yield 1
    var b = initTracked(2)
    yield b.id
  let next = it
  log.add "it" & $next()
  if not stopEarly: log.add "it" & $next()

check iterate(true)
check iterate(false)
doAssert "it2" in log

# from a template, a macro and in a generic instance
template capture(i: cint) =
  var t = initTracked(i)
  let f = proc () = log.add "t" & $t.id
  f()

proc byTemplate(stopEarly: bool) =
  let g = proc () = log.add $stopEarly
  g()
  if stopEarly: return
  capture(4)
  capture(5)

check byTemplate(true)
check byTemplate(false)
doAssert "t5" in log

macro captureM(i: static cint): untyped =
  let s = genSym(nskVar, "m")
  result = newStmtList(
    newVarStmt(s, newCall(bindSym"initTracked", newLit i)),
    quote do:
      let f = proc () = log.add "m" & $`s`.id
      f())

proc byMacro() = captureM(6)
check byMacro()
doAssert "m6" in log

proc generic[T](x: T; stopEarly: bool) =
  let g = proc () = log.add $x
  g()
  if stopEarly: return
  var a = initTracked(cint x)
  let f = proc () = log.add "g" & $a.id
  f()

check generic(7, true)
check generic(7'i8, false)
doAssert "g7" in log
