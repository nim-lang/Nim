discard """
  targets: "c cpp js"
  matrix: "--mm:refc; --mm:arc; --mm:orc"
"""

var a = [7, 13]
var b = [3, 4]
proc readB(i: int): int {.noinline.} = b[0] + i
var flag = true
a = [9, (if flag: readB(1) else: readB(2))]
doAssert a == [9, 4]
flag = false
a = [9, (if flag: readB(1) else: readB(2))]
doAssert a == [9, 5]
