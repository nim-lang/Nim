import std/macros

proc depProc*(x: int): int = x + 100

template defCallTempl*() =
  # the macro belongs to the module that expands the template
  macro callTempl*(name: static string; x: untyped): untyped =
    newCall(bindSym(name), x)
