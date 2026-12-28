discard """
  output: '''
first
second value
a:b
'''
  joinable: false
"""

# bug #16946

const
  one {.strdefine.} = ""
  two {.strdefine.} = ""
  three {.strdefine.} = ""

echo one
echo two
echo three
