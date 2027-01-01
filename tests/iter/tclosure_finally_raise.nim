discard """
  targets: "c cpp js"
  matrix: "; --mm:refc"
"""

# bug #27217: an exception raised in a `finally` that a `break`, `continue` or
# `return` runs must go through the outer `finally` and leave the iterator.

var trace: seq[string]

proc note(s: string) = trace.add s

template check(it: untyped; expected: varargs[string]) =
  trace = @[]
  try:
    for x in it(): note $x
  except ValueError as e:
    note "raised " & e.msg
  doAssert trace == @expected, $trace

iterator breaks(): int {.closure.} =
  block outer:
    try:
      try:
        yield 1
        break outer
      finally:
        raise newException(ValueError, "lost")
    finally:
      note "outer finally"
  note "after the block"

check breaks, "1", "outer finally", "raised lost"

iterator continues(): int {.closure.} =
  for i in 0..1:
    try:
      try:
        yield i
        continue
      finally:
        raise newException(ValueError, "lost")
    finally:
      yield 10
  note "after the loop"

check continues, "0", "10", "raised lost"

iterator threeLevels(): int {.closure.} =
  block outer:
    try:
      try:
        try:
          yield 1
          break outer
        finally:
          yield 2
      finally:
        raise newException(ValueError, "lost")
    finally:
      yield 3
  note "after the block"

check threeLevels, "1", "2", "3", "raised lost"

iterator handled(): int {.closure.} =
  block outer:
    try:
      try:
        yield 1
        break outer
      finally:
        raise newException(ValueError, "lost")
    except ValueError as e:
      note "handled " & e.msg
    finally:
      yield 2
    note "after the try"
  note "after the block"

check handled, "1", "handled lost", "2", "after the try", "after the block"

# The inner `try` has no `yield` here, so it stays a real `try`.

iterator breaksPlainTry(): int {.closure.} =
  block outer:
    try:
      yield 1
      try:
        break outer
      finally:
        raise newException(ValueError, "lost")
    finally:
      note "outer finally"
  note "after the block"

check breaksPlainTry, "1", "outer finally", "raised lost"

iterator returnsPlainTry(): int {.closure.} =
  try:
    yield 1
    try:
      return 5
    finally:
      raise newException(ValueError, "lost")
  finally:
    yield 2

check returnsPlainTry, "1", "2", "raised lost"

iterator handledPlainTry(): int {.closure.} =
  block outer:
    try:
      yield 1
      try:
        break outer
      finally:
        raise newException(ValueError, "lost")
    except ValueError as e:
      note "handled " & e.msg
  note "after the block"

check handledPlainTry, "1", "handled lost", "after the block"

# nothing is raised: the path that `break` and `return` set is taken

iterator quiet(): int {.closure.} =
  for i in 0..2:
    block outer:
      try:
        try:
          yield i
          if i == 0: break outer
          if i == 1: continue
          return
        finally:
          note "inner"
      finally:
        note "outer"
    note "after the block"

check quiet, "0", "inner", "outer", "after the block", "1", "inner", "outer",
      "2", "inner", "outer"
