from std/strutils import endsWith, join
from std/os import commandLineParams
import std/parseopt

let cmdParams = commandLineParams()
var
  rawHasNims = false
  rawHasMain = false
  parsed: seq[string]

for i in 0..compilerParamCount():
  let arg = compilerParamStr(i)
  rawHasNims = rawHasNims or arg.endsWith(".nims")
  rawHasMain = rawHasMain or arg.endsWith("test.nim")

doAssert paramStr(0).endsWith(".nims")
doAssert paramCount() == cmdParams.len
for i in 1..paramCount():
  doAssert paramStr(i) == cmdParams[i - 1]

# parseopt follows the current script's arguments in NimScript.
var p = initOptParser()
for _, key, val in p.getopt():
  parsed.add key

echo "nims cmdline test:\n",
  "  scriptArgs=[", cmdParams.join(", "), "]; (paramCount > 0)==", paramCount() > 0,
  "; rawHasNims=", rawHasNims, "; rawHasMain=", rawHasMain, ";\n",
  "  parseopt got args: ", parsed.len
