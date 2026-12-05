discard """
  matrix: "--mm:refc --reportLargeStackObjects:100000 --warningAsError:LargeStackObject; --mm:orc --reportLargeStackObjects:100000 --warningAsError:LargeStackObject; --mm:orc -d:release --reportLargeStackObjects:100000 --warningAsError:LargeStackObject"
  output: '''
1
1
2
bad
ok
'''
"""

# bug #26835: no stack copy of a huge value produced by a `try` expression

type
  Points = array[4096, array[48, byte]]  # 192 KiB
  Res = object
    case ok: bool
    of true: val: Points
    of false: err: string

proc load(n: int): Points =
  if n < 0: raise newException(ValueError, "bad")
  result[0][0] = byte(n)

template err(R: type Res, x: untyped): R = R(ok: false, err: x)
template err(v: auto): auto = err(typeof(result), v)

proc parse(n: int): Res =
  try:
    Res(ok: true, val: load(n))
  except ValueError as e:
    err(e.msg)

proc parse2(n: int): Res =
  try:
    Res(ok: true, val: load(n))
  except ValueError as e:
    Res(ok: false, err: e.msg)

# globals, so that the callers do not need a `Res` on the stack either
var r1 = parse(1)
var r2 = parse2(1)
var r3 = parse(2)
var r4 = parse(-1)
echo r1.val[0][0]
echo r2.val[0][0]
echo r3.val[0][0]
echo r4.err

# a local (unlike `result`) is still protected against partial writes (#26712)

type
  Small = object
    a: int
    b: array[4, int]

proc mayRaise(n: int): array[4, int] =
  result[0] = 7
  if n < 0: raise newException(ValueError, "bad")

proc local(n: int) =
  var x = Small()
  try:
    x = Small(a: 1, b: mayRaise(n))
  except ValueError:
    doAssert x.a == 0 and x.b[0] == 0

local(-1)
echo "ok"
