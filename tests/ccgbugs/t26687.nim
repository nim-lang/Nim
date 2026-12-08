discard """
  matrix: "--mm:refc; --mm:orc"
"""

# bug #26687: in place construction must not be observable
type
  O2 = object
    a, b: int
  F = object
    b: array[65536, byte]
    d: int

var gF: F
proc g(): int = gF.d
func m(x: int): int =
  if x < 0: raise newException(ValueError, "neg")
  x

proc p(w: var F) = w = F(d: g())
proc v(w: var F, x: var int) = w = F(d: x)
proc c(w: var F) =
  let cl = proc(): int = gF.d
  w = F(d: cl())
proc e(w: var O2, x: int) = w = O2(a: 1, b: m(x))

proc z() =
  gF.d = 42; p(gF); doAssert gF.d == 42
  let f = new F
  f.d = 11; v(f[], f.d); doAssert f.d == 11
  gF.d = 42; c(gF); doAssert gF.d == 42
  var o = O2(a: 13, b: 13)
  (try: e(o, -1) except ValueError: discard); doAssert o == O2(a: 13, b: 13)

z()

# the reverse check looks at the roots of the locations the values read: these
# all read the destination through a pointer and must see its old contents

type
  H = ref object
    f: F
  O3 = object
    pad: int
    f: F

func rd(p: ptr F): int = p.d

proc viaSeq(w: var F, s: seq[F]) = w = F(d: s[0].d + 1)
proc viaOpenArray(w: var F, s: openArray[F]) = w = F(d: s[0].d + 1)
proc viaPtr(w: var F, p: ptr F) = w = F(d: p.d + 1)
proc viaFuncArg(w: var F, p: ptr F) = w = F(d: rd(p) + 1)
proc viaRef(w: var F, h: H) = w = F(d: h.f.d + 1)
proc viaVarObj(w: var F, o: var O3) = w = F(d: o.f.d + 1)
proc viaGlobal(w: var F) = w = F(d: gF.d + 1)
proc viaValueParam(w: var F, src: F) = w = F(d: src.d + 1)

proc y() =
  var q = @[F(d: 3)]
  viaSeq(q[0], q); doAssert q[0].d == 4
  viaOpenArray(q[0], q); doAssert q[0].d == 5
  let f = new F
  f.d = 11
  viaPtr(f[], addr f[]); doAssert f.d == 12
  viaFuncArg(f[], addr f[]); doAssert f.d == 13
  let h = H(f: F(d: 20))
  viaRef(h.f, h); doAssert h.f.d == 21
  var o = O3(f: F(d: 30))
  viaVarObj(o.f, o); doAssert o.f.d == 31
  gF.d = 40
  viaGlobal(gF); doAssert gF.d == 41
  viaValueParam(gF, gF); doAssert gF.d == 42

y()
