discard """
  matrix: "--mm:orc --reportLargeStackObjects:1000000 --warningAsError:LargeStackObject:on; --mm:arc -d:useMalloc --reportLargeStackObjects:1000000 --warningAsError:LargeStackObject:on"
  output: '''
true
@[1, 2]
false
@[3]
abc
destroy Res 7
true
3
inner @[5]
destroyed 1
'''
"""

# bug #26416: the `=copy` of a case object must not keep the whole old
# value in a stack temporary, only the fields that need to be destroyed.
type
  Big = object
    case kind: bool
    of false:
      s: seq[int]
    of true:
      data: array[16 * 1024 * 1024, byte]

block:
  let
    a = new Big
    b = (ref Big)(kind: true)
  a[] = b[]
  echo a.kind
  let c = (ref Big)(kind: false, s: @[1, 2])
  a[] = c[]
  echo a.s
  b[] = a[]
  echo b.kind

# nested case objects, a nested object field and inheritance:
type
  Res = object
    id: int
  Inner = object
    s: seq[int]
    data: array[4 * 1024 * 1024, byte]
  Base {.inheritable.} = object
    name: string
  Nested = object of Base
    case k: range[0..2]
    of 0:
      case sub: bool
      of false: x: seq[int]
      of true: y: string
    of 1:
      inner: Inner
    of 2:
      res: Res
    more: array[4 * 1024 * 1024, byte]

proc `=destroy`(r: Res) =
  if r.id != 0: echo "destroy Res ", r.id

block:
  let a = (ref Nested)(k: 0, sub: false, x: @[3], name: "abc")
  let b = (ref Nested)(k: 0, sub: true, y: "xyz")
  b[] = a[]
  echo b.x
  echo b.name
  let c = (ref Nested)(k: 2, res: Res(id: 7))
  c[] = a[]
  echo c.sub == false
  let d = (ref Nested)(k: 1, inner: Inner(s: @[5]))
  a[] = d[]
  echo a.k + 2
  echo "inner ", a.inner.s

# the source is reachable only through the destination:
type
  Node = object
    case leaf: bool
    of true: val: int
    of false: kids: seq[Node]
    tag: Tag
  Tag = object
    id: int

proc `=destroy`(t: Tag) =
  if t.id != 0: echo "destroyed ", t.id

proc `=copy`(a: var Tag; b: Tag) =
  a.id = b.id

block:
  var n = Node(leaf: false, kids: @[Node(leaf: true, val: 1, tag: Tag(id: 1))])
  n = n.kids[0]
  doAssert n.leaf and n.val == 1
  n.tag.id = 0
