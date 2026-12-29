discard """
  description: '''IC: proc taking a generic `distinct` type runs the instance for a different type argument (#27006)'''
  output: '''
32
0
int
8
string
9223372036854775807
'''
"""

import mdistinctgenericinst
fromA()
var y: DB[0]
read(y)

fromB()
var z: DT[string]
name(z)
echo maxLen(DynBytes[0])
