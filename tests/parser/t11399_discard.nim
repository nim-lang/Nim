# bug #11399: a more indented line after an inline `discard` is an
# indentation error, not the discarded expression
proc g(): int = 1
for word in @["a", ""]:
  if len(word) == 0: discard
    g() #[tt.Error
    ^ invalid indentation]#
