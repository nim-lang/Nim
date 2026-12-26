discard """
  output: "found: 3"
"""

# The program finds the nimhcr and nimrtl libraries next to it, without the help
# of the environment or of the current directory. It replaces itself instead of
# starting a child: two running copies would share the copied module libraries.

import std/[os, posix]
import nimhcr_rpath_a

if paramCount() == 0:
  delEnv("LD_LIBRARY_PATH")
  setCurrentDir(getTempDir())
  let args = allocCStringArray([getAppFilename(), "again"])
  discard execv(args[0], args)
  quit "execv failed: " & osErrorMsg(osLastError())
else:
  echo "found: ", add(1, 2)
