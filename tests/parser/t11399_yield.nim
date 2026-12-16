# bug #11399: a more indented line after an inline `yield` is an
# indentation error, not the yielded value
iterator items2(words: seq[string]): string =
  for word in words:
    if len(word) == 0: yield
      word #[tt.Error
      ^ invalid indentation]#
