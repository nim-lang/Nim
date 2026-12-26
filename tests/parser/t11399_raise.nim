# bug #11399: a more indented line after an inline `raise` is an
# indentation error, not the raised exception
proc f(x: int) =
  if x == 0: raise
    newException(ValueError, "zero") #[tt.Error
    ^ invalid indentation]#
