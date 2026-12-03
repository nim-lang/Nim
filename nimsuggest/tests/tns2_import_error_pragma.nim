# As tns2_import_error, for a module that fails with an `{.error.}` pragma.

import mns2errpragmamid

discard mid()

discard """
$nimsuggest2 $file
>chk $file:0:0
chk;;skUnknown;;;;Error;;*/mns2errpragma.nim;;4;;7;;"some error";;0
chk;;skUnknown;;;;Error;;$file;;3;;7;;"module \'mns2errpragmamid\' has errors";;0
chk;;skUnknown;;;;Error;;*/mns2errpragmamid.nim;;2;;7;;"module \'mns2errpragma\' has errors";;0
chk;;skUnknown;;;;Hint;;???;;0;;-1;;"> (toplevel): import: tests/tns2_import_error_pragma.nim [Processing]";;0
chk;;skUnknown;;;;Hint;;???;;0;;-1;;">> tns2_import_error_pragma: import: tests/mns2errpragmamid.nim [Processing]";;0
chk;;skUnknown;;;;Hint;;???;;0;;-1;;">>> mns2errpragmamid: import: tests/mns2errpragma.nim [Processing]";;0
"""
