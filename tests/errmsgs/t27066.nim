discard """
  cmd: "nim check --hints:off $options $file"
  matrix: "--mm:orc; --mm:refc"
  action: "reject"
  nimout: '''
t27066.nim(22, 3) Error: illegal recursion in type 'Box'
t27066.nim(24, 3) Error: illegal recursion in type 'A'
t27066.nim(26, 3) Error: illegal recursion in type 'B'
t27066.nim(28, 3) Error: illegal recursion in type 'InTuple'
t27066.nim(30, 3) Error: illegal recursion in type 'InCase'
t27066.nim(35, 3) Error: illegal recursion in type 'Base'
t27066.nim(37, 3) Error: illegal recursion in type 'Derived'
t27066.nim(41, 3) Error: illegal recursion in type 'PtrDerived'
t27066.nim(43, 29) Error: 'b.other' cannot be assigned to
'''
"""

# bug #27066: `nim check` reported the recursion and then crashed as it lifted
# the hooks, or built the default value, of a type that contains itself.

type
  Box = object
    other: Box
  A = object
    b: B
  B = object
    a: A
  InTuple = object
    t: (int, InTuple)
  InCase = object
    case k: bool
    of true: other: InCase
    else: discard

  Base = object of RootObj
    d: Derived
  Derived = object of Base

  PtrBase = ptr object of RootObj
    d: PtrDerived
  PtrDerived = object of PtrBase

proc assignField(b: Box) = b.other = default(Box)

proc copies(a: A; t: InTuple; c: InCase; d: Base; p: PtrDerived) =
  var a2 = a
  var t2 = t
  var c2 = c
  var d2 = d
  var p2 = p
  discard (a2, t2, c2, d2, p2)

proc construct(b: var Box) =
  b = Box()

proc inSeq(s: seq[Box]) =
  var s2 = s
  s2.add default(Box)
  s2.setLen 0

proc inRef(): ref Box =
  result = new Box
  result[] = Box()
