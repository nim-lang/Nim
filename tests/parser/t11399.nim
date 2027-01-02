# bug #11399: a more indented line after `continue` is an indentation error,
# not a label of the `continue`
for word in @["Hello", "World", ""]:
  if len(word) == 0: continue
    echo word #[tt.Error
    ^ invalid indentation]#
