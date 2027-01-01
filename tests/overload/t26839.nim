discard """
  output: '''
10
10
10
10
1
-1
7
8
'''
"""

# bug #26839: in a generic body `v[0]` must use the builtin subscript of a
# seq/array, not a `[]` of a converter's target type

type
  Wrapped = distinct seq[int]
  WrappedArr = distinct array[3, int]

converter toWrapped(x: seq[int]): Wrapped = Wrapped(x)
converter toWrappedArr(x: array[3, int]): WrappedArr = WrappedArr(x)

proc `[]`(x: Wrapped, i: int): int = -1
proc `[]`(x: WrappedArr, i: int): int = -1

proc plain(v: seq[int]): int = v[0]
proc generic[T](v: seq[T]): T = v[0]
proc genericArr[T](v: array[3, T]): T = v[0]
proc first[T](v: var seq[T]): ptr T = addr v[0]

var s = @[10, 20, 30]
echo s[0]
echo plain(s)
echo generic(s)
echo genericArr([10, 20, 30])
first(s)[] = 1
echo s[0]

# an overload for the type itself is still found:
proc viaWrapped[T](v: T): int = v[0]
echo viaWrapped(Wrapped(@[1]))

# `[]=` in generic bodies:
proc setFirst[T](v: var seq[T]; x: T) = v[0] = x
proc setFirstArr[T](v: var array[3, T]; x: T) = v[0] = x
setFirst(s, 7)
echo s[0]
var a = [1, 2, 3]
setFirstArr(a, 8)
echo a[0]

# the index type of an array can be narrower than `int`:
proc at[I, T](a: var array[I, T]; i: I): ptr T = addr a[i]
const N: cint = 4
var narrow: array[N, int] = [1, 2, 3, 4]
doAssert narrow[1 .. 2] == @[2, 3]
doAssert narrow[^1] == 4
template sub(a, i: untyped): untyped = a[i]
let second = 1.cint
doAssert sub(narrow, second) == 2
at(narrow, 2)[] = 7
doAssert narrow[2] == 7
