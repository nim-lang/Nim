## tests for -d:checkAbi with imported procs, see `addProcAbiCheck`

const h = "mprocabi.h"

type
  LongInt = (when sizeof(clong) == 8: int64 else: int32)
  Color {.size: sizeof(cint).} = enum red, green
  Handle {.importc: "handle", header: h.} = int
  WrongSize {.importc: "int", nodecl.} = int64
  Pair {.importc: "pair", header: h.} = object
    a, b: cint
  Callback = proc (a: cint): cint {.cdecl.}

block: # same size and class
  proc takeInt(a: cint): cint {.importc, header: h.}
  proc takeUnsigned(a: int32): cint {.importc, header: h.}
  proc takeLong(a: LongInt): cint {.importc, header: h.}
  proc takeLongLong(a: int64): cint {.importc, header: h.}
  proc takeSize(a: int): cint {.importc, header: h.}
  proc takePtrdiff(a: int): cint {.importc, header: h.}
  proc takeChar(a: char): cint {.importc, header: h.}
  proc takeBool(a: bool): cint {.importc: "takeChar", header: h.}
  proc takeFloat(a: float32): cint {.importc, header: h.}
  proc takeDouble(a: float): cint {.importc, header: h.}
  proc takePositive(a: int32): cint {.importc, header: h.}
  doAssert takeInt(1) == 1
  doAssert takeUnsigned(2) == 2
  doAssert takeLong(3) == 3
  doAssert takeLongLong(4) == 4
  doAssert takeSize(5) == 5
  doAssert takePtrdiff(6) == 6
  doAssert takeChar('a') == 97
  doAssert takeBool(true) == 1
  doAssert takeFloat(8.0) == 8
  doAssert takeDouble(9.0) == 9
  doAssert takePositive(10) == 10

  when not defined(cpp): # C++ has no implicit conversion to enums
    proc takeEnum(a: Color): cint {.importc, header: h.}
    proc takeEnumInt(a: cint): cint {.importc: "takeEnum", header: h.}
    doAssert takeEnum(green) == 1
    doAssert takeEnumInt(1) == 1

  proc takeVoidPtr(a: var cint): cint {.importc, header: h.}
  proc takeConstPtr(a: ptr cint): cint {.importc, header: h.}
  proc takeStr(a: cstring): cint {.importc, header: h.}
  proc takeHandle(a: Handle): cint {.importc, header: h.}
  proc takeCallback(a: Callback): cint {.importc, header: h.}
  proc takePair(a: Pair): cint {.importc, header: h.}
  proc takeArray(a: openArray[cint]): cint {.importc, header: h.}
  proc takeMany(a: cint, b: int64, c: float, d: cstring, e: int16): cint {.importc, header: h.}
  proc callback(a: cint): cint {.cdecl.} = a
  var x = 10.cint
  var handle: Handle
  doAssert takeVoidPtr(x) == 10
  doAssert takeConstPtr(addr x) == 10
  doAssert takeStr("a") == 97
  doAssert takeHandle(handle) == 0
  doAssert takeCallback(callback) == 7
  doAssert takePair(Pair(a: 1, b: 2)) == 3
  doAssert takeArray([1.cint, 2, 3]) == 3
  doAssert takeMany(1, 2, 3.0, "a", 4) == 107

block: # not checked
  proc takeVariadic(n: int64, a: cint): cint {.importc, header: h.}
  proc takeVarargs(n: int64): cint {.importc: "takeInt", header: h, varargs.}
  proc takeMacro(a: int64): cint {.importc, header: h.}
  proc takeWrongSize(a: WrongSize): cint {.importc: "takeInt", header: h.}
  doAssert takeVariadic(1, 2) == 2
  doAssert takeVarargs(3) == 3
  doAssert takeMacro(4) == 4
  doAssert takeWrongSize(5) == 5 # passes a C `int`

when defined(caseBad):
  proc badInt(a: int64): cint {.importc: "takeInt", header: h.}
  proc badLongLong(a: cint): cint {.importc: "takeLongLong", header: h.}
  proc badChar(a: cint): cint {.importc: "takeChar", header: h.}
  proc badFloat(a: cint): cint {.importc: "takeFloat", header: h.}
  proc badDouble(a: int64): cint {.importc: "takeDouble", header: h.}
  proc badIntClass(a: float32): cint {.importc: "takeInt", header: h.}
  proc badArray(a: ptr cint, len: int8): cint {.importc: "takeArray", header: h.}
  proc badMany(a: cint, b: int64, c: float, d: cstring, e: cint): cint {.
    importc: "takeMany", header: h.}
  proc badSix(a, b, c, d, e, f: int64): cint {.importc: "takeSix", header: h.}
  doAssert badInt(1) == 1
  doAssert badLongLong(1) == 1
  doAssert badChar(1) == 1
  doAssert badFloat(1) == 1
  doAssert badDouble(1) == 1
  doAssert badIntClass(1.0) == 1
  var y = 1.cint
  doAssert badArray(addr y, 1) == 1
  doAssert badMany(1, 2, 3.0, "a", 4) == 107
  doAssert badSix(1, 2, 3, 4, 5, 6) == 21
