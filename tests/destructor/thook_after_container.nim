discard """
  matrix: "--mm:orc; --mm:arc; --mm:refc"
"""

# a hook declared after the types that contain its type applies to them too
# (#26814)

import std/typetraits

var log: seq[string] = @[]

template check(expected: seq[string]; body: untyped) =
  log.setLen 0
  body
  doAssert log == expected, $log

type
  Handle = object
    id: int
  Holder = object
    handle: Handle

proc `=destroy`(x: Handle) =
  if x.id != 0: {.cast(raises: []).}: log.add "destroy " & $x.id

static: doAssert not supportsCopyMem(Holder)

proc shrinkSeq =
  var s = @[Holder(handle: Handle(id: 1)), Holder(handle: Handle(id: 2))]
  s.setLen(1)
  log.add "after setLen"

when defined(gcDestructors):
  # `setLen` does not destroy the elements it removes for --mm:refc
  check @["destroy 2", "after setLen", "destroy 1"]:
    shrinkSeq()

type
  Outer = object
    inner: Inner
  Inner = object
    c: Copied
  Copied = object
    x: int
  Pair = tuple[c: Copied]
  Arr = array[2, Copied]
  InSeq = object
    s: seq[Copied]
  Variant = object
    case k: bool
    of true: c: Copied
    of false: i: int
  Box[T] = object
    t: T
  InBox = object
    b: Box[Copied]
  Base = object of RootObj
    x: int
  Derived = object of Base
    y: int

proc `=copy`(a: var Copied; b: Copied) = a.x = b.x + 100
proc `=copy`(a: var Base; b: Base) = a.x = b.x + 100

type Plain = object
  a: array[2, tuple[x: int, y: float]]

static:
  doAssert not supportsCopyMem(Copied)
  doAssert not supportsCopyMem(Outer)
  doAssert not supportsCopyMem(Pair)
  doAssert not supportsCopyMem(Arr)
  doAssert not supportsCopyMem(InSeq)
  doAssert not supportsCopyMem(Variant)
  doAssert not supportsCopyMem(InBox)
  doAssert not supportsCopyMem(Derived)
  doAssert supportsCopyMem(Plain)

proc copies =
  let nested = Outer(inner: Inner(c: Copied(x: 1)))
  var nested2 = nested
  nested2.inner.c.x += 1
  doAssert (nested.inner.c.x, nested2.inner.c.x) == (1, 102)

  let pair: Pair = (c: Copied(x: 1))
  var pair2 = pair
  pair2.c.x += 1
  doAssert (pair.c.x, pair2.c.x) == (1, 102)

  let arr: Arr = [Copied(x: 1), Copied(x: 2)]
  var arr2 = arr
  arr2[1].x += 1
  doAssert (arr[1].x, arr2[1].x) == (2, 103)

  let inSeq = InSeq(s: @[Copied(x: 1)])
  var inSeq2 = inSeq
  inSeq2.s[0].x += 1
  doAssert (inSeq.s[0].x, inSeq2.s[0].x) == (1, 102)

  let variant = Variant(k: true, c: Copied(x: 1))
  var variant2 = variant
  variant2.c.x += 1
  doAssert (variant.c.x, variant2.c.x) == (1, 102)

  let inBox = InBox(b: Box[Copied](t: Copied(x: 1)))
  var inBox2 = inBox
  inBox2.b.t.x += 1
  doAssert (inBox.b.t.x, inBox2.b.t.x) == (1, 102)

  let derived = Derived(x: 1, y: 5)
  var derived2 = derived
  derived2.y += 1
  doAssert (derived.x, derived2.x, derived2.y) == (1, 101, 6)
copies()

# the instances of a generic can be older than its hook
type
  Gen[T] = object
    x: T
  HasGen = object
    g: Gen[int]
    s: seq[Gen[string]]

proc `=destroy`[T](g: Gen[T]) =
  {.cast(raises: []).}: log.add "destroy " & $g.x

static: doAssert not supportsCopyMem(HasGen)

proc generics =
  let h = HasGen(g: Gen[int](x: 1), s: @[Gen[string](x: "a")])
  log.add $h.g.x & $h.s.len

check @["11", "destroy a", "destroy 1"]:
  generics()

# a type that contains itself via a seq
var alive = 0
type
  Counted = object
    x: int
  DNode = distinct Node
  Node = object
    kids: seq[Node]
    pairs: seq[(int, Node)]
    dists: seq[DNode]
    c: Counted

proc `=destroy`(c: Counted) =
  if c.x != 0: dec alive
proc `=copy`(a: var Counted; b: Counted) =
  `=destroy`(a)
  a.x = b.x
  if b.x != 0: inc alive

proc newNode(kids: sink seq[Node] = @[]): Node =
  inc alive
  Node(c: Counted(x: 1), kids: kids)

proc recursive =
  var a = newNode(@[newNode(), newNode(@[newNode()])])
  a.pairs.add (1, newNode())
  a.dists.add DNode(newNode())
  var b = a
  doAssert b.kids[1].kids[0].c.x == 1
  doAssert alive >= 6
recursive()
doAssert alive == 0, $alive
