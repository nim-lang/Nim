discard """
  matrix: "--mm:orc; --mm:arc"
"""

# like thook_after_container, but the late hook is reached via a `ref`

var log: seq[string] = @[]

proc destroyed[T](x: T) =
  if x != default(T): {.cast(raises: []).}: log.add $x

block refOfHooked:
  type
    Ref = ref Copied
    Copied = object
      x: int

  proc `=copy`(a: var Copied; b: Copied) = a.x = b.x + 100
  proc `=destroy`(c: Copied) = destroyed c.x

  proc use =
    let a = Ref(x: 1)
    let b = a
    let c = b[]
    doAssert (b.x, c.x) == (1, 101)

  log.setLen 0
  use()
  doAssert log == @["101", "1"], $log

block refObject:
  type
    Node = ref object
      c: Copied
    Copied = object
      x: int

  proc `=copy`(a: var Copied; b: Copied) = a.x = b.x + 100
  proc `=destroy`(c: Copied) = destroyed c.x

  proc use =
    let a = Node(c: Copied(x: 1))
    let b = a
    let c = b[]
    doAssert (b.c.x, c.c.x) == (1, 101)

  log.setLen 0
  use()
  doAssert log == @["101", "1"], $log

block refsInContainer:
  # copying the container does not copy the objects
  type
    HasRefs = object
      s: seq[Node]
    Node = ref object
      c: Copied
    Copied = object
      x: int

  proc `=copy`(a: var Copied; b: Copied) = a.x = b.x + 100
  proc `=destroy`(c: Copied) = destroyed c.x

  proc use =
    let a = HasRefs(s: @[Node(c: Copied(x: 1)), Node(c: Copied(x: 2))])
    var b = a
    b.s.setLen 1
    doAssert (a.s[1].c.x, b.s[0].c.x) == (2, 1)

  log.setLen 0
  use()
  doAssert log == @["1", "2"], $log

block refInheritance:
  # destroyed via a `ref` of the base type
  type
    Base = ref object of RootObj
      b: Copied
    Mid = ref object of Base
    Derived = ref object of Mid
      d: Copied
    Copied = object
      x: int

  proc `=copy`(a: var Copied; b: Copied) = a.x = b.x + 100
  proc `=destroy`(c: Copied) = destroyed c.x

  proc use =
    let a: Base = Derived(b: Copied(x: 1), d: Copied(x: 2))
    doAssert a of Derived
    doAssert (a.b.x, Derived(a).d.x) == (1, 2)

  log.setLen 0
  use()
  doAssert log == @["2", "1"], $log

block refOfHookedBase:
  # the base object itself has the hook
  type
    Derived = ref object of Base
      y: int
    Base = object of RootObj
      x: int

  proc `=destroy`(b: Base) = destroyed b.x

  proc use =
    let a: ref Base = Derived(x: 1, y: 5)
    doAssert a of Derived

  log.setLen 0
  use()
  doAssert log == @["1"], $log

block refOfGeneric:
  type
    Gen[T] = object
      x: T
    HasRefs = object
      r: ref Gen[int]
      s: seq[ref Gen[float]]

  proc `=destroy`[T](g: Gen[T]) = destroyed g.x

  proc use =
    let a = HasRefs(r: (ref Gen[int])(x: 1), s: @[(ref Gen[float])(x: 2.0)])
    let b = a
    doAssert (b.r.x, b.s[0].x) == (1, 2.0)

  log.setLen 0
  use()
  doAssert log == @["2.0", "1"], $log

block genericRefObject:
  type
    Gen[T] = object
      x: T
    Node[T] = ref object
      next: Node[T]
      g: Gen[T]
    HasNode = object
      n: Node[int]

  proc `=copy`[T](a: var Gen[T]; b: Gen[T]) = a.x = b.x + 100
  proc `=destroy`[T](g: Gen[T]) = destroyed g.x

  proc use =
    let a = HasNode(n: Node[int](g: Gen[int](x: 1), next: Node[int](g: Gen[int](x: 2))))
    let b = a.n.next[]
    doAssert (a.n.next.g.x, b.g.x) == (2, 102)

  log.setLen 0
  use()
  doAssert log == @["102", "1", "2"], $log

block refOfGenericNode:
  # the object behind the `ref` has the hook
  type
    Node[T] = ref NodeObj[T]
    NodeObj[T] = object
      x: T
      next: Node[T]
    HasNode = object
      n: Node[int]

  proc `=destroy`[T](n: NodeObj[T]) =
    destroyed n.x
    `=destroy`(n.next)

  proc use =
    let a = HasNode(n: Node[int](x: 1, next: Node[int](x: 2)))
    doAssert a.n.next.x == 2

  log.setLen 0
  use()
  doAssert log == @["1", "2"], $log

block genericRefInheritance:
  type
    Gen[T] = object
      x: T
    Base[T] = ref object of RootObj
      g: Gen[T]
    Mid[T] = ref object of Base[T]
    Derived = ref object of Mid[int]
      f: Gen[float]

  proc `=destroy`[T](g: Gen[T]) = destroyed g.x

  proc use =
    let a: Base[int] = Derived(g: Gen[int](x: 1), f: Gen[float](x: 2.0))
    doAssert a of Derived

  log.setLen 0
  use()
  doAssert log == @["2.0", "1"], $log

block staticRefInheritance:
  type
    Gen[N: static int] = object
      x: array[N, int]
    Base[N: static int] = ref object of RootObj
      g: Gen[N]
    Derived = ref object of Base[2]

  proc `=destroy`[N](g: Gen[N]) = destroyed g.x

  proc use =
    let a: Base[2] = Derived(g: Gen[2](x: [1, 2]))
    doAssert a of Derived

  log.setLen 0
  use()
  doAssert log == @["[1, 2]"], $log

when defined(gcOrc):
  block cycle:
    type
      Gen[T] = object
        x: T
      Node[T] = ref object
        next: Node[T]
        g: Gen[T]

    proc `=destroy`[T](g: Gen[T]) = destroyed g.x

    proc use =
      let a = Node[int](g: Gen[int](x: 1))
      a.next = Node[int](g: Gen[int](x: 2), next: a)

    GC_fullCollect()
    log.setLen 0
    use()
    GC_fullCollect()
    doAssert log == @["1", "2"], $log
