discard """
  output: '''
child: hello child
hello parent
'''
"""

# Two running copies of a program share its nimcache. The child copies the
# module libraries while the parent runs from them; the parent then calls into
# them again.

import std/[os, osproc, strutils]
import nimhcr_two_instances_a

if paramCount() > 0:
  echo greet("child")
else:
  let (output, code) = execCmdEx(quoteShell(getAppFilename()) & " child")
  doAssert code == 0, output
  echo "child: ", output.strip
  echo greet("parent")
