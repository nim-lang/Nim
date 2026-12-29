discard """
  matrix: "--mm:orc; --mm:arc -d:release; --mm:refc --exceptions:goto; --exceptions:setjmp"
  output: '''
slice: IndexDefect
array slice: IndexDefect
conversion: ObjectConversionDefect
ref conversion: ObjectConversionDefect
discriminant: FieldDefect
'''
"""

# bug #27114: the caller went on after a check in a callee had failed

type
  A = object of RootObj
  B = object of A
    s: string
  RefA = ref object of RootObj
  RefB = ref object of RefA
    s: string
  Kind = enum ka, kb
  V = object
    case k: Kind
    of ka: a: int
    of kb: b: int

proc slice(s: openArray[char], last: int): seq[char] =
  @(s.toOpenArray(0, last))

proc slice(s: array[3, int], last: int): int =
  s.toOpenArray(0, last).len

proc conv(a: var A): string = B(a).s
proc conv(a: RefA): RefB = RefB(a)

proc setKind(v: var V, k: Kind): RefB =
  v.k = k
  result = RefB(s: "x")

proc smash(depth: int): int {.noinline.} =
  # leave garbage on the stack for a `result` that is not initialized
  var x {.volatile.}: array[100, int]
  for i in 0 ..< x.len: x[i] = 0x41414141
  result = if depth == 0: x[1] else: smash(depth - 1)

template check(label: string, body: untyped) =
  discard smash(5)
  try:
    body
    echo label, ": not stopped"
  except Defect as e:
    echo label, ": ", e.name

proc main() =
  check("slice"):
    echo slice("abc", 7).len
  check("array slice"):
    echo slice([1, 2, 3], 7)
  check("conversion"):
    var a = A()
    echo conv(a).len
  check("ref conversion"):
    echo conv(RefA()).isNil
  var v = V(k: kb, b: 1)
  check("discriminant"):
    echo setKind(v, ka).isNil

main()
