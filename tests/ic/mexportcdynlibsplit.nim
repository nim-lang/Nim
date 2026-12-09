let kExported* {.exportc, dynlib.} = 3.cint
var vExported* {.exportc, dynlib.}: cint = 7
var tExported* {.exportc, dynlib, threadvar.}: cint

proc p1*(x: cint): cint {.exportc, dynlib.} = x + kExported + vExported
proc p2*(x: cint): cint {.exportc, dynlib.} = x * kExported + tExported
