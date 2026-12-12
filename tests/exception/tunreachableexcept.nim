discard """
  cmd: "nim check --warningAsError:UnreachableExcept $file"
  action: "reject"
  nimout: '''
tunreachableexcept.nim(17, 10) Error: unreachable except branch: 'MyErr' is a subtype of 'ValueError', which an earlier branch catches [UnreachableExcept]
tunreachableexcept.nim(20, 10) Error: unreachable except branch: 'MyErr' is a subtype of 'CatchableError', which an earlier branch catches [UnreachableExcept]
'''
"""

# bug #26812: a branch for a subtype after a branch for its base type never runs

type MyErr = object of ValueError

proc main() =
  try: discard
  except ValueError: discard
  except MyErr: discard
  try: discard
  except CatchableError, IOError: discard
  except MyErr: discard
  try: discard
  except ValueError, MyErr: discard # one branch: redundant, but the branch runs
  try: discard
  except MyErr: discard # the subtype first: both branches can run
  except ValueError: discard

main()
