discard """
  cmd: "nim check --hints:off $file"
  action: reject
  errormsg: "empty new-styled concept: expected at least one routine declaration"
  line: 14
  column: 7
  nimoutFull: true
  nimout: '''
t17419_empty.nim(14, 7) Error: empty new-styled concept: expected at least one routine declaration
'''
"""

type
  B = concept
