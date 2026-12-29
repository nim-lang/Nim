discard """
  matrix: "--mm:orc; --mm:refc"
  output: '''
0
1
2
nested 0
nested 1
named 0
after
finally 0
cleanup
finally 1
cleanup
return 0
cleanup
async 0
async 1
async 2
'''
"""

# bug #27084: a loop over a closure iterator without a `yield` in its body
# ended the enclosing loop of a closure iterator.

import std/asyncdispatch

iterator inner(): int {.closure.} =
  yield 10
  yield 20

iterator inner2(): int {.closure.} =
  yield 1
  yield 2

iterator outer(): int {.closure.} =
  for i in 0 ..< 3:
    yield i
    for x in inner():
      discard

for i in outer():
  echo i

iterator nested(): int {.closure.} =
  for i in 0 ..< 2:
    yield i
    var sum = 0
    for x in inner():
      for y in inner2():
        sum += y
      sum += x
    doAssert sum == 36

for i in nested():
  echo "nested ", i

iterator namedBreak(): int {.closure.} =
  # a `break` that does target the split loop still has to leave it
  block outerLoop:
    for i in 0 ..< 3:
      yield i
      for x in inner():
        if x == 20: break outerLoop
  echo "after"

for i in namedBreak():
  echo "named ", i

iterator withFinally(): int {.closure.} =
  for i in 0 ..< 2:
    try:
      yield i
      for x in inner():
        discard
    finally:
      echo "cleanup"

for i in withFinally():
  echo "finally ", i

iterator withReturn(): int {.closure.} =
  # a `return` inside the unsplit loop still has to run the `finally`
  for i in 0 ..< 2:
    try:
      yield i
      for x in inner():
        return
    finally:
      echo "cleanup"

for i in withReturn():
  echo "return ", i

proc asyncOuter() {.async.} =
  for i in 0 ..< 3:
    echo "async ", i
    await sleepAsync(1)
    for x in inner():
      discard

waitFor asyncOuter()
