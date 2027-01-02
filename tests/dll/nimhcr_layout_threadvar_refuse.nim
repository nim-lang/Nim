discard """
  output: '''
v0 1
refused: true
names the threadvar: true
still: v0 2
reloaded: v1 3
removed: v2
refused: true
still: v2
reloaded: v0 4
'''
"""

# A reload that changes the type of a threadvar is refused before any module is
# re-initialized, like one that changes the type of a global
# (nimhcr_layout_refuse): the program goes on with the old code, and a later
# reload that keeps the type keeps the value. The slot of a thread stays when the
# threadvar is removed, so bringing it back with another type is refused too.

import std/[os, osproc, strutils], hotcodereloading
import nimhcr_layout_threadvar_b

let module = currentSourcePath().parentDir / "nimhcr_layout_threadvar_b.nim"
let original = readFile(module)
let cmd = commandLineParams().join(" ").replace(" --forceBuild")

proc rebuildWith(source: string) =
  writeFile(module, source)
  let (output, code) = execCmdEx(cmd)
  # Restore the fixture before reloading, so that the working tree stays clean
  # whatever the reload does.
  writeFile(module, original)
  if code != 0:
    echo "COMPILATION ERROR: ", output
    quit 2

let otherType = original.replace("  a*: int\n", "  b*: string\n  a*: int\n")
doAssert otherType != original

echo bump()
rebuildWith(otherType)
try:
  performCodeReload()
  echo "not refused"
except CodeReloadRefusedError as e:
  echo "refused: true"
  echo "names the threadvar: ",
    e.msg.startsWith("hot code reloading: the type of threadvar 'st_")
echo "still: ", bump()

rebuildWith(original.replace("v0", "v1"))
performCodeReload()
echo "reloaded: ", bump()

rebuildWith("proc bump*(): string = \"v2\"\n")
performCodeReload()
echo "removed: ", bump()
rebuildWith(otherType)
try:
  performCodeReload()
  echo "not refused"
except CodeReloadRefusedError:
  echo "refused: true"
echo "still: ", bump()
rebuildWith(original)
performCodeReload()
echo "reloaded: ", bump()
