import std/macros
import mdynbindsymdep
{.experimental: "dynamicBindSym".}

proc helper(x: int): int = x * 2
proc over(x: int): string = "int " & $x
proc over(x: string): string = "string " & x

proc lookup(name: string): NimNode {.compileTime.} =
  # the routine that runs `bindSym` is not the macro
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

defCallTempl()

# in the module itself, the lookup runs in the scope of the call
doAssert callIt("helper", 1) == 2
