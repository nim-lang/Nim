discard """
  matrix: "--mm:orc; --mm:arc; --mm:refc"
"""

# bug #27199: `=dup` of a distinct type called the `=copy` of its base type,
# although the base type has its own `=dup`

var log: seq[string] = @[]

template check(expected: seq[string]; body: untyped) =
  log.setLen 0
  body
  doAssert log == expected, $log

type
  Hooked = object
    id: int

proc `=copy`(a: var Hooked; b: Hooked) =
  log.add "copy"
  a.id = b.id

proc `=dup`(a: Hooked): Hooked =
  log.add "dup"
  Hooked(id: a.id)

proc take[T](x: sink T) = discard

block: # the distinct type, also inside of other types
  type
    D = distinct Hooked
    E = distinct D
    G[T] = distinct Hooked

  let d = D(Hooked(id: 1))
  check @["dup"]: take(d)
  doAssert Hooked(d).id == 1

  let e = E(D(Hooked(id: 2)))
  check @["dup"]: take(e)
  doAssert Hooked(D(e)).id == 2

  let g = G[int](Hooked(id: 3))
  check @["dup"]: take(g)
  doAssert Hooked(g).id == 3

  let s = @[D(Hooked(id: 4))]
  check @["dup"]: take(s)
  doAssert Hooked(s[0]).id == 4

block: # a field whose type has no lifted hooks yet
  type
    D = distinct Hooked
    Holder = object
      d: D

  let h = Holder(d: D(Hooked(id: 1)))
  check @["dup"]: take(h)
  doAssert Hooked(h.d).id == 1

type
  OwnCopy = distinct Hooked
  OverOwnCopy = distinct OwnCopy
  OwnDup = distinct Hooked

proc `=copy`(a: var OwnCopy; b: OwnCopy) =
  log.add "own copy"
  Hooked(a).id = Hooked(b).id

proc `=dup`(a: OwnDup): OwnDup =
  log.add "own dup"
  OwnDup(Hooked(id: Hooked(a).id))

block: # the hooks of the distinct type itself win
  let a = OwnCopy(Hooked(id: 1))
  check @["own copy"]: take(a)
  doAssert Hooked(a).id == 1

  let b = OverOwnCopy(OwnCopy(Hooked(id: 2)))
  check @["own copy"]: take(b)
  doAssert Hooked(OwnCopy(b)).id == 2

  let c = OwnDup(Hooked(id: 3))
  check @["own dup"]: take(c)
  doAssert Hooked(c).id == 3

type
  NoCopy = object
    id: int

proc `=copy`(a: var NoCopy; b: NoCopy) {.error.}

proc `=dup`(a: NoCopy): NoCopy =
  log.add "dup"
  NoCopy(id: a.id)

block: # `=copy` is not available
  type D = distinct NoCopy

  let d = D(NoCopy(id: 1))
  check @["dup"]: take(d)
  doAssert NoCopy(d).id == 1
