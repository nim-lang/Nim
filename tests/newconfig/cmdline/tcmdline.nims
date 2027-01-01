import std/[cmdline, parseopt]

let params = commandLineParams()
doAssert initOptParser().remainingArgs == params
# `paramStr` still is the raw command line:
doAssert paramCount() > params.len
echo params
