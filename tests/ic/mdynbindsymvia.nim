import std/macros
import mdynbindsym

template viaTempl*(x: untyped): untyped = callIt("helper", x)

macro viaCtProc*(x: untyped): untyped =
  result = newCall(lookup("helper"), x)
