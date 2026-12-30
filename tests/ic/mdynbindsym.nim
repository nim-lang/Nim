import std/macros
from mdynbindsymdep import depProc, defCallTempl, Color
import mdynbindsymdep2 {.all.} except over
from mdynbindsymdep3 import merged1
from mdynbindsymdep3 import merged2   # merged with the import above
export depProc
{.experimental: "dynamicBindSym".}

proc helper(x: int): int = x * 2
proc over(x: int): string = "int " & $x
proc over(x: string): string = "string " & x

proc lookup*(name: string): NimNode {.compileTime.} =
  # the routine that runs `bindSym` is not the macro
  bindSym(name)

proc lookupGeneric[T](name: string): NimNode {.compileTime.} =
  bindSym(name)

macro callIt*(name: static string; x: untyped): untyped =
  result = newCall(bindSym(name), x)

macro callOpen*(name: static string; x: untyped): untyped =
  let s = bindSym(name, brOpen)
  doAssert s.kind == nnkOpenSymChoice
  result = newCall(s, x)

macro viaProc*(name: static string; x: untyped): untyped =
  # `genSym` after the lookup
  let p = genSym(nskProc, "wrapper")
  let call = newCall(lookup(name), x)
  result = quote do:
    proc `p`(): int = `call`
    `p`()

macro symOf*(name: static string): untyped =
  result = bindSym(name)

macro viaGeneric*(name: static string; x: untyped): untyped =
  result = newCall(lookupGeneric[int](name), x)

macro callLocal*(x: untyped): untyped =
  result = newCall(bindSym("twice"), x)
  # declared after the call, in its scope
  template twice(a: int): int = a * 2

defCallTempl()

proc laterProc(x: int): int = x + 1000   # declared after the macros

# in the module itself, the lookup runs in the scope of the call
doAssert callIt("helper", 1) == 2
