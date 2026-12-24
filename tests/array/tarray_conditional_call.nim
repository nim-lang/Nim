discard """
  targets: "c cpp js"
  matrix: "--mm:refc; --mm:arc; --mm:orc"
"""

var a = [7, 13]
var trace = ""
proc first(): int {.noinline.} =
  trace.add 'a'
  9
proc readA(): int {.noinline.} =
  trace.add 'b'
  a[0]
proc readOther(): int {.noinline.} =
  trace.add 'c'
  19
proc cond(ok: bool): bool {.noinline.} =
  trace.add 'q'
  ok
a = [9, (if cond(true): readA() else: readOther()) + 2]
doAssert a == [9, 9]
doAssert trace == "qb"
a = [7, 13]
trace = ""
a = [9, (if cond(false): readA() else: readOther()) + 2]
doAssert a == [9, 21]
doAssert trace == "qc"
