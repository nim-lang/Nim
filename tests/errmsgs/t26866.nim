discard """
  cmd: "nim check --hints:off $file"
  errormsg: ""
  nimout: '''
t26866.nim(13, 18) Error: '' cannot be assigned to
t26866.nim(21, 3) Error: 'c' cannot be assigned to
t26866.nim(26, 3) Error: 'c' cannot be assigned to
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
