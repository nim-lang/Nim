discard """
  output: '''
0
5
3
4
200
'''
"""

# issue #25194: a generic parameter with a concrete constraint is bound to
# the constraint when the argument only matches it via a conversion

proc w[T: uint](v: T): T =
  static: doAssert not (v is int)
  static: doAssert T is uint
  v

echo w(0)
echo w(5)

proc i[T: int](v: T) =
  static: doAssert T is int
  echo v

let s = 3'i8
i(s)
i(4)

proc u8[T: uint8](v: T) =
  static: doAssert T is uint8
  echo v

u8(200)

type
  O = object of RootObj
  D = object of O

proc o[T: O](v: T) =
  # subtypes still bind the argument's type
  static: doAssert T is D

o(D())
