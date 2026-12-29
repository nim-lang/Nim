discard """
  cmd: "nim check --hints:off $file"
  action: "reject"
  nimout: '''
tlambdatypedesc.nim(15, 14) Error: an anonymous proc returning a 'typedesc' can only be used at compile time
tlambdatypedesc.nim(16, 14) Error: an anonymous proc returning a 'typedesc' can only be used at compile time
tlambdatypedesc.nim(17, 8) Error: an anonymous proc returning a 'typedesc' can only be used at compile time
'''
"""

# bug #23048

proc g(x: proc) = discard

let a = proc (): auto = void
let b = proc (): auto = int
g(proc (): auto = void)
