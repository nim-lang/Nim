discard """
  errormsg: "illegal recursion in type 'A1'"
  line: 9
"""

# issue #23910: recursive type classes used to crash the compiler

type
  A1 = K1 | C1
  B1 = J1 | A1
  C1 = H1 | R1
  D1 = T1 | S1
  E1 = W1 | O1
  F1 = M1 | S1
  G1 = X1 | B1
  H1 = P1 | Q1
  I1 = W1 | G1
  J1 = I1 | E1
  K1 = U1 | O1
  L1 = X1 | D1
  M1 = B1 | N1
  N1 = R1 | L1
  O1 = L1 | Q1
  P1 = V1 | F1
  Q1 = A1 | N1
  R1 = H1 | E1
  S1 = J1 | M1
  T1 = I1 | P1
  U1 = F1 | T1
  V1 = D1 | C1
  W1 = K1 | G1
  X1 = V1 | U1
discard 0 is M1
