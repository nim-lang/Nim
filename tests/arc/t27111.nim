discard """
  matrix: "--mm:arc; --mm:orc; --mm:orc -d:release; --mm:orc --exceptions:setjmp"
  targets: "c cpp"
"""

# bug #27111, bug #27125: a use of a local in a branch can write to it, so a
# later assignment is not the first write and must destroy the old value

var destroyed = 0

type
  Obj = object
    id: int
  O = ref Obj
  Pair = object
    a, b: O

proc `=destroy`(x: Obj) = inc destroyed

template check(call: untyped; expected: int) =
  destroyed = 0
  call
  doAssert destroyed == expected, astToStr(call) & ": " & $destroyed

proc fill(s: var O) = s = O()

proc viaVarParam(cond: bool) =
  var s: O
  if cond:
    s.fill()
  s = nil

proc viaSwap(cond: bool) =
  var s: O
  if cond:
    var t = O()
    swap(s, t)
  s = nil

proc viaCase(x: int) =
  var s: O
  case x
  of 0: discard
  of 1: s.fill()
  else: s = nil
  s = O()

proc viaLoop(n: int) =
  var s: O
  for i in 0 ..< n:
    s.fill()
  s = nil

proc viaTry() =
  var s: O
  try:
    s.fill()
    raise newException(ValueError, "")
  except ValueError:
    discard
  s = nil

proc viaField(cond: bool) =
  var s: Pair
  if cond:
    s.a = O()
  s = Pair()

proc viaIndex(cond: bool) =
  var s: array[2, O]
  if cond:
    s[1] = O()
  s = default(array[2, O])

proc viaResult(cond: bool): O =
  if cond:
    result.fill()
  result = nil

proc noUse(cond: bool) =
  var s: O
  if cond:
    discard
  s = O()

check viaVarParam(true), 1
check viaVarParam(false), 0
check viaSwap(true), 1
check viaCase(0), 1
check viaCase(1), 2
check viaLoop(0), 0
check viaLoop(3), 3
check viaTry(), 1
check viaField(true), 1
check viaIndex(true), 1
check (discard viaResult(true)), 1
check noUse(true), 1

proc exceptReturn(): Pair = # bug #27125
  try:
    result.a = O()
    raise newException(ValueError, "")
  except ValueError:
    return Pair()

proc exceptAssign(): Pair =
  try:
    result.a = O()
    raise newException(ValueError, "")
  except ValueError:
    result = Pair()

check (discard exceptReturn()), 1
check (discard exceptAssign()), 1

proc strings(cond: bool) =
  var s: seq[int]
  if cond:
    s.add 1
  s = @[9]

strings(true)
let before = getOccupiedMem()
for i in 1 .. 1000:
  strings(true)
doAssert getOccupiedMem() == before
