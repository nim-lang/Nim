type DB*[N: static[int]] = distinct int
proc read*(val: DB) =
  echo DB.N

proc fromA*() =
  var x: DB[32]
  read(x)

type DT*[T] = distinct int
proc name*(val: DT) =
  echo $DT.T

type DynBytes*[minLen: static[int] = 0, maxLen: static[int] = high(int)] =
  distinct seq[byte]
proc maxLen*[T: DynBytes](t: type T): int = T.maxLen

proc fromB*() =
  var x: DT[int]
  name(x)
  echo maxLen(DynBytes[0, 8])
