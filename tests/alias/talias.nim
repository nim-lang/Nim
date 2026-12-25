# Test the alias analysis

type
  TAnalysisResult* = enum
    arNo, arMaybe, arYes

proc isPartOf*[S, T](a: S, b: T): TAnalysisResult {.
  magic: "IsPartOf", noSideEffect.}
  ## not yet exported properly.

template compileTimeAssert(cond) =
  when not cond:
    {.compile: "is false: " & astToStr(cond).}

template `<|` (a, b) =
  compileTimeAssert isPartOf(a, b) == arYes

template `!<|` (a, b) =
  compileTimeAssert isPartOf(a, b) == arNo

template `?<|` (a, b) =
  compileTimeAssert isPartOf(a, b) == arMaybe

type
  TA {.inheritable.} = object
  TC = object of TA
    arr: array[0..3, int]
    le, ri: ref TC
    f: string
    c: char
    se: seq[TA]

proc p(param1, param2: TC, param3: var TC): TC =
  result = TC()
  var
    local: TC = default(TC)
    plocal: ptr TC = nil
    plocal2: ptr TA = nil

  local.arr <| local
  local.arr[0] <| local
  local.arr[2] !<| local.arr[1]

  plocal2[] ?<| local

  param1 ?<| param2
  local ?<| param3

  local.arr[0] !<| param1
  local.arr !<| param1
  local.le[] ?<| param1

  param1 !<| local.arr[0]
  param1 !<| local.arr
  param1 ?<| local.le[]

  result !<| local
  result <| result

  # a `let` is a location of its own, just like a `var`:
  let
    let1 = param1
    let2 = param1
    plet1: ptr TC = addr local
    plet2 = plet1

  let1 <| let1
  let1.arr <| let1
  let1 !<| let2
  let1.arr !<| let2
  let1 !<| param1
  param1 !<| let1
  let1 !<| local

  # but what a `let` points to can alias:
  plet1[] ?<| plet2[]
  plet1[] ?<| let1
  let1 ?<| param3

var
  a, b: int
  x: TC

a <| a
a !<| b

discard p(x, x, x)

