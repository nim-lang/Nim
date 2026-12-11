# nimsuggest2's `chk` reports an exception escaping compile-time code where it
# was raised and at every call of its stack trace: the IDE marks the callers,
# as it marks a caller whose call does not compile.

proc fail(): int = raise newException(ValueError, "boom")

proc mid(): int = fail()

static:
  discard mid()

discard """
$nimsuggest2 $file
>chk $file:0:0
chk;;skUnknown;;;;Error;;$file;;7;;22;;"unhandled exception: boom [ValueError]";;0
chk;;skUnknown;;;;Error;;$file;;10;;13;;"unhandled exception: boom [ValueError]";;0
chk;;skUnknown;;;;Error;;$file;;5;;19;;"unhandled exception: boom [ValueError]";;0
chk;;skUnknown;;;;Hint;;???;;0;;-1;;"> (toplevel): import: tests/tns2_vm_trace.nim [Processing]";;0
"""
