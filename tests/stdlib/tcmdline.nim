discard """
  matrix: "--mm:refc; --mm:orc"
  targets: "c js"
  joinable: false
"""

import std/os
import std/assertions

var params = paramCount()
doAssert params == 0
doAssert paramStr(0).len > 0
doAssert commandLineParams().len == 0

block: # control characters do not make `parseCmdLine` loop forever
  when not defined(windows):
    doAssert parseCmdLine("a\1b \0 c\vd\f") == @["a\1b", "\0", "c\vd\f"]
    doAssert parseCmdLine("\1") == @["\1"]
  else:
    doAssert parseCmdLine("a\1b \0") == @["a\1b", "\0"]

block: # quoted and unquoted pieces next to each other form one word
  when not defined(windows):
    doAssert parseCmdLine("a\"b c\"d 'e f'g") == @["ab cd", "e fg"]
    when not defined(js):
      for s in ["it's", "a b", "", "a'b c", "x\"y", "$HOME", "back\\slash", "tab\tx"]:
        doAssert parseCmdLine(quoteShell(s)) == @[s]
    # an unterminated quote: literal inside a word, runs to the end at its start
    doAssert parseCmdLine("don't stop") == @["don't", "stop"]
    doAssert parseCmdLine("a'b x\"y") == @["a'b", "x\"y"]
    doAssert parseCmdLine("'abc def") == @["abc def"]
