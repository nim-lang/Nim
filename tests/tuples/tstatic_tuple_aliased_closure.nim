discard """
  targets: "c cpp js"
"""

type
  Operation = proc (a, b: int): int
  Holder[V: static[tuple[op: Operation]]] = object

proc sumValues(a, b: int): int {.nimcall.} = a + b

const packed: tuple[op: Operation] = (op: sumValues)
let holder = Holder[packed]()
let run = holder.V.op
doAssert run(3, 4) == 7
