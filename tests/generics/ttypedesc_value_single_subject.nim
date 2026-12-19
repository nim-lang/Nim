discard """
  targets: "c cpp js"
"""

type Sig[T] = proc(t: typedesc[T]): int {.nimcall.}

proc descriptorValue[T](t: typedesc[T]): int =
  when T is int: 71
  else: 73

proc integerDescriptorValue[T: SomeInteger](t: typedesc[T]): int = 17
proc sharedDescriptorValue[T](a, b: typedesc[T]): int = 19

let one: Sig[int] = descriptorValue
let integer: proc(t: typedesc[int]): int {.nimcall.} = integerDescriptorValue
let pair: proc(a, b: typedesc[int]): int {.nimcall.} = sharedDescriptorValue
doAssert one(int) == 71
doAssert integer(int) == 17
doAssert pair(int, int) == 19

static:
  doAssert not compiles(block:
    let invalid: Sig[float] = integerDescriptorValue
    discard invalid)
  doAssert not compiles(block:
    let invalid: proc(a: typedesc[int]; b: typedesc[string]): int {.nimcall.} = sharedDescriptorValue
    discard invalid)
  doAssert not compiles(block:
    let invalid: proc(a: typedesc[int]): int {.cdecl.} = descriptorValue
    discard invalid)
