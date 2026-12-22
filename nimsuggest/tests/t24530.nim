proc bug(a: string): string =
  if a == "":
    const compiledFile = readFile("t24530_no_such_file.json")
    return compiledFile
  else:
    return a

echo bug("aa")#[!]#

discard """
$nimsuggest --tester $file
>chk $1
chk;;skUnknown;;;;Hint;;???;;0;;-1;;">> (toplevel): import(dirty): tests/t24530.nim [Processing]";;0
chk;;skUnknown;;;;Error;;$file;;3;;33;;"unhandled exception: cannot open: t24530_no_such_file.json [IOError]";;0
chk;;skUnknown;;;;Error;;$file;;3;;33;;"constant expression expected";;0
"""
