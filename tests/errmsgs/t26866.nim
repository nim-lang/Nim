discard """
  cmd: "nim check --hints:off --warnings:on $file"
  errormsg: ""
  nimoutFull: true
  nimout: '''
t26866.nim(24, 3) Error: undeclared identifier: 'undeclaredThing'
t26866.nim(24, 3) Error: expression 'undeclaredThing' has no type (or is ambiguous)
t26866.nim(24, 18) Error: undeclared field: 'port'
t26866.nim(24, 18) Error: undeclared field: '.'
t26866.nim(24, 18) Error: undeclared field: '.'
t26866.nim(24, 18) Error: expression '' has no type (or is ambiguous)
t26866.nim(24, 18) Error: '' cannot be assigned to
t26866.nim(32, 3) Error: 'c' cannot be assigned to
t26866.nim(37, 3) Error: 'c' cannot be assigned to
t26866.nim(45, 7) Error: undeclared identifier: 'undeclaredQ'
t26866.nim(45, 7) Error: expression 'undeclaredQ' has no type (or is ambiguous)
t26866.nim(48, 7) Error: undeclared identifier: 'undeclaredR'
t26866.nim(48, 7) Error: expression 'undeclaredR' has no type (or is ambiguous)
'''
"""

# bug #26866
proc f() =
  undeclaredThing.port =
    try:
      1
    except ValueError as e:
      0

let c = 3
proc g() =
  c =
    try: 1
    except ValueError as e: 0

proc h() =
  c =
    try: 1
    except ValueError: 0

{.push experimental: "strictDefs".}
proc k() =
  # an erroneous rhs must not make the variables look uninitialized
  var x: int
  x = undeclaredQ
  echo x
  let y: int
  y = undeclaredR
  echo y
{.pop.}
