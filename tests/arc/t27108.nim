discard """
  matrix: "--mm:orc; --mm:arc"
"""

# bug #27108; an element of an unpacked tuple that is not used afterwards
# was never destroyed

type
  Resource = object
    id: int
  Base = ref object of RootObj
    res: Resource
  Derived = ref object of Base

var created, destroyed = 0

proc `=destroy`(x: Resource) =
  if x.id != 0: inc destroyed

proc `=wasMoved`(x: var Resource) =
  x.id = 0

proc `=copy`(dest: var Resource; src: Resource) =
  if src.id != 0: inc created
  let id = src.id
  `=destroy`(dest)
  dest.id = id

proc create(): Resource =
  inc created
  Resource(id: created)

proc pair(): (int, Resource) = (1, create())
proc resources(): (Resource, Resource) = (create(), create())
proc nested(): (int, (Resource, Resource)) = (1, resources())

iterator items1(): (int, Resource) =
  yield pair()

iterator items2(): (int, (Resource, Resource)) =
  yield nested()

iterator items3(x: (int, Resource)): int =
  yield x[0]

template check(body: untyped) =
  block:
    created = 0
    destroyed = 0
    proc test() {.gensym.} = body
    test()
    doAssert created > 0
    doAssert created == destroyed, $created & " created, " & $destroyed & " destroyed"

check:
  var a: int
  (a, _) = pair()

check:
  (_, _) = resources()

check: # a named variable that is not read
  var a: int
  var b: Resource
  (a, b) = pair()

check: # a named variable that is read
  var a: int
  var b: Resource
  (a, b) = pair()
  doAssert b.id == 1

check:
  var a: int
  if created == 0:
    (a, _) = pair()

check:
  var a: int
  for i in 1..3:
    (a, _) = pair()

check:
  var a: int
  (a, _) = nested()

check:
  var a: int
  var b: Resource
  (a, (b, _)) = nested()

check: # the unpacked tuple keeps its elements
  let t = pair()
  var a: int
  (a, _) = t
  doAssert t[1].id == 1

check:
  var a: int
  try:
    (a, _) = pair()
    raise newException(ValueError, "")
  except ValueError:
    discard

check:
  let (a, _) = pair()
  doAssert a == 1

check:
  for (a, _) in items1():
    doAssert a == 1

check:
  for a, b in items1():
    doAssert a == 1

check:
  for a, (b, _) in items2():
    doAssert a == 1

check: # a tuple argument of an inline iterator
  for a in items3(pair()):
    doAssert a == 1

proc derived(): (int, Derived) = (1, Derived(res: create()))

check: # with a conversion
  var a: int
  var b: Base
  (a, b) = derived()
