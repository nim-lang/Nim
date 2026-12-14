discard """
action: run
"""

# bug #19637

type
  Index = int or BackwardsIndex

  # ----------- OK -----------
  MySlice[A: Index, B: int or BackwardsIndex] = HSlice[A, B] # CASE 1
  # MySlice[A: int or BackwardsIndex, B: Index] = HSlice[A, B] # CASE 2
  # MySlice[A: int or BackwardsIndex, B: int or BackwardsIndex] = HSlice[A, B] # CASE 3

  # ----------- ERROR -----------
  # MySlice[A: Index, B: Index] = HSlice[A, B] # CASE 4
  # MySlice[A, B: Index] = HSlice[A, B] # CASE 5
  # MySlice[A, B: int or BackwardsIndex] = HSlice[A, B] # CASE 6

var r: MySlice[int, BackwardsIndex]
