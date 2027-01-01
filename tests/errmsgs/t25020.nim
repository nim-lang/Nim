discard """
  errormsg: "type mismatch"
  line: 11
"""

# bug #25020
proc stuff(x: int | uint) = discard
proc callThis(this: pointer) = discard

callThis(stuff[int])
callThis(stuff)
