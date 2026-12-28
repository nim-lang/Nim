discard """
  targets: "js"
"""

proc getVar(x: var int): lent int = x
var value = 7
doAssert addr(getVar(value)) == addr value
doAssert getVar(value) == 7

proc getElement(x: openArray[int]): lent int = x[1]
var a = [7, 11]
doAssert addr(getElement(a)) == addr a[1]
doAssert getElement(a) == 11

proc getValue(x: int): lent int = x
doAssert getValue(value) == 7
doAssert getValue(value) + 1 == 8
