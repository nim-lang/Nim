discard """
  targets: "cpp"
  disabled: "windows"
  matrix: "--mm:orc -d:release -d:useMalloc; --mm:arc -d:release -d:useMalloc"
  output: '''
caught 0
caught 1
caught 2
caught 0
caught 1
caught 2
destroyed 6
'''
"""

# bug #26864: with g++ at -O1+, the `result` that the callee destroys before
# rethrowing could be the caller's destination (NRVO + return slot
# optimization), which the caller destroyed again: a double free.
# Disabled on Windows: the `decode2` part crashes there with MinGW, for a
# reason not yet understood.

type
  Inner = object
    values: seq[int32]
  Obj = object
    has: bool
    v: Inner
  MyError = object of CatchableError

proc fail(v: var Inner) =
  raise newException(MyError, "boom")

proc decode(): Obj =
  result = Obj(has: true, v: Inner(values: @[1'i32]))
  fail(result.v)

for i in 0 ..< 3:
  try:
    discard decode()
  except MyError:
    echo "caught ", i

# A type that is returned by value, with a hook that frees memory:
var destroyed = 0

type
  Buf = object
    p: ptr int
  Obj2 = object
    has: bool
    v: Buf

proc `=destroy`(b: Buf) =
  if b.p != nil:
    inc destroyed
    dealloc(b.p)
proc `=copy`(a: var Buf; b: Buf) {.error.}

proc fail2(v: var Buf) =
  raise newException(MyError, "boom")

proc decode2(): Obj2 =
  result = Obj2(has: true, v: Buf(p: create(int)))
  fail2(result.v)

for i in 0 ..< 3:
  try:
    let x = decode2()
    doAssert x.has
  except MyError:
    echo "caught ", i

for i in 0 ..< 3:
  try:
    discard decode2()
  except MyError:
    discard

echo "destroyed ", destroyed
