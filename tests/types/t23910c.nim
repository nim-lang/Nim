discard """
  errormsg: "illegal recursion in type 'E2'"
  line: 13
"""

# issue #23910: recursive type classes used to crash the compiler

type
  S2 = A2 | C2
  N2 = W2 | F2
  L2 = object
  C2 = object
  E2 = V2 | K2
  X2 = Y2 | M2
  W2 = object
  P2 = object
  V2 = B2 | H2
  F2 = object
  B2 = U2 | E2
  D2 = S2 | J2
  M2 = object
  A2 = object
  H2 = object
  U2 = X2 | D2
  Y2 = L2 | T2
  J2 = object
  T2 = object
  K2 = N2 | P2
discard 0 is E2
