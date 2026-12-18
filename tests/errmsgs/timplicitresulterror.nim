discard """
  cmd: "nim check --hints:off $file"
  action: "reject"
  nimoutFull: true
  nimout: '''
timplicitresulterror.nim(26, 6) Error: type mismatch: got <int literal(1)>
but expected one of:
proc foo(a, b: cint): cint
  first type mismatch at position: 2
  missing parameter: b

expression: foo(1)
timplicitresulterror.nim(28, 25) Error: undeclared identifier: 'missing'
timplicitresulterror.nim(30, 22) Error: undeclared identifier: 'missing2'
timplicitresulterror.nim(33, 22) Error: undeclared identifier: 'missing3'
'''
"""

# an erroneous implicit result must not abort `nim check` with "illformed AST",
# nor cause follow-up errors about `result`
type R {.requiresInit.} = object
  x: int

proc foo(a, b: cint): cint = a
proc t(): cint =
  foo(1)

proc inferred(): auto = missing

proc mustInit(): R = missing2

{.experimental: "strictDefs".}
proc other(): cint = missing3
