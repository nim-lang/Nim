# bug #11399: a more indented line after an inline `return` is an
# indentation error, not the returned expression
proc f(x: int): int =
  if x == 0: return
    5 #[tt.Error
    ^ invalid indentation]#
  x
