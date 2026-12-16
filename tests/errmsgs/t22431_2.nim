discard """
  errormsg: "cannot evaluate 'sizeof' of a non concrete type: 'array[0..-1, empty]'"
  line: 8
  column: 15
"""

discard sizeof(@[]) # bug #22431
discard sizeof([])
