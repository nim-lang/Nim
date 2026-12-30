discard """
  output: '''
14
16
'''
"""

# IC: the macro and the compile-time proc that run a dynamic `bindSym` are
# reached through another module only; this module does not import theirs.

import mdynbindsymvia

echo viaTempl(7)
echo viaCtProc(8)
