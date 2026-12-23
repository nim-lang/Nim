discard """
  targets: "cpp"
  matrix: "--mm:orc; --mm:arc; --mm:refc"
"""

# bug #19443: a local with a `=destroy` hook was declared at the top of its
# scope and assigned later: `T x{}; x = T(...);`. `Tracked` has a private
# `operator=`, so this test does not compile if that happens.

import std/macros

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

# the program of the bug report
proc report() =
  var bar = initTracked()
  var bar2 = initTracked(bar)
  var bar3 = bar2

report()
doAssert liveTracked() == 0
doAssert errorsTracked() == 0
doAssert defaultsTracked() == 1 # only the explicit `initTracked()`

# written by hand; an argument is evaluated once and in its place
proc byHand() =
  log.add "start"
  var a = initTracked(arg(1))
  log.add "mid"
  let b = initTracked(arg(2))
  log.add "end" & $(a.id + b.id)

expect byHand(), ["start", "arg1", "mid", "arg2", "end3", "d2", "d1"]

# from templates: the declaration is in a nested statement list, but what
# follows the expansion uses the variable
template declare(name: untyped; i: cint) =
  var name = initTracked(i)

template hygienic(i: cint) =
  var t = initTracked(i)
  log.add "t" & $t.id

proc byTemplate() =
  declare(q, 1)
  hygienic(2)
  hygienic(3)
  log.add "q" & $q.id

expect byTemplate(), ["t2", "t3", "q1", "d3", "d2", "d1"]

# from a macro
macro declareAndUse(i: static cint): untyped =
  let s = genSym(nskVar, "m")
  result = newStmtList(
    newStmtList(newVarStmt(s, newCall(bindSym"initTracked", newLit(i)))),
    newStmtList(quote do: log.add "m" & $`s`.id))

proc byMacro() =
  declareAndUse(1)
  declareAndUse(2)

expect byMacro(), ["m1", "m2", "d2", "d1"]

# in a generic instance
proc generic[T](x: T) =
  var a = initTracked(cint(x))
  var b = initTracked(a)
  log.add "g" & $(a.id + b.id)

expect generic(3), ["g6", "d3", "d3"]
expect generic(4'i8), ["g8", "d4", "d4"]

# several variables in a section
proc section() =
  var
    a = initTracked(1)
    b = initTracked(2)
  log.add $(a.id + b.id)

expect section(), ["3", "d2", "d1"]

# loops, `continue` and `break`
proc loop() =
  for i in 0..3:
    if i == 1: continue
    var a = initTracked(cint(i))
    if i == 2: break
    log.add "use" & $a.id

expect loop(), ["use0", "d0", "d2"]

# branches
proc branches(c: bool) =
  if c:
    var a = initTracked(1)
    log.add "if" & $a.id
  else:
    log.add "else"
  case ord(c)
  of 0:
    let a = initTracked(2)
    log.add "of" & $a.id
  else:
    let a = initTracked(3)
    log.add "caseelse" & $a.id

expect branches(true), ["if1", "d1", "caseelse3", "d3"]
expect branches(false), ["else", "of2", "d2"]

# `return` destroys what has been constructed so far, nothing else
proc early(n: int): int =
  if n == 0: return 0
  var a = initTracked(1)
  if n == 1: return 1
  var b = initTracked(2)
  if n == 2: return 2
  result = 3 + a.id + b.id

expect (doAssert early(0) == 0), []
expect (doAssert early(1) == 1), ["d1"]
expect (doAssert early(2) == 2), ["d2", "d1"]
expect (doAssert early(3) == 6), ["d2", "d1"]

# so does an exception
proc raising(n: int) =
  if n == 0: raise newException(ValueError, "")
  var a = initTracked(1)
  if n == 1: raise newException(ValueError, "")
  var b = initTracked(2)
  if n == 2: raise newException(ValueError, "")
  log.add $(a.id + b.id)

proc catching(n: int) =
  try: raising(n)
  except ValueError: log.add "caught"

expect catching(0), ["caught"]
expect catching(1), ["d1", "caught"]
expect catching(2), ["d2", "d1", "caught"]
expect catching(3), ["3", "d2", "d1"]

# in the parts of a `try` statement
proc inTry() =
  try:
    var a = initTracked(1)
    if a.id == 1: raise newException(ValueError, "")
  except ValueError:
    var b = initTracked(2)
    log.add "except" & $b.id
  finally:
    var c = initTracked(3)
    log.add "finally" & $c.id

expect inTry(), ["d1", "except2", "d2", "finally3", "d3"]

proc deferred() =
  var a = initTracked(1)
  defer: log.add "defer" & $a.id
  var b = initTracked(2)
  defer: log.add "defer" & $b.id
  log.add "body"

expect deferred(), ["body", "defer2", "d2", "defer1", "d1"]

# the body is an expression
proc expression(): string =
  let a = initTracked(1)
  "v" & $a.id

expect log.add(expression()), ["d1", "v1"]

proc blockExpression() =
  let s = block:
    let a = initTracked(2)
    "v" & $a.id
  log.add s

expect blockExpression(), ["d2", "v2"]

# inlined iterator
iterator items(n: cint): cint =
  var a = initTracked(n)
  yield a.id
  var b = initTracked(n + 1)
  yield b.id

proc inlined() =
  for x in items(1): log.add $x

expect inlined(), ["1", "2", "d2", "d1"]

doAssert defaultsTracked() == 1

# related to bug #18982: a move-only type, constructed by a factory function. With
# the `constructor` pragma, too, the pattern is what initializes the variable.
type
  UniquePtr[T] {.importcpp: "std::unique_ptr", header: "<memory>", bycopy.} = object

proc makeUnique(T: typedesc): UniquePtr[T] {.
  importcpp: "std::make_unique<'*0>()", header: "<memory>".}
proc makeUniqueCtor(T: typedesc): UniquePtr[T] {.
  importcpp: "std::make_unique<'*0>()", header: "<memory>", constructor.}
proc get[T](p: UniquePtr[T]): ptr T {.importcpp: "(#.get())", header: "<memory>".}
proc `=copy`[T](dest: var UniquePtr[T]; src: UniquePtr[T]) {.error.}
proc `=destroy`[T](p: var UniquePtr[T]) =
  {.cast(raises: []).}: log.add "u" & $(p.get != nil)

proc wrapped(): UniquePtr[int] =
  result = makeUnique(int)
  result.get[] = 5

proc wrappers() =
  let a = wrapped()
  var b = UniquePtr[int]()
  log.add $a.get[] & $(b.get == nil)

proc factories() =
  var a = makeUnique(int)
  var b = makeUniqueCtor(int)
  a.get[] = 1
  b.get[] = 2
  log.add $(a.get[] + b.get[])

expect factories(), ["3", "utrue", "utrue"]

expect wrappers(), ["5true", "ufalse", "utrue"]
