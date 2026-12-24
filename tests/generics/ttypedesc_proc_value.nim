discard """
  targets: "c cpp js"
"""

type
  Sig[T] = proc(t: typedesc[T]): int {.nimcall.}
  IntAlias = int
  Strong = distinct int

proc onlyInt(t: typedesc[int]): int = 7
proc choose(t: typedesc[int]): int = 7
proc choose(t: typedesc[string]): int = 12
proc choose(t: int): int = 99

let single: Sig[int] = onlyInt
let first: Sig[IntAlias] = choose
let second: proc(t: typedesc[string]): int {.nimcall.} = choose
let copied: Sig[int] = first
let explicit: Sig[int] = onlyInt[int]
doAssert single(int) == 7
doAssert first(IntAlias) == 7
doAssert second(string) == 12
doAssert copied(int) == 7
doAssert explicit(int) == 7

static:
  doAssert not compiles(block:
    let wrong: Sig[float] = choose
    discard wrong)
  doAssert not compiles(block:
    let wrong: Sig[Strong] = choose
    discard wrong)
  doAssert not compiles(block:
    let wrong: Sig[int] = second
    discard wrong)
  doAssert not compiles(block:
    let wrong: proc(t: typedesc[int]): int {.cdecl.} = choose
    discard wrong)
  type ClosureSig[T] = proc(t: typedesc[T]): int {.closure.}
  doAssert not compiles(block:
    let crossConvention: ClosureSig[int] = choose
    discard crossConvention)
  doAssert not compiles(block:
    let captured = 7
    proc withEnvironment(t: typedesc[int]): int {.closure.} = captured
    let closureValue: ClosureSig[int] = withEnvironment
    discard closureValue)
