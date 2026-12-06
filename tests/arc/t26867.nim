discard """
  matrix: "--mm:orc --reportLargeStackObjects:100000 --warningAsError:LargeStackObject; --mm:orc -d:release --reportLargeStackObjects:100000 --warningAsError:LargeStackObject; --mm:arc -d:useMalloc --reportLargeStackObjects:100000 --warningAsError:LargeStackObject"
  output: '''
3 @[1, 2]
3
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

# `=destroy(b)` before the construction cannot free `a`

type
  A = object
    data: array[16 * 1024 * 1024, byte]
  B = object
    data: array[16 * 1024 * 1024, byte]
    s: seq[int]

proc f(a: A, b: var B) =
  b = B(data: a.data)

let
  a = new A
  b = new B
a.data[9] = 3
b.s = @[7]
f(a[], b[])
doAssert b.s.len == 0
echo b.data[9]

# the value lives in memory that `=destroy(dest)` frees: it must be read first

type
  Small = object
    data: array[8, int]
  D = object
    data: array[8, int]
    s: seq[Small]

proc g(a: Small, d: var D) =
  d = D(data: a.data)

var d = D(s: @[Small(data: [1, 2, 3, 4, 5, 6, 7, 8])])
g(d.s[0], d)
doAssert d.data == [1, 2, 3, 4, 5, 6, 7, 8]
doAssert d.s.len == 0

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
