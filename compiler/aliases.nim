#
#
#           The Nim Compiler
#        (c) Copyright 2012 Andreas Rumpf
#
#    See the file "copying.txt", included in this
#    distribution, for details about the copyright.
#

## Simple alias analysis for the HLO and the code generators.

import
  ast, astalgo, types, trees

import std/intsets

when defined(nimPreviewSlimSystem):
  import std/assertions

type
  TAnalysisResult* = enum
    arNo, arMaybe, arYes

  PartFlag* = enum
    pfStructural    ## use structural prefix-chain detection and tree-walk
    pfBidirectional ## also check reverse direction per field in nkObjConstr
    pfReads         ## `a` is an expression that is evaluated while `b` is
                    ## written: decide by the locations `a` reads (see
                    ## `readMayAlias`) instead of the type of `a`

proc isCompileTimeOnlyNode*(n: PNode): bool {.inline.} =
  ## `typeof` and typedesc/static values describe types at compile time; they
  ## do not read the runtime location that alias analysis is protecting.
  n.kind == nkTypeOfExpr or (n.typ != nil and n.typ.isCompileTimeOnly)

proc isInertValue*(n: PNode): bool =
  ## Evaluating `n` reads no location and cannot raise: literals, `default(T)`,
  ## `zeroDefault(T)` and value constructors built from them. Such a field
  ## value needs no temporary in `dest = Constr(...)`; it can be constructed in
  ## place even after `dest` was destroyed (bugs #26707, #26711).
  case n.kind
  of nkCharLit..nkNilLit: result = true
  of nkExprColonExpr, nkHiddenStdConv, nkHiddenSubConv:
    result = isInertValue(n[1])
  of nkCurly, nkRange, nkBracket, nkPar, nkTupleConstr, nkObjConstr:
    # a `ref` constructor allocates, which can raise
    if n.typ != nil and n.typ.skipTypes(abstractInst).kind == tyRef: return false
    for it in sonsFrom(n, ord(n.kind == nkObjConstr)):
      if not isInertValue(it): return false
    result = true
  of nkCallKinds:
    result = n[0].kind == nkSym and n[0].sym.magic in {mDefault, mZeroDefault}
  else:
    result = n.isCompileTimeOnlyNode

func sameLocation*(a, b: PNode): bool =
  template sameConstIndex(a, b: PNode): bool =
    a.kind in nkLiterals and b.kind in nkLiterals and a.intVal == b.intVal
  var a = a
  var b = b
  while a.kind in {nkHiddenStdConv, nkHiddenSubConv, nkConv}: a = a[1]
  while b.kind in {nkHiddenStdConv, nkHiddenSubConv, nkConv}: b = b[1]
  if a.kind != b.kind: return false
  case a.kind
  of nkSym: result = a.sym.id == b.sym.id
  of nkDotExpr, nkCheckedFieldExpr:
    result = a[1].kind == nkSym and b[1].kind == nkSym and
             sameLocation(a[0], b[0]) and a[1].sym.id == b[1].sym.id
  of nkBracketExpr:
    result = sameLocation(a[0], b[0]) and sameConstIndex(a[1], b[1])
  of nkObjUpConv, nkObjDownConv, nkDerefExpr, nkHiddenDeref:
    result = sameLocation(a[0], b[0])
  else: result = false

proc isAccessorPrefixOf(a, b: PNode): bool =
  var cur = b
  while cur.kind in {nkDotExpr, nkBracketExpr, nkCheckedFieldExpr, nkObjUpConv,
                     nkObjDownConv, nkHiddenDeref, nkDerefExpr,
                     nkHiddenStdConv, nkHiddenSubConv, nkConv}:
    if sameLocation(cur, a): return true
    case cur.kind
    of nkDotExpr, nkBracketExpr, nkCheckedFieldExpr, nkObjUpConv, nkObjDownConv,
       nkHiddenDeref, nkDerefExpr:
      cur = cur[0]
    of nkHiddenStdConv, nkHiddenSubConv, nkConv:
      cur = cur[1]
    else: discard
  result = sameLocation(cur, a)

proc isPartOfAux(a, b: PType, marker: var IntSet): TAnalysisResult

proc isPartOfAux(n: PNode, b: PType, marker: var IntSet): TAnalysisResult =
  result = arNo
  case n.kind
  of nkRecList:
    for i in 0..<n.len:
      result = isPartOfAux(n[i], b, marker)
      if result == arYes: return
  of nkRecCase:
    assert(n[0].kind == nkSym)
    result = isPartOfAux(n[0], b, marker)
    if result == arYes: return
    for i in 1..<n.len:
      case n[i].kind
      of nkOfBranch, nkElse:
        result = isPartOfAux(lastSon(n[i]), b, marker)
        if result == arYes: return
      else: discard "isPartOfAux(record case branch)"
  of nkSym:
    result = isPartOfAux(n.sym.typ, b, marker)
  else: discard

proc isPartOfAux(a, b: PType, marker: var IntSet): TAnalysisResult =
  result = arNo
  if a == nil or b == nil: return
  if containsOrIncl(marker, a.id): return
  if compareTypes(a, b, dcEqIgnoreDistinct): return arYes
  case a.kind
  of tyObject:
    if a.baseClass != nil:
      result = isPartOfAux(a.baseClass.skipTypes(skipPtrs), b, marker)
    if result == arNo: result = isPartOfAux(a.n, b, marker)
  of tyGenericInst, tyDistinct, tyAlias, tySink:
    result = isPartOfAux(skipModifier(a), b, marker)
  of tySet, tyArray:
    result = isPartOfAux(a.elementType, b, marker)
  of tyTuple:
    for aa in a.kids:
      result = isPartOfAux(aa, b, marker)
      if result == arYes: return
  else: discard

proc isPartOf*(a, b: PType): TAnalysisResult =
  ## checks iff 'a' can be part of 'b'. Iterates over VALUE types!
  var marker = initIntSet()
  # watch out: parameters reversed because I'm too lazy to change the code...
  result = isPartOfAux(b, a, marker)

proc valueRoot(n: PNode): PNode =
  ## The location that `n` is a part of without following an indirection:
  ## `x` for `x.f[2].g`, but `x[]` for `x[].f` and `s[i]` for `s[i].f` when
  ## `s` is a seq.
  result = n
  while true:
    case result.kind
    of nkDotExpr, nkCheckedFieldExpr, nkObjUpConv, nkObjDownConv:
      result = result[0]
    of nkBracketExpr:
      if result[0].typ != nil and
          result[0].typ.skipTypes(abstractInst).kind in {tyArray, tyTuple}:
        result = result[0]
      else:
        break
    of nkHiddenStdConv, nkHiddenSubConv, nkConv:
      result = result[1]
    else:
      break

proc typesOverlap(a, b: PType): bool =
  ## Whether a location of type `a` and one of type `b` can share memory: one of
  ## the two types has to contain the other.
  let a = a.skipTypes(abstractInst + {tyVar, tyLent})
  let b = b.skipTypes(abstractInst + {tyVar, tyLent})
  result = isPartOf(a, b) != arNo or isPartOf(b, a) != arNo

proc isStackSlot(s: PSym; freshLocals: bool): bool =
  ## `s` is a local of the current routine that nothing can point to. With
  ## `freshLocals` the location is reached through a parameter: it existed
  ## before any local of the current routine did, so even a local whose
  ## address was taken is not part of it (bug #26916).
  s.kind in {skVar, skLet, skForVar, skTemp} and
    {sfGlobal, sfThread} * s.flags == {} and
    (freshLocals or sfAddrTaken notin s.flags)

proc elementsMayAlias(typ: PType; t: PType): bool =
  ## A value of type `typ` refers to memory elsewhere (a pointer, a view, a
  ## seq or string buffer): can a `t` live there?
  let k = typ.skipTypes(abstractInst)
  case k.kind
  of tyPtr, tyRef, tyVar, tyLent, tyOpenArray, tyVarargs, tyUncheckedArray:
    result = typesOverlap(k.elementType, t)
  of tySequence:
    # the buffer is an allocation of its own that holds only elements: a `t`
    # can live there only as (a part of) an element (bug #26917)
    result = isPartOf(t.skipTypes(abstractInst + {tyVar, tyLent}),
                      k.elementType.skipTypes(abstractInst)) != arNo
  of tyString:
    # the buffer holds only characters
    result = t.skipTypes(abstractInst).kind == tyChar
  of tyPointer, tyProc, tyCstring:
    # untyped memory, or code that can read anything (a closure)
    result = true
  else:
    result = false

proc readMayAlias(n: PNode; t: PType; freshLocals = false): bool

proc pointerMayAlias(n: PNode; t: PType; freshLocals: bool): bool =
  ## Whether reading the pointer value `n` (not what it points to) can read
  ## memory of an object of type `t` reached through a pointer.
  if n.kind == nkSym:
    let s = n.sym
    case s.kind
    of skParam: result = false # a copy of the argument
    of skVar, skLet, skForVar, skTemp, skResult:
      result = not isStackSlot(s, freshLocals) and typesOverlap(s.typ, t)
    else: result = false
  else:
    result = readMayAlias(n, t, freshLocals)

proc readMayAlias(n: PNode; t: PType; freshLocals = false): bool =
  ## Whether evaluating `n` can read the memory of an object of type `t` that
  ## is reached through a pointer. This is decided by the value root of every
  ## location `n` reads, not only by the type of what it reads (bugs #26687,
  ## #26904): `x.f` for a local `x` reads the stack slot of `x`, which is not
  ## part of any object behind a pointer, whatever the type of `x.f` is.
  ## A call is a new value; what a callee reads on its own (globals, closures)
  ## is not covered here.
  if n == nil or n.isCompileTimeOnlyNode: return false
  case n.kind
  of nkDotExpr, nkCheckedFieldExpr, nkObjUpConv, nkObjDownConv, nkBracketExpr,
      nkHiddenStdConv, nkHiddenSubConv, nkConv:
    let r = valueRoot(n)
    # array indexes along the path are read too:
    var it = n
    while it != r:
      case it.kind
      of nkBracketExpr:
        if readMayAlias(it[1], t, freshLocals): return true
        it = it[0]
      of nkHiddenStdConv, nkHiddenSubConv, nkConv: it = it[1]
      else: it = it[0]
    if r == n:
      # an element of a seq, string, `openArray` or `UncheckedArray`
      return n.typ == nil or typesOverlap(n.typ, t) or
             pointerMayAlias(n[0], t, freshLocals) or readMayAlias(n[1], t, freshLocals)
    # `n` is a part of `r`: unless one of the types of `n` and `t` contains
    # the other, `n` is not part of a `t` and does not contain one
    let partMayOverlap = n.typ == nil or typesOverlap(n.typ, t)
    case r.kind
    of nkSym:
      result = partMayOverlap and readMayAlias(r, t, freshLocals)
    of nkHiddenDeref, nkDerefExpr:
      result = (partMayOverlap and (r.typ == nil or typesOverlap(r.typ, t))) or
               pointerMayAlias(r[0], t, freshLocals)
    of nkBracketExpr:
      result = (partMayOverlap and (r.typ == nil or typesOverlap(r.typ, t))) or
               pointerMayAlias(r[0], t, freshLocals) or readMayAlias(r[1], t, freshLocals)
    else:
      # a call or another expression: a new value
      result = readMayAlias(r, t, freshLocals)
  of nkHiddenDeref, nkDerefExpr:
    # what the pointer points to can be a `t` or be inside one
    result = n.typ == nil or typesOverlap(n.typ, t) or pointerMayAlias(n[0], t, freshLocals)
  of nkSym:
    let s = n.sym
    if s.kind notin {skVar, skLet, skForVar, skTemp, skParam, skResult}:
      # constants, routines, types and field names (bug #26915)
      return false
    if s.typ == nil: return true
    let k = s.typ.skipTypes(abstractInst + {tyRange}).kind
    if k in {tySequence, tyString}:
      # reading the whole seq or string reads its buffer
      result = elementsMayAlias(s.typ, t)
    elif k in {tyVar, tyLent, tyOpenArray, tyVarargs}:
      # the location behind a view is read through `nkHiddenDeref` and
      # indexing; a call that receives the view is checked by its argument
      result = false
    else:
      case s.kind
      of skVar, skLet, skForVar, skTemp:
        # a local is a stack slot of its own, unless something can point to it
        result = not isStackSlot(s, freshLocals) and typesOverlap(s.typ, t)
      of skParam:
        # a scalar parameter is a copy; an object, array, tuple or set can be
        # passed as a pointer to the caller's location
        result = k notin {tyBool, tyChar, tyEnum, tyInt..tyUInt64,
                          tyFloat..tyFloat128, tyPtr, tyRef, tyPointer,
                          tyCstring, tyNil, tyProc} and
                 typesOverlap(s.typ, t)
      else:
        # `result` can be a hidden pointer to the caller's destination
        result = typesOverlap(s.typ, t)
  of nkHiddenAddr, nkAddr:
    # whoever receives the address can read the location
    result = readMayAlias(n[0], t, freshLocals)
  of nkCallKinds:
    # the result is a new value; the callee reads its arguments, and through
    # a pointer argument also what it points to
    result = false
    for i in 1..<n.len:
      let arg = n[i]
      if arg.isCompileTimeOnlyNode: continue
      if readMayAlias(arg, t, freshLocals): return true
      if arg.kind notin {nkHiddenAddr, nkAddr} and arg.typ != nil and
          elementsMayAlias(arg.typ, t):
        return true
  of nkCharLit..nkNilLit, nkEmpty, nkType, nkLambdaKinds:
    result = false
  of nkObjConstr:
    # the first son is the type, e.g. `G[int]` which looks like an index
    # operation (bug #26915)
    result = false
    for i in 1..<n.len:
      if readMayAlias(n[i], t, freshLocals): return true
  of nkExprColonExpr:
    # the first son names a field or a tuple element
    result = readMayAlias(n[1], t, freshLocals)
  else:
    result = false
    for it in sons(n):
      if readMayAlias(it, t, freshLocals): return true

proc rootMayOverlap(a: PNode; t: PType): bool =
  ## `a` lies inside its value root, so `a` can only overlap a location of
  ## type `t` if its root can: one of the two types has to contain the other
  ## (bug #26869: in `b[] = B(data: a.data)` the field `a.data` has a type that
  ## is part of `B`, but `a: A` cannot overlap a `B`).
  let r = valueRoot(a)
  if r == a or r.typ == nil: return true
  let rt = r.typ.skipTypes(abstractInst + {tyVar, tyLent})
  result = isPartOf(rt, t) != arNo or isPartOf(t, rt) != arNo

proc isParamRooted(n: PNode): bool =
  ## `n` is a pointer that a parameter of the current routine holds: what it
  ## points to is older than every local of the current routine.
  var n = n
  while n.kind in {nkHiddenStdConv, nkHiddenSubConv, nkConv}: n = n[1]
  result = n.kind == nkSym and n.sym.kind == skParam

proc isPartOf*(a, b: PNode; flags: set[PartFlag] = {}): TAnalysisResult =
  ## Checks if location `a` can be part of location `b`: i.e. whether writing to
  ## `b` could affect what `a` reads. We treat seqs and strings as pointers
  ## because the code gen often just passes them as such.
  ##
  ## Note: `a` can only be part of `b`, if `a`'s type can be part of `b`'s
  ## type. Since however type analysis is more expensive, we perform it only
  ## if necessary.
  ##
  ## When `pfStructural` is set additional aliasing is detected:
  ## * a structural prefix of an accessor chain is considered part of it
  ##   (e.g. `x.f <| x.f.g`). Normally `x.f !<| x.f.g` because the
  ##   same-kind `nkDotExpr` comparison treats the differing field names as
  ##   siblings, but `pfStructural` walks the chain to recognise the
  ##   relationship.
  ## * Unrecognised node kinds are traversed recursively.
  ##
  ## When `pfBidirectional` is set:
  ## * In `nkObjConstr` the reverse direction `isPartOf(value, a)` is also
  ##   checked per field value so that reads hidden behind calls/closures
  ##   are detected.
  ##
  ## cases:
  ##
  ## YES-cases:
  ##  ```
  ##  x    <| x   # for general trees
  ##  x[]  <| x
  ##  x[i] <| x
  ##  x.f  <| x
  ##  x.f  <| x.f.g   # when pfStructural (prefix chain)
  ##  ```
  ##
  ## NO-cases:
  ## ```
  ## x           !<| y    # depending on type and symbol kind
  ## x[constA]   !<| x[constB]
  ## x.f         !<| x.g          # sibling fields at same level
  ## x.f         !<| y.f  iff x !<= y
  ## ```
  ##
  ## MAYBE-cases:
  ##
  ##  ```
  ##  x[] ?<| y[]   iff compatible type
  ##
  ##
  ##  x[]  ?<| y  depending on type
  ##  ```
  if a.isCompileTimeOnlyNode or b.isCompileTimeOnlyNode:
    return arNo
  # Literals do not read a runtime location. In particular, the reverse
  # constructor check must not mistake a literal for a read through a ref
  # merely because its type occurs in the referenced object.
  if a.kind in {nkCharLit..nkNilLit} or b.kind in {nkCharLit..nkNilLit}:
    return arNo

  if a.kind == b.kind:
    case a.kind
    of nkSym:
      const varKinds = {skVar, skLet, skTemp, skResult, skProc, skFunc}
      # same symbol: aliasing:
      if a.sym.id == b.sym.id: result = arYes
      elif a.sym.kind in varKinds or b.sym.kind in varKinds:
        # actually, a param could alias a var but we know that cannot happen
        # here. XXX make this more generic
        result = arNo
      else:
        # use expensive type check:
        if isPartOf(a.sym.typ, b.sym.typ) != arNo:
          result = arMaybe
        else:
          result = arNo
    of nkBracketExpr:
      result = isPartOf(a[0], b[0], flags)
      if a.len >= 2 and b.len >= 2:
        # array accesses:
        if result == arYes and isDeepConstExpr(a[1]) and isDeepConstExpr(b[1]):
          # we know it's the same array and we have 2 constant indexes;
          # if they are
          var x = if a[1].kind == nkHiddenStdConv: a[1][1] else: a[1]
          var y = if b[1].kind == nkHiddenStdConv: b[1][1] else: b[1]

          if sameValue(x, y): result = arYes
          elif pfStructural in flags and isAccessorPrefixOf(a, b):
            result = arYes
          else: result = arNo
        elif pfStructural in flags and isAccessorPrefixOf(a, b):
          result = arYes
        # else: maybe and no are accurate
      else:
        # pointer derefs:
        if result != arYes:
          if isPartOf(a.typ, b.typ) != arNo: result = arMaybe

    of nkDotExpr:
      result = isPartOf(a[0], b[0], flags)
      if result != arNo:
        # if the fields are different, it's not the same location
        if a[1].sym.id != b[1].sym.id:
          if pfStructural in flags and isAccessorPrefixOf(a, b):
            result = arYes
          else:
            result = arNo

    of nkHiddenDeref, nkDerefExpr:
      result = isPartOf(a[0], b[0], flags)
      # weaken because of indirection, unless one side is the only pointer
      # to its object:
      if result != arYes and {nfFreshDeref} * (a.flags + b.flags) == {}:
        if isPartOf(a.typ, b.typ) != arNo: result = arMaybe

    of nkHiddenStdConv, nkHiddenSubConv, nkConv:
      result = isPartOf(a[1], b[1], flags)
    of nkObjUpConv, nkObjDownConv, nkCheckedFieldExpr:
      result = isPartOf(a[0], b[0], flags)
    else: result = arNo
    # Calls return a new location, so a default of ``arNo`` is fine.
  else:
    # go down recursively; this is quite demanding:
    const
      Ix0Kinds = {nkDotExpr, nkBracketExpr, nkObjUpConv, nkObjDownConv,
                  nkCheckedFieldExpr, nkHiddenAddr}
      Ix1Kinds = {nkHiddenStdConv, nkHiddenSubConv, nkConv}
      DerefKinds = {nkHiddenDeref, nkDerefExpr}
    case b.kind
    of Ix0Kinds:
      # a* !<| b.f  iff  a* !<| b
      result = isPartOf(a, b[0], flags)

    of DerefKinds:
      # a* !<| b[] iff
      result = arNo
      if nfFreshDeref in b.flags:
        # nothing but `b[0]` points to the object
        result = isPartOf(a, b[0], flags)
      elif pfReads in flags:
        # `a` is evaluated while `b[]` is written (the reverse check of an
        # object constructor, bug #26687): any location that `a` reads counts
        if readMayAlias(a, b.typ, freshLocals = isParamRooted(b[0])):
          result = isPartOf(a, b[0], flags)
          if result == arNo: result = arMaybe
      elif a.kind == nkSym and a.sym.kind == skTemp and sfGlobal notin a.sym.flags:
        # a compiler introduced temporary is a local whose address is not
        # taken, it cannot live behind a pointer
        discard
      elif isPartOf(a.typ, b.typ) != arNo and rootMayOverlap(a, b.typ):
        # `a` can only be a part of `b[]` if its type can be a part of
        # `b[]`'s type. `readMayAlias` must not be used here: its type check
        # is symmetric, so `r[] = f(x)` with `x: var byte` would lose NRVO and
        # copy a huge call result through a stack temporary.
        result = isPartOf(a, b[0], flags)
        if result == arNo: result = arMaybe

    of Ix1Kinds:
      # a* !<| T(b)  iff a* !<| b
      result = isPartOf(a, b[1], flags)

    of nkSym:
      # b is an atom, so we have to check a:
      case a.kind
      of Ix0Kinds:
        # a.f !<| b*  iff  a.f !<| b*
        result = isPartOf(a[0], b, flags)
      of Ix1Kinds:
        result = isPartOf(a[1], b, flags)

      of DerefKinds:
        if nfFreshDeref in a.flags:
          result = isPartOf(a[0], b, flags)
        elif isPartOf(a.typ, b.typ) != arNo:
          result = isPartOf(a[0], b, flags)
          if result == arNo: result = arMaybe
        else:
          result = arNo
      else: result = arNo
    of nkObjConstr:
      result = arNo
      for i in 1..<b.len:
        let res = isPartOf(a, b[i][1], flags)
        if res != arNo:
          result = res
          if res == arYes: break
        if pfBidirectional in flags:
          let res2 = isPartOf(b[i][1], a, {pfStructural, pfReads})
          if res2 != arNo:
            result = res2
            if res2 == arYes: break
    of nkCallKinds:
      result = arNo
      for i in 1..<b.len:
        # A call such as `fill(typeof(result.f))` has a compile-time-only
        # argument. It must not make the object constructor look aliased with
        # `result.f`; runtime arguments remain subject to the normal analysis.
        if b[i].isCompileTimeOnlyNode:
          continue
        let res = isPartOf(a, b[i], flags)
        if res != arNo:
          result = res
          if res == arYes: break
    of nkBracket:
      # every element can read `a`, not just the first one (bug #26329)
      result = arNo
      for i in 0..<b.len:
        let res = isPartOf(a, b[i], flags)
        if res != arNo:
          result = res
          if res == arYes: break
    else:
      if pfStructural in flags:
        for i in 0..<b.safeLen:
          if isPartOf(a, b[i], flags) != arNo: return arMaybe
      result = arNo
