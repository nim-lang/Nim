discard """
  description: '''IC defines an `{.exportc, dynlib.}` global once when its module is split into extra C files (#26891)'''
  output: '''15 11 10 8'''
"""

# `-d:icCPartBytes:1` is in `texportcdynlibsplit_temp.nim.cfg`.
type Kind = enum kA, kB

let
  kExported {.exportc, dynlib.} = Kind.kB.cint
var
  vExported {.exportc, dynlib.}: cint = 7
var
  tExported {.exportc, dynlib, threadvar.}: cint

proc p1(x: cint): cint {.exportc, dynlib.} = x + kExported + vExported + tExported + 1
proc p2(x: cint): cint {.exportc, dynlib.} = x * kExported + vExported + 2
proc p3(x: cint): cint {.exportc, dynlib.} = x - kExported + tExported + 3
proc p4(x: cint): cint {.exportc, dynlib.} = x div (kExported + 4)

tExported = 5
echo p1(1), " ", p2(2), " ", p3(3), " ", p4(40)
