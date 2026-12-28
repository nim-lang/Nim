discard """
  targets: "js"
"""

var slot = 7
var trace = ""
proc getSlot(): lent int =
  trace.add 'g'
  slot
let p = addr getSlot()
doAssert p == addr slot
doAssert trace == "g"
doAssert p[] == 7

type E = enum aa, bb
var b = true
var f = 7.5
var e = bb
proc getBool(): lent bool = b
proc getFloat(): lent float = f
proc getEnum(): lent E = e
doAssert addr(getBool()) == addr b
doAssert addr(getFloat()) == addr f
doAssert addr(getEnum()) == addr e
