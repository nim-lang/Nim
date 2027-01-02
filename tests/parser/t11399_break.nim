# bug #11399: a more indented line after `break` is an indentation error,
# not a label of the `break`
for word in @["Hello", "World", ""]:
  if len(word) == 0: break
    echo word #[tt.Error
    ^ invalid indentation]#
