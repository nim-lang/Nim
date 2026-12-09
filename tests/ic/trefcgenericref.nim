discard """
  description: '''IC refc: the GC marker of a generic ref object type gets the object's full struct in the module that emits it (#26889)'''
  output: '''true
1'''
"""

# `--mm:refc -d:icBatchSize:1000` is in `trefcgenericref_temp.nim.cfg`: the
# batch makes `mrefcgenericrefa` code-generated before `mrefcgenericrefb`, so
# the object's type info is already defined and only referenced from `b`.
import mrefcgenericrefa, mrefcgenericrefb

echo mkRaises() != nil
echo listeners().len
