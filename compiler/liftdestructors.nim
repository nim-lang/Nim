#
#
#           The Nim Compiler
#        (c) Copyright 2015 Andreas Rumpf
#
#    See the file "copying.txt", included in this
#    distribution, for details about the copyright.
#

## This module implements lifting for type-bound operations
## (`=sink`, `=copy`, `=destroy`, `=deepCopy`, `=wasMoved`, `=dup`).

import modulegraphs, lineinfos, idents, ast, renderer, semdata,
  sighashes, lowerings, options, types, msgs, magicsys, ccgutils

import std/[intsets, tables]
from trees import isCaseObj

when defined(nimPreviewSlimSystem):
  import std/assertions

type
  TLiftCtx = object
    g: ModuleGraph
    info: TLineInfo # for construction
    kind: TTypeAttachedOp
    fn: PSym
    asgnForType: PType
    recurse: bool
    inSeqElem: bool # inside the elements of a seq without the new runtime
    addMemReset: bool    # add wasMoved() call after destructor call
    canRaise: bool
    filterDiscriminator: PSym  # we generating destructor for case branch
    c: PContext # c can be nil, then we are called from lambdalifting!
    idgen: IdGenerator
    ownedEdge: bool # filling the body for an `owned` location (RFC #575)
    freshBranch: bool # wasMoved: resetting a just selected branch whose bytes
                      # are left over from another branch (bug #26519)

template destructor*(t: PType): PSym = getAttachedOp(c.g, t, attachedDestructor)
template assignment*(t: PType): PSym = getAttachedOp(c.g, t, attachedAsgn)
template dup*(t: PType): PSym = getAttachedOp(c.g, t, attachedDup)
template asink*(t: PType): PSym = getAttachedOp(c.g, t, attachedSink)

proc fillBody(c: var TLiftCtx; t: PType; body, x, y: PNode)
proc produceSym(g: ModuleGraph; c: PContext; typ: PType; kind: TTypeAttachedOp;
              info: TLineInfo; idgen: IdGenerator): PSym

proc createTypeBoundOps*(g: ModuleGraph; c: PContext; orig: PType; info: TLineInfo;
                         idgen: IdGenerator)

proc at(a, i: PNode, elemType: PType): PNode =
  result = newNodeI(nkBracketExpr, a.info, 2)
  result[0] = a
  result[1] = i
  result.typ = elemType

proc destructorOverridden(g: ModuleGraph; t: PType): bool =
  let op = getAttachedOp(g, t, attachedDestructor)
  op != nil and sfOverridden in op.flags

proc fillBodyTup(c: var TLiftCtx; t: PType; body, x, y: PNode) =
  for i, a in t.ikids:
    let lit = lowerings.newIntLit(c.g, x.info, i)
    let b = if c.kind == attachedTrace: y else: y.at(lit, a)
    fillBody(c, a, body, x.at(lit, a), b)

proc dotField(x: PNode, f: PSym): PNode =
  result = newNodeI(nkDotExpr, x.info, 2)
  if x.typ.skipTypes(abstractInst).kind == tyVar:
    result[0] = x.newDeref
  else:
    result[0] = x
  result[1] = newSymNode(f, x.info)
  result.typ = f.typ

proc newAsgnStmt(le, ri: PNode): PNode =
  result = newNodeI(nkAsgn, le.info, 2)
  result[0] = le
  result[1] = ri

proc genBuiltin*(g: ModuleGraph; idgen: IdGenerator; magic: TMagic; name: string; i: PNode): PNode =
  result = newNodeI(nkCall, i.info)
  result.add createMagic(g, idgen, name, magic).newSymNode
  result.add i

proc genBuiltin(c: var TLiftCtx; magic: TMagic; name: string; i: PNode): PNode =
  result = genBuiltin(c.g, c.idgen, magic, name, i)

proc defaultOp(c: var TLiftCtx; t: PType; body, x, y: PNode) =
  if c.kind in {attachedAsgn, attachedDeepCopy, attachedSink, attachedDup}:
    body.add newAsgnStmt(x, y)
  elif c.kind == attachedDestructor and c.addMemReset:
    let call = genBuiltin(c, mDefault, "default", x)
    call.typ = t
    body.add newAsgnStmt(x, call)
  elif c.kind == attachedWasMoved:
    body.add genBuiltin(c, mWasMoved, "wasMoved", x)

proc genAddr(c: var TLiftCtx; x: PNode): PNode =
  # These synthesized addresses are always passed to codegen procs that expect a
  # genuine pointer (nimAsgnYrc, nimSinkYrc, destructors, ...). `addr(deref x)`
  # collapses to `x` only when `x` is a real pointer; on the C++ backend a `var`
  # parameter is a C++ reference, so we must keep the `nkHiddenAddr` to actually
  # take its address (`&dest`) instead of passing the reference's value. Likewise
  # `tfVarIsPtr` keeps the C++ backend from lowering the synthesized address back
  # to a reference and dropping the `&` (e.g. a closure's `tyPointer` env). See
  # #26026 CI (yrc + cpp).
  if x.kind == nkHiddenDeref and c.g.config.backend != backendCpp:
    checkSonsLen(x, 1, c.g.config)
    result = x[0]
  else:
    let addrTyp = makeVarType(x.typ.owner, x.typ, c.idgen)
    addrTyp.incl tfVarIsPtr
    result = newNodeIT(nkHiddenAddr, x.info, addrTyp)
    result.add x

proc genWhileLoop(c: var TLiftCtx; i, dest: PNode): PNode =
  result = newNodeI(nkWhileStmt, c.info, 2)
  let cmp = genBuiltin(c, mLtI, "<", i)
  cmp.add genLen(c.g, dest)
  cmp.typ = getSysType(c.g, c.info, tyBool)
  result[0] = cmp
  result[1] = newNodeI(nkStmtList, c.info)

proc genIf(c: var TLiftCtx; cond, action: PNode): PNode =
  result = newTree(nkIfStmt, newTree(nkElifBranch, cond, action))

proc genContainerOf(c: var TLiftCtx; objType: PType, field, x: PSym): PNode =
  # generate: cast[ptr ObjType](cast[int](addr(x)) - offsetOf(objType.field))
  let intType = getSysType(c.g, unknownLineInfo, tyInt)

  let addrOf = newNodeIT(nkAddr, c.info, makePtrType(x.owner, x.typ, c.idgen))
  addrOf.add newDeref(newSymNode(x))
  let castExpr1 = newNodeIT(nkCast, c.info, intType)
  castExpr1.add newNodeIT(nkType, c.info, intType)
  castExpr1.add addrOf

  let dotExpr = newNodeIT(nkDotExpr, c.info, x.typ)
  dotExpr.add newNodeIT(nkType, c.info, objType)
  dotExpr.add newSymNode(field)

  let offsetOf = genBuiltin(c, mOffsetOf, "offsetof", dotExpr)
  offsetOf.typ = intType

  let minusExpr = genBuiltin(c, mSubI, "-", castExpr1)
  minusExpr.typ = intType
  minusExpr.add offsetOf

  let objPtr = makePtrType(objType.owner, objType, c.idgen)
  result = newNodeIT(nkCast, c.info, objPtr)
  result.add newNodeIT(nkType, c.info, objPtr)
  result.add minusExpr

proc destructorCall(c: var TLiftCtx; op: PSym; x: PNode): PNode =
  var destroy = newNodeIT(nkCall, x.info, op.typ.returnType)
  destroy.add(newSymNode(op))
  if op.typ.firstParamType.kind != tyVar:
    destroy.add x
  else:
    destroy.add genAddr(c, x)
  if sfNeverRaises notin op.flags:
    c.canRaise = true
  if c.addMemReset:
    result = newTree(nkStmtList, destroy, genBuiltin(c, mWasMoved,  "wasMoved", x))
  else:
    result = destroy

proc genWasMovedCall(c: var TLiftCtx; op: PSym; x: PNode): PNode =
  result = newNodeIT(nkCall, x.info, op.typ.returnType)
  result.add(newSymNode(op))
  result.add genAddr(c, x)

proc fillBodyObj(c: var TLiftCtx; n, body, x, y: PNode; enforceDefaultOp: bool, enforceWasMoved = false) =
  case n.kind
  of nkSym:
    if c.filterDiscriminator != nil: return
    let f = n.sym
    let b = if c.kind == attachedTrace: y else: y.dotField(f)
    if (sfCursor in f.flags and c.g.config.selectedGC in {gcArc, gcAtomicArc, gcOrc, gcYrc, gcHooks}) or
        enforceDefaultOp:
      defaultOp(c, f.typ, body, x.dotField(f), b)
    else:
      if enforceWasMoved:
        body.add genBuiltin(c, mWasMoved, "wasMoved", x.dotField(f))
      fillBody(c, f.typ, body, x.dotField(f), b)
  of nkNilLit: discard
  of nkRecCase:
    # XXX This is only correct for 'attachedSink'!
    var localEnforceDefaultOp = enforceDefaultOp
    if c.kind == attachedSink:
      # the value needs to be destroyed before we assign the selector
      # or the value is lost
      let prevKind = c.kind
      let prevAddMemReset = c.addMemReset
      c.kind = attachedDestructor
      c.addMemReset = true
      fillBodyObj(c, n, body, x, y, enforceDefaultOp = false)
      c.kind = prevKind
      c.addMemReset = prevAddMemReset
      localEnforceDefaultOp = true

    if c.kind notin {attachedDestructor, attachedWasMoved}:
      # copy the selector before case stmt, but destroy (or reset) after case stmt:
      # the branch fields can only be reached while the selector still has its old value
      fillBodyObj(c, n[0], body, x, y, enforceDefaultOp = false)

    let oldfilterDiscriminator = c.filterDiscriminator
    if c.filterDiscriminator == n[0].sym:
      c.filterDiscriminator = nil # we have found the case part, proceed as normal

    # we need to generate a case statement:
    proc genCaseStmt(c: var TLiftCtx; n, x, y: PNode; enforceDefaultOp: bool;
                     emptyBranches: var int): PNode {.nimcall.} =
      result = newNodeI(nkCaseStmt, c.info)
      # XXX generate 'if' that checks same branches
      # generate selector:
      result.add dotField(x, n[0].sym)
      # copy the branches over, but replace the fields with the for loop body:
      for i in 1..<n.len:
        var branch = copyTree(n[i])
        branch[^1] = newNodeI(nkStmtList, c.info)

        fillBodyObj(c, n[i].lastSon, branch[^1], x, y,
                    enforceDefaultOp = enforceDefaultOp, enforceWasMoved = c.kind == attachedAsgn)
        if branch[^1].len == 0: inc emptyBranches
        result.add(branch)

    var emptyBranches = 0
    if not c.freshBranch:
      # in a fresh branch the selector is garbage: it must not be read before
      # it is reset below
      let caseStmt = genCaseStmt(c, n, x, y, localEnforceDefaultOp, emptyBranches)
      if emptyBranches != n.len-1:
        body.add(caseStmt)

    if c.kind in {attachedDestructor, attachedWasMoved}:
      # destructor/wasMoved for selector is done after case stmt
      fillBodyObj(c, n[0], body, x, y, enforceDefaultOp = false)
    if c.kind == attachedWasMoved:
      # the reset selector now selects a different branch whose fields
      # overlap the old ones: reset them too, the old branch's hooks
      # need not have cleared every byte. The nested selectors of that branch
      # are leftover bytes too, so they are reset before they are read:
      let prevFresh = c.freshBranch
      c.freshBranch = true
      var freshEmpty = 0
      let freshCase = genCaseStmt(c, n, x, y, localEnforceDefaultOp, freshEmpty)
      if freshEmpty != n.len-1:
        body.add freshCase
      c.freshBranch = prevFresh
    c.filterDiscriminator = oldfilterDiscriminator
  of nkRecList:
    # destroys in reverse order #24719
    if c.kind == attachedDestructor:
      for i in countdown(n.len-1, 0):
        fillBodyObj(c, n[i], body, x, y, enforceDefaultOp, enforceWasMoved)
    else:
      for t in items(n): fillBodyObj(c, t, body, x, y, enforceDefaultOp, enforceWasMoved)
  else:
    illFormedAstLocal(n, c.g.config)

proc fillBodyObjTImpl(c: var TLiftCtx; t: PType, body, x, y: PNode) =
  template fillBase =
    if t.baseClass != nil:
      let dest = newNodeIT(nkHiddenSubConv, c.info, t.baseClass)
      dest.add newNodeI(nkEmpty, c.info)
      dest.add x
      var src = y
      if c.kind in {attachedAsgn, attachedDeepCopy, attachedSink}:
        src = newNodeIT(nkHiddenSubConv, c.info, t.baseClass)
        src.add newNodeI(nkEmpty, c.info)
        src.add y

      fillBody(c, skipTypes(t.baseClass, abstractPtrs), body, dest, src)
  template fillFields =
    fillBodyObj(c, t.n, body, x, y, enforceDefaultOp = false)

  if c.kind == attachedDestructor:
    # destroys in reverse order #24719
    fillFields()
    fillBase()
  else:
    fillBase()
    fillFields()

proc stashObjFields(c: var TLiftCtx; t: PType; x, decls, save, destroy: PNode)

proc stashValue(c: var TLiftCtx; t: PType; v, decls, save, destroy: PNode) =
  var temp = newSym(skTemp, getIdent(c.g.cache, lowerings.genPrefix), c.idgen, c.fn, c.info)
  temp.typ = t
  incl(temp.flagsImpl, sfFromGeneric)
  let tmp = newSymNode(temp)
  let prevKind = c.kind
  c.kind = attachedDestructor
  var d = newNodeI(nkStmtList, c.info)
  fillBody(c, t, d, tmp, tmp)
  c.kind = prevKind
  if d.len > 0:
    decls.addVar(tmp, newNodeI(nkEmpty, c.info))
    save.add newTreeI(nkFastAsgn, c.info, tmp, v)
    destroy.add d

proc stashFields(c: var TLiftCtx; n, x, decls, save, destroy: PNode) =
  ## `save` copies the fields of `x` that need to be destroyed bitwise into
  ## temporaries declared in `decls`, `destroy` destroys these temporaries.
  ## Fields without a destructor are not remembered, so a large array does not
  ## end up on the stack.
  case n.kind
  of nkSym:
    let f = n.sym
    if sfCursor in f.flags and c.g.config.selectedGC in {gcArc, gcAtomicArc, gcOrc, gcYrc, gcHooks}:
      return
    let ft = f.typ.skipTypes(abstractInst)
    if ft.kind == tyObject and ft.n != nil and tfUnion notin ft.flags and
        (ft.sym == nil or sfImportc notin ft.sym.flags) and
        not destructorOverridden(c.g, ft):
      # its destructor is lifted and destroys field by field, so remembering
      # its fields is the same:
      stashObjFields(c, ft, x.dotField(f), decls, save, destroy)
      return
    stashValue(c, f.typ, x.dotField(f), decls, save, destroy)
  of nkNilLit: discard
  of nkRecCase:
    var saveCase = newNodeI(nkCaseStmt, c.info)
    var destroyCase = newNodeI(nkCaseStmt, c.info)
    let kind = n[0].sym
    var temp = newSym(skTemp, getIdent(c.g.cache, lowerings.genPrefix), c.idgen, c.fn, c.info)
    temp.typ = kind.typ
    incl(temp.flagsImpl, sfFromGeneric)
    let oldKind = newSymNode(temp)
    saveCase.add x.dotField(kind)
    destroyCase.add oldKind
    var used = false
    for i in 1..<n.len:
      var saveBranch = copyTree(n[i])
      saveBranch[^1] = newNodeI(nkStmtList, c.info)
      var destroyBranch = copyTree(n[i])
      destroyBranch[^1] = newNodeI(nkStmtList, c.info)
      stashFields(c, n[i].lastSon, x, decls, saveBranch[^1], destroyBranch[^1])
      if destroyBranch[^1].len > 0: used = true
      saveCase.add saveBranch
      destroyCase.add destroyBranch
    if used:
      decls.addVar(oldKind, newNodeI(nkEmpty, c.info))
      save.add newAsgnStmt(oldKind, x.dotField(kind))
      save.add saveCase
      destroy.add destroyCase
  of nkRecList:
    # destroys in reverse order #24719
    var destroys: seq[PNode] = @[]
    for i in 0..<n.len:
      var d = newNodeI(nkStmtList, c.info)
      stashFields(c, n[i], x, decls, save, d)
      destroys.add d
    for i in countdown(destroys.len-1, 0):
      for s in destroys[i]: destroy.add s
  else:
    illFormedAstLocal(n, c.g.config)

proc stashObjFields(c: var TLiftCtx; t: PType; x, decls, save, destroy: PNode) =
  stashFields(c, t.n, x, decls, save, destroy)
  if t.baseClass != nil:
    let base = skipTypes(t.baseClass, abstractPtrs)
    # the base's fields are destroyed after the fields of `t` (#24719):
    if base.kind == tyObject and not destructorOverridden(c.g, base):
      stashObjFields(c, base, x, decls, save, destroy)
    else:
      let conv = newNodeIT(nkHiddenSubConv, c.info, t.baseClass)
      conv.add newNodeI(nkEmpty, c.info)
      conv.add x
      stashValue(c, t.baseClass, conv, decls, save, destroy)

proc fillBodyObjT(c: var TLiftCtx; t: PType, body, x, y: PNode) =
  var hasCase = isCaseObj(t.n)
  var obj = t
  while obj.baseClass != nil:
    obj = skipTypes(obj.baseClass, abstractPtrs)
    if obj.kind != tyObject: break # after an instantiation error (`nim check`)
    hasCase = hasCase or isCaseObj(obj.n)

  if hasCase and c.kind in {attachedAsgn, attachedDeepCopy}:
    # assignment for case objects is complex, we do:
    # =destroy(dest)
    # wasMoved(dest)
    # for every field:
    #   `=` dest.field, src.field
    # ^ this is what we used to do, but for 'result = result.sons[0]' it
    # destroys 'result' too early.
    # So this is what we really need to do:
    # let blob {.cursor.} = dest # remembers the old dest.kind
    # wasMoved(dest)
    # dest.kind = src.kind
    # for every field (dependent on dest.kind):
    #   `=` dest.field, src.field
    # =destroy(blob)
    #
    # `blob` would be a copy of the entire object on the stack, which can
    # overflow it for large objects (#26416). So only the fields that have a
    # destructor are remembered, plus the discriminators that select them:
    var dummy = newSym(skTemp, getIdent(c.g.cache, lowerings.genPrefix), c.idgen, c.fn, c.info)
    dummy.typ = y.typ
    if ccgIntroducedPtr(c.g.config, dummy, y.typ):
      # Because of potential aliasing when the src param is passed by ref, we need to check for equality here,
      # because the wasMoved(dest) call would zero out src, if dest aliases src.
      var cond = newTree(nkCall, newSymNode(c.g.getSysMagic(c.info, "==", mEqRef)),
        newTreeIT(nkAddr, c.info, makePtrType(c.fn, x.typ, c.idgen), x), newTreeIT(nkAddr, c.info, makePtrType(c.fn, y.typ, c.idgen), y))
      cond.typ = getSysType(c.g, x.info, tyBool)
      body.add genIf(c, cond, newTreeI(nkReturnStmt, c.info, newNodeI(nkEmpty, c.info)))
    var decls = newNodeI(nkVarSection, c.info)
    var save = newNodeI(nkStmtList, c.info)
    var destroy = newNodeI(nkStmtList, c.info)
    stashObjFields(c, t, x, decls, save, destroy)
    if decls.len > 0:
      body.add decls
    body.add save

    var wasMovedCall = newNodeI(nkCall, c.info)
    wasMovedCall.add(newSymNode(createMagic(c.g, c.idgen, "wasMoved", mWasMoved)))

    wasMovedCall.add x # mWasMoved does not take the address
    body.add wasMovedCall

    fillBodyObjTImpl(c, t, body, x, y)
    body.add destroy

  else:
    fillBodyObjTImpl(c, t, body, x, y)

proc boolLit*(g: ModuleGraph; info: TLineInfo; value: bool): PNode =
  result = newIntLit(g, info, ord value)
  result.typ = getSysType(g, info, tyBool)

proc getCycleParam(c: TLiftCtx): PNode =
  assert c.kind in {attachedAsgn, attachedDup}
  if c.fn.typ.len == 3 + ord(c.kind == attachedAsgn):
    result = c.fn.typ.n.lastSon
    assert result.kind == nkSym
    assert result.sym.name.s == "cyclic"
  else:
    result = boolLit(c.g, c.info, true)

proc newHookCall(c: var TLiftCtx; op: PSym; x, y: PNode): PNode =
  #if sfError in op.flags:
  #  localError(c.config, x.info, "usage of '$1' is a user-defined error" % op.name.s)
  result = newNodeI(nkCall, x.info)
  result.add newSymNode(op)
  if sfNeverRaises notin op.flags:
    c.canRaise = true
  if op.typ.firstParamType.kind == tyVar:
    result.add genAddr(c, x)
  else:
    result.add x
  if y != nil:
    result.add y
  if op.typ.signatureLen == 4:
    assert y != nil
    if c.fn.typ.signatureLen == 4:
      result.add getCycleParam(c)
    else:
      # assume the worst: A cycle is created:
      result.add boolLit(c.g, y.info, true)

proc newOpCall(c: var TLiftCtx; op: PSym; x: PNode): PNode =
  result = newNodeIT(nkCall, x.info, op.typ.returnType)
  result.add(newSymNode(op))
  result.add x
  if sfNeverRaises notin op.flags:
    c.canRaise = true

  if c.kind == attachedDup and op.typ.len == 3:
    assert x != nil
    if c.fn.typ.len == 3:
      result.add getCycleParam(c)
    else:
      # assume the worst: A cycle is created:
      result.add boolLit(c.g, x.info, true)

proc newDeepCopyCall(c: var TLiftCtx; op: PSym; x, y: PNode): PNode =
  result = newAsgnStmt(x, newOpCall(c, op, y))

proc newDupCall(c: var TLiftCtx; op: PSym; x, y: PNode): PNode =
  result = newAsgnStmt(x, newOpCall(c, op, y))

proc usesBuiltinArc(t: PType): bool =
  proc wrap(t: PType): bool {.nimcall.} = ast.isGCedMem(t)
  result = types.searchTypeFor(t, wrap)

proc useNoGc(c: TLiftCtx; t: PType): bool {.inline.} =
  result = optSeqDestructors in c.g.config.globalOptions and
    ({tfHasGCedMem, tfHasOwned} * t.flags != {} or usesBuiltinArc(t))

proc requiresDestructor(c: TLiftCtx; t: PType): bool {.inline.} =
  result = optSeqDestructors in c.g.config.globalOptions and
    containsGarbageCollectedRef(t)

proc instantiateGeneric(c: var TLiftCtx; op: PSym; t, typeInst: PType): PSym =
  if c.c != nil and typeInst != nil:
    result = c.c.instTypeBoundOp(c.c, op, typeInst, c.info, attachedAsgn, 1)
  elif typeInst != nil and getAttachedOp(c.g, typeInst, c.kind) != nil:
    # c.c == nil in lambdalifting
    # hooks are already insted
    result = getAttachedOp(c.g, typeInst, c.kind)
  else:
    localError(c.g.config, c.info,
      "cannot generate destructor for generic type: " & typeToString(t))
    result = nil

proc considerAsgnOrSink(c: var TLiftCtx; t: PType; body, x, y: PNode;
                        field: var PSym): bool =
  if optSeqDestructors in c.g.config.globalOptions:
    var op = field
    let destructorOverridden = destructorOverridden(c.g, t)
    if op != nil and op != c.fn and
        (sfOverridden in op.flags or destructorOverridden):
      if sfError in op.flags:
        ensureMutable c.fn
        incl c.fn.flagsImpl, sfError
      #else:
      #  markUsed(c.g.config, c.info, op, c.g.usageSym)
      onUse(c.info, op)
      body.add newHookCall(c, op, x, y)
      result = true
    elif op == nil and destructorOverridden:
      op = produceSym(c.g, c.c, t, c.kind, c.info, c.idgen)
      body.add newHookCall(c, op, x, y)
      result = true
    else:
      result = false
  elif hasAsgn(t):
    var op: PSym
    if sameType(t, c.asgnForType):
      # generate recursive call:
      if c.recurse:
        op = c.fn
      else:
        c.recurse = true
        return false
    else:
      op = field
      if op == nil:
        op = produceSym(c.g, c.c, t, c.kind, c.info, c.idgen)
    if sfError in op.flags:
      ensureMutable c.fn
      incl c.fn.flagsImpl, sfError
    #else:
    #  markUsed(c.g.config, c.info, op, c.g.usageSym)
    onUse(c.info, op)
    # We also now do generic instantiations in the destructor lifting pass:
    if op.ast.isGenericRoutine:
      op = instantiateGeneric(c, op, t, t.typeInst)
      field = op
      #echo "trying to use ", op.ast
      #echo "for ", op.name.s, " "
      #debug(t)
      #return false
    assert op.ast[genericParamsPos].kind == nkEmpty
    body.add newHookCall(c, op, x, y)
    result = true
  else:
    result = false

proc addDestructorCall(c: var TLiftCtx; orig: PType; body, x: PNode) =
  let t = orig.skipTypes(abstractInst - {tyDistinct})
  var op = t.destructor

  if op != nil and sfOverridden in op.flags:
    if op.ast.isGenericRoutine:
      # patch generic destructor:
      op = instantiateGeneric(c, op, t, t.typeInst)
      setAttachedOp(c.g, c.idgen.module, t, attachedDestructor, op)

  if op == nil and (useNoGc(c, t) or requiresDestructor(c, t)):
    op = produceSym(c.g, c.c, t, attachedDestructor, c.info, c.idgen)
    doAssert op != nil
    doAssert op == t.destructor

  if op != nil:
    #markUsed(c.g.config, c.info, op, c.g.usageSym)
    onUse(c.info, op)
    body.add destructorCall(c, op, x)
  elif useNoGc(c, t):
    internalError(c.g.config, c.info,
      "type-bound operator could not be resolved")

proc considerUserDefinedOp(c: var TLiftCtx; t: PType; body, x, y: PNode): bool =
  case c.kind
  of attachedDestructor:
    var op = t.destructor
    if op != nil and sfOverridden in op.flags:

      if op.ast.isGenericRoutine:
        # patch generic destructor:
        op = instantiateGeneric(c, op, t, t.typeInst)
        setAttachedOp(c.g, c.idgen.module, t, attachedDestructor, op)

      #markUsed(c.g.config, c.info, op, c.g.usageSym)
      onUse(c.info, op)
      body.add destructorCall(c, op, x)
      result = true
    else:
      result = false
    #result = addDestructorCall(c, t, body, x)
  of attachedAsgn, attachedSink, attachedTrace:
    var op = getAttachedOp(c.g, t, c.kind)
    if op != nil and sfOverridden in op.flags:
      if op.ast.isGenericRoutine:
        # patch generic =trace:
        op = instantiateGeneric(c, op, t, t.typeInst)
        setAttachedOp(c.g, c.idgen.module, t, c.kind, op)

    result = considerAsgnOrSink(c, t, body, x, y, op)
    if op != nil:
      setAttachedOp(c.g, c.idgen.module, t, c.kind, op)

  of attachedDeepCopy:
    let op = getAttachedOp(c.g, t, attachedDeepCopy)
    if op != nil:
      #markUsed(c.g.config, c.info, op, c.g.usageSym)
      onUse(c.info, op)
      body.add newDeepCopyCall(c, op, x, y)
      result = true
    else:
      result = false

  of attachedWasMoved:
    var op = getAttachedOp(c.g, t, attachedWasMoved)
    if op != nil and sfOverridden in op.flags:

      if op.ast.isGenericRoutine:
        # patch generic destructor:
        op = instantiateGeneric(c, op, t, t.typeInst)
        setAttachedOp(c.g, c.idgen.module, t, attachedWasMoved, op)

      if sfError in op.flags:
        # like `=copy` and `=sink`: an aggregate cannot be moved if a
        # field cannot be reset after the move
        ensureMutable c.fn
        incl c.fn.flagsImpl, sfError
      #markUsed(c.g.config, c.info, op, c.g.usageSym)
      onUse(c.info, op)
      body.add genWasMovedCall(c, op, x)
      result = true
    else:
      result = false

  of attachedDup:
    var op = getAttachedOp(c.g, t, attachedDup)
    if op != nil and sfOverridden in op.flags:

      if op.ast.isGenericRoutine:
        # patch generic destructor:
        op = instantiateGeneric(c, op, t, t.typeInst)
        setAttachedOp(c.g, c.idgen.module, t, attachedDup, op)

      #markUsed(c.g.config, c.info, op, c.g.usageSym)
      onUse(c.info, op)
      body.add newDupCall(c, op, x, y)
      result = true
    else:
      result = false

proc declareCounter(c: var TLiftCtx; body: PNode; first: BiggestInt): PNode =
  var temp = newSym(skTemp, getIdent(c.g.cache, lowerings.genPrefix), c.idgen, c.fn, c.info)
  temp.typ = getSysType(c.g, body.info, tyInt)
  incl(temp.flagsImpl, sfFromGeneric)

  var v = newNodeI(nkVarSection, c.info)
  result = newSymNode(temp)
  v.addVar(result, lowerings.newIntLit(c.g, body.info, first))
  body.add v

proc declareTempOf(c: var TLiftCtx; body: PNode; value: PNode): PNode =
  var temp = newSym(skTemp, getIdent(c.g.cache, lowerings.genPrefix), c.idgen, c.fn, c.info)
  temp.typ = value.typ
  incl(temp.flagsImpl, sfFromGeneric)

  var v = newNodeI(nkVarSection, c.info)
  result = newSymNode(temp)
  v.addVar(result, value)
  body.add v

proc considerInferDupFromCopy(c: var TLiftCtx; t: PType; body, x, y: PNode): bool =
  ## For `=dup`, if no explicit hook exists, try to infer from `=copy` hook
  ## to maintain backward compatibility. Returns true if inference was applied.
  if c.kind == attachedDup:
    var op2 = getAttachedOp(c.g, t, attachedAsgn)
    if op2 != nil and sfOverridden in op2.flags:
      #markUsed(c.g.config, c.info, op, c.g.usageSym)
      onUse(c.info, op2)
      body.add genBuiltin(c, mWasMoved, "wasMoved", x)
      body.add newHookCall(c, op2, x, y)
      result = true
    else:
      result = false
  else:
    result = false

proc considerSeqElemOp(c: var TLiftCtx; t: PType; body, x, y: PNode): bool =
  ## An object can only contain itself via a seq. Without the new runtime a seq
  ## has no operations of its own, so expanding the elements in place would
  ## never end: call the operation of the object instead, like
  ## `considerAsgnOrSink` does.
  result = c.inSeqElem and c.kind in {attachedDestructor, attachedDup} and hasAsgn(t)
  if result:
    var op = getAttachedOp(c.g, t, c.kind)
    if op == nil:
      op = produceSym(c.g, c.c, t, c.kind, c.info, c.idgen)
    if sfError in op.flags:
      ensureMutable c.fn
      incl c.fn.flagsImpl, sfError
    onUse(c.info, op)
    if c.kind == attachedDestructor:
      body.add destructorCall(c, op, x)
    else:
      body.add newDupCall(c, op, x, y)

proc addIncStmt(c: var TLiftCtx; body, i: PNode) =
  let incCall = genBuiltin(c, mInc, "inc", i)
  incCall.add lowerings.newIntLit(c.g, c.info, 1)
  body.add incCall

proc newSeqCall(c: var TLiftCtx; x, y: PNode): PNode =
  # don't call genAddr(c, x) here:
  result = genBuiltin(c, mNewSeq, "newSeq", x)
  let lenCall = genBuiltin(c, mLengthSeq, "len", y)
  lenCall.typ = getSysType(c.g, x.info, tyInt)
  result.add lenCall

proc setLenSeqCall(c: var TLiftCtx; t: PType; x, y: PNode; noinit = false): PNode =
  let lenCall = genBuiltin(c, mLengthSeq, "len", y)
  lenCall.typ = getSysType(c.g, x.info, tyInt)
  let name = if noinit: "setLenUninit" else: "setLen"
  let magic = if noinit: mSetLengthSeqUninit else: mSetLengthSeq
  if c.c == nil:
    # Without a sem context `setLen[T]` cannot be instantiated, and
    # `instantiateGeneric`'s fallback would return the type's attached hook
    # instead: the very `=copy`/`=dup` being built, which then calls itself
    # (#26928). Such a hook must be lifted by sem.
    globalError(c.g.config, c.info, "internal error: cannot instantiate '" &
      name & "' for " & typeToString(t) & " without a sem context")
  var op = getSysMagic(c.g, x.info, name, magic)
  op = instantiateGeneric(c, op, t, t)
  result = newTree(nkCall, newSymNode(op, x.info), x, lenCall)

proc forallElements(c: var TLiftCtx; t: PType; body, x, y: PNode) =
  let counterIdx = body.len
  let i = declareCounter(c, body, toInt64(firstOrd(c.g.config, t)))
  let whileLoop = genWhileLoop(c, i, x)
  let elemType = t.elementType
  let b = if c.kind == attachedTrace: y else: y.at(i, elemType)
  fillBody(c, elemType, whileLoop[1], x.at(i, elemType), b)
  if whileLoop[1].len > 0:
    addIncStmt(c, whileLoop[1], i)
    body.add whileLoop
  else:
    body.sons.setLen counterIdx

proc checkSelfAssignment(c: var TLiftCtx; t: PType; body, x, y: PNode) =
  var cond = callCodegenProc(c.g, "sameSeqPayload", c.info,
      newTreeIT(nkAddr, c.info, makePtrType(c.fn, x.typ, c.idgen), x),
      newTreeIT(nkAddr, c.info, makePtrType(c.fn, y.typ, c.idgen), y)
      )
  cond.typ = getSysType(c.g, c.info, tyBool)
  body.add genIf(c, cond, newTreeI(nkReturnStmt, c.info, newNodeI(nkEmpty, c.info)))

proc genBulkCopySeq(c: var TLiftCtx; t: PType; body, x, y: PNode) =
  ## Generates a call to nimCopySeqPayload for bulk memcpy of seq data.
  let elemType = t.elementType
  let sym = magicsys.getCompilerProc(c.g, "nimCopySeqPayload")
  if sym == nil:
    localError(c.g.config, c.info, "system module needs: nimCopySeqPayload")
    return
  var sizeOf = genBuiltin(c, mSizeOf, "sizeof", newNodeIT(nkType, c.info, elemType))
  sizeOf.typ = getSysType(c.g, c.info, tyInt)
  var alignOf = genBuiltin(c, mAlignOf, "alignof", newNodeIT(nkType, c.info, elemType))
  alignOf.typ = getSysType(c.g, c.info, tyInt)
  let call = newNodeI(nkCall, c.info)
  call.add newSymNode(sym)
  call.add newTreeIT(nkAddr, c.info, makePtrType(c.fn, x.typ, c.idgen), x)
  call.add newTreeIT(nkAddr, c.info, makePtrType(c.fn, y.typ, c.idgen), y)
  call.add sizeOf
  call.add alignOf
  call.typ = sym.typ.returnType
  body.add call

proc fillSeqOp(c: var TLiftCtx; t: PType; body, x, y: PNode) =
  case c.kind
  of attachedDup:
    let bulkCopy = supportsCopyMem(t.elementType)
    body.add setLenSeqCall(c, t, x, y, noinit = bulkCopy)
    if bulkCopy:
      genBulkCopySeq(c, t, body, x, y)
    else:
      forallElements(c, t, body, x, y)
  of attachedAsgn, attachedDeepCopy:
    # we generate:
    # if x.p == y.p:
    #   return
    # setLen(dest, y.len)
    # var i = 0
    # while i < y.len: dest[i] = y[i]; inc(i)
    # This is usually more efficient than a destroy/create pair.
    # For trivially copyable types, use bulk copyMem instead of element loop.
    checkSelfAssignment(c, t, body, x, y)
    let bulkCopy = supportsCopyMem(t.elementType)
    body.add setLenSeqCall(c, t, x, y, noinit = bulkCopy)
    if bulkCopy:
      genBulkCopySeq(c, t, body, x, y)
    else:
      forallElements(c, t, body, x, y)
  of attachedSink:
    let moveCall = genBuiltin(c, mMove, "move", x)
    moveCall.add y
    doAssert t.destructor != nil
    moveCall.add destructorCall(c, t.destructor, x)
    body.add moveCall
  of attachedDestructor:
    # destroy all elements:
    forallElements(c, t, body, x, y)
    body.add genBuiltin(c, mDestroy, "destroy", x)
  of attachedTrace:
    if canFormAcycle(c.g, t.elemType):
      # follow all elements:
      forallElements(c, t, body, x, y)
  of attachedWasMoved: body.add genBuiltin(c, mWasMoved, "wasMoved", x)

proc useSeqOrStrOp(c: var TLiftCtx; t: PType; body, x, y: PNode) =
  createTypeBoundOps(c.g, c.c, t, body.info, c.idgen)
  # recursions are tricky, so we might need to forward the generated
  # operation here:
  var t = t
  if t.assignment == nil or t.destructor == nil or t.dup == nil:
    let h = sighashes.hashType(t,c.g.config, {CoType, CoConsiderOwned, CoDistinct})
    let canon = c.g.canonTypes.getOrDefault(h)
    if canon != nil: t = canon
  if t.destructor == nil and c.g.config.errorCounter > 0:
    return # e.g. `seq[empty]` after "invalid type" under `nim check`

  case c.kind
  of attachedAsgn, attachedDeepCopy:
    # XXX: replace these with assertions.
    if t.assignment == nil:
      return # protect from recursion
    body.add newHookCall(c, t.assignment, x, y)
  of attachedSink:
    # we always inline the move for better performance:
    let moveCall = genBuiltin(c, mMove, "move", x)
    moveCall.add y
    doAssert t.destructor != nil
    moveCall.add destructorCall(c, t.destructor, x)
    body.add moveCall
    # alternatively we could do this:
    when false:
      doAssert t.asink != nil
      body.add newHookCall(c, t.asink, x, y)
  of attachedDestructor:
    when defined(icDbg):
      if t.destructor == nil:
        echo "MISSING destructor: ", typeToString(t), " kind=", t.kind,
          " itemId=", t.itemId, " bindingId=", t.bindingId, " state=", t.state,
          " owner=", (if t.owner != nil: t.owner.name.s else: "nil")
    doAssert t.destructor != nil
    body.add destructorCall(c, t.destructor, x)
  of attachedTrace:
    if t.kind != tyString and canFormAcycle(c.g, t.elemType):
      let op = getAttachedOp(c.g, t, c.kind)
      if op == nil:
        return # protect from recursion
      body.add newHookCall(c, op, x, y)
  of attachedWasMoved: body.add genBuiltin(c, mWasMoved, "wasMoved", x)
  of attachedDup:
    # XXX: replace these with assertions.
    let op = getAttachedOp(c.g, t, c.kind)
    if op == nil:
      return # protect from recursion
    body.add newDupCall(c, op, x, y)

proc fillStrOp(c: var TLiftCtx; t: PType; body, x, y: PNode) =
  case c.kind
  of attachedAsgn, attachedDeepCopy, attachedDup:
    body.add callCodegenProc(c.g, "nimAsgnStrV2", c.info, genAddr(c, x), y)
  of attachedSink:
    if c.g.config.usesSso():
      # SmallString: destroy old dst, then bit-copy src (no rc increment — this is a move).
      # No .p aliasing check needed; rc-based destroy handles COW sharing correctly.
      doAssert t.destructor != nil
      body.add destructorCall(c, t.destructor, x)
      body.add newAsgnStmt(x, y)
    else:
      let moveCall = genBuiltin(c, mMove, "move", x)
      moveCall.add y
      doAssert t.destructor != nil
      moveCall.add destructorCall(c, t.destructor, x)
      body.add moveCall
  of attachedDestructor:
    body.add genBuiltin(c, mDestroy, "destroy", x)
  of attachedTrace:
    discard "strings are atomic and have no inner elements that are to trace"
  of attachedWasMoved: body.add genBuiltin(c, mWasMoved, "wasMoved", x)

proc cyclicType*(g: ModuleGraph, t: PType): bool =
  case t.kind
  of tyRef: result = types.canFormAcycle(g, t.elementType)
  of tyProc: result = t.callConv == ccClosure
  of tyOwned:
    # an `owned` closure is acyclic by contract, see `canFormAcycle`
    let b = t.skipModifier.skipTypes(abstractInst)
    result = b.kind == tyRef and types.canFormAcycle(g, b.elementType)
  else: result = false

proc whenNimvm(c: var TLiftCtx; vmBranch, nativeBranch: PNode): PNode =
  ## `when nimvm: vmBranch else: nativeBranch`
  result = newNodeI(nkWhenStmt, c.info)
  result.flags.incl nfLL
  result.add newTree(nkElifBranch, newSymNode(getSysSym(c.g, c.info, "nimvm")), vmBranch)
  result.add newTree(nkElse, nativeBranch)

proc atomicRefOp(c: var TLiftCtx; t: PType; outerBody, x, y: PNode) =
  #[ bug #15753 is really subtle. Usually the classical write barrier for reference
  counting looks like this::

    incRef source  # increment first; this takes care of self-assignments1
    decRef dest
    dest[] = source

  However, 'decRef dest' might trigger a cycle collection and then the collector
  traverses the graph. It is crucial that when it follows the pointers the assignment
  'dest[] = source' already happened so that we don't do trial deletion on a wrong
  graph -- this causes premature freeing of objects! The correct barrier looks like
  this::

    let tmp = dest
    incRef source
    dest[] = source
    decRef tmp

  For YRC the write barrier is more complicated still and must be:

    let tmp = dest
    # assignment must come first so that the collector sees the most-recent graph:
    atomic: dest[] = source
    # Then teach the cycle collector about the changes edge (these use locks, see yrc.nim):
    incRef source
    decRef tmp

  This is implemented as a single runtime call (nimAsgnYrc / nimSinkYrc).
  ]#
  var actions = newNodeI(nkStmtList, c.info)
  let elemType = t.elementType

  createTypeBoundOps(c.g, c.c, elemType, c.info, c.idgen)

  # YRC uses dedicated runtime procs for the entire write barrier -- but ONLY
  # for refs that can actually form cycles. Routing an acyclic ref through
  # `nimAsgnYrc` defeats the entire purpose of `.acyclic`: the barrier defers
  # the dec into a stripe queue, `drainStripe` then hands the cell to
  # `registerLocal`, and it enters the collector as a capture ROOT -- so a
  # type annotated precisely to stay out of the cycle collector gets traced
  # by it anyway. (The collector never reaches such a cell by TRAVERSAL: the
  # attachedTrace hook below only emits `nimTraceRef` when `isCyclic`. The
  # queued dec was the only way in.)
  #
  # Falling through instead gives acyclic refs the same prompt arc-style
  # reclamation they get under --mm:arc/orc, which is also what lets a thread
  # that avoids cycles at compile time avoid the collector entirely at run
  # time. `canFormAcycle` is the same predicate ccgtypes.nim:1903 uses to set
  # the descriptor's acyclic flag, so codegen and runtime cannot disagree.
  #
  # The VM has neither threads nor a collector and cannot run the YRC barrier
  # (#26579), so the barrier is put into the runtime branch of a `when nimvm`
  # whose VM branch is the ORC-style code generated below.
  var body = outerBody
  var yrcBarrier: PNode = nil
  if c.g.config.selectedGC == gcYrc and types.canFormAcycle(c.g, elemType) and
      c.kind in {attachedAsgn, attachedDup, attachedSink}:
    let desc =
      if isFinal(elemType):
        let ti = genBuiltin(c, mGetTypeInfoV2, "getTypeInfoV2", newNodeIT(nkType, x.info, elemType))
        ti.typ = getSysType(c.g, c.info, tyPointer)
        ti
      else:
        newNodeIT(nkNilLit, c.info, getSysType(c.g, c.info, tyPointer))
    let barrier = if c.kind == attachedSink: "nimSinkYrc" else: "nimAsgnYrc"
    yrcBarrier = callCodegenProc(c.g, barrier, c.info, genAddr(c, x), y, desc)
    body = newNodeI(nkStmtList, c.info)

  let isCyclic = c.g.config.selectedGC in {gcOrc, gcYrc} and types.canFormAcycle(c.g, elemType)

  let isInheritableAcyclicRef = c.g.config.selectedGC in {gcOrc, gcYrc} and
                      (not isPureObject(elemType)) and
                      tfAcyclic in skipTypes(elemType, abstractInst+{tyOwned}-{tyTypeDesc}).flags
  # dynamic Acyclic refs need to use dyn decRef

  let useStatic = isFinal(elemType)

  let tmp =
    if isCyclic and c.kind in {attachedAsgn, attachedSink, attachedDup}:
      declareTempOf(c, body, x)
    else:
      x

  if useStatic:
    addDestructorCall(c, elemType, actions, genDeref(tmp, nkDerefExpr))
    var alignOf = genBuiltin(c, mAlignOf, "alignof", newNodeIT(nkType, c.info, elemType))
    alignOf.typ = getSysType(c.g, c.info, tyInt)
    actions.add callCodegenProc(c.g, "nimRawDispose", c.info, tmp, alignOf)
  else:
    addDestructorCall(c, elemType, newNodeI(nkStmtList, c.info), genDeref(tmp, nkDerefExpr))
    actions.add callCodegenProc(c.g, "nimDestroyAndDispose", c.info, tmp)

  var cond: PNode
  if isCyclic:
    if useStatic:
      let typInfo = genBuiltin(c, mGetTypeInfoV2, "getTypeInfoV2", newNodeIT(nkType, x.info, elemType))
      typInfo.typ = getSysType(c.g, c.info, tyPointer)
      cond = callCodegenProc(c.g, "nimDecRefIsLastCyclicStatic", c.info, tmp, typInfo)
    else:
      cond = callCodegenProc(c.g, "nimDecRefIsLastCyclicDyn", c.info, tmp)
  elif isInheritableAcyclicRef:
    cond = callCodegenProc(c.g, "nimDecRefIsLastDyn", c.info, x)
  elif c.ownedEdge and (c.g.config.selectedGC == gcYrc or
      isDefined(c.g.config, "nimOwnedStrict")):
    # releasing the owning edge of an acyclic cell: see `nimDecRefIsLastOwned`
    cond = callCodegenProc(c.g, "nimDecRefIsLastOwned", c.info, x)
  else:
    cond = callCodegenProc(c.g, "nimDecRefIsLast", c.info, x)
  cond.typ = getSysType(c.g, x.info, tyBool)

  case c.kind
  of attachedSink:
    if isCyclic:
      body.add newAsgnStmt(x, y)
      body.add genIf(c, cond, actions)
    else:
      body.add genIf(c, cond, actions)
      body.add newAsgnStmt(x, y)
  of attachedAsgn:
    if isCyclic:
      body.add genIf(c, y, callCodegenProc(c.g,
          "nimIncRefCyclic", c.info, y, getCycleParam(c)))
      body.add newAsgnStmt(x, y)
      body.add genIf(c, cond, actions)
    else:
      body.add genIf(c, y, callCodegenProc(c.g, "nimIncRef", c.info, y))
      body.add genIf(c, cond, actions)
      body.add newAsgnStmt(x, y)
  of attachedDestructor:
    body.add genIf(c, cond, actions)
  of attachedDeepCopy: assert(false, "cannot happen")
  of attachedTrace:
    if isCyclic:
      if useStatic:
        let typInfo = genBuiltin(c, mGetTypeInfoV2, "getTypeInfoV2", newNodeIT(nkType, x.info, elemType))
        typInfo.typ = getSysType(c.g, c.info, tyPointer)
        body.add callCodegenProc(c.g, "nimTraceRef", c.info, genAddrOf(x, c.idgen), typInfo, y)
      else:
        # If the ref is polymorphic we have to account for this
        body.add callCodegenProc(c.g, "nimTraceRefDyn", c.info, genAddrOf(x, c.idgen), y)
      #echo "can follow ", elemType, " static ", isFinal(elemType)
  of attachedWasMoved: body.add genBuiltin(c, mWasMoved, "wasMoved", x)
  of attachedDup:
    if isCyclic:
      body.add newAsgnStmt(x, y)
      body.add genIf(c, y, callCodegenProc(c.g,
          "nimIncRefCyclic", c.info, y, getCycleParam(c)))
    else:
      body.add newAsgnStmt(x, y)
      body.add genIf(c, y, callCodegenProc(c.g,
          "nimIncRef", c.info, y))

  if yrcBarrier != nil:
    outerBody.add whenNimvm(c, body, yrcBarrier)

proc atomicClosureOp(c: var TLiftCtx; t: PType; outerBody, x, y: PNode) =
  ## Closures are really like refs except they always use a virtual destructor
  ## and we need to do the refcounting only on the ref field which we call 'xenv':
  let xenv = genBuiltin(c, mAccessEnv, "accessEnv", x)
  xenv.typ = getSysType(c.g, c.info, tyPointer)

  # Closures are (fnPtr, env) pairs. nimAsgnYrc/nimSinkYrc handle the env pointer
  # (atomic store + buffered inc/dec). We also need newAsgnStmt to copy the fnPtr.
  # As for refs, the VM gets the ORC-style code generated below (#26579).
  var body = outerBody
  var yrcBarrier: PNode = nil
  if c.g.config.selectedGC == gcYrc and c.kind in {attachedAsgn, attachedDup, attachedSink}:
    let nilDesc = newNodeIT(nkNilLit, c.info, getSysType(c.g, c.info, tyPointer))
    let yenv = genBuiltin(c, mAccessEnv, "accessEnv", y)
    yenv.typ = getSysType(c.g, c.info, tyPointer)
    # nimAsgnYrc: save old env, atomic store new env, inc new env, dec old env
    let barrier = if c.kind == attachedSink: "nimSinkYrc" else: "nimAsgnYrc"
    yrcBarrier = newNodeI(nkStmtList, c.info)
    yrcBarrier.add callCodegenProc(c.g, barrier, c.info, genAddr(c, xenv), yenv, nilDesc)
    # Raw struct copy to also update the function pointer (env write is redundant but benign)
    yrcBarrier.add newAsgnStmt(x, y)
    body = newNodeI(nkStmtList, c.info)

  let isCyclic = c.g.config.selectedGC in {gcOrc, gcYrc}
  let tmp =
    if isCyclic and c.kind in {attachedAsgn, attachedSink, attachedDup}:
      declareTempOf(c, body, xenv)
    else:
      xenv

  var actions = newNodeI(nkStmtList, c.info)
  actions.add callCodegenProc(c.g, "nimDestroyAndDispose", c.info, tmp)

  let decRefProc =
    if isCyclic: "nimDecRefIsLastCyclicDyn"
    else: "nimDecRefIsLast"
  let cond = callCodegenProc(c.g, decRefProc, c.info, tmp)
  cond.typ = getSysType(c.g, x.info, tyBool)

  case c.kind
  of attachedSink:
    if isCyclic:
      body.add newAsgnStmt(x, y)
      body.add genIf(c, cond, actions)
    else:
      body.add genIf(c, cond, actions)
      body.add newAsgnStmt(x, y)
  of attachedAsgn:
    let yenv = genBuiltin(c, mAccessEnv, "accessEnv", y)
    yenv.typ = getSysType(c.g, c.info, tyPointer)
    if isCyclic:
      body.add genIf(c, yenv, callCodegenProc(c.g, "nimIncRefCyclic", c.info, yenv, getCycleParam(c)))
      body.add newAsgnStmt(x, y)
      body.add genIf(c, cond, actions)
    else:
      body.add genIf(c, yenv, callCodegenProc(c.g, "nimIncRef", c.info, yenv))
      body.add genIf(c, cond, actions)
      body.add newAsgnStmt(x, y)
  of attachedDup:
    let yenv = genBuiltin(c, mAccessEnv, "accessEnv", y)
    yenv.typ = getSysType(c.g, c.info, tyPointer)
    if isCyclic:
      body.add newAsgnStmt(x, y)
      body.add genIf(c, yenv, callCodegenProc(c.g, "nimIncRefCyclic", c.info, yenv, getCycleParam(c)))
    else:
      body.add newAsgnStmt(x, y)
      body.add genIf(c, yenv, callCodegenProc(c.g, "nimIncRef", c.info, yenv))
  of attachedDestructor:
    body.add genIf(c, cond, actions)
  of attachedDeepCopy: assert(false, "cannot happen")
  of attachedTrace:
    body.add callCodegenProc(c.g, "nimTraceRefDyn", c.info, genAddrOf(xenv, c.idgen), y)
  of attachedWasMoved: body.add genBuiltin(c, mWasMoved, "wasMoved", x)

  if yrcBarrier != nil:
    outerBody.add whenNimvm(c, body, yrcBarrier)

proc weakrefOp(c: var TLiftCtx; t: PType; body, x, y: PNode) =
  case c.kind
  of attachedSink:
    # we 'nil' y out afterwards so we *need* to take over its reference
    # count value:
    body.add genIf(c, x, callCodegenProc(c.g, "nimDecWeakRef", c.info, x))
    body.add newAsgnStmt(x, y)
  of attachedAsgn:
    body.add genIf(c, y, callCodegenProc(c.g, "nimIncRef", c.info, y))
    body.add genIf(c, x, callCodegenProc(c.g, "nimDecWeakRef", c.info, x))
    body.add newAsgnStmt(x, y)
  of attachedDup:
    body.add newAsgnStmt(x, y)
    body.add genIf(c, y, callCodegenProc(c.g, "nimIncRef", c.info, y))
  of attachedDestructor:
    # it's better to prepend the destruction of weak refs in order to
    # prevent wrong "dangling refs exist" problems:
    var actions = newNodeI(nkStmtList, c.info)
    actions.add callCodegenProc(c.g, "nimDecWeakRef", c.info, x)
    let des = genIf(c, x, actions)
    if body.len == 0:
      body.add des
    else:
      body.sons.insert(des, 0)
  of attachedDeepCopy: assert(false, "cannot happen")
  of attachedTrace: discard
  of attachedWasMoved: body.add genBuiltin(c, mWasMoved, "wasMoved", x)

proc ownedRefOp(c: var TLiftCtx; t: PType; body, x, y: PNode) =
  var actions = newNodeI(nkStmtList, c.info)

  let elemType = t.skipModifier
  #fillBody(c, elemType, actions, genDeref(x), genDeref(y))
  #var disposeCall = genBuiltin(c, mDispose, "dispose", x)

  if isFinal(elemType):
    addDestructorCall(c, elemType, actions, genDeref(x, nkDerefExpr))
    var alignOf = genBuiltin(c, mAlignOf, "alignof", newNodeIT(nkType, c.info, elemType))
    alignOf.typ = getSysType(c.g, c.info, tyInt)
    actions.add callCodegenProc(c.g, "nimRawDispose", c.info, x, alignOf)
  else:
    addDestructorCall(c, elemType, newNodeI(nkStmtList, c.info), genDeref(x, nkDerefExpr))
    actions.add callCodegenProc(c.g, "nimDestroyAndDispose", c.info, x)

  case c.kind
  of attachedSink, attachedAsgn:
    body.add genIf(c, x, actions)
    body.add newAsgnStmt(x, y)
  of attachedDup:
    body.add newAsgnStmt(x, y)
  of attachedDestructor:
    body.add genIf(c, x, actions)
  of attachedDeepCopy: assert(false, "cannot happen")
  of attachedTrace: discard
  of attachedWasMoved: body.add genBuiltin(c, mWasMoved, "wasMoved", x)

proc closureOp(c: var TLiftCtx; t: PType; body, x, y: PNode) =
  if c.kind == attachedDeepCopy:
    # a big problem is that we don't know the environment's type here, so we
    # have to go through some indirection; we delegate this to the codegen:
    let call = newNodeI(nkCall, c.info, 2)
    call.typ = t
    call[0] = newSymNode(createMagic(c.g, c.idgen, "deepCopy", mDeepCopy))
    call[1] = y
    body.add newAsgnStmt(x, call)
  elif (optOwnedRefs in c.g.config.globalOptions and
      optRefCheck in c.g.config.options) or c.g.config.selectedGC in {gcArc, gcAtomicArc, gcOrc, gcYrc}:
    let xx = genBuiltin(c, mAccessEnv, "accessEnv", x)
    xx.typ = getSysType(c.g, c.info, tyPointer)
    case c.kind
    of attachedSink:
      # we 'nil' y out afterwards so we *need* to take over its reference
      # count value:
      body.add genIf(c, xx, callCodegenProc(c.g, "nimDecWeakRef", c.info, xx))
      body.add newAsgnStmt(x, y)
    of attachedAsgn:
      let yy = genBuiltin(c, mAccessEnv, "accessEnv", y)
      yy.typ = getSysType(c.g, c.info, tyPointer)
      body.add genIf(c, yy, callCodegenProc(c.g, "nimIncRef", c.info, yy))
      body.add genIf(c, xx, callCodegenProc(c.g, "nimDecWeakRef", c.info, xx))
      body.add newAsgnStmt(x, y)
    of attachedDup:
      let yy = genBuiltin(c, mAccessEnv, "accessEnv", y)
      yy.typ = getSysType(c.g, c.info, tyPointer)
      body.add newAsgnStmt(x, y)
      body.add genIf(c, yy, callCodegenProc(c.g, "nimIncRef", c.info, yy))
    of attachedDestructor:
      let des = genIf(c, xx, callCodegenProc(c.g, "nimDecWeakRef", c.info, xx))
      if body.len == 0:
        body.add des
      else:
        body.sons.insert(des, 0)
    of attachedDeepCopy: assert(false, "cannot happen")
    of attachedTrace: discard
    of attachedWasMoved: body.add genBuiltin(c, mWasMoved, "wasMoved", x)
  else:
    # the GC manages the environment, as for a `ref`
    defaultOp(c, t, body, x, y)

proc ownedClosureOp(c: var TLiftCtx; t: PType; body, x, y: PNode) =
  let xx = genBuiltin(c, mAccessEnv, "accessEnv", x)
  xx.typ = getSysType(c.g, c.info, tyPointer)
  var actions = newNodeI(nkStmtList, c.info)
  #discard addDestructorCall(c, elemType, newNodeI(nkStmtList, c.info), genDeref(xx))
  actions.add callCodegenProc(c.g, "nimDestroyAndDispose", c.info, xx)
  case c.kind
  of attachedSink, attachedAsgn:
    body.add genIf(c, xx, actions)
    body.add newAsgnStmt(x, y)
  of attachedDup:
    body.add newAsgnStmt(x, y)
  of attachedDestructor:
    body.add genIf(c, xx, actions)
  of attachedDeepCopy: assert(false, "cannot happen")
  of attachedTrace: discard
  of attachedWasMoved: body.add genBuiltin(c, mWasMoved, "wasMoved", x)

proc nimNodeOp(c: var TLiftCtx; t: PType; body, x, y: PNode) =
  ## NimNodes (and the deprecated NimIdent, NimSym) only exist at compile
  ## time; the VM represents them as reference counted handles. `GC_ref` and
  ## `GC_unref` of a NimNode count its handle.
  case c.kind
  of attachedAsgn, attachedDeepCopy:
    # count first: `x` and `y` can be the same handle
    body.add genBuiltin(c, mGCref, "GC_ref", y)
    body.add genBuiltin(c, mGCunref, "GC_unref", x)
    body.add newAsgnStmt(x, y)
  of attachedSink:
    body.add genBuiltin(c, mGCunref, "GC_unref", x)
    body.add newAsgnStmt(x, y)
  of attachedDup:
    body.add genBuiltin(c, mGCref, "GC_ref", y)
    body.add newAsgnStmt(x, y)
  of attachedDestructor:
    body.add genBuiltin(c, mGCunref, "GC_unref", x)
  of attachedWasMoved, attachedTrace:
    defaultOp(c, t, body, x, y)

proc fillBody(c: var TLiftCtx; t: PType; body, x, y: PNode) =
  if isNimNodeType(t):
    if optSeqDestructors in c.g.config.globalOptions:
      nimNodeOp(c, t, body, x, y)
    else:
      # --mm:refc, JS: the VM counts NimNodes like it manages strings and
      # seqs, without hooks, see `vmlayout.hasPayloads`:
      defaultOp(c, t, body, x, y)
    return
  case t.kind
  of tyNone, tyEmpty, tyVoid: discard
  of tyUncheckedArray:
    # An UncheckedArray has no known length, so it cannot be copied, moved or
    # destroyed as a value: it only ever lives behind a pointer and its bytes
    # are managed manually (element ops for seqs/strings go through the
    # seq/string hooks, which know the length). Emitting `x = y` for it (as the
    # pointer-like group below does) produces an assignment of an unsized array,
    # which the C backend cannot lower (genAssignment: tyUncheckedArray). So all
    # value hooks for it are no-ops.
    discard
  of tyPointer, tySet, tyBool, tyChar, tyEnum, tyInt..tyUInt64, tyCstring,
      tyPtr, tyVar, tyLent:
    defaultOp(c, t, body, x, y)
  of tyRef:
    if c.g.config.selectedGC in {gcArc, gcOrc, gcYrc, gcAtomicArc}:
      atomicRefOp(c, t, body, x, y)
    elif (optOwnedRefs in c.g.config.globalOptions and
        optRefCheck in c.g.config.options):
      weakrefOp(c, t, body, x, y)
    else:
      defaultOp(c, t, body, x, y)
  of tyProc:
    if t.callConv == ccClosure:
      if c.g.config.selectedGC in {gcArc, gcOrc, gcYrc, gcAtomicArc}:
        atomicClosureOp(c, t, body, x, y)
      else:
        closureOp(c, t, body, x, y)
    else:
      defaultOp(c, t, body, x, y)
  of tyOwned:
    let base = t.skipTypes(abstractInstOwned)
    if optOwnedRefs in c.g.config.globalOptions:
      case base.kind
      of tyRef:
        ownedRefOp(c, base, body, x, y)
        return
      of tyProc:
        if base.callConv == ccClosure:
          ownedClosureOp(c, base, body, x, y)
          return
      else: discard
      defaultOp(c, base, body, x, y)
    else:
      # `--experimental:ownedRefs`: the owning edge is an ordinary counted
      # reference, but it is unique and so cannot be copied, only moved or
      # converted to an unowned reference (RFC #575).
      if c.kind in {attachedAsgn, attachedDup}:
        ensureMutable c.fn
        incl c.fn.flagsImpl, sfError
      let oldOwnedEdge = c.ownedEdge
      c.ownedEdge = base.kind == tyRef
      fillBody(c, base, body, x, y)
      c.ownedEdge = oldOwnedEdge
  of tyArray:
    if hasAsgn(t) or useNoGc(c, t):
      forallElements(c, t, body, x, y)
    else:
      defaultOp(c, t, body, x, y)
  of tySequence:
    if useNoGc(c, t):
      useSeqOrStrOp(c, t, body, x, y)
    elif optSeqDestructors in c.g.config.globalOptions:
      # note that tfHasAsgn is propagated so we need the check on
      # 'selectedGC' here to determine if we have the new runtime.
      discard considerUserDefinedOp(c, t, body, x, y)
    elif hasAsgn(t):
      # seqs with elements using custom hooks in refc
      if c.kind in {attachedAsgn, attachedSink, attachedDeepCopy, attachedDup}:
        body.add newSeqCall(c, x, y)
      if c.kind == attachedWasMoved:
        body.add genBuiltin(c, mWasMoved, "wasMoved", x)
      else:
        let oldInSeqElem = c.inSeqElem
        c.inSeqElem = true
        forallElements(c, t, body, x, y)
        c.inSeqElem = oldInSeqElem
    else:
      defaultOp(c, t, body, x, y)
  of tyString:
    if useNoGc(c, t):
      useSeqOrStrOp(c, t, body, x, y)
    elif hasAsgn(t):
      discard considerUserDefinedOp(c, t, body, x, y)
    else:
      defaultOp(c, t, body, x, y)
  of tyObject:
    if t.size == szIllegalRecursion:
      # its fields never end (bug #27066); the instance of a generic object is
      # not checked when it is created, so it may not have been reported yet:
      if c.g.config.errorCounter == 0:
        localError(c.g.config, c.info, "illegal recursion in type '" & typeToString(t) & "'")
    elif not considerUserDefinedOp(c, t, body, x, y):
      if t.sym != nil and sfImportc in t.sym.flags:
        case c.kind
        of {attachedAsgn, attachedSink, attachedDup}:
          body.add newAsgnStmt(x, y)
        of attachedWasMoved:
          body.add genBuiltin(c, mWasMoved, "wasMoved", x)
        else:
          fillBodyObjT(c, t, body, x, y)
      elif tfUnion in t.flags: # bug #25236
        defaultOp(c, t, body, x, y)
      else:
        if not considerInferDupFromCopy(c, t, body, x, y) and
            not considerSeqElemOp(c, t, body, x, y):
          fillBodyObjT(c, t, body, x, y)
  of tyDistinct:
    if not considerUserDefinedOp(c, t, body, x, y):
      if not considerInferDupFromCopy(c, t, body, x, y):
        fillBody(c, t.elementType, body, x, y)
  of tyTuple:
    fillBodyTup(c, t, body, x, y)
  of tyVarargs, tyOpenArray:
    if c.kind == attachedDestructor and (hasAsgn(t) or useNoGc(c, t)):
      forallElements(c, t, body, x, y)
    else:
      discard "cannot copy openArray"

  of tyFromExpr, tyError, tyBuiltInTypeClass, tyUserTypeClass,
     tyUserTypeClassInst, tyCompositeTypeClass, tyAnd, tyOr, tyNot, tyAnything,
     tyGenericParam, tyGenericBody, tyNil, tyUntyped, tyTyped,
     tyTypeDesc, tyGenericInvocation, tyForward, tyStatic:
    #internalError(c.g.config, c.info, "assignment requested for type: " & typeToString(t))
    discard
  of tyOrdinal, tyRange, tyInferred,
     tyGenericInst, tyAlias, tySink:
    fillBody(c, skipModifier(t), body, x, y)
  of tyConcept, tyIterable: raiseAssert "unreachable"

proc produceSymDistinctType(g: ModuleGraph; c: PContext; typ: PType;
                            kind: TTypeAttachedOp; info: TLineInfo;
                            idgen: IdGenerator): PSym =
  assert typ.kind == tyDistinct
  let baseType = typ.elementType
  if getAttachedOp(g, baseType, kind) == nil:
    discard produceSym(g, c, baseType, kind, info, idgen)
  result = getAttachedOp(g, baseType, kind)
  setAttachedOp(g, idgen.module, typ, kind, result)

proc symDupPrototype(g: ModuleGraph; typ: PType; owner: PSym; kind: TTypeAttachedOp;
              info: TLineInfo; idgen: IdGenerator): PSym =
  let procname = getIdent(g.cache, AttachedOpToStr[kind])
  result = newSym(skProc, procname, idgen, owner, info)
  let res = newSym(skResult, getIdent(g.cache, "result"), idgen, result, info)
  let src = newSym(skParam, getIdent(g.cache, "src"),
                   idgen, result, info)
  res.typ = typ
  src.typ = typ

  result.typ = newType(tyProc, idgen, result)
  result.typ.n = newNodeI(nkFormalParams, info)
  rawAddSon(result.typ, res.typ)
  result.typ.n.add newNodeI(nkEffectList, info)

  result.typ.addParam src

  if g.config.selectedGC in {gcOrc, gcYrc} and
    cyclicType(g, typ.skipTypes(abstractInst)):
    let cycleParam = newSym(skParam, getIdent(g.cache, "cyclic"),
                            idgen, result, info)
    cycleParam.typ = getSysType(g, info, tyBool)
    result.typ.addParam cycleParam

  var n = newNodeI(nkProcDef, info, bodyPos+2)
  for i in 0..<n.len: n[i] = newNodeI(nkEmpty, info)
  n[namePos] = newSymNode(result)
  n[paramsPos] = result.typ.n
  n[bodyPos] = newNodeI(nkStmtList, info)
  n[resultPos] = newSymNode(res)
  result.ast = n
  incl result.flagsImpl, {sfFromGeneric, sfGeneratedOp}
  setHookDisamb(g, result, AttachedOpToStr[kind], typ)

proc symPrototype(g: ModuleGraph; typ: PType; owner: PSym; kind: TTypeAttachedOp;
              info: TLineInfo; idgen: IdGenerator; isDiscriminant = false): PSym =
  if kind == attachedDup:
    return symDupPrototype(g, typ, owner, kind, info, idgen)

  let procname = getIdent(g.cache, AttachedOpToStr[kind])
  result = newSym(skProc, procname, idgen, owner, info)
  let dest = newSym(skParam, getIdent(g.cache, "dest"), idgen, result, info)
  let src = newSym(skParam, getIdent(g.cache, if kind == attachedTrace: "env" else: "src"),
                   idgen, result, info)

  if kind == attachedDestructor and g.config.selectedGC in {gcArc, gcOrc, gcYrc, gcAtomicArc} and
     ((g.config.isDefined("nimPreviewNonVarDestructor") and not isDiscriminant) or (typ.kind in {tyRef, tyString, tySequence})):
    dest.typ = typ
  else:
    dest.typ = makeVarType(typ.owner, typ, idgen)

  if kind == attachedTrace:
    src.typ = getSysType(g, info, tyPointer)
  else:
    src.typ = typ

  # the hook OWNS its signature, like any routine sem'd from source
  result.typ = newProcType(info, idgen, result)
  result.typ.addParam dest
  if kind notin {attachedDestructor, attachedWasMoved}:
    result.typ.addParam src

  if kind == attachedAsgn and g.config.selectedGC in {gcOrc, gcYrc} and
      cyclicType(g, typ.skipTypes(abstractInst)):
    let cycleParam = newSym(skParam, getIdent(g.cache, "cyclic"),
                            idgen, result, info)
    cycleParam.typ = getSysType(g, info, tyBool)
    result.typ.addParam cycleParam

  var n = newNodeI(nkProcDef, info, bodyPos+1)
  for i in 0..<n.len: n[i] = newNodeI(nkEmpty, info)
  n[namePos] = newSymNode(result)
  n[paramsPos] = result.typ.n
  n[bodyPos] = newNodeI(nkStmtList, info)
  result.ast = n
  incl result.flagsImpl, sfFromGeneric
  incl result.flagsImpl, sfGeneratedOp
  if kind == attachedWasMoved:
    incl result.flagsImpl, sfNoSideEffect
    incl result.typ, tfNoSideEffect
  if not isDiscriminant:
    # discriminant destructors derive their body from the enclosing object
    # AND the selected field; their key is set at the call site
    setHookDisamb(g, result, AttachedOpToStr[kind], typ)

proc genTypeFieldCopy(c: var TLiftCtx; t: PType; body, x, y: PNode) =
  let xx = genBuiltin(c, mAccessTypeField, "accessTypeField", x)
  let yy = genBuiltin(c, mAccessTypeField, "accessTypeField", y)
  xx.typ = getSysType(c.g, c.info, tyPointer)
  yy.typ = xx.typ
  body.add newAsgnStmt(xx, yy)

proc genObjAsgnCheck(c: var TLiftCtx; t: PType; body, y: PNode) =
  # bug #7002: like refc's `genericAssign`, reject a source whose dynamic type
  # is a subtype of `t`. Done first, before the destination is modified; the
  # `return` hands the error to the caller under `--exceptions:goto`.
  let src = genBuiltin(c, mAccessTypeField, "accessTypeField", y)
  src.typ = getSysType(c.g, c.info, tyPointer)
  let dest = genBuiltin(c, mGetTypeInfoV2, "getTypeInfoV2", newNodeIT(nkType, c.info, t))
  dest.typ = src.typ
  body.add genIf(c, callCodegenProc(c.g, "isObjAsgnSlicing", c.info, src, dest),
    newTree(nkStmtList, callCodegenProc(c.g, "raiseObjectAssignmentError", c.info),
      newTreeI(nkReturnStmt, c.info, newNodeI(nkEmpty, c.info))))
  c.canRaise = true

proc produceSym(g: ModuleGraph; c: PContext; typ: PType; kind: TTypeAttachedOp;
              info: TLineInfo; idgen: IdGenerator): PSym =
  if typ.kind == tyDistinct:
    # For =dup, if the distinct type has a user-defined =copy, don't delegate
    # to the base type. Instead fall through to the normal produceSym logic
    # so that fillBody -> considerInferDupFromCopy can synthesize =dup from =copy.
    if kind == attachedDup:
      let copyOp = getAttachedOp(g, typ, attachedAsgn)
      if copyOp != nil and sfOverridden in copyOp.flags:
        discard "fall through to normal produceSym logic"
      else:
        return produceSymDistinctType(g, c, typ, kind, info, idgen)
    else:
      return produceSymDistinctType(g, c, typ, kind, info, idgen)

  result = getAttachedOp(g, typ, kind)
  if result == nil:
    result = symPrototype(g, typ, typ.owner, kind, info, idgen)

  var a = TLiftCtx(info: info, g: g, kind: kind, c: c, asgnForType: typ, idgen: idgen,
                   fn: result)

  let dest = if kind == attachedDup: result.ast[resultPos].sym else: result.typ.n[1].sym
  let d = if result.typ.firstParamType.kind == tyVar: newDeref(newSymNode(dest)) else: newSymNode(dest)
  let src = case kind
            of {attachedDestructor, attachedWasMoved}: newNodeIT(nkSym, info, getSysType(g, info, tyPointer))
            of attachedDup: newSymNode(result.typ.n[1].sym)
            else: newSymNode(result.typ.n[2].sym)

  # register this operation already:
  setAttachedOpPartial(g, idgen.module, typ, kind, result)

  if kind == attachedSink and destructorOverridden(g, typ):
    ## compiler can use a combination of `=destroy` and memCopy for sink op
    ensureMutable dest
    dest.flagsImpl.incl sfCursor
    let op = getAttachedOp(g, typ, attachedDestructor)
    result.ast[bodyPos].add newOpCall(a, op, if op.typ.firstParamType.kind == tyVar: d[0] else: d)
    result.ast[bodyPos].add newAsgnStmt(d, src)
  else:
    var tk: TTypeKind
    var skipped: PType = nil
    if g.config.selectedGC in {gcArc, gcOrc, gcYrc, gcHooks, gcAtomicArc}:
      skipped = skipTypes(typ, {tyOrdinal, tyRange, tyInferred, tyGenericInst, tyStatic, tyAlias, tySink})
      tk = skipped.kind
    else:
      tk = tyNone # no special casing for strings and seqs
    case tk
    of tySequence:
      let needsYrcLock = g.config.selectedGC == gcYrc and
         kind in {attachedDestructor, attachedSink, attachedAsgn, attachedDeepCopy, attachedDup} and
         types.canFormAcycle(g, skipped.elementType)
      # YRC: topology-changing seq ops must hold the mutator (read) lock
      if needsYrcLock:
        result.ast[bodyPos].add callCodegenProc(g, "acquireMutatorLock", info)
      fillSeqOp(a, typ, result.ast[bodyPos], d, src)
      if needsYrcLock:
        result.ast[bodyPos].add callCodegenProc(g, "releaseMutatorLock", info)
    of tyString:
      fillStrOp(a, typ, result.ast[bodyPos], d, src)
    else:
      if tk == tyObject and a.kind in {attachedAsgn, attachedSink, attachedDup} and
          not isObjLackingTypeField(skipped) and
          optTinyRtti in g.config.globalOptions and optObjCheck in g.config.options:
        genObjAsgnCheck(a, skipped, result.ast[bodyPos], src)
      fillBody(a, typ, result.ast[bodyPos], d, src)
      if tk == tyObject and a.kind in {attachedAsgn, attachedSink, attachedDeepCopy, attachedDup} and not isObjLackingTypeField(skipped):
        # bug #19205: Do not forget to also copy the hidden type field:
        genTypeFieldCopy(a, typ, result.ast[bodyPos], d, src)

  if not a.canRaise:
    ensureMutable result
    incl result.flagsImpl, sfNeverRaises
    result.ast[pragmasPos] = newNodeI(nkPragma, info)
    result.ast[pragmasPos].add newTree(nkExprColonExpr,
        newIdentNode(g.cache.getIdent("raises"),  info), newNodeI(nkBracket, info))

  if kind == attachedDestructor:
    ensureMutable result
    incl result.optionsImpl, optQuirky
  completePartialOp(g, idgen.module, typ, kind, result)


proc produceDestructorForDiscriminator*(g: ModuleGraph; typ: PType; field: PSym,
                                        info: TLineInfo; idgen: IdGenerator): PSym =
  assert(typ.skipTypes({tyAlias, tyGenericInst}).kind == tyObject)
  # discrimantor assignments needs pointers to destroy fields; alas, we cannot use non-var destructor here
  result = symPrototype(g, field.typ, typ.owner, attachedDestructor, info, idgen, isDiscriminant = true)
  setHookDisamb(g, result, "=destroy¦" & field.name.s & "¦" & $field.position, typ)
  var a = TLiftCtx(info: info, g: g, kind: attachedDestructor, asgnForType: typ, idgen: idgen,
                   fn: result)
  a.asgnForType = typ
  a.filterDiscriminator = field
  a.addMemReset = true
  let discrimantDest = result.typ.n[1].sym

  let dst = newSym(skVar, getIdent(g.cache, "dest"), idgen, result, info)
  dst.typ = makePtrType(typ.owner, typ, idgen)
  let dstSym = newSymNode(dst)
  let d = newDeref(dstSym)
  let v = newNodeI(nkVarSection, info)
  v.addVar(dstSym, genContainerOf(a, typ, field, discrimantDest))
  result.ast[bodyPos].add v
  let placeHolder = newNodeIT(nkSym, info, getSysType(g, info, tyPointer))
  fillBody(a, typ, result.ast[bodyPos], d, placeHolder)
  if not a.canRaise:
    ensureMutable result
    incl result.flagsImpl, sfNeverRaises


template liftTypeBoundOps*(c: PContext; typ: PType; info: TLineInfo) =
  discard "now a nop"

proc patchBody(g: ModuleGraph; c: PContext; n: PNode; info: TLineInfo; idgen: IdGenerator) =
  if n.kind in nkCallKinds:
    if n[0].kind == nkSym and n[0].sym.magic == mDestroy:
      let t = n[1].typ.skipTypes(abstractVar)
      if getAttachedOp(g, t, attachedDestructor) == nil:
        discard produceSym(g, c, t, attachedDestructor, info, idgen)

      let op = getAttachedOp(g, t, attachedDestructor)
      if op != nil:
        if op.ast.isGenericRoutine:
          internalError(g.config, info, "resolved destructor is generic")
        if op.magic == mDestroy and t.kind != tyString:
          internalError(g.config, info, "patching mDestroy with mDestroy?")
        n[0] = newSymNode(op)
  for x in n: patchBody(g, c, x, info, idgen)

proc inst(g: ModuleGraph; c: PContext; t: PType; kind: TTypeAttachedOp; idgen: IdGenerator;
          info: TLineInfo) =
  let op = getAttachedOp(g, t, kind)
  if op != nil and op.ast != nil and op.ast.isGenericRoutine:
    if t.typeInst != nil:
      var a = TLiftCtx(info: info, g: g, kind: kind, c: c, idgen: idgen)
      let opInst = instantiateGeneric(a, op, t, t.typeInst)
      if opInst.ast != nil:
        patchBody(g, c, opInst.ast, info, a.idgen)
      setAttachedOp(g, idgen.module, t, kind, opInst)
    else:
      localError(g.config, info, "unresolved generic parameter")

proc isTrivial*(s: PSym): bool {.inline.} =
  s == nil or (s.ast != nil and s.ast[bodyPos].len == 0)

proc liftContainedTypes(g: ModuleGraph; c: PContext; t: PType; info: TLineInfo;
                        idgen: IdGenerator; marker: var IntSet)

proc liftFieldTypes(g: ModuleGraph; c: PContext; n: PNode; info: TLineInfo;
                    idgen: IdGenerator; marker: var IntSet) =
  if n == nil: return
  if n.kind == nkSym:
    if n.sym.kind == skField:
      liftContainedTypes(g, c, n.sym.typ, info, idgen, marker)
  else:
    for i in 0..<n.safeLen:
      liftFieldTypes(g, c, n[i], info, idgen, marker)

proc liftContainedTypes(g: ModuleGraph; c: PContext; t: PType; info: TLineInfo;
                        idgen: IdGenerator; marker: var IntSet) =
  ## The operations of a type rely on the types it contains not having hooks
  ## that were not declared yet. So these types count as used too, a hook that
  ## comes later must be rejected.
  if t == nil: return
  let s = t.skipTypes({tyGenericInst, tyAlias, tySink})
  # a hook belongs to the module of its type, and only types that were created
  # in this module can contain such a type:
  if s.itemId.module != idgen.module or containsOrIncl(marker, s.id): return
  case s.kind
  of tyObject, tyDistinct:
    # does the same for the types that `t` contains
    createTypeBoundOps(g, c, t, info, idgen)
  of tyTuple, tyArray, tySequence:
    for a in s.kids: liftContainedTypes(g, c, a, info, idgen, marker)
  else: discard

proc createTypeBoundOps(g: ModuleGraph; c: PContext; orig: PType; info: TLineInfo;
                        idgen: IdGenerator) =
  ## In the semantic pass this is called in strategic places
  ## to ensure we lift assignment, destructors and moves properly.
  ## The later 'injectdestructors' pass depends on it.
  if orig == nil or {tfCheckedForDestructor, tfHasMeta} * orig.flags != {}: return

  # the last chance to notice the hooks that were declared after `orig`:
  discard hasAsgn(orig)
  # IC: review this solution again later
  orig.inclDerived {tfCheckedForDestructor}
  # for user defined generic destructors:
  let origRoot = genericRoot(orig)
  if origRoot != nil:
    # IC: review this solution again later
    incl origRoot.flagsImpl, tfGenericHasDestructor

  let skipped = orig.skipTypes({tyGenericInst, tyAlias, tySink})
  if isEmptyContainer(skipped) or skipped.kind == tyStatic: return

  let h = sighashes.hashType(skipped, g.config, {CoType, CoConsiderOwned, CoDistinct})
  var canon = g.canonTypes.getOrDefault(h)
  if canon == nil:
    g.canonTypes[h] = skipped
    canon = skipped

  # multiple cases are to distinguish here:
  # 1. we don't know yet if 'typ' has a nontrival destructor.
  # 2. we have a nop destructor. --> mDestroy
  # 3. we have a lifted destructor.
  # 4. We have a custom destructor.
  # 5. We have a (custom) generic destructor.

  # we do not generate '=trace' procs if we
  # have the cycle detection disabled, saves code size.
  let lastAttached = if g.config.selectedGC in {gcOrc, gcYrc}: attachedTrace
                     else: attachedSink

  # bug #15122: We need to produce all prototypes before entering the
  # mind boggling recursion. Hacks like these imply we should rewrite
  # this module.
  var generics = default(array[attachedWasMoved..attachedTrace, bool])
  for k in attachedWasMoved..lastAttached:
    generics[k] = getAttachedOp(g, canon, k) != nil
    if not generics[k]:
      setAttachedOp(g, idgen.module, canon, k,
          symPrototype(g, canon, canon.owner, k, info, idgen))

  # we generate the destructor first so that other operators can depend on it:
  for k in attachedWasMoved..lastAttached:
    if not generics[k]:
      discard produceSym(g, c, canon, k, info, idgen)
    else:
      inst(g, c, canon, k, idgen, info)
    if canon != orig:
      setAttachedOp(g, idgen.module, orig, k, getAttachedOp(g, canon, k))

  if not isTrivial(getAttachedOp(g, orig, attachedDestructor)):
    #or not isTrivial(orig.assignment) or
    # not isTrivial(orig.sink):
    # A hook was lifted for `orig` in THIS module, which may be a module that
    # merely uses the type. `inclDerived` is the sanctioned way to record that
    # on a possibly-`Sealed` foreign type (it used to write `flagsImpl` behind
    # the accessor's back precisely to dodge the seal assert).
    orig.inclDerived {tfHasAsgn}

  if c != nil and skipped.itemId.module == idgen.module:
    # Done last: a contained type can refer back to `orig` via a seq or ref.
    var marker = initIntSet()
    case skipped.kind
    of tyObject:
      liftContainedTypes(g, c, skipped.baseClass, info, idgen, marker)
      liftFieldTypes(g, c, skipped.n, info, idgen, marker)
    of tyDistinct, tyTuple, tyArray, tySequence:
      for a in skipped.kids: liftContainedTypes(g, c, a, info, idgen, marker)
    else: discard

proc liftNimNodeHooks*(g: ModuleGraph; c: PContext; info: TLineInfo; idgen: IdGenerator) =
  ## The hooks of NimNode count the VM's handles. Every routine that uses
  ## NimNodes must see them, also a routine that only passes on its
  ## parameters, so they are lifted before such routines are checked, not on
  ## demand.
  let nn = systemModuleSym(g, getIdent(g.cache, "NimNode"))
  if nn != nil and nn.kind == skType and nn.typ != nil:
    createTypeBoundOps(g, c, nn.typ, info, idgen)
