discard """
  action: run
  targets: "c cpp"
  matrix: "--mm:refc --reportLargeStackObjects:1000000 --warningAsError:LargeStackObject; --mm:arc --reportLargeStackObjects:1000000 --warningAsError:LargeStackObject; --mm:orc --reportLargeStackObjects:1000000 --warningAsError:LargeStackObject"
"""

type Payload = array[8 * 1024 * 1024, byte]
var first, second: Payload
var dest: array[2, Payload]

proc borrow(): lent Payload {.noinline.} =
  second

proc assign() {.noinline.} =
  dest = [first, borrow()]

proc reload() {.noinline.} =
  dest = [dest[0], dest[1]]

proc clearAndShift() {.noinline.} =
  dest = [default(Payload), dest[0]]

first[0] = 11
second[0] = 13
assign()
reload()
doAssert dest[0][0] == 11
doAssert dest[1][0] == 13

clearAndShift()
doAssert dest[0][0] == 0
doAssert dest[1][0] == 11
