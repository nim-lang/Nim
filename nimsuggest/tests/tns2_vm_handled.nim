# nimsuggest2's `chk` reports no error for an exception raised in compile-time
# code and handled there, neither where it was raised nor at the calls of its
# stack trace: only an exception that escapes is reported (see tns2_vm_trace).

proc fail(): int = raise newException(ValueError, "boom")

proc mid(): int =
  try:
    result = fail()
  except ValueError:
    result = 1

proc outer(): int = mid()

static:
  discard outer()
  try:
    discard fail()
  except ValueError:
    discard

discard """
$nimsuggest2 $file
>chk $file:0:0
chk;;skUnknown;;;;Hint;;???;;0;;-1;;">> (toplevel): import(dirty): tests/tns2_vm_handled.nim [Processing]";;0
"""
