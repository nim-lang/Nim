discard """
  matrix: "--mm:refc; --mm:orc"
"""

import std/packedsets
import std/sets
import std/random

import sequtils
import algorithm

import std/assertions

block basicIntSetTests:
  var y = initPackedSet[int]()
  y.incl(1)
  y.incl(2)
  y.incl(7)
  y.incl(1056)

  y.incl(1044)
  y.excl(1044)

  doAssert y == [1, 2, 7, 1056].toPackedSet
  doAssert toSeq(y.items) == [1, 2, 7, 1056]

  doAssert y.containsOrIncl(888) == false
  doAssert 888 in y
  doAssert y.containsOrIncl(888) == true

  doAssert y.missingOrExcl(888) == false
  doAssert 888 notin y
  doAssert y.missingOrExcl(888) == true

proc sortedPairs[T](t: T): auto = toSeq(t.pairs).sorted
template sortedItems(t: untyped): untyped = sorted(toSeq(t))

type Id = distinct int
proc `$`(x: Id): string {.borrow.}
proc cmp(a: Id, b: Id): int {.borrow.}
proc `==`(a: Id, b: Id): bool {.borrow.}
proc `<`(a: Id, b: Id): bool {.borrow.}

block genericTests: 
  # we use HashSet as groundtruth, it's well tested elsewhere
  template testDel(A: typedesc, t: typed, t0: typed) =

    block:
      template checkEquals() =
        doAssert t.len == t0.len
        for k in t0:
          doAssert k in t
        for k in t:
          doAssert k in t0

        doAssert sortedItems(t) == sortedItems(t0)

      template incl2(i) =
        t.incl i
        t0.incl i

      template excl2(i) =
        t.excl i
        t0.excl i

      var expected: seq[A]
      let n = 100
      let n2 = n*2
      for i in 0..<n:
        incl2(A(i))
      checkEquals()
      for i in 0..<n:
        if i mod 3 == 0:
          if i < n div 2:
            excl2(A(i))
          else:
            t0.excl A(i)
            doAssert A(i) in t
            doAssert not t.missingOrExcl A(i)

      checkEquals()
      for i in n..<n2:
        incl2(A(i))
      checkEquals()
      for i in 0..<n2:
        if i mod 7 == 0:
          excl2(A(i))
      checkEquals()

      # notin check
      for i in 0..<t.len:
        if i mod 7 == 0:
          doAssert A(i) notin t0
          doAssert A(i) notin t
          # issue #13505
          doAssert t.missingOrExcl(A(i))

  var t: PackedSet[int]
  var t0: HashSet[int]
  testDel(int, t, t0)

  var distT: PackedSet[Id]
  var distT0: HashSet[Id]
  testDel(Id, distT, distT0)

  doAssert union(distT, initPackedSet[Id]()) == distT

  var charT: PackedSet[char]
  var charT0: HashSet[char]
  testDel(char, charT, charT0)


block typeSafetyTest:
  # mixing sets of different types shouldn't compile
  doAssert not compiles( union(initPackedSet[Id](), initPackedSet[int]()) )
  doAssert     compiles( union(initPackedSet[Id](), initPackedSet[Id]()))

  var ids: PackedSet[Id]
  doAssert not compiles( ids.incl(3) )
  doAssert     compiles( ids.incl(Id(3)) )

  type NonOrdinal = string
  doAssert not compiles( initPackedSet[NonOrdinal]() )

type EnumABCD = enum A, B, C, D

block enumTest:
  var letterSet = initPackedSet[EnumABCD]()

  for x in [A, C]:
    letterSet.incl(x)

  doAssert A in letterSet
  doAssert B notin letterSet
  doAssert C in letterSet
  doAssert D notin letterSet

type Foo = distinct int16
proc `$`(a: Foo): string {.borrow.} # `echo a` below won't work without `$` defined, as expected

block printTest:
  var a = initPackedSet[EnumABCD]()
  a.incl A
  a.incl C 
  doAssert $a == "{A, C}"

import intsets

block legacyMainModuleTests:
  template genericTests(A: typedesc[Ordinal], x: typed) =
    block:
      proc typSeq(s: seq[int]): seq[A] = s.map(proc (i: int): A = A(i))
      x.incl(A(1))
      x.incl(A(2))
      x.incl(A(7))
      x.incl(A(1056))

      x.incl(A(1044))
      x.excl(A(1044))

      doAssert x == typSeq(@[1, 2, 7, 1056]).toPackedSet

      doAssert x.containsOrIncl(A(888)) == false
      doAssert A(888) in x
      doAssert x.containsOrIncl(A(888)) == true

      doAssert x.missingOrExcl(A(888)) == false
      doAssert A(888) notin x
      doAssert x.missingOrExcl(A(888)) == true

      var xs = toSeq(items(x))
      xs.sort(cmp[A])
      doAssert xs == typSeq(@[1, 2, 7, 1056])

      var y: PackedSet[A]
      assign(y, x)
      var ys = toSeq(items(y))
      ys.sort(cmp[A])
      doAssert ys == typSeq(@[1, 2, 7, 1056])

      doAssert x == y

      var z: PackedSet[A]
      for i in 0..1000:
        incl z, A(i)
        doAssert z.len() == i+1
      for i in 0..1000:
        doAssert z.contains(A(i))

      var w = initPackedSet[A]()
      w.incl(A(1))
      w.incl(A(4))
      w.incl(A(50))
      w.incl(A(1001))
      w.incl(A(1056))

      var xuw = x.union(w)
      var xuws = toSeq(items(xuw))
      xuws.sort(cmp)
      doAssert xuws == typSeq(@[1, 2, 4, 7, 50, 1001, 1056])

      var xiw = x.intersection(w)
      var xiws = toSeq(items(xiw))
      xiws.sort(cmp)
      doAssert xiws == @[A(1), A(1056)]

      var xdw = x.difference(w)
      var xdws = toSeq(items(xdw))
      xdws.sort(cmp[A])
      doAssert xdws == @[A(2), A(7)]

      var xsw = x.symmetricDifference(w)
      var xsws = toSeq(items(xsw))
      xsws.sort(cmp[A])
      doAssert xsws == typSeq(@[2, 4, 7, 50, 1001])

      x.incl(w)
      xs = toSeq(items(x))
      xs.sort(cmp[A])
      doAssert xs == typSeq(@[1, 2, 4, 7, 50, 1001, 1056])

      doAssert w <= x

      doAssert w < x

      doAssert(not disjoint(w, x))

      var u = initPackedSet[A]()
      u.incl(A(3))
      u.incl(A(5))
      u.incl(A(500))
      doAssert disjoint(u, x)

      var v = initPackedSet[A]()
      v.incl(A(2))
      v.incl(A(50))

      x.excl(v)
      xs = toSeq(items(x))
      xs.sort(cmp[A])
      doAssert xs == typSeq(@[1, 4, 7, 1001, 1056])

      proc bug12366 =
        var
          x = initPackedSet[A]()
          y = initPackedSet[A]()
          n = 3584

        for i in 0..n:
          x.incl(A(i))
          y.incl(A(i))

        let z = symmetricDifference(x, y)
        doAssert z.len == 0
        doAssert $z == "{}"

      bug12366()

  var legacyInit = initIntSet()
  genericTests(int, legacyInit)

  var intGenericInit = initPackedSet[int]()
  genericTests(int, intGenericInit)

  var intDistinct = initPackedSet[Id]()
  genericTests(Id, intDistinct)


block packedSetModel:
  # helpers shared by the blocks below, a HashSet is the model of a PackedSet
  proc same(p: PackedSet[int], h: HashSet[int]): bool =
    var got: seq[int]
    for x in p.items: got.add x
    got.sort
    var want: seq[int]
    for x in h: want.add x
    want.sort
    got == want

  proc mk(keys: openArray[int]): (PackedSet[int], HashSet[int]) =
    var p = initPackedSet[int]()
    var h = initHashSet[int]()
    for k in keys:
      p.incl k
      h.incl k
    (p, h)

  block isNilTracksEmptiness:
    doAssert initPackedSet[int]().isNil
    var a = initPackedSet[int]()
    a.incl 2
    doAssert not a.isNil
    a.excl 2
    doAssert a.isNil
    for i in 0 .. 100: a.incl i
    doAssert not a.isNil
    a.clear
    doAssert a.isNil
    doAssert a.len == 0
    a.incl 1000000
    doAssert a.len == 1
    doAssert 1000000 in a
    doAssert 5 notin a
    var b = initPackedSet[int]()
    for i in 0 .. 10: b.incl i
    b.clear
    doAssert b.isNil
    doAssert b.len == 0

  block sizesAroundTheRepresentationChange:
    for n in [0, 1, 2, 34, 36, 300]:
      for stride in [1, 512, 100003]:
        for start in [0, -3000000]:
          var keys: seq[int]
          for i in 0 ..< n: keys.add start + i * stride
          let (p, h) = mk(keys)
          doAssert p.len == n
          doAssert same(p, h)
          for k in keys:
            doAssert k in p
            doAssert (k + 1 in p) == (k + 1 in h)
          # a copy is independent of the original
          var c = p
          c.incl start - 999999
          doAssert start - 999999 notin p
          doAssert p.len == n
          doAssert c.len == n + 1
          doAssert same(p, h)
          let c2 = p
          doAssert c2 == p
          doAssert same(c2, h)
          doAssert c2.len == n
          # removing every key leaves an empty set
          var q = p
          for k in keys: q.excl k
          doAssert q.len == 0
          for x in q.items: doAssert false, "an emptied set must not yield items"

  block randomOperationsAgainstHashSet:
    var rng = initRand(2024)
    for round in 0 ..< 60:
      var p = initPackedSet[int]()
      var h = initHashSet[int]()
      let span = [40, 100, 1000, 100000, 10000000][round mod 5]
      for s in 0 ..< rng.rand(10 .. 400):
        let k = rng.rand(-span .. span)
        case rng.rand(0 .. 4)
        of 0, 1:
          p.incl k
          h.incl k
        of 2:
          p.excl k
          h.excl k
        of 3:
          doAssert p.containsOrIncl(k) == (k in h)
          h.incl k
        else:
          doAssert p.missingOrExcl(k) == (k notin h)
          h.excl k
        doAssert (k in p) == (k in h)
      doAssert same(p, h)
      doAssert p.len == h.len
      doAssert p.card == h.len

  block setAlgebraAgainstHashSet:
    var rng = initRand(2024)
    for round in 0 ..< 80:
      let span = [20, 60, 200, 5000][round mod 4]
      var ka, kb: seq[int]
      for i in 0 ..< rng.rand(0 .. 80): ka.add rng.rand(0 .. span)
      for i in 0 ..< rng.rand(0 .. 80): kb.add rng.rand(0 .. span)
      let (a, ha) = mk(ka)
      let (b, hb) = mk(kb)
      doAssert same(a + b, ha + hb)
      doAssert same(union(a, b), ha + hb)
      doAssert same(a * b, ha * hb)
      doAssert same(a - b, ha - hb)
      doAssert same(symmetricDifference(a, b), ha -+- hb)
      doAssert disjoint(a, b) == ((ha * hb).len == 0)
      doAssert (a <= b) == (ha <= hb)
      doAssert (a < b) == (ha < hb)
      doAssert (a == b) == (ha == hb)
      doAssert (b <= a) == (hb <= ha)
      doAssert (b < a) == (hb < ha)
      var c = a
      c.incl b
      doAssert same(c, ha + hb)
      var d = a
      d.excl b
      doAssert same(d, ha - hb)

  block setsOfDifferentRepresentationCompareEqual:
    var big = initPackedSet[int]()
    for i in 0 .. 99: big.incl i
    for i in 3 .. 99: big.excl i
    let small = [0, 1, 2].toPackedSet
    doAssert big == small
    doAssert small == big
    doAssert big.len == 3
    doAssert not (big < small)
    doAssert not (small < big)
    doAssert small < [0, 1, 2, 3].toPackedSet

  block emptySetStringification:
    doAssert $(initPackedSet[int]()) == "{}"

  block keysThatCollideInTheHashTable:
    # trunk indexes (key shr 9) that are all even, so every first probe lands on an even slot
    var s = initPackedSet[int]()
    for t in 0 ..< 400: s.incl (2 * t) * 512
    for t in 0 ..< 400: doAssert (2 * t) * 512 in s
    doAssert s.len == 400
    for t in 0 ..< 50: s.incl (2 * t + 1) * 512
    for t in 0 ..< 400: doAssert (2 * t) * 512 in s
    for t in 0 ..< 50: doAssert (2 * t + 1) * 512 in s
    doAssert s.len == 450
    doAssert 7 * 512 + 3 notin s

block: # elements wider than `int` (32 bit targets) must not be truncated
  proc check[T](base, distance: T) =
    # the elements differ only by multiples of `distance`; 100 of them do not
    # fit into the array that small sets use
    for n in [3, 100]:
      var s = initPackedSet[T]()
      for i in 0..<n:
        let x = base + T(i) * distance
        doAssert x notin s
        doAssert not s.containsOrIncl(x)
        doAssert s.containsOrIncl(x)
      doAssert s.len == n
      let copy = s
      for i in 0..<n:
        let x = base + T(i) * distance
        doAssert x in copy
        doAssert not s.missingOrExcl(x)
        doAssert x notin s
      doAssert s.len == 0
      var sum = T(0)
      for x in copy: sum += (x - base) div distance
      doAssert sum == T(n * (n - 1) div 2)

  check(5'i64, 1'i64 shl 32)
  check(-5'i64, -(1'i64 shl 32))
  check(5'i64, 1'i64 shl 41)
  check(7'i64, 3'i64)
  check(5'u64, 1'u64 shl 32)
  check(high(uint64) - (200'u64 shl 32), 1'u64 shl 32)
  check(5, 1024)

  type
    WideId = distinct int64
    WideRange = range[1'i64 shl 40 .. 1'i64 shl 50]
  var ids = initPackedSet[WideId]()
  var ranges = initPackedSet[WideRange]()
  for i in 0'i64..<100:
    doAssert not ids.containsOrIncl(WideId(5 + i shl 32))
    doAssert WideId(5 + i shl 32) in ids
    doAssert not ranges.containsOrIncl(WideRange((i + 1) shl 40))
  type UnsignedId = distinct uint64
  var uids = initPackedSet[UnsignedId]()
  for i in 0'u64..<100:
    doAssert not uids.containsOrIncl(UnsignedId(high(uint64) - i shl 32))
    doAssert UnsignedId(high(uint64) - i shl 32) in uids
  doAssert uids.len == 100
  doAssert ids.len == 100
  doAssert ranges.len == 100

block: # integers narrower than `int`, over their whole range
  proc check[T]() =
    # 3 elements fit into the array that small sets use, 200 do not
    for n in [3, 200]:
      let step = (int64(high(T)) - int64(low(T))) div int64(n - 1)
      var elems: seq[T] = @[]
      for i in 0..<n: elems.add T(int64(low(T)) + int64(i) * step)
      elems[^1] = high(T)

      var s = initPackedSet[T]()
      for x in elems:
        doAssert x notin s
        doAssert not s.containsOrIncl(x)
        doAssert s.containsOrIncl(x)
      doAssert s.len == n
      doAssert low(T) in s
      doAssert high(T) in s
      doAssert sorted(toSeq(s.items)) == elems

      let copy = s
      for x in elems:
        doAssert not s.missingOrExcl(x)
        doAssert x notin s
        doAssert x in copy
      doAssert s.len == 0
      doAssert copy.len == n

  check[int8]()
  check[int16]()
  check[int32]()
  check[uint8]()
  check[uint16]()
  check[uint32]()

# a set only stores the integer values of its elements, it must not run their hooks

type Tracked = distinct int

var destroyed: seq[int] = @[]
proc `=destroy`(x: Tracked) = destroyed.add int(x)

block: # the elements and the unused slots of a set are not destroyed
  proc check(n: int) =
    var s = initPackedSet[Tracked]()
    for i in 1..n: s.incl Tracked(i)
    for i in 1..n: doAssert Tracked(i) in s
    let copy = s
    s.excl Tracked(1)
    doAssert Tracked(1) notin s
    doAssert Tracked(1) in copy
    s.clear
    doAssert s.isNil

  for n in [1, 3, 100]:
    check(n)
    doAssert destroyed.len == 0, $destroyed

type NoCopy = distinct int

proc `=copy`(dest: var NoCopy, src: NoCopy) {.error.}

block: # elements that cannot be copied
  proc check(n: int) =
    var s = initPackedSet[NoCopy]()
    for i in 1..n:
      s.incl NoCopy(i)
      doAssert NoCopy(i) in s
      doAssert s.containsOrIncl(NoCopy(i))
    doAssert s.len == n
    let copy = s
    doAssert not s.missingOrExcl(NoCopy(1))
    s.excl NoCopy(1)
    doAssert NoCopy(1) notin s
    doAssert NoCopy(1) in copy

  for n in [3, 100]: check(n)

block: # sets in the VM
  proc check[T](base, step: T) =
    # 3 elements fit into the array that small sets use, 100 do not
    for n in [3, 100]:
      var s = initPackedSet[T]()
      for i in 0..<n: s.incl base + T(i) * step
      doAssert s.len == n
      for i in 0..<n: doAssert base + T(i) * step in s
      doAssert base + step div 2 notin s
      var sum = 0
      for x in s: sum += int((x - base) div step)
      doAssert sum == n * (n - 1) div 2
      var copy = s
      doAssert not copy.missingOrExcl(base)
      doAssert base notin copy
      doAssert base in s
      copy.incl base
      doAssert copy == s

  static:
    check(5, 1024)
    check(5'i64, 1'i64 shl 32)
    check(5'i64, 1'i64 shl 41)
    check(-5'i64, -(1'i64 shl 32))
    check(high(uint64) - (200'u64 shl 32), 1'u64 shl 32)
    check(high(uint32) - 200_000'u32, 1000'u32)
    check(low(int16), 300'i16)
