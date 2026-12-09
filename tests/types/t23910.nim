discard """
  errormsg: "illegal recursion in type 'A'"
  line: 9
"""

# issue #23910: recursive type classes used to crash the compiler

type
  A = A | B
  B = A | B
discard 0 is A
