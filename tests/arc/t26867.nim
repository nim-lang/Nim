discard """
  matrix: "--mm:orc --reportLargeStackObjects:100000 --warningAsError:LargeStackObject; --mm:orc -d:release --reportLargeStackObjects:100000 --warningAsError:LargeStackObject; --mm:arc -d:useMalloc --reportLargeStackObjects:100000 --warningAsError:LargeStackObject"
  output: '''
3 @[1, 2]
ok
'''
"""

# bug #26867: no stack copy of a large value with hooks in a constructor

type
  Big = object
    data: array[16 * 1024 * 1024, byte]
    s: seq[int]
  W = object
    a: Big

let x = new Big
x.data[5] = 3
x.s = @[1, 2]
let w = (ref W)(a: x[])
x.s.add 3
x.data[5] = 4
echo w.a.data[5], " ", w.a.s

# moving a `sink` parameter into a `ref` constructor; `exportc` generates the
# proc without a caller, which would need a 16 MiB argument
proc wrap(x: sink Big): ref W {.exportc: "wrap26867".} = (ref W)(a: x)

# the value lives in memory that `=destroy(dest)` frees: it must be read first.
# Through a `ref` this is a valid call. A non-ref parameter that points into
# memory that `dest` owns (`g(d.s[0], d)` for `proc g(a: Small, d: var D)`)
# violates the aliasing rules and is not supported: a temporary for it would
# cost every valid call a stack copy.

type
  R = ref object
    data: array[8, int]
  E = object
    data: array[8, int]
    r: R

proc h(r: R, e: var E) =
  e = E(data: r.data)

var e = E(r: R(data: [8, 7, 6, 5, 4, 3, 2, 1]))
h(e.r, e)
doAssert e.data == [8, 7, 6, 5, 4, 3, 2, 1]
echo "ok"
