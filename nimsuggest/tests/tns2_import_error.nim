# nimsuggest2's `chk` reports an error where a module fails and at every
# import up the chain that leads to it, so the IDE marks the imports too.

import mns2errmid

discard mid()

discard """
$nimsuggest2 $file
>chk $file:0:0
chk;;skUnknown;;;;Error;;$lib/system/fatal.nim;;62;;4;;"unhandled exception: */mns2errbase.nim(5, 3) `answer == 2`  [AssertionDefect]";;0
chk;;skUnknown;;;;Error;;$lib/std/assertions.nim;;40;;12;;"unhandled exception: */mns2errbase.nim(5, 3) `answer == 2`  [AssertionDefect]";;0
chk;;skUnknown;;;;Error;;$lib/std/assertions.nim;;45;;13;;"unhandled exception: */mns2errbase.nim(5, 3) `answer == 2`  [AssertionDefect]";;0
chk;;skUnknown;;;;Error;;$file;;4;;7;;"module \'mns2errmid\' has errors";;0
chk;;skUnknown;;;;Error;;*/mns2errmid.nim;;2;;7;;"module \'mns2errbase\' has errors";;0
chk;;skUnknown;;;;Error;;*/mns2errbase.nim;;5;;10;;"unhandled exception: */mns2errbase.nim(5, 3) `answer == 2`  [AssertionDefect]";;0
chk;;skUnknown;;;;Hint;;???;;0;;-1;;"> (toplevel): import: tests/tns2_import_error.nim [Processing]";;0
chk;;skUnknown;;;;Hint;;???;;0;;-1;;">> tns2_import_error: import: tests/mns2errmid.nim [Processing]";;0
chk;;skUnknown;;;;Hint;;???;;0;;-1;;">>> mns2errmid: import: tests/mns2errbase.nim [Processing]";;0
>chkFile $file:0:0
chk;;skUnknown;;;;Error;;$file;;4;;7;;"module \'mns2errmid\' has errors";;0
"""
