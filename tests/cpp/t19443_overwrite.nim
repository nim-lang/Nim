discard """
  targets: "cpp"
  matrix: "--mm:orc; --mm:arc; --mm:refc; --mm:orc --exceptions:goto"
"""

# bug #19443: where a declaration cannot contain the value, the variable is
# default constructed and its first value replaces that object. `Tracked` has a
# private `operator=`, so the object is destroyed and constructed again.
{.passC: "-DT19443_CAPTURED".}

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
  # whether a default constructed object is destroyed depends on --mm
  if x.id != 0:
    {.cast(raises: []).}: log.add "d" & $x.id

var globals = liveTracked() # the C++ constructors of `g1` to `g3` ran before

template expect(call: untyped; expected: openArray[string]) =
  log.setLen 0
  call
  doAssert log == @expected, $log
  doAssert liveTracked() == globals, $liveTracked()
  doAssert errorsTracked() == 0

proc raiseIf(c: bool) =
  if c: raise newException(ValueError, "")

# `result`
proc make(id: cint): Tracked =
  raiseIf id < 0
  result = initTracked(id)

proc makeExpr(id: cint): Tracked = initTracked(id)

proc called() =
  let a = make(1)
  let b = makeExpr(2)
  log.add $(a.id + b.id)

expect called(), ["3", "d2", "d1"]

# control flow expressions
proc branches(c: int) =
  let x = if c == 0: initTracked(1) elif c == 1: make(2) else: make(-1)
  let y = case c
          of 0: make(3)
          else: initTracked(4)
  log.add $x.id & $y.id

expect branches(0), ["13", "d3", "d1"]
expect branches(1), ["24", "d4", "d2"]

proc tried(id: cint) =
  let x = try: make(id)
          except ValueError: initTracked(9)
  log.add $x.id

expect tried(5), ["5", "d5"]
expect tried(-1), ["9", "d9"]

# in a condition
proc condition(c: bool) =
  if c and (let x = initTracked(3); x.id == 3): log.add "yes"
  else: log.add "no"

expect condition(true), ["yes", "d3"]
expect condition(false), ["no"]

# parts of an object, a tuple and an array
type Holder = object
  a: Tracked
  n: int

proc makeHolder(id: cint): Holder = Holder(a: initTracked(id), n: 1)

proc parts() =
  let h = makeHolder(1)
  let t = (make(2), make(3))
  let a = [make(4), make(5)]
  log.add $h.a.id & $t[0].id & $t[1].id & $a[0].id & $a[1].id

expect parts(), ["12345", "d4", "d5", "d2", "d3", "d1"]

# a new value for a variable
proc assigned(c: bool) =
  var x: Tracked
  if c: x = initTracked(1)
  x = make(x.id + 1)
  log.add $x.id

expect assigned(true), ["d1", "2", "d2"]
expect assigned(false), ["1", "d1"]

# temporaries
proc sum(a, b: Tracked): cint = a.id + b.id
proc consume(a: sink Tracked): cint = a.id
proc temporaries() =
  log.add $sum(initTracked(1), make(2))
  log.add $consume(initTracked(3))

expect temporaries(), ["3", "d3", "3", "d2", "d1"]

# a closure and a closure iterator
proc captured() =
  var x = initTracked(3)
  let f = proc () = log.add "x" & $x.id
  f()
  iterator it(): cint {.closure.} =
    yield 1
    var b = make(2)
    yield b.id
  for y in it(): log.add "it" & $y

captured()
GC_fullCollect()
doAssert "x3" in log and "it2" in log
doAssert errorsTracked() == 0
globals = liveTracked() # an environment does not run the C++ destructor

# from a template, a macro and in a generic instance
template choose(c: bool) =
  let t = if c: make(1) else: initTracked(2)
  log.add "t" & $t.id

proc byTemplate() =
  choose(true)
  choose(false)

expect byTemplate(), ["t1", "t2", "d2", "d1"]

macro chooseM(c: untyped): untyped =
  let s = genSym(nskLet, "m")
  let value = nnkIfExpr.newTree(
    nnkElifExpr.newTree(c, newCall(bindSym"make", newLit 3'i32)),
    nnkElseExpr.newTree(newCall(bindSym"make", newLit 4'i32)))
  result = newStmtList(newLetStmt(s, value), quote do: log.add "m" & $`s`.id)

proc byMacro(c: bool) = chooseM(c)

expect byMacro(true), ["m3", "d3"]
expect byMacro(false), ["m4", "d4"]

proc generic[T](x: T) =
  let g = if x > 5: make(cint x) else: initTracked(cint x)
  var h = (g.id, make(1))
  log.add "g" & $h[0]

expect generic(5), ["g5", "d1", "d5"]
expect generic(6'i8), ["g6", "d1", "d6"]

# globals
log.setLen 0
var g1 = initTracked(1)
let g2 = make(2)
let g3 = if g1.id == 1: make(3) else: make(4)
doAssert g1.id + g2.id + g3.id == 6
doAssert errorsTracked() == 0
doAssert log.len == 0, $log
