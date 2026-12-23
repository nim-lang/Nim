import std/macros

type Color* {.pure.} = enum red, green

proc over*(x: int): string = "dep " & $x   # `mdynbindsym` does not import it
proc depProc*(x: int): int = x + 100

template defCallTempl*() =
  # the macro belongs to the module that expands the template
  macro callTempl*(name: static string; x: untyped): untyped =
    newCall(bindSym(name), x)
