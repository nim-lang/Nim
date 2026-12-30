# `chk` reports the errors of every project nimsuggest2 is started with, not
# only of the project answering it: `mns2errmid` fails through the module it
# imports, while this project and `mns2lib` build without errors, so only
# `mns2errmid` is compiled again.

proc clean(): int = 1

discard clean()

discard """
$nimsuggest2 $file $path/mns2errmid.nim $path/mns2lib.nim
>chk $file:0:0
chk;;skUnknown;;;;Hint;;???;;0;;-1;;">> (toplevel): import(dirty): tests/tns2_chk_projects.nim [Processing]";;0
chk;;skUnknown;;;;Error;;*/mns2errmid.nim;;2;;7;;"module \'mns2errbase\' has errors";;0
chk;;skUnknown;;;;Error;;$lib/std/assertions.nim;;40;;12;;"unhandled exception: */mns2errbase.nim(5, 3) `answer == 2`  [AssertionDefect]";;0
chk;;skUnknown;;;;Error;;$lib/std/assertions.nim;;45;;13;;"unhandled exception: */mns2errbase.nim(5, 3) `answer == 2`  [AssertionDefect]";;0
chk;;skUnknown;;;;Error;;$lib/system/fatal.nim;;62;;4;;"unhandled exception: */mns2errbase.nim(5, 3) `answer == 2`  [AssertionDefect]";;0
chk;;skUnknown;;;;Error;;*/mns2errbase.nim;;5;;10;;"unhandled exception: */mns2errbase.nim(5, 3) `answer == 2`  [AssertionDefect]";;0
chk;;skUnknown;;;;Hint;;???;;0;;-1;;"> (toplevel): import: tests/mns2errmid.nim [Processing]";;0
chk;;skUnknown;;;;Hint;;???;;0;;-1;;">> mns2errmid: import: tests/mns2errbase.nim [Processing]";;0
"""
