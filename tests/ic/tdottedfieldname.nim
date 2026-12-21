discard """
output: '''1 true 7
plain=1
trace.memory=true
trace.stack=7
trace`dstack=lit
tick`=2.5
3 5 3 5'''
"""

# A field is a local NIF symbol `<ident>`f.<position>`, and the NIF index takes
# a name with two or more dots for a global. `trace.memory`f.1` got an index
# entry, and the backend's load of it failed with
# `key not found: trace.memory.1.<module>`.

import mdottedfieldname

let c = make(true, 7)
echo c.plain, " ", c.memory, " ", c.stack
for k, v in c.fieldPairs:
  echo k, "=", v

var r = new int
r[] = 5
let q = Quoted(`a.b`: 3, `x.y`: r)
echo q.ab, " ", q.xy, " ", q.`a.b`, " ", q.`x.y`[]
