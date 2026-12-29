discard """
  targets: "c cpp js"
"""

type
  TupleHolder[p: static[tuple]] = object
  ProcHolder[p: static[proc(a: int): int]] = object
  AutoHolder[p: static[auto]] = object

var a = TupleHolder[(proc(x: int): int = x + 1,)]()
var b = TupleHolder[(proc(x: int): int = x + 2,)]()
static:
  doAssert not (typeof(a) is typeof(b))
  doAssert not (typeof(b) is typeof(a))

doAssert a.p[0](3) == 4
doAssert b.p[0](3) == 5
let callA = a.p[0]
let callB = b.p[0]
doAssert callA(3) == 4
doAssert callB(3) == 5

proc increment(x: int): int = x + 1
var named1 = TupleHolder[(increment,)]()
var named2 = TupleHolder[(increment,)]()
static: doAssert typeof(named1) is typeof(named2)
doAssert named1.p[0](3) == 4
doAssert named2.p[0](3) == 4

var proc1 = ProcHolder[proc(x: int): int = x + 1]()
var proc2 = ProcHolder[proc(x: int): int = x + 2]()
doAssert proc1.p(3) == 4
doAssert proc2.p(3) == 5

var auto1 = AutoHolder[proc(x: int): int = x + 1]()
var auto2 = AutoHolder[proc(x: int): int = x + 2]()
doAssert auto1.p(3) == 4
doAssert auto2.p(3) == 5
