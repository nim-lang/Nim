discard """
  matrix: "--mm:arc -d:useMalloc --reportLargeStackObjects:1000000 --warningAsError:LargeStackObject:on; --mm:orc --reportLargeStackObjects:1000000 --warningAsError:LargeStackObject:on; --mm:refc --reportLargeStackObjects:1000000 --warningAsError:LargeStackObject:on"
  output: "done"
"""

# bug #26565: no stack temporaries for `x[] = move(r[])` with globals, for
# `r[] = f()` with a fresh local `r` and for the result of a `.noinline` proc.

type
  Big = object
    d: array[8 * 1024 * 1024, byte]
    s: seq[int]
  Holder = object
    x: int
    big: Big
  Plain = object
    d: array[8 * 1024 * 1024, byte]

proc f(): Big =
  result.d[5] = 7
  result.s = @[1, 2]

proc noinl(): Big {.noinline.} =
  result.s = @[3]

proc plain(): Plain {.noinline.} =
  result.d[9] = 4

let r = new Big
let x = new Big
r.s = @[1]
r.d[3] = 9
x.s = @[5]
x[] = move(r[])
doAssert x.s == @[1] and x.d[3] == 9
when not defined(gcRefc):
  doAssert r.s.len == 0 and r.d[3] == 0

proc freshCalls() =
  let a = new Big
  a[] = f()
  doAssert a.d[5] == 7 and a.s == @[1, 2]
  let b = new Holder
  b.big = f()
  doAssert b.big.d[5] == 7 and b.big.s == @[1, 2]
  let c = new Big
  c[] = noinl()
  doAssert c.s == @[3]
  let d = new Plain
  d[] = plain()
  doAssert d.d[9] == 4
proc raisingCallee(fail: bool): Big =
  result.s = @[4]
  if fail: raise newException(ValueError, "")

proc freshRaising(fail: bool) =
  let a = new Big
  a[] = raisingCallee(fail)
  doAssert a.s == @[4]

freshCalls()
freshRaising(false)
try: freshRaising(true)
except ValueError: discard

# --- semantics, with small values ---

type
  Pair = object
    a, b: seq[int]
  Tracked = object
    id: int
  Node = object
    t: Tracked
    s: seq[int]

var destroyed: seq[int]
proc `=destroy`(t: var Tracked) =
  if t.id != 0: destroyed.add t.id
proc `=copy`(d: var Tracked; s: Tracked) {.error.}

var g1 = Pair(a: @[1], b: @[2])
var gr: ref Pair = (ref Pair)(a: @[1], b: @[2])
var gq = gr

proc moveFromGlobal(d: var Pair) = d = move(g1)

proc globalMoves() =
  # `d` is `g1` itself: a self move leaves the value alone
  moveFromGlobal(g1)
  when not defined(gcRefc):
    doAssert g1.a == @[1] and g1.b == @[2]
  g1 = Pair(a: @[1], b: @[2])
  var other = Pair(a: @[3])
  moveFromGlobal(other)
  doAssert other.a == @[1] and other.b == @[2]
  when not defined(gcRefc):
    doAssert g1.a.len == 0
    # two globals for the same object
    gq[] = move(gr[])
    doAssert gr.a == @[1] and gr.b == @[2]
globalMoves()

proc mk(id: int; fail = false): Node =
  result = Node(t: Tracked(id: id), s: @[id])
  if fail: raise newException(ValueError, "fail")

proc overwriteConstructed() =
  # the old value is destroyed exactly once
  let n = (ref Node)(t: Tracked(id: 1), s: @[1, 1])
  n[] = mk(2)
  doAssert n.t.id == 2 and n.s == @[2]

proc raising() =
  # as above, but the callee raises: no double free of the old value
  let n = (ref Node)(t: Tracked(id: 3), s: @[3, 3])
  n[] = mk(4, fail = true)

when not defined(gcRefc):
  overwriteConstructed()
  doAssert destroyed == @[1, 2], $destroyed
  destroyed.setLen 0
  try: raising()
  except ValueError: discard
  doAssert destroyed.len > 0 and destroyed[0] == 3
  var count = 0
  for d in destroyed:
    if d == 3: inc count
  doAssert count == 1, $destroyed

echo "done"
