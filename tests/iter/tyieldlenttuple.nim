discard """
  output: '''
@[((1, 2), "ab")]
(1, 2)
(1, 2)
1
(1, (2, 3))
'''
"""

# issue #27023: `lent` of a tuple type inside a yielded tuple

type
  Pair = (int, int)
  Named = tuple[a, b: int]
  Small = range[0..3]

var s = @[((1, 2), "a")]

iterator mixed[K, V](s: var seq[(K, V)]): (lent K, var V) =
  yield (s[0][0], s[0][1])
for k, v in mixed(s): v.add "b"
echo s

iterator second(s: seq[(Pair, string)]): (int, lent Pair) =
  yield (1, s[0][0])
for _, p in second(s): echo p

iterator namedFields(s: seq[(Pair, string)]): tuple[k: int, v: lent Pair] =
  yield (k: 1, v: s[0][0])
for _, p in namedFields(s): echo p

iterator toNamed(s: seq[(Pair, string)]): (int, lent Named) =
  yield (1, s[0][0])
for _, p in toNamed(s): echo p.a

iterator nested(s: seq[((int, Pair), string)]): (int, lent (int, Pair)) =
  yield (1, s[0][0])
for _, p in nested(@[((1, (2, 3)), "a")]): echo p

# the element is viewed, not copied:
iterator view(s: seq[(Pair, string)]): (int, lent Pair) =
  yield (1, s[0][0])
for _, p in view(s): doAssert unsafeAddr(p) == unsafeAddr(s[0][0])

# a tuple of ranges is still no l-value of a tuple of integers (#26775):
proc setPair(x: var Pair) = x = (100, 100)
var r: (Small, Small) = (Small(1), Small(1))
doAssert not compiles(setPair(Pair(r)))
