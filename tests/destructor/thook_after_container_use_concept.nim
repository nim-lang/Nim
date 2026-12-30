discard """
  matrix: "--mm:orc; --mm:refc"
  cmd: "nim check --hints:off $options $file"
  action: "reject"
"""

# like thook_after_container_use, but the contained type was inferred by a
# concept: `T` is then a `tyInferred` that wraps the type

type
  HasGet[T] = concept c
    get(c) is T

  InSeq = object
    x: int
  SeqSource = object

  InObject = object
    x: int
  ObjectSource = object
  Box[T] = object
    t: T

proc get(s: SeqSource): InSeq {.importc, nodecl.}
proc get(s: ObjectSource): InObject {.importc, nodecl.}

proc useSeq[T](c: HasGet[T]) =
  var s: seq[T]
  discard s.len

proc useObject[T](c: HasGet[T]) =
  var b: Box[T]
  discard b

useSeq(SeqSource())
useObject(ObjectSource())

proc `=destroy`(x: InSeq) = discard #[tt.Error
^ cannot bind another '=destroy' to: InSeq; previous declaration was constructed here implicitly: thook_after_container_use_concept.nim(28, 7)]#
proc `=destroy`(x: InObject) = discard #[tt.Error
^ cannot bind another '=destroy' to: InObject; previous declaration was constructed here implicitly: thook_after_container_use_concept.nim(32, 7)]#
