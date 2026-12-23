discard """
  targets: "cpp"
  matrix: "--mm:orc; --mm:arc; --mm:refc"
"""

# bug #19443: the values, besides a constructor call and another variable, that
# initialize a local in its declaration. `Tracked` has a private `operator=`.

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
proc make(id: cint): Tracked {.importcpp: "makeTracked(@)".}
proc makeRaising(id: cint): Tracked {.importcpp: "makeTracked(@)", raises: [ValueError].}
proc makeCdecl(id: cint): Tracked {.importc: "makeTracked", cdecl.}
proc resetTracked(x: var Tracked) {.importcpp: "resetTracked(@)", raises: [].}
{.pop.}

type
  Pair {.importcpp: "TrackedPair", header: "t19443.h", cppNonPod, bycopy.} = object
    a, b: Tracked

proc initPair(a, b: cint): Pair {.importcpp: "TrackedPair(@)", header: "t19443.h", constructor.}

var log: seq[string]

proc `=destroy`(x: var Tracked) =
  checkTracked(x)
  {.cast(raises: []).}: log.add "d" & $x.id

proc `=wasMoved`(x: var Tracked) = resetTracked(x)

template expect(call: untyped; expected: openArray[string]) =
  log.setLen 0
  call
  doAssert log == @expected, $log
  doAssert liveTracked() == 0, $liveTracked()
  doAssert errorsTracked() == 0

# a field; it is moved, so the pair keeps a reset one
proc field() =
  var p = initPair(1, 2)
  let x = p.b
  log.add "x" & $x.id

expect field(), ["x2", "d2", "d0", "d1"]

# `move`
proc moved() =
  var a = initTracked(3)
  var b = move(a)
  log.add "b" & $b.id
  log.add "a" & $a.id

expect moved(), ["b3", "a0", "d3", "d0"]

# a call through a variable
proc indirect() =
  let f: proc (id: cint): Tracked {.cdecl.} = makeCdecl
  let x = f(4)
  log.add "x" & $x.id

expect indirect(), ["x4", "d4"]

# a call that can raise
proc mayRaise(id: cint) =
  let x = makeRaising(id)
  log.add "x" & $x.id

proc catching(id: cint) =
  try: mayRaise(id)
  except: log.add "caught"

expect catching(5), ["x5", "d5"]
expect catching(-1), ["caught"]

# a conversion
type Other = distinct Tracked
proc `=destroy`(x: var Other) =
  checkTracked(Tracked(x))
  {.cast(raises: []).}: log.add "o" & $Tracked(x).id

proc converted() =
  let x = Other(make(6))
  log.add "x" & $Tracked(x).id

expect converted(), ["x6", "o6"]

# A large class is returned through a pointer. What the callee stored before it
# raised is destroyed.
{.emit: """/*TYPESECTION*/
struct Large {
  long long a, b, c, d;
  Large(): a(0), b(0), c(0), d(0) {}
  explicit Large(int x): a(x), b(x), c(x), d(x) {}
};
""".}
type Large {.importcpp, nodecl, completeStruct.} = object
  a, b, c, d: int64

proc initLarge(x: cint): Large {.importcpp: "Large(@)", constructor, nodecl.}
proc `=destroy`(x: var Large) =
  if x.a != 0:
    {.cast(raises: []).}: log.add "l" & $x.a

proc makeLarge(x: cint): Large =
  result = initLarge(x)
  if x == 2: raise newException(ValueError, "")

proc large(x: cint) =
  try:
    let a = makeLarge(x)
    log.add $a.d
  except ValueError:
    log.add "caught"

expect large(1), ["1", "l1"]
expect large(2), ["l2", "caught"]

# from a template, a macro and in a generic instance
template takeField(p: untyped) =
  let t = p.b
  log.add "t" & $t.id

proc byTemplate() =
  var p = initPair(1, 2)
  takeField(p)
  log.add "end"

expect byTemplate(), ["t2", "end", "d2", "d0", "d1"]

macro takeAll(p: typed; names: varargs[untyped]): untyped =
  result = newStmtList()
  for name in names:
    result.add newLetStmt(name, newCall(bindSym"makeRaising", newDotExpr(p, ident"id")))

proc byMacro() =
  var a = initTracked(7)
  takeAll(a, x, y)
  log.add $(x.id + y.id)

expect byMacro(), ["14", "d7", "d7", "d7"]

proc generic[T](x: T) =
  var a = makeRaising(cint x)
  var b = move(a)
  log.add "g" & $b.id

expect generic(8), ["g8", "d8"]
expect generic(9'i8), ["g9", "d9"]

doAssert defaultsTracked() == 0
