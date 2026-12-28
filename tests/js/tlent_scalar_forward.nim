discard """
  targets: "js"
"""

var a = [7, 11]
var trace = ""
proc index(): int =
  trace.add 'i'
  1
proc getElement(): lent int =
  trace.add 'g'
  a[index()]
let p = addr getElement()
doAssert p == addr a[1]
doAssert p[] == 11
doAssert trace == "gi"

var slot = 7
proc inner(): lent int = slot
proc outer(): lent int = inner()
doAssert addr(outer()) == addr slot
doAssert outer() == 7

type Callback = proc(): lent int {.closure.}
let callback: Callback = inner
doAssert addr(callback()) == addr slot
doAssert callback() == 7
