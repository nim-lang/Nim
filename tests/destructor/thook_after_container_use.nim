discard """
  matrix: "--mm:orc; --mm:refc"
  cmd: "nim check --hints:off $options $file"
  action: "reject"
"""

# using a type also uses the types it contains, a hook that is declared later
# is rejected for them like it is for the used type itself

type
  Direct = object
    x: int

  InObject = object
    x: int
  Nested = object
    f: InObject
  Obj = object
    n: Nested

  InTuple = object
    x: int
  Tup = tuple[a: int, f: InTuple]

  InArray = object
    x: int
  Arr = array[2, InArray]

  InSeq = object
    x: int
  Sequence = object
    s: seq[InSeq]

  InBranch = object
    x: int
  Variant = object
    case k: bool
    of true: f: InBranch
    of false: discard

  InBase = object
    x: int
  Base = object of RootObj
    f: InBase
  Derived = object of Base

  InGeneric = object
    x: int
  Box[T] = object
    t: T
  HasBox = object
    b: Box[InGeneric]

  Gen[T] = object
    x: T
  HasGen = object
    g: Gen[int]

  BehindPtr = object
    x: int
  HasPtr = object
    p: ptr BehindPtr

proc early =
  var
    a: Direct
    b: Obj
    c: Tup
    d: Arr
    e: Sequence
    f: Variant
    g: Derived
    h: HasBox
    i: HasGen
    j: HasPtr

proc `=destroy`(x: Direct) = discard #[tt.Error
^ cannot bind another '=destroy' to: Direct; previous declaration was constructed here implicitly: thook_after_container_use.nim(66, 5)]#
proc `=destroy`(x: InObject) = discard #[tt.Error
^ cannot bind another '=destroy' to: InObject; previous declaration was constructed here implicitly: thook_after_container_use.nim(67, 5)]#
proc `=destroy`(x: InTuple) = discard #[tt.Error
^ cannot bind another '=destroy' to: InTuple; previous declaration was constructed here implicitly: thook_after_container_use.nim(68, 5)]#
proc `=destroy`(x: InArray) = discard #[tt.Error
^ cannot bind another '=destroy' to: InArray; previous declaration was constructed here implicitly: thook_after_container_use.nim(69, 5)]#
proc `=destroy`(x: InSeq) = discard #[tt.Error
^ cannot bind another '=destroy' to: InSeq; previous declaration was constructed here implicitly: thook_after_container_use.nim(70, 5)]#
proc `=destroy`(x: InBranch) = discard #[tt.Error
^ cannot bind another '=destroy' to: InBranch; previous declaration was constructed here implicitly: thook_after_container_use.nim(71, 5)]#
proc `=destroy`(x: InBase) = discard #[tt.Error
^ cannot bind another '=destroy' to: InBase; previous declaration was constructed here implicitly: thook_after_container_use.nim(72, 5)]#
proc `=destroy`(x: InGeneric) = discard #[tt.Error
^ cannot bind another '=destroy' to: InGeneric; previous declaration was constructed here implicitly: thook_after_container_use.nim(73, 5)]#
proc `=destroy`[T](x: Gen[T]) = discard #[tt.Error
^ cannot bind another '=destroy' to: Gen; previous declaration was constructed implicitly]#

# does not contain it:
proc `=destroy`(x: BehindPtr) = discard
early()
