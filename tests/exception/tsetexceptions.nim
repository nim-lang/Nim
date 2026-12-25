discard """
  targets: "c cpp js"
  joinable: false
"""

# refs https://github.com/nim-lang/Nim/pull/18247#issuecomment-860877161

let ex = newException(CatchableError, "test")
setCurrentException(ex)
doAssert getCurrentException().msg == ex.msg
doAssert getCurrentExceptionMsg() == ex.msg

setCurrentException(nil)

# The current exception is restored on every way out of an except branch,
# not only at its end (the JS backend kept the handled exception).
proc returnFromExcept(): int =
  try:
    raise newException(ValueError, "a")
  except ValueError:
    return 1

doAssert returnFromExcept() == 1
doAssert getCurrentException() == nil

for i in 0..1:
  try:
    raise newException(ValueError, "loop")
  except ValueError:
    if i == 0: continue
doAssert getCurrentException() == nil

block leave:
  try:
    raise newException(ValueError, "break")
  except ValueError:
    break leave
doAssert getCurrentException() == nil

proc raiseInExcept() =
  try:
    try:
      raise newException(ValueError, "inner")
    except ValueError:
      raise newException(IOError, "outer")
  except IOError:
    doAssert getCurrentExceptionMsg() == "outer"

raiseInExcept()
doAssert getCurrentException() == nil

# An exception that no branch takes stays the current one in an enclosing finally.
proc passThrough() =
  try:
    try:
      try:
        raise newException(ValueError, "passing")
      except IOError:
        doAssert false
    finally:
      doAssert getCurrentExceptionMsg() == "passing"
  except ValueError:
    doAssert getCurrentExceptionMsg() == "passing"

passThrough()
doAssert getCurrentException() == nil

proc nestedInExcept() =
  try:
    raise newException(ValueError, "first")
  except ValueError:
    try:
      raise newException(IOError, "second")
    except IOError:
      doAssert getCurrentExceptionMsg() == "second"
    doAssert getCurrentExceptionMsg() == "first"

nestedInExcept()
doAssert getCurrentException() == nil

# An exception that leaves an except branch some other way than a raise
# statement of the branch: the handled one does not stay current behind it.
proc uncaughtInNestedTry() =
  try:
    try:
      raise newException(ValueError, "first")
    except ValueError:
      try:
        raise newException(IOError, "second")
      except KeyError:
        doAssert false
  except IOError:
    doAssert getCurrentExceptionMsg() == "second"

uncaughtInNestedTry()
doAssert getCurrentException() == nil

proc raiseSecond() =
  raise newException(IOError, "second")

proc raisingCallInExcept() =
  try:
    try:
      raise newException(ValueError, "first")
    except ValueError:
      raiseSecond()
  except IOError:
    doAssert getCurrentExceptionMsg() == "second"

raisingCallInExcept()
doAssert getCurrentException() == nil

var raisedAgain: ref Exception
proc raiseAgain() = raise raisedAgain

proc raiseAgainFromNestedExcept() =
  # an exception further down the chain raised again while another is current
  try:
    try:
      raise newException(ValueError, "first")
    except ValueError:
      raisedAgain = getCurrentException()
      try:
        raise newException(IOError, "second")
      except IOError:
        raiseAgain()
  except ValueError:
    doAssert getCurrentExceptionMsg() == "first"

raiseAgainFromNestedExcept()
doAssert getCurrentException() == nil
raisedAgain = nil
