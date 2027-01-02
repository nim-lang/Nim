#
#
#           The Nim Compiler
#        (c) Copyright 2017 Andreas Rumpf
#
#    See the file "copying.txt", included in this
#    distribution, for details about the copyright.
#

## Injects destructor calls into Nim code as well as
## an optimizer that optimizes copies to moves. This is implemented as an
## AST to AST transformation so that every backend benefits from it.

## See doc/destructors.rst for a spec of the implemented rewrite rules

import
  ast, astalgo, msgs, renderer, magicsys, types, idents,
  options, lowerings, modulegraphs,
  lineinfos, parampatterns, sighashes, liftdestructors, optimizer,
  varpartitions, aliasanalysis, dfa, wordrecg

from aliases import isInertValue, isPartOf, TAnalysisResult

import std/[strtabs, tables, strutils, intsets]

when defined(nimPreviewSlimSystem):
  import std/assertions

from vmlayout import hasPayloads
from ccgutils import stmtsContainPragma
from trees import exprStructuralEquivalent, getMagic, getRoot, isCursor, whichPragma, getPotentialWrites,
  errorPragmaMessage

type
  Con = object
    owner: PSym
    when true:
      g: ControlFlowGraph
    graph: ModuleGraph
    inLoop, inSpawn, inLoopCond: int
    uninit: IntSet # set of uninit'ed vars
    idgen: IdGenerator
    body: PNode
    otherUsage: TLineInfo
    inUncheckedAssignSection: int
    inEnsureMove: int
    prevStmt: PNode # the statement before the one `p` processes next, if any
    inPlaceCall: PNode # the call whose result is written directly to a
                       # location that owns it, see `callInPlace`

  Scope = object # we do scope-based memory management.
    # a scope is comparable to an nkStmtListExpr like
    # (try: statements; dest = y(); finally: destructors(); dest)
    vars: seq[PSym]
    wasMoved: seq[PNode]
    final: seq[PNode] # finally section
    locals: seq[PSym]
    body: PNode
    needsTry: bool
    parent: ptr Scope
    namedByRoutines: IntSet # globals that a routine declared in `body` names
    namedByRoutinesDone: bool

  ProcessMode = enum
    normal
    consumed
    sinkArg

  ConstrFieldKind = enum
    notField
    valueField
    refField

  ConstrField = object
    ## Whether the processed value is a field of an object constructor.
    ## A constructor field takes over a `=dup` call directly, a `ref`
    ## constructor field also a moved location: the temporaries would be
    ## full sized copies on the stack (bug #26867).
    kind: ConstrFieldKind
    after: ptr seq[PNode] # refField: `wasMoved` calls that follow the constructor

const toDebug {.strdefine.} = ""
when toDebug.len > 0:
  var shouldDebug = false

template dbg(body) =
  when toDebug.len > 0:
    if shouldDebug:
      body

proc hasDestructor(c: Con; t: PType): bool {.inline.} =
  # A cached sink wrapper can predate its element's lifted operations. The
  # parameter still owns the element even if the wrapper's derived flags lag.
  let typ = t.skipTypes({tySink})
  result = ast.hasDestructor(typ)
  if not result and c.graph.vmInjecting and
      optSeqDestructors notin c.graph.config.globalOptions:
    # the VM manages strings and seqs like --mm:orc does, also for --mm:refc
    # where they have no hooks:
    result = hasPayloads(t)
  when toDebug.len > 0:
    # for more effective debugging
    if not result and c.graph.config.selectedGC in {gcArc, gcOrc, gcYrc, gcAtomicArc}:
      assert(not containsGarbageCollectedRef(typ))

proc getTemp(c: var Con; s: var Scope; typ: PType; info: TLineInfo; needsInit: bool): PNode =
  let sym = newSym(skTemp, getIdent(c.graph.cache, ":tmpD"), c.idgen, c.owner, info)
  sym.typ = typ
  if not needsInit:
    sym.incl sfNoInit
  s.vars.add(sym)
  result = newSymNode(sym)

proc nestedScope(parent: var Scope; body: PNode): Scope =
  Scope(vars: @[], locals: @[], wasMoved: @[], final: @[], body: body, needsTry: false, parent: addr(parent))

proc p(n: PNode; c: var Con; s: var Scope; mode: ProcessMode; tmpFlags = {sfSingleUsedTemp}; inReturn = false;
       inConstr = ConstrField()): PNode

type
  MoveOrCopyFlag = enum
    IsDecl, IsExplicitSink, IsReturn

proc moveOrCopy(dest, ri: PNode; c: var Con; s: var Scope; flags: set[MoveOrCopyFlag] = {}): PNode

when false:
  var
    perfCounters: array[InstrKind, int]

  proc showCounters*() =
    for i in low(InstrKind)..high(InstrKind):
      echo "INSTR ", i, " ", perfCounters[i]

proc isLastReadImpl(n: PNode; c: var Con; scope: var Scope): bool =
  let root = parampatterns.exprRoot(n, allowCalls=false)
  if root == nil: return false
  elif sfSingleUsedTemp in root.flags: return true

  var s = addr(scope)
  while s != nil:
    if s.locals.contains(root): break
    s = s.parent

  c.g = constructCfg(c.owner, if s != nil: s.body else: c.body, root)
  dbg:
    echo "\n### ", c.owner.name.s, ":\nCFG:"
    echoCfg(c.g)
    #echo c.body

  var j = 0
  while j < c.g.len:
    if c.g[j].kind == use and c.g[j].n == n: break
    inc j
  c.otherUsage = unknownLineInfo
  if j < c.g.len:
    var pcs = @[j+1]
    var marked = initIntSet()
    result = true
    while pcs.len > 0:
      var pc = pcs.pop()
      if not marked.contains(pc):
        let oldPc = pc
        while pc < c.g.len:
          dbg:
            echo "EXEC ", c.g[pc].kind, " ", pc, " ", n
          when false:
            inc perfCounters[c.g[pc].kind]
          case c.g[pc].kind
          of loop:
            let back = pc + c.g[pc].dest
            if not marked.containsOrIncl(back):
              pc = back
            else:
              break
          of goto:
            pc = pc + c.g[pc].dest
          of fork:
            if not marked.contains(pc+1):
              pcs.add pc + 1
            pc = pc + c.g[pc].dest
          of use:
            if c.g[pc].n.aliases(n) != no or n.aliases(c.g[pc].n) != no:
              c.otherUsage = c.g[pc].n.info
              return false
            inc pc
          of def:
            if c.g[pc].n.aliases(n) == yes:
              # the path leads to a redefinition of 's' --> sink 's'.
              break
            elif n.aliases(c.g[pc].n) != no:
              # only partially writes to 's' --> can't sink 's', so this def reads 's'
              # or maybe writes to 's' --> can't sink 's'
              c.otherUsage = c.g[pc].n.info
              return false
            inc pc
        marked.incl oldPc
  else:
    result = false

template hasDestructorOrAsgn(c: var Con, typ: PType): bool =
  # bug #23354; an object type could have a non-trivial assignements when it is passed to a sink parameter
  hasDestructor(c, typ) or (c.graph.config.selectedGC in {gcArc, gcOrc, gcYrc, gcAtomicArc} and
        typ.kind == tyObject and not isTrivial(getAttachedOp(c.graph, typ, attachedAsgn)))

proc isLastRead(n: PNode; c: var Con; s: var Scope): bool =
  if not hasDestructorOrAsgn(c, n.typ): return true

  result = isLastReadImpl(n, c, s)

proc isFirstWrite(n: PNode; c: var Con): bool =
  let m = skipConvDfa(n)
  result = nfFirstWrite in m.flags

template isFullyUnpackedTuple(n: PNode): bool =
  ## we move out all elements of unpacked tuples,
  ## hence unpacked tuples themselves don't need to be destroyed
  ## except it's already a cursor
  ## restricted to `skTemp`, tuple temps where not every field is unpacked should not use `skTemp`
  (n.kind == nkSym and n.sym.kind == skTemp and
   n.sym.typ.kind == tyTuple and sfCursor notin n.sym.flags)

proc checkForErrorPragma(c: Con; t: PType; ri: PNode; opname: string; op: PSym;
                         inferredFromCopy = false) =
  var m = "'" & opname & "' is not available for type <" & typeToString(t) & ">"
  if inferredFromCopy:
    m.add ", which is inferred from unavailable '=copy'"

  if (opname == "=" or opname == "=copy" or opname == "=dup") and
       ri != nil:
    m.add "; requires a copy because it's not the last read of '"
    m.add renderTree(ri)
    m.add '\''
    if c.otherUsage != unknownLineInfo:
       # ri.comment.startsWith('\n'):
      m.add "; another read is done here: "
      m.add c.graph.config $ c.otherUsage
      #m.add c.graph.config $ c.g[parseInt(ri.comment[1..^1])].n.info
    elif ri.kind == nkSym and ri.sym.kind == skParam and not isSinkType(ri.sym.typ):
      m.add "; try to make "
      m.add renderTree(ri)
      m.add " a 'sink' parameter"
  m.add "; routine: "
  m.add c.owner.name.s
  if op != nil:
    # `proc `=copy`(...) {.error: "msg".}`
    let userMsg = errorPragmaMessage(op)
    if userMsg.len > 0:
      m.add "; "
      m.add userMsg
  #m.add "\n\n"
  #m.add renderTree(c.body, {renderIds})
  localError(c.graph.config, ri.info, errGenerated, m)

proc makePtrType(c: var Con, baseType: PType): PType =
  result = newType(tyPtr, c.idgen, c.owner)
  addSonSkipIntLit(result, baseType, c.idgen)

proc genOp(c: var Con; op: PSym; dest: PNode): PNode =
  var addrExp: PNode
  if op.typ != nil and op.typ.signatureLen > 1 and op.typ.firstParamType.kind != tyVar:
    addrExp = dest
  else:
    addrExp = newNodeIT(nkHiddenAddr, dest.info, makePtrType(c, dest.typ))
    addrExp.add(dest)
  result = newTree(nkCall, newSymNode(op), addrExp)

proc vmManagesItself(c: Con; op: PSym; t: PType): bool {.inline.} =
  ## --mm:refc lifts hooks without memory management for types without user
  ## defined hooks; the VM manages their strings, seqs and NimNodes itself:
  c.graph.vmInjecting and op != nil and sfGeneratedOp in op.flags and
    optSeqDestructors notin c.graph.config.globalOptions and
    tfHasAsgn notin t.flags

proc findOp(c: Con; t: PType; kind: TTypeAttachedOp): PSym =
  result = getAttachedOp(c.graph, t, kind)
  if result == nil or result.ast.isGenericRoutine:
    # give up and find the canonical type instead:
    let h = sighashes.hashType(t, c.graph.config, {CoType, CoConsiderOwned, CoDistinct})
    let canon = c.graph.canonTypes.getOrDefault(h)
    if canon != nil:
      result = getAttachedOp(c.graph, canon, kind)

proc genOp(c: var Con; t: PType; kind: TTypeAttachedOp; dest, ri: PNode): PNode =
  var op = findOp(c, t, kind)
  if vmManagesItself(c, op, t):
    op = nil
  if (op == nil or op.ast.isGenericRoutine) and c.graph.vmInjecting:
    # The VM does not lift hooks: that could conflict with hooks that are
    # declared later. It implements these magics with value semantics instead:
    const fallbacks: array[TTypeAttachedOp, (TMagic, string)] = [
      attachedWasMoved: (mWasMoved, "=wasMoved"),
      attachedDestructor: (mDestroy, "=destroy"),
      attachedAsgn: (mAsgn, "=copy"),
      attachedDup: (mDup, "=dup"),
      attachedSink: (mAsgn, "=sink"),
      attachedTrace: (mTrace, "=trace"),
      attachedDeepCopy: (mAsgn, "=deepcopy")]
    let (m, name) = fallbacks[kind]
    var addrExp = newNodeIT(nkHiddenAddr, dest.info, makePtrType(c, dest.typ))
    addrExp.add(dest)
    return newTree(nkCall, newSymNode(createMagic(c.graph, c.idgen, name, m)),
                   if kind == attachedDup: dest else: addrExp)
  if op == nil or op.ast.isGenericRoutine:
    # IC: injectDestructorCalls is demand-driven and runs HERE (cg), not in the
    # `lower` stage, so a structural, env-agnostic op the lower stage never had
    # reason to serialize — most often a closure PROC type's `=destroy`/`=sink`
    # (which act on the `(ClP_0, ClE_0)` tuple, NOT the concrete env) — must be
    # lifted on demand, exactly as the lazy path's cg does. This is safe now:
    # closure-env identity resolves via `attachedOps[itemId]`/env-erased typeKey,
    # env objects load complete, and atomicRefOp's type-erased path covers any
    # still-incomplete env (so the lift never walks a nil field).
    t.exclDerived {tfCheckedForDestructor}
    createTypeBoundOps(c.graph, nil, t, dest.info, c.idgen)
    op = getAttachedOp(c.graph, t, kind)
  if op == nil:
    #echo dest.typ.id
    globalError(c.graph.config, dest.info, "internal error: '" & AttachedOpToStr[kind] &
      "' operator not found for type " & typeToString(t))
  elif op.ast.isGenericRoutine:
    globalError(c.graph.config, dest.info, "internal error: '" & AttachedOpToStr[kind] &
      "' operator is generic")
  dbg:
    if kind == attachedDestructor:
      echo "destructor is ", op.id, " ", op.ast
  if sfError in op.flags:
    if ri != nil:
      checkForErrorPragma(c, t, ri, AttachedOpToStr[kind], op = op)
    else:
      # uses the lineinfos of `dest` is `ri` is not available
      checkForErrorPragma(c, t, dest, AttachedOpToStr[kind], op = op)
  c.genOp(op, dest)

proc genDestroy(c: var Con; dest: PNode): PNode =
  let t = dest.typ.skipTypes({tyGenericInst, tyAlias, tySink})
  result = c.genOp(t, attachedDestructor, dest, nil)

proc canBeMoved(c: Con; t: PType): bool {.inline.} =
  let t = t.skipTypes({tyGenericInst, tyAlias, tySink})
  # `findOp` also consults the canonical type: an instance like `Box[seq[int]]`
  # created by a generic instantiation may not carry the hooks itself (#26821).
  if optOwnedRefs in c.graph.config.globalOptions:
    result = t.kind != tyRef and findOp(c, t, attachedSink) != nil
  else:
    result = findOp(c, t, attachedSink) != nil

proc isNoInit(dest: PNode): bool {.inline.} =
  result = dest.kind == nkSym and sfNoInit in dest.sym.flags

proc deepAliases(dest, ri: PNode): bool =
  case ri.kind
  of nkCallKinds, nkStmtListExpr, nkBracket, nkTupleConstr, nkObjConstr,
     nkCast, nkConv, nkObjUpConv, nkObjDownConv:
    for r in ri:
      if deepAliases(dest, r): return true
    return false
  else:
    return aliases(dest, ri) != no

proc readRoot(n: PNode): PNode =
  ## The symbol that `n` reads if `n` is a plain read that cannot raise:
  ## fields and constant array indexes of a symbol, or of what a `var`
  ## parameter points to. nil otherwise.
  case n.kind
  of nkSym:
    result = n
  of nkHiddenDeref:
    # only for a `var` parameter the type of the location is the type of the
    # parameter; a `ref` or `ptr` parameter points to a location elsewhere
    if n[0].kind == nkSym and n[0].sym.kind == skParam and
        n[0].sym.typ.skipTypes(abstractInst).kind in {tyVar, tyLent}:
      result = n[0]
    else:
      result = nil
  of nkDotExpr:
    result = readRoot(n[0])
  of nkBracketExpr:
    let k = n[0].typ.skipTypes(abstractInst).kind
    if k == tyTuple or (k == tyArray and n[1].kind in nkLiterals):
      result = readRoot(n[0])
    else:
      result = nil
  of nkHiddenStdConv, nkHiddenSubConv:
    result = readRoot(n[1])
  else:
    result = nil

proc readableAfterDestroy(c: Con; dest, value: PNode): bool =
  ## Whether `value` can still be evaluated after `=destroy(dest)`, in the
  ## constructor of `dest = T(f: value)`: it is a plain read without hooks
  ## of a local or a parameter. A local lives on the stack, `=destroy(dest)`
  ## cannot free it. A parameter cannot point into memory that `dest` owns:
  ## a call like `g(d.s[0], d)` violates the aliasing rules (which Nimony
  ## enforces). The in place construction reads it before it writes `dest`
  ## if they overlap (bug #26867).
  if value.typ == nil or hasDestructor(c, value.typ): return false
  let root = readRoot(value)
  if root == nil or {sfGlobal, sfThread} * root.sym.flags != {}: return false
  case root.sym.kind
  of skVar, skLet, skTemp, skParam:
    result = root.sym.owner == c.owner
  else:
    result = false

proc genSink(c: var Con; s: var Scope; dest, ri: PNode; flags: set[MoveOrCopyFlag] = {}): PNode =
  if (c.inLoopCond == 0 and (isFullyUnpackedTuple(dest) or IsDecl in flags or
      (isAnalysableFieldAccess(dest, c.owner) and isFirstWrite(dest, c)))) or
      isNoInit(dest):
    # optimize sink call into a bitwise memcopy
    result = newTree(nkFastAsgn, dest, ri)
  else:
    let t = dest.typ.skipTypes({tyGenericInst, tyAlias, tySink})
    # like `genOp`, fall back to the canonical type: a structurally equal
    # duplicate of `t` may not have its own hooks (bug #26680). Without the
    # `=sink` the fallback below destroys `dest` before `ri` is evaluated.
    let op = findOp(c, t, attachedSink)
    if op != nil and sfOverridden notin op.flags and ri.kind == nkObjConstr and
        t.kind == tyObject and sameType(t, ri.typ.skipTypes({tyGenericInst, tyAlias, tySink})):
      # `=sink(dest, T(f: v))` would construct the (potentially huge) object
      # in a temporary first (bug #26417). Instead evaluate the field values
      # into temporaries, then `=destroy(dest)` and construct in place. All
      # reads of `dest` and all exceptions happen before the destruction.
      result = newNodeI(nkStmtList, dest.info)
      var constr = copyNode(ri)
      constr.add ri[0]
      for i in 1..<ri.len:
        let it = ri[i]
        # an inert value like `default(T)` is constructed in place: a
        # temporary for a huge field overflows the stack (bug #26707)
        if it.kind == nkExprColonExpr and not isInertValue(it[1]) and
            not readableAfterDestroy(c, dest, it[1]):
          let tmp = c.getTemp(s, it[1].typ, it[1].info, needsInit = false)
          result.add newTree(nkFastAsgn, tmp, it[1])
          let field = shallowCopy(it)
          for j in 0..<it.len: field[j] = it[j]
          field[1] = tmp
          constr.add field
        else:
          constr.add it
      result.add c.genDestroy(dest)
      result.add newTree(nkFastAsgn, dest, constr)
    elif op != nil:
      result = c.genOp(t, attachedSink, dest, ri)
      result.add ri
    else:
      # the default is to use combination of `=destroy(dest)` and
      # and copyMem(dest, source). This is efficient.
      if deepAliases(dest, ri):
        # consider: x = x + y, it is wrong to destroy the destination first!
        # tmp to support self assignments
        let tmp = c.getTemp(s, dest.typ, dest.info, needsInit = false)
        result = newTree(nkStmtList, newTree(nkFastAsgn, tmp, dest), newTree(nkFastAsgn, dest, ri),
                         c.genDestroy(tmp))
      else:
        result = newTree(nkStmtList, c.genDestroy(dest), newTree(nkFastAsgn, dest, ri))

proc isCriticalLink(dest: PNode): bool {.inline.} =
  #[
  Lins's idea that only "critical" links can introduce a cycle. This is
  critical for the performance guarantees that we strive for: If you
  traverse a data structure, no tracing will be performed at all.
  ORC is about this promise: The GC only touches the memory that the
  mutator touches too.

  These constructs cannot possibly create cycles::

    local = ...

    new(x)
    dest = ObjectConstructor(field: noalias(dest))

  But since 'ObjectConstructor' is already moved into 'dest' all we really have
  to look for is assignments to local variables.
  ]#
  result = dest.kind != nkSym

proc finishCopy(c: var Con; result, dest: PNode; flags: set[MoveOrCopyFlag]; isFromSink: bool) =
  if c.graph.config.selectedGC in {gcOrc, gcYrc} and IsExplicitSink notin flags:
    # add cyclic flag, but not to sink calls, which IsExplicitSink generates
    let t = dest.typ.skipTypes(tyUserTypeClasses + {tyGenericInst, tyAlias, tySink, tyDistinct})
    if cyclicType(c.graph, t):
      result.add boolLit(c.graph, result.info, isFromSink or isCriticalLink(dest))

proc genMarkCyclic(c: var Con; result, dest: PNode) =
  if c.graph.config.selectedGC in {gcOrc, gcYrc}:
    let t = dest.typ.skipTypes({tyGenericInst, tyAlias, tySink, tyDistinct})
    if cyclicType(c.graph, t):
      if t.kind == tyRef:
        result.add callCodegenProc(c.graph, "nimMarkCyclic", dest.info, dest)
      else:
        let xenv = genBuiltin(c.graph, c.idgen, mAccessEnv, "accessEnv", dest)
        xenv.typ = getSysType(c.graph, dest.info, tyPointer)
        result.add callCodegenProc(c.graph, "nimMarkCyclic", dest.info, xenv)

proc genCopyNoCheck(c: var Con; dest, ri: PNode; a: TTypeAttachedOp): PNode =
  let t = dest.typ.skipTypes({tyGenericInst, tyAlias, tySink})
  result = c.genOp(t, a, dest, ri)
  assert ri.typ != nil

proc genCopy(c: var Con; dest, ri: PNode; flags: set[MoveOrCopyFlag]): PNode =
  if c.inEnsureMove > 0:
    localError(c.graph.config, ri.info, errFailedMove, "cannot move '" & $ri &
                                                      "', which introduces an implicit copy")
  let t = dest.typ
  if tfHasOwned in t.flags and ri.kind != nkNilLit:
    # try to improve the error message here:
    if IsExplicitSink in flags:
      c.checkForErrorPragma(t, ri, "=sink", op = getAttachedOp(c.graph, t, attachedSink))
    else:
      c.checkForErrorPragma(t, ri, "=copy", op = getAttachedOp(c.graph, t, attachedAsgn))
  let a = if IsExplicitSink in flags: attachedSink else: attachedAsgn
  result = c.genCopyNoCheck(dest, ri, a)
  assert ri.typ != nil

proc genDiscriminantAsgn(c: var Con; s: var Scope; n: PNode): PNode =
  # discriminator is ordinal value that doesn't need sink destroy
  # but fields within active case branch might need destruction

  # tmp to support self assignments
  let tmp = c.getTemp(s, n[1].typ, n.info, needsInit = false)

  result = newTree(nkStmtList)
  result.add newTree(nkFastAsgn, tmp, p(n[1], c, s, consumed))
  result.add p(n[0], c, s, normal)

  let le = p(n[0], c, s, normal)
  let leDotExpr = if le.kind == nkCheckedFieldExpr: le[0] else: le
  let objType = leDotExpr[0].typ

  if hasDestructor(c, objType):
    if getAttachedOp(c.graph, objType, attachedDestructor) != nil and
        sfOverridden in getAttachedOp(c.graph, objType, attachedDestructor).flags:
      localError(c.graph.config, n.info, errGenerated, """Assignment to discriminant for objects with user defined destructor is not supported, object must have default destructor.
It is best to factor out piece of object that needs custom destructor into separate object or not use discriminator assignment""")
      result.add newTree(nkFastAsgn, le, tmp)
      return

    # generate: if le != tmp: `=destroy`(le)
    if c.inUncheckedAssignSection != 0:
      let branchDestructor = produceDestructorForDiscriminator(c.graph, objType, leDotExpr[1].sym, n.info, c.idgen)
      let cond = newNodeIT(nkInfix, n.info, getSysType(c.graph, unknownLineInfo, tyBool))
      cond.add newSymNode(getMagicEqSymForType(c.graph, le.typ, n.info))
      cond.add le
      cond.add tmp
      let notExpr = newNodeIT(nkPrefix, n.info, getSysType(c.graph, unknownLineInfo, tyBool))
      notExpr.add newSymNode(createMagic(c.graph, c.idgen, "not", mNot))
      notExpr.add cond
      result.add newTree(nkIfStmt, newTree(nkElifBranch, notExpr, c.genOp(branchDestructor, le)))
  result.add newTree(nkFastAsgn, le, tmp)

proc genWasMoved(c: var Con, n: PNode): PNode =
  let typ = n.typ.skipTypes({tyGenericInst, tyAlias, tySink})
  let op = getAttachedOp(c.graph, n.typ, attachedWasMoved)
  if op != nil:
    if sfError in op.flags:
      c.checkForErrorPragma(n.typ, n, "=wasMoved", op = op)
    result = genOp(c, op, n)
  else:
    result = newNodeI(nkCall, n.info)
    result.add(newSymNode(createMagic(c.graph, c.idgen, "wasMoved", mWasMoved)))
    result.add copyTree(n) #mWasMoved does not take the address
    #if n.kind != nkSym:
    #  message(c.graph.config, n.info, warnUser, "wasMoved(" & $n & ")")

proc genDefaultCall(t: PType; c: Con; info: TLineInfo): PNode =
  result = newNodeI(nkCall, info)
  result.add(newSymNode(createMagic(c.graph, c.idgen, "default", mDefault)))
  result.typ = t

proc stabilizeBracketIndex(n: PNode; c: var Con; body: var PNode): PNode =
  ## Evaluate a side-effecting index once and return the stable access.
  doAssert n.kind == nkBracketExpr and not isAtom(n[1])
  let temp = newSym(skLet, getIdent(c.graph.cache, "bracketTmp"), c.idgen,
                    c.owner, n[1].info)
  temp.typ = n[1].typ
  let tempAsNode = newSymNode(temp)
  body.add newTree(nkLetSection, n[1].info,
                   newTree(nkIdentDefs, tempAsNode,
                           newNodeI(nkEmpty, tempAsNode.info), n[1]))
  result = copyNode(n)
  result.add n[0]
  result.add tempAsNode

proc destructiveMoveVar(n: PNode; c: var Con; s: var Scope; inConstr = ConstrField()): PNode =
  ## `(let tmp = v; wasMoved(v); tmp)`. A field of a `ref` constructor reads
  ## `v` directly instead, its `wasMoved(v)` follows the constructor. Later
  ## field values do not read `v` as this was its last read.
  if (not hasDestructor(c, n.typ)) and c.inEnsureMove == 0:
    assert n.kind != nkSym or not hasDestructor(c, n.sym.typ) or
          (n.typ.kind == tyPtr and n.sym.typ.kind == tyRef)
      # bug #23505; transformed by `transf`: addr (deref ref) -> ptr
      # we know it's really a pointer; so here we assign it directly
    result = copyTree(n)
  elif inConstr.kind == refField and not (n.kind == nkBracketExpr and not isAtom(n[1])):
    result = n
    let nn = skipConv(n)
    var after = newNodeI(nkStmtList, n.info)
    if hasDestructor(c, n.typ):
      c.genMarkCyclic(after, nn)
    after.add c.genWasMoved(nn)
    for it in after: inConstr.after[].add it
  else:
    result = newNodeIT(nkStmtListExpr, n.info, n.typ)

    var n = n
    if n.kind == nkBracketExpr and not isAtom(n[1]):
      n = stabilizeBracketIndex(n, c, result)

    var temp = newSym(skLet, getIdent(c.graph.cache, "blitTmp"), c.idgen, c.owner, n.info)
    temp.typ = n.typ
    var v = newNodeI(nkLetSection, n.info)
    let tempAsNode = newSymNode(temp)

    var vpart = newNodeI(nkIdentDefs, tempAsNode.info, 3)
    vpart[0] = tempAsNode
    vpart[1] = newNodeI(nkEmpty, tempAsNode.info)
    vpart[2] = n
    v.add(vpart)

    result.add v
    let nn = skipConv(n)
    if hasDestructor(c, n.typ):
      c.genMarkCyclic(result, nn)
    let wasMovedCall = c.genWasMoved(nn)
    result.add wasMovedCall
    result.add tempAsNode

proc isCapturedVar(n: PNode): bool =
  let root = getRoot(n)
  if root != nil: result = root.name.s[0] == ':'
  else: result = false

proc passCopyToSink(n: PNode; c: var Con; s: var Scope; hint = true; inConstr = ConstrField()): PNode =
  ## `(tmp = =dup(n); tmp)`, or just `=dup(n)` for a constructor field.
  let nTyp = n.typ.skipTypes(tyUserTypeClasses)
  if not hasDestructorOrAsgn(c, nTyp):
    # Non-managed (plain-old-data) type: no ownership transfer is needed.
    # Return the expression directly — no temp required.
    if c.graph.config.selectedGC in {gcArc, gcOrc, gcYrc, gcAtomicArc}:
      assert(not containsManagedMemory(nTyp))
    if nTyp.skipTypes(abstractInst).kind in {tyOpenArray, tyVarargs}:
      localError(c.graph.config, n.info, "cannot create an implicit openArray copy to be passed to a sink parameter")
    return p(n, c, s, normal)
  result = newNodeIT(nkStmtListExpr, n.info, n.typ)
  let typ = nTyp.skipTypes({tyGenericInst, tyAlias, tySink})
  let op = getAttachedOp(c.graph, typ, attachedDup)
  let useDup = op != nil and tfHasOwned notin typ.flags and not vmManagesItself(c, op, typ)
  let tmp = if useDup and inConstr.kind != notField: nil
            else: c.getTemp(s, nTyp, n.info, needsInit = false)
  if useDup:
    if sfError in op.flags:
      c.checkForErrorPragma(nTyp, n, "=dup", op = op)
    else:
      let copyOp = getAttachedOp(c.graph, typ, attachedAsgn)
      if copyOp != nil and sfError in copyOp.flags and
         sfOverridden notin op.flags:
        c.checkForErrorPragma(nTyp, n, "=dup", inferredFromCopy = true, op = copyOp)

    let src = p(n, c, s, normal)
    var newCall = newTreeIT(nkCall, src.info, src.typ,
          newSymNode(op),
          src)
    c.finishCopy(newCall, n, {}, isFromSink = true)
    if tmp == nil:
      result = newCall
    else:
      result.add newTreeI(nkFastAsgn, src.info, tmp, newCall)
  else:
    result.add c.genWasMoved(tmp)
    var m = c.genCopy(tmp, n, {})
    m.add p(n, c, s, normal)
    c.finishCopy(m, n, {}, isFromSink = true)
    result.add m
  if hint and isLValue(n) and not isCapturedVar(n) and nTyp.skipTypes(abstractInst).kind != tyRef and c.inSpawn == 0:
    message(c.graph.config, n.info, hintPerformance,
      ("passing '$1' to a sink parameter introduces an implicit copy; " &
      "if possible, rearrange your program's control flow to prevent it") % $n)
  if c.inEnsureMove > 0:
    localError(c.graph.config, n.info, errFailedMove,
      ("cannot move '$1', passing '$1' to a sink parameter introduces an implicit copy") % $n)
  # Since we know somebody will take over the produced copy, there is
  # no need to destroy it.
  if tmp != nil: result.add tmp

proc isDangerousSeq(t: PType): bool {.inline.} =
  let t = t.skipTypes(abstractInst)
  result = t.kind == tySequence and tfHasOwned notin t.elementType.flags

proc containsConstSeq(n: PNode): bool =
  if n.kind == nkBracket and n.len > 0 and n.typ != nil and isDangerousSeq(n.typ):
    return true
  result = false
  case n.kind
  of nkExprEqExpr, nkExprColonExpr, nkHiddenStdConv, nkHiddenSubConv, nkCast:
    result = containsConstSeq(n[1])
  of nkObjConstr, nkClosure:
    for i in 1..<n.len:
      if containsConstSeq(n[i]): return true
  of nkCurly, nkBracket, nkPar, nkTupleConstr:
    for son in n:
      if containsConstSeq(son): return true
  else: discard

proc ensureDestruction(arg, orig: PNode; c: var Con; s: var Scope;
                       consume = false): PNode =
  # it can happen that we need to destroy expression contructors
  # like [], (), closures explicitly in order to not leak them.
  if arg.typ != nil and hasDestructor(c, arg.typ):
    # produce temp creation for (fn, env). But we need to move 'env'?
    # This was already done in the sink parameter handling logic.
    result = newNodeIT(nkStmtListExpr, arg.info, arg.typ)
    let tmp = c.getTemp(s, arg.typ, arg.info, true)
    result.add c.genSink(s, tmp, arg, {IsDecl})
    # In consumed mode, the destination takes ownership of the data.
    # Clear the temporary after moving from it to prevent double destruction.
    result.add if consume: destructiveMoveVar(tmp, c, s) else: tmp
    s.final.add c.genDestroy(tmp)
  else:
    result = arg

proc cycleCheck(n: PNode; c: var Con) =
  if c.graph.config.selectedGC notin {gcArc, gcAtomicArc}: return
  var value = n[1]
  if value.kind == nkClosure:
    value = value[1]
  if value.kind == nkNilLit: return
  let destTyp = n[0].typ.skipTypes(abstractInst)
  if destTyp.kind != tyRef and not (destTyp.kind == tyProc and destTyp.callConv == ccClosure):
    return

  var x = n[0]
  var field: PNode = nil
  while true:
    if x.kind == nkDotExpr:
      field = x[1]
      if field.kind == nkSym and sfCursor in field.sym.flags: return
      x = x[0]
    elif x.kind in {nkBracketExpr, nkCheckedFieldExpr, nkDerefExpr, nkHiddenDeref}:
      x = x[0]
    else:
      break
    if exprStructuralEquivalent(x, value, strictSymEquality = true):
      let msg =
        if field != nil:
          "'$#' creates an uncollectable ref cycle; annotate '$#' with .cursor" % [$n, $field]
        else:
          "'$#' creates an uncollectable ref cycle" % [$n]
      message(c.graph.config, n.info, warnCycleCreated, msg)
      break

proc isReloadableGlobalWithInit(c: Con; s: Scope; it: PNode): bool =
  ## With hot code reloading: a module level global with a destructor that
  ## is declared with its initial value.
  result = c.graph.config.hcrOn and s.parent == nil and
    it.kind == nkIdentDefs and it.len == 3 and it[0].kind == nkSym and
    it[2].kind != nkEmpty and
    {sfGlobal, sfThread, sfCursor, sfCompileTime, sfPure} * it[0].sym.flags == {sfGlobal} and
    hasDestructor(c, it[0].typ)

proc collectNamedByRoutines(n: PNode; inRoutine: bool; found: var IntSet) =
  ## Adds the globals that a routine (a closure included) declared within `n`
  ## names. Only the routines declared there are entered, not the ones they
  ## call: a routine that names a variable of the scope is declared in it.
  case n.kind
  of nkSym:
    let sym = n.sym
    if inRoutine and sfGlobal in sym.flags:
      found.incl sym.id
    elif sym.kind in routineKinds and sym.ast != nil and
        sym.ast.kind in {nkLambda, nkDo} and sym.ast.len > bodyPos and
        not found.containsOrIncl(sym.id):
      # a lambda has been replaced by its symbol by now
      collectNamedByRoutines(sym.ast[bodyPos], true, found)
  of routineDefs, nkLambda, nkDo:
    collectNamedByRoutines(n[bodyPos], true, found)
  of nkCharLit..nkNilLit, nkEmpty:
    discard
  else:
    for it in n:
      collectNamedByRoutines(it, inRoutine, found)

proc outlivesScope(v: PSym; s: var Scope): bool =
  ## A module level variable declared in a nested scope is a global: a routine
  ## naming it reads that one location, there is no closure environment to
  ## keep it alive (see `liftLambdasForTopLevel`). Such a variable lives as
  ## long as the program, unlike a local of the scope.
  # a `{.global.}` of a routine is initialized once and `pVarTopLevel` already
  # registers it for destruction at the end of the program
  result = sfGlobal in v.flags and {sfThread, sfCursor, sfPure} * v.flags == {} and
    s.parent != nil
  if result:
    if not s.namedByRoutinesDone:
      # one walk of the scope for all of its variables
      collectNamedByRoutines(s.body, false, s.namedByRoutines)
      s.namedByRoutinesDone = true
    result = v.id in s.namedByRoutines

proc pVarTopLevel(v: PNode; c: var Con; s: var Scope; res: PNode) =
  let outlives = outlivesScope(v.sym, s) and not isFullyUnpackedTuple(v)
  if outlives and c.inLoop > 0:
    # every round of the loop declares the one location again and the backend
    # resets it there, so the previous value is destroyed first:
    res.add c.genDestroy(v)
    if c.graph.vmInjecting:
      # The VM needs the global's slot before generating the destructor call.
      var outer = addr s
      while outer.parent != nil:
        outer = outer.parent
      outer.vars.add v.sym
      res.add newTree(nkFastAsgn, v, genDefaultCall(v.typ, c, v.info))
    else:
      res.add newTree(nkVarSection, newTree(nkIdentDefs, v, newNodeI(nkEmpty, v.info),
                                            newNodeI(nkEmpty, v.info)))
  else:
    # move the variable declaration to the top of the frame:
    s.vars.add v.sym
  if isFullyUnpackedTuple(v):
    if c.inLoop > 0:
      # unpacked tuple needs reset at every loop iteration
      res.add newTree(nkFastAsgn, v, genDefaultCall(v.typ, c, v.info))
  elif sfThread notin v.sym.flags and sfCursor notin v.sym.flags:
    # do not destroy thread vars for now at all for consistency.
    if {sfGlobal, sfPure} <= v.sym.flags or sfGlobal in v.sym.flags and s.parent == nil or
        outlives:
      c.graph.globalDestructors.add c.genDestroy(v)
    else:
      s.final.add c.genDestroy(v)

proc processScope(c: var Con; s: var Scope; ret: PNode): PNode =
  result = newNodeI(nkStmtList, ret.info)
  if s.vars.len > 0:
    let varSection = newNodeI(nkVarSection, ret.info)
    for tmp in s.vars:
      varSection.add newTree(nkIdentDefs, newSymNode(tmp), newNodeI(nkEmpty, ret.info),
                                                           newNodeI(nkEmpty, ret.info))
    result.add varSection
  if s.wasMoved.len > 0 or s.final.len > 0:
    let finSection = newNodeI(nkStmtList, ret.info)
    for m in s.wasMoved: finSection.add m
    for i in countdown(s.final.high, 0): finSection.add s.final[i]
    if s.needsTry:
      let tryFinally = newTryFinally(ret, finSection)
      if c.graph.config.hcrOn and s.parent == nil and c.owner.kind == skModule:
        # the statements of a module are judged one by one for whether a
        # reload runs them; as one 'try' they would all be skipped.
        tryFinally.flags.incl nfExecuteOnReload
      result.add tryFinally
    else:
      result.add ret
      result.add finSection
  else:
    result.add ret

  if s.parent != nil: s.parent[].needsTry = s.parent[].needsTry or s.needsTry

template processScopeExpr(c: var Con; s: var Scope; ret: PNode, processCall: untyped, tmpFlags: TSymFlags): PNode =
  assert not ret.typ.isEmptyType
  var result = newNodeIT(nkStmtListExpr, ret.info, ret.typ)
  # There is a possibility to do this check: s.wasMoved.len > 0 or s.final.len > 0
  # later and use it to eliminate the temporary when theres no need for it, but its
  # tricky because you would have to intercept moveOrCopy at a certain point
  let tmp = c.getTemp(s.parent[], ret.typ, ret.info, needsInit = true)
  tmp.sym.flags = tmpFlags
  let cpy = if hasDestructor(c, ret.typ) and
                ret.typ.kind notin {tyOpenArray, tyVarargs}:
                # bug #23247 we don't own the data, so it's harmful to destroy it
              s.parent[].final.add c.genDestroy(tmp)
              moveOrCopy(tmp, ret, c, s, {IsDecl})
            else:
              newTree(nkFastAsgn, tmp, p(ret, c, s, normal))

  if s.vars.len > 0:
    let varSection = newNodeI(nkVarSection, ret.info)
    for tmp in s.vars:
      varSection.add newTree(nkIdentDefs, newSymNode(tmp), newNodeI(nkEmpty, ret.info),
                                                           newNodeI(nkEmpty, ret.info))
    result.add varSection
  let finSection = newNodeI(nkStmtList, ret.info)
  for m in s.wasMoved: finSection.add m
  for i in countdown(s.final.high, 0): finSection.add s.final[i]
  if s.needsTry:
    result.add newTryFinally(newTree(nkStmtListExpr, cpy, processCall(tmp, s.parent[])), finSection)
  else:
    result.add cpy
    result.add finSection
    result.add processCall(tmp, s.parent[])

  if s.parent != nil: s.parent[].needsTry = s.parent[].needsTry or s.needsTry

  result

proc isFreshAlloc(n: PNode): bool =
  ## `n` evaluates to a pointer to a new heap block: a `ref` constructor or
  ## `new(T)`.
  case n.kind
  of nkObjConstr:
    result = n.typ != nil and n.typ.skipTypes(abstractInst).kind == tyRef
  of nkHiddenStdConv, nkHiddenSubConv, nkConv:
    result = isFreshAlloc(n[1])
  of nkCallKinds:
    result = false
    if n.len <= 2 and n[0].kind == nkSym and n.typ != nil and
        n.typ.skipTypes(abstractInst).kind == tyRef:
      var fn = n[0].sym
      if fn.instantiatedFrom != nil: fn = fn.instantiatedFrom
      result = fn.name.s == "new" and fn.owner != nil and
        fn.owner.kind == skModule and sfSystemModule in fn.owner.flags
  else:
    result = false

proc mentions(n: PNode; s: PSym): bool =
  if n.kind == nkSym: return n.sym == s
  for i in 0..<n.safeLen:
    if mentions(n[i], s): return true
  result = false

proc markFreshDeref(prev, asgn: PNode) =
  ## `var x = construct(); x[] = y` or `x.field = y`: only the local `x`
  ## points to the object and `y` does not mention `x`, so `y` can neither
  ## alias nor read `x[]`.
  if prev.kind notin {nkVarSection, nkLetSection} or prev.len == 0: return
  let it = prev[^1]
  var le = asgn[0]
  while le.kind == nkDotExpr: le = le[0]
  if it.kind == nkIdentDefs and it.len == 3 and it[0].kind == nkSym and
      le.kind in {nkHiddenDeref, nkDerefExpr} and le[0].kind == nkSym and
      le[0].sym == it[0].sym and
      {sfGlobal, sfThread} * it[0].sym.flags == {} and
      isFreshAlloc(it[2]) and not mentions(asgn[1], it[0].sym):
    le.flags.incl nfFreshDeref

proc wantsCppInit(c: Con; it: PNode): bool =
  ## Whether `it` declares a local whose first value has to reach the C++ code
  ## generator as the initializer of the declaration. `T x; x = y` is not the
  ## same as `T x = y` for an imported C++ class: it needs a default constructor
  ## and an accessible `operator=` (bug #19443).
  result = false
  if it.kind == nkIdentDefs and it.len == 3 and it[2].kind != nkEmpty:
    let v = skipPragmaExpr(it[0])
    if v.kind == nkSym and v.sym.kind in {skVar, skLet} and
        {sfGlobal, sfThread, sfCompileTime, sfGoto} * v.sym.flags == {} and
        hasDestructor(c, v.typ):
      let ri = it[2]
      result = isImportedCppType(v.typ) or
        (ri.kind in nkCallKinds and ri[0].kind == nkSym and
         sfConstructor in ri[0].sym.flags)

proc containsCppInit(c: Con; n: PNode): bool =
  result = false
  case n.kind
  of nkStmtList, nkStmtListExpr, nkVarSection, nkLetSection:
    for it in n:
      if containsCppInit(c, it): return true
  of nkIdentDefs: result = wantsCppInit(c, n)
  else: discard

proc spliceStmts(c: Con; n, dest: PNode) =
  for i in 0..<n.len:
    let it = n[i]
    if it.kind == nkStmtList or (it.kind == nkStmtListExpr and i == n.len-1):
      spliceStmts(c, it, dest)
    elif it.kind in {nkVarSection, nkLetSection} and it.len > 1 and containsCppInit(c, it):
      for def in it:
        let section = copyNode(it)
        section.add def
        dest.add section
    else:
      dest.add it

proc endsWith(body, n: PNode): bool =
  ## Whether nothing in `body` runs after `n`, except for the assignment of its
  ## value, as in the `result = (var x = y; x.f)` of an expression body.
  var it = body
  while it != n:
    case it.kind
    of nkStmtList, nkStmtListExpr:
      if it.len == 0: return false
      it = it[^1]
    of nkAsgn, nkFastAsgn, nkSinkAsgn:
      if it[0].kind != nkSym: return false
      it = it[1]
    else: return false
  result = true

proc flattenForCppInit(c: Con; n: PNode; s: Scope): PNode =
  ## If the statement list `n` ends the scope `s` and contains a declaration
  ## that `wantsCppInit`, returns `n` with the nested statement lists (from
  ## template expansions and macros) spliced in and one declaration per section:
  ## a statement list opens no scope, so what follows it can use its variables.
  result = n
  if c.graph.config.backend == backendCpp and
      # `--exceptions:goto` jumps, and stores the result of a call in a
      # temporary to check the error flag:
      c.graph.config.exc == excCpp and not c.graph.vmInjecting and
      c.owner.kind in {skProc, skFunc, skMethod, skIterator, skConverter} and
      # the states of a closure iterator are jump targets:
      not (c.owner.kind == skIterator and c.owner.typ.callConv == ccClosure) and
      containsCppInit(c, n) and endsWith(s.body, n) and
      # the `case` statement has to stay a direct child of the loop body:
      not stmtsContainPragma(n, wComputedGoto):
    result = copyNode(n)
    spliceStmts(c, n, result)

proc isCppInitializer(n: PNode): bool =
  ## Whether the code generator can turn `n` into `T x = n;` without a temporary
  ## that would have to be copied, which a move-only class does not support.
  case n.kind
  of nkSym: result = true
  of nkCallKinds:
    result = n[0].kind == nkSym and n[0].sym.kind in routineKinds and
      n[0].sym.magic == mNone
  else: result = false

proc declareWithCppInit(n: PNode; i: int; c: var Con; s, rest: var Scope; res: PNode): bool =
  ## Processes the declaration `n[i]` of a list from `flattenForCppInit`. If the
  ## first assignment is a plain write of an `isCppInitializer`, that stays the
  ## initializer of the declaration.
  ## The statements after it become the body of the scope `rest` that destroys
  ## the variable: it is entered only after the variable was constructed.
  ## Otherwise the variable is hoisted as usual and the result is false.
  result = false
  let it = n[i][0]
  let v = skipPragmaExpr(it[0])
  s.locals.add v.sym
  let firstVar = s.vars.len
  let firstFinal = s.final.len
  pVarTopLevel(v, c, s, res)
  let afterFinal = s.final.len
  let value = moveOrCopy(v, it[2], c, s, {IsDecl})
  let asgn = if value.kind == nkStmtList and value.len > 0: value[0] else: value
  if asgn.kind == nkFastAsgn and asgn[0] == v and isCppInitializer(asgn[1]):
    s.vars.delete firstVar
    let restBody = newNodeIT(n.kind, n.info, n.typ)
    for j in i+1..<n.len: restBody.add n[j]
    rest = nestedScope(s, restBody)
    for j in firstFinal..<afterFinal:
      rest.final.add s.final[firstFinal]
      s.final.delete firstFinal
    let section = copyNode(n[i])
    section.add newTree(nkIdentDefs, v, it[1], asgn[1])
    res.add section
    if value.kind == nkStmtList:
      for j in 1..<value.len: res.add value[j]
    result = true
  else:
    res.add value

template handleNestedTempl(n, processCall: untyped, willProduceStmt = false,
                           tmpFlags = {sfSingleUsedTemp}) =
  template maybeVoid(child, s): untyped =
    if isEmptyType(child.typ): p(child, c, s, normal)
    else: processCall(child, s)

  case n.kind
  of nkStmtList, nkStmtListExpr:
    # a statement list does not open a new scope
    if n.len == 0: return n
    let list = if willProduceStmt or isEmptyType(n.typ): flattenForCppInit(c, n, s)
               else: n
    result = copyNode(n)
    for i in 0..<list.len:
      if list != n and list[i].kind in {nkVarSection, nkLetSection} and
          wantsCppInit(c, list[i][0]):
        var rest = default(Scope)
        if declareWithCppInit(list, i, c, s, rest, result):
          result.add processScope(c, rest, maybeVoid(rest.body, rest))
          break
      elif i < list.len-1:
        if i > 0: c.prevStmt = list[i-1]
        result.add p(list[i], c, s, normal)
      else:
        if i > 0 and isEmptyType(list[i].typ): c.prevStmt = list[i-1]
        result.add maybeVoid(list[i], s)

  of nkCaseStmt:
    result = copyNode(n)
    result.add p(n[0], c, s, normal)
    for i in 1..<n.len:
      let it = n[i]
      assert it.kind in {nkOfBranch, nkElse}

      var branch = shallowCopy(it)
      for j in 0 ..< it.len-1:
        branch[j] = copyTree(it[j])
      var ofScope = nestedScope(s, it.lastSon)
      branch[^1] = if n.typ.isEmptyType or it[^1].typ.isEmptyType or willProduceStmt:
                     processScope(c, ofScope, maybeVoid(it[^1], ofScope))
                   else:
                     processScopeExpr(c, ofScope, it[^1], processCall, tmpFlags)
      result.add branch

  of nkWhileStmt:
    inc c.inLoop
    inc c.inLoopCond
    result = copyNode(n)
    result.add p(n[0], c, s, normal)
    dec c.inLoopCond
    var bodyScope = nestedScope(s, n[1])
    let bodyResult = p(n[1], c, bodyScope, normal)
    result.add processScope(c, bodyScope, bodyResult)
    dec c.inLoop

  of nkParForStmt:
    inc c.inLoop
    result = shallowCopy(n)
    let last = n.len-1
    for i in 0..<last-1:
      result[i] = n[i]
    result[last-1] = p(n[last-1], c, s, normal)
    var bodyScope = nestedScope(s, n[1])
    let bodyResult = p(n[last], c, bodyScope, normal)
    result[last] = processScope(c, bodyScope, bodyResult)
    dec c.inLoop

  of nkBlockStmt, nkBlockExpr:
    result = copyNode(n)
    result.add n[0]
    var bodyScope = nestedScope(s, n[1])
    result.add if n[1].typ.isEmptyType or willProduceStmt:
                 processScope(c, bodyScope, processCall(n[1], bodyScope))
               else:
                 processScopeExpr(c, bodyScope, n[1], processCall, tmpFlags)

  of nkIfStmt, nkIfExpr:
    result = copyNode(n)
    for i in 0..<n.len:
      let it = n[i]
      var branch = shallowCopy(it)
      var branchScope = nestedScope(s, it.lastSon)
      if it.kind in {nkElifBranch, nkElifExpr}:
        #Condition needs to be destroyed outside of the condition/branch scope
        branch[0] = p(it[0], c, s, normal)

      branch[^1] = if n.typ.isEmptyType or it[^1].typ.isEmptyType or willProduceStmt:
                     processScope(c, branchScope, maybeVoid(it[^1], branchScope))
                   else:
                     processScopeExpr(c, branchScope, it[^1], processCall, tmpFlags)
      result.add branch

  of nkTryStmt:
    result = copyNode(n)
    var tryScope = nestedScope(s, n[0])
    result.add if n[0].typ.isEmptyType or willProduceStmt:
                 processScope(c, tryScope, maybeVoid(n[0], tryScope))
               else:
                 processScopeExpr(c, tryScope, n[0], maybeVoid, tmpFlags)

    for i in 1..<n.len:
      let it = n[i]
      var branch = copyTree(it)
      var branchScope = nestedScope(s, it[^1])
      branch[^1] = if it[^1].typ.isEmptyType or willProduceStmt or it.kind == nkFinally:
                     processScope(c, branchScope, if it.kind == nkFinally: p(it[^1], c, branchScope, normal)
                                                  else: maybeVoid(it[^1], branchScope))
                   else:
                     processScopeExpr(c, branchScope, it[^1], processCall, tmpFlags)
      result.add branch

  of nkWhen: # This should be a "when nimvm" node.
    result = copyTree(n)
    result[1][0] = processCall(n[1][0], s)

  of nkPragmaBlock:
    var inUncheckedAssignSection = 0
    let pragmaList = n[0]
    for pi in pragmaList:
      if whichPragma(pi) == wCast:
        case whichPragma(pi[1])
        of wUncheckedAssign:
          inUncheckedAssignSection = 1
        else:
          discard
    result = shallowCopy(n)
    inc c.inUncheckedAssignSection, inUncheckedAssignSection
    for i in 0 ..< n.len-1:
      result[i] = p(n[i], c, s, normal)
    result[^1] = maybeVoid(n[^1], s)
    dec c.inUncheckedAssignSection, inUncheckedAssignSection

  else:
    result = nil
    assert(false)

  if willProduceStmt:
    # The value is now produced by statements in the branches. Keeping the
    # control-flow node's expression type would make code generators allocate
    # a second, unused destination for it.
    result.typ = nil
    if result.kind == nkIfExpr:
      # The branches now assign to the destination directly, so the node no
      # longer produces a value: keep the kind/typ invariant that an nkIfExpr
      # always has a type (bug #26218)
      result.transitionSonsKind(nkIfStmt)

proc ownedToUnowned(c: Con; arg: PNode; formal: PType): PNode =
  ## `--experimental:ownedRefs`: an `owned` argument passed to an unowned
  ## sink parameter is converted, so that if a copy is required it is a
  ## counted copy of the unowned reference rather than a copy of the owner.
  result = arg
  if optOwnedRefs notin c.graph.config.globalOptions and arg.typ != nil and
      arg.typ.skipTypes(abstractInst-{tyOwned}).kind == tyOwned:
    let f = formal.skipTypes({tyGenericInst, tyAlias, tySink})
    if f.kind != tyOwned:
      result = newTreeIT(nkHiddenSubConv, arg.info, f, newNodeI(nkEmpty, arg.info), arg)

proc pRaiseStmt(n: PNode, c: var Con; s: var Scope): PNode =
  if optOwnedRefs in c.graph.config.globalOptions and n[0].kind != nkEmpty:
    if n[0].kind in nkCallKinds:
      let call = p(n[0], c, s, normal)
      result = copyNode(n)
      result.add call
    else:
      let tmp = c.getTemp(s, n[0].typ, n.info, needsInit = true)
      var m = c.genCopyNoCheck(tmp, n[0], attachedAsgn)
      m.add p(n[0], c, s, normal)
      c.finishCopy(m, n[0], {}, isFromSink = false)
      result = newTree(nkStmtList, c.genWasMoved(tmp), m)
      var toDisarm = n[0]
      if toDisarm.kind == nkStmtListExpr: toDisarm = toDisarm.lastSon
      if toDisarm.kind == nkSym and toDisarm.sym.owner == c.owner:
        result.add c.genWasMoved(toDisarm)
      result.add newTree(nkRaiseStmt, tmp)
  else:
    result = copyNode(n)
    if n[0].kind != nkEmpty:
      result.add p(n[0], c, s, sinkArg)
    else:
      result.add copyNode(n[0])
  s.needsTry = true

template isCustomDestructor(c: Con, t: PType): bool =
  hasDestructor(c, t) and
          getAttachedOp(c.graph, t, attachedDestructor) != nil and
          sfOverridden in getAttachedOp(c.graph, t, attachedDestructor).flags

proc hasCustomDestructor(c: Con, t: PType): bool =
  result = isCustomDestructor(c, t)
  var obj = t
  while obj.baseClass != nil:
    obj = skipTypes(obj.baseClass, abstractPtrs)
    result = result or isCustomDestructor(c, obj)

const
  exprBranchKinds = {nkStmtListExpr, nkBlockExpr, nkIfExpr, nkCaseStmt,
                     nkTryStmt, nkPragmaBlock}

proc readsSym(n: PNode; s: PSym): bool =
  ## Whether `n` might read `s`.
  case n.kind
  of nkSym: result = n.sym == s
  of nkNone..pred(nkSym), succ(nkSym)..nkNilLit, nkTypeOfExpr: result = false
  of nkAsgn, nkFastAsgn, nkSinkAsgn:
    if n[0].kind == nkSym and n[0].sym == s:
      # `s = x` replaces `s` as a whole, it does not read it. Typical case:
      # `return result = x` in a branch (bugs #26821, #26836).
      result = readsSym(n[1], s)
    else:
      result = readsSym(n[0], s) or readsSym(n[1], s)
  else:
    result = false
    for child in n:
      if readsSym(child, s): return true

proc aliasesTarget(dest, ri: PNode): bool =
  ## Whether ``ri`` might read the location ``dest``. If so, the assignment
  ## ``dest = ri`` must not be distributed into the branches of ``ri``.
  var root = dest
  while true:
    case root.kind
    of nkDotExpr, nkBracketExpr, nkCheckedFieldExpr, nkHiddenDeref, nkDerefExpr,
       nkHiddenAddr, nkObjUpConv, nkObjDownConv:
      root = root[0]
    of nkHiddenStdConv, nkHiddenSubConv, nkConv:
      root = root[1]
    else: break
  result = root.kind != nkSym or readsSym(ri, root.sym)

proc distributeAsgn(asgnKind: TNodeKind; dest, ri: PNode; c: var Con; s: var Scope): PNode =
  ## Distributes an assignment ``dest = ri`` into the leaf expressions of
  ## ``ri`` when ``ri`` is an expression-based control flow construct. This
  ## avoids creating pointless intermediate temporaries (bug #25850). The
  ## descent is recursive so that nestings like ``block: ...; if c: a else: b``
  ## assign directly to ``dest`` instead of going through a temp per branch.
  if ri.kind in exprBranchKinds:
    template process(child, s): untyped =
      distributeAsgn(asgnKind, dest, child, c, s)
    handleNestedTempl(ri, process, willProduceStmt = true)
  else:
    result = newTree(asgnKind, dest, p(ri, c, s, consumed))

proc checkOwnedClosure(c: var Con; n: PNode): bool =
  ## `--experimental:ownedRefs`: an `owned` closure promises that its
  ## environment cannot be part of a cycle, which `canFormAcycle` relies on.
  ## Now that lambda lifting has run, the environment type is known.
  ## Returns true if `n` is such a conversion, which is a no-op at runtime.
  result = false
  if optOwnedRefs in c.graph.config.globalOptions or n.typ == nil or
      n.typ.skipTypes({tyGenericInst, tyAlias, tySink}).kind != tyOwned:
    return
  var x = n[1]
  while x.kind in {nkHiddenStdConv, nkHiddenSubConv, nkConv} and x.len == 2: x = x[1]
  if x.kind != nkClosure: return
  result = true
  if x[1].kind == nkNilLit or x[1].typ == nil: return
  let envT = x[1].typ.skipTypes(abstractInst+{tyOwned})
  if envT.kind != tyRef or not canFormAcycle(c.graph, envT.elementType, envCheck = true): return
  var culprit = ""
  let obj = envT.elementType.skipTypes(abstractInst)
  if obj.n != nil:
    for f in obj.n:
      if f.kind == nkSym and sfCursor notin f.sym.flags:
        let ft = f.sym.typ.skipTypes(abstractInst)
        if (ft.kind == tyRef and canFormAcycle(c.graph, ft.elementType)) or
            (ft.kind == tyProc and ft.callConv == ccClosure):
          culprit = f.sym.name.s
          break
  localError(c.graph.config, n.info, "cannot produce an 'owned' closure: its environment " &
    "can be part of a cycle" &
    (if culprit.len > 0: " via the captured '" & culprit & "'" else: ""))

proc isRefcPayload(c: Con; t: PType): bool =
  ## Strings and seqs that the C code generator copies. A `seq[T]` where `T`
  ## has hooks is excluded, it has hooks too.
  result = c.graph.config.selectedGC == gcRefc and
    t.skipTypes(abstractInst).kind in {tyString, tySequence} and
    not hasDestructor(c, t)

proc isConsumedRefcParam(n: PNode; c: var Con; s: var Scope): bool =
  ## The last read of a `sink` parameter moves it.
  result = n.kind == nkSym and isSinkParam(n.sym) and isRefcPayload(c, n.typ) and
    isLastReadImpl(n, c, s)

proc p(n: PNode; c: var Con; s: var Scope; mode: ProcessMode; tmpFlags = {sfSingleUsedTemp}; inReturn = false;
       inConstr = ConstrField()): PNode =
  # only a statement directly in a statement list has a previous statement:
  let prevStmt = c.prevStmt
  c.prevStmt = nil
  if n.kind in {nkHiddenSubConv, nkHiddenStdConv, nkConv} and n.len == 2 and
      checkOwnedClosure(c, n):
    return p(n[1], c, s, mode, tmpFlags, inReturn, inConstr)
  if n.kind in {nkBlockExpr, nkIfExpr, nkCaseStmt, nkTryStmt} and not isEmptyType(n.typ):
    # Like Nimony's xelim: a single destination for the whole construct that
    # every branch assigns to directly. A temporary per branch would be copied
    # into the construct's own destination afterwards (bug #26491).
    result = newNodeIT(nkStmtListExpr, n.info, n.typ)
    let tmp = c.getTemp(s, n.typ, n.info, needsInit = true)
    tmp.sym.flags = tmpFlags
    if hasDestructor(c, n.typ) and n.typ.kind notin {tyOpenArray, tyVarargs}:
      # bug #23247 we don't own the data, so it's harmful to destroy it
      s.final.add c.genDestroy(tmp)
      result.add moveOrCopy(tmp, n, c, s, {IsDecl})
    else:
      # every branch assigns to it or leaves the construct and there is no
      # destructor to run on it. With refc a type can have GC'ed memory
      # without having a destructor; a callee resets such a result before it
      # writes to it, so the temporary must not be garbage (bug #26566):
      if not containsManagedMemory(n.typ):
        tmp.sym.incl sfNoInit
      result.add distributeAsgn(nkFastAsgn, tmp, n, c, s)
    result.add p(tmp, c, s, mode)
  elif n.kind in {nkStmtList, nkStmtListExpr, nkBlockStmt, nkIfStmt,
                nkIfExpr, nkCaseStmt, nkWhen, nkWhileStmt, nkParForStmt, nkTryStmt, nkPragmaBlock}:
    template process(child, s): untyped = p(child, c, s, mode)
    handleNestedTempl(n, process, tmpFlags = tmpFlags)
  elif mode == sinkArg:
    if n.containsConstSeq:
      # const sequences are not mutable and so we need to pass a copy to the
      # sink parameter (bug #11524). Note that the string implementation is
      # different and can deal with 'const string sunk into var'.
      result = passCopyToSink(n, c, s, inConstr = inConstr)
    elif n.kind in {nkBracket, nkObjConstr, nkTupleConstr, nkClosure, nkNilLit} +
         nkCallKinds + nkLiterals:
      result = p(n, c, s, consumed)
    elif ((n.kind == nkSym and isSinkParam(n.sym)) or isAnalysableFieldAccess(n, c.owner)) and
        isLastRead(n, c, s) and not (n.kind == nkSym and isCursor(n)):
      # Sinked params can be consumed only once. We need to reset the memory
      # to disable the destructor which we have not elided
      result = destructiveMoveVar(n, c, s, inConstr)
    elif n.kind in {nkHiddenSubConv, nkHiddenStdConv, nkConv}:
      result = copyTree(n)
      if n.typ.skipTypes(abstractInst-{tyOwned}).kind != tyOwned and
          n[1].typ.skipTypes(abstractInst-{tyOwned}).kind == tyOwned:
        # allow conversions from owned to unowned via this little hack:
        let nTyp = n[1].typ
        n[1].typ = n.typ
        result[1] = p(n[1], c, s, sinkArg)
        result[1].typ = nTyp
      else:
        result[1] = p(n[1], c, s, sinkArg)
    elif n.kind in {nkObjDownConv, nkObjUpConv}:
      result = copyTree(n)
      result[0] = p(n[0], c, s, sinkArg)
    elif n.kind == nkCast and n.typ.skipTypes(abstractInst).kind in {tyString, tySequence}:
      result = copyTree(n)
      result[1] = p(n[1], c, s, sinkArg)
    elif n.typ == nil:
      # 'raise X' can be part of a 'case' expression. Deal with it here:
      result = p(n, c, s, normal)
    else:
      # copy objects that are not temporary but passed to a 'sink' parameter
      result = passCopyToSink(n, c, s, inConstr = inConstr)
  else:
    case n.kind
    of nkBracket, nkTupleConstr, nkClosure, nkCurly:
      # Let C(x) be the construction, 'x' the vector of arguments.
      # C(x) either owns 'x' or it doesn't.
      # If C(x) owns its data, we must consume C(x).
      # If it doesn't own the data, it's harmful to destroy it (double frees etc).
      # We have the freedom to choose whether it owns it or not so we are smart about it
      # and we say, "if passed to a sink we demand C(x) to own its data"
      # otherwise we say "C(x) is just some temporary storage, it doesn't own anything,
      # don't destroy it"
      # but if C(x) is a ref it MUST own its data since we must destroy it
      # so then we have no choice but to use 'sinkArg'.
      let m = if mode == normal: normal
              else: sinkArg

      result = copyTree(n)
      for i in ord(n.kind == nkClosure)..<n.len:
        if n[i].kind == nkExprColonExpr:
          result[i][1] = p(n[i][1], c, s, m)
        elif n[i].kind == nkRange:
          result[i][0] = p(n[i][0], c, s, m)
          result[i][1] = p(n[i][1], c, s, m)
        else:
          result[i] = p(n[i], c, s, m)
    of nkObjConstr:
      # see also the remark about `nkTupleConstr`.
      let t = n.typ.skipTypes(abstractInst)
      let isRefConstr = t.kind == tyRef
      let m = if isRefConstr: sinkArg
              elif mode == normal: normal
              else: sinkArg

      result = copyTree(n)
      var afterConstr: seq[PNode] = @[]
      let constrField =
        if isRefConstr and mode != normal: ConstrField(kind: refField, after: addr afterConstr)
        else: ConstrField(kind: valueField)
      for i in 1..<n.len:
        if n[i].kind == nkExprColonExpr:
          let field = lookupFieldAgain(t, n[i][0].sym)
          if field != nil and (sfCursor in field.flags or field.typ.kind in {tyOpenArray, tyVarargs}):
            # don't sink fields with openarray types
            result[i][1] = p(n[i][1], c, s, normal)
          else:
            result[i][1] = p(n[i][1], c, s, m, inConstr = constrField)
        else:
          result[i] = p(n[i], c, s, m)
      if afterConstr.len > 0:
        # `(let r = (ref T)(f: x); wasMoved(x); r)`: only a pointer is
        # copied, not the moved value (bug #26867)
        let constr = result
        result = newNodeIT(nkStmtListExpr, n.info, n.typ)
        let r = newSym(skLet, getIdent(c.graph.cache, "constrTmp"), c.idgen, c.owner, n.info)
        r.typ = n.typ
        result.add newTree(nkLetSection,
          newTree(nkIdentDefs, newSymNode(r), newNodeI(nkEmpty, n.info), constr))
        for it in afterConstr: result.add it
        result.add newSymNode(r)
      if mode == normal and (isRefConstr or hasCustomDestructor(c, t)):
        result = ensureDestruction(result, n, c, s)
    of nkCallKinds:
      let inPlace = c.inPlaceCall == n
      c.inPlaceCall = nil
      let inSpawn = c.inSpawn
      if n[0].kind == nkSym and n[0].sym.magic == mSpawn:
        c.inSpawn.inc
      elif c.inSpawn > 0:
        c.inSpawn.dec

      # bug #23907; skips tyGenericInst for generic callbacks
      let parameters = if n[0].typ != nil: n[0].typ.skipTypes(abstractInst) else: n[0].typ
      let L = if parameters != nil: parameters.signatureLen else: 0

      when false:
        var isDangerous = false
        if n[0].kind == nkSym and n[0].sym.magic in {mOr, mAnd}:
          inc c.inDangerousBranch
          isDangerous = true

      result = shallowCopy(n)

      if n[0].kind == nkSym and n[0].sym.magic == mEnsureMove:
        inc c.inEnsureMove
        result[1] = p(n[1], c, s, sinkArg)
        dec c.inEnsureMove
      else:
        # dynamic bindSym: (ident, rule, ..., info node, callback index);
        # the info node is the call's AST, not code (see `transf`):
        let args = if n[0].kind == nkSym and n[0].sym.magic == mNBindSym and n.len > 2: n.len-2
                   else: n.len
        for i in 1..<n.len:
          if i >= args or (i < L and isCompileTimeOnly(parameters[i])):
            result[i] = n[i]
          elif i < L and isSinkTypeForParam(parameters[i]) and isRefcPayload(c, parameters[i]) and
              getMagic(n) != mAppendSeqElem: # `add` copies the element itself
            if isConsumedRefcParam(n[i], c, s):
              result[i] = n[i]
            else:
              # `f(x)` --> `tmp = x; f(tmp)`: the callee owns the value. The
              # assignment does not copy if `x` is a call like `move(y)`.
              let tmp = c.getTemp(s, n[i].typ.skipTypes({tySink}), n[i].info, needsInit = true)
              result[i] = newTreeIT(nkStmtListExpr, n[i].info, tmp.typ,
                newTreeI(nkAsgn, n[i].info, tmp, p(n[i], c, s, normal)), tmp)
          elif i < L and (isSinkTypeForParam(parameters[i]) or inSpawn > 0):
            result[i] = p(ownedToUnowned(c, n[i], parameters[i]), c, s, sinkArg)
          else:
            result[i] = p(n[i], c, s, normal)

      when false:
        if isDangerous:
          dec c.inDangerousBranch

      if n[0].kind == nkSym and n[0].sym.magic in {mNew, mNewFinalize}:
        result[0] = copyTree(n[0])
        if c.graph.config.selectedGC in {gcHooks, gcArc, gcAtomicArc, gcOrc, gcYrc}:
          let destroyOld = c.genDestroy(result[1])
          result = newTree(nkStmtList, destroyOld, result)
      else:
        result[0] = p(n[0], c, s, normal)
      if canRaise(n[0]): s.needsTry = true
      # A raising call needs owned storage even when its value is consumed: the
      # callee can partially initialize the result before control unwinds.
      if inPlace:
        discard "the destination owns the result"
      elif mode == normal or (canRaise(n[0]) and inSpawn == 0):
        if result.typ != nil and result.typ.kind notin {tyOpenArray, tyVarargs}:
          # Returns of openarray types shouldn't be destroyed
          # bug #19435; # bug #23247
          result = ensureDestruction(result, n, c, s, consume = mode != normal)
    of nkDiscardStmt: # Small optimization
      result = shallowCopy(n)
      if n[0].kind != nkEmpty:
        result[0] = p(n[0], c, s, normal)
      else:
        result[0] = copyNode(n[0])
    of nkVarSection, nkLetSection:
      # transform; var x = y to  var x; x op y  where op is a move or copy
      result = newNodeI(nkStmtList, n.info)

      let isInProc = c.owner.kind in {skProc, skFunc, skMethod, skIterator, skConverter}

      for it in n:
        var ri = it[^1]
        if it.kind == nkVarTuple and hasDestructor(c, ri.typ):
          for i in 0..<it.len-2:
            if it[i].kind == nkSym: s.locals.add it[i].sym
          let x = lowerTupleUnpacking(c.graph, it, c.idgen, c.owner)
          result.add p(x, c, s, consumed)
        elif isReloadableGlobalWithInit(c, s, it):
          # keep 'var x = y' one statement: the code generator runs the
          # initializer of such a section only when a reload introduced 'x',
          # and a separate 'x op y' would be top level code, which a reload
          # does not run.
          let v = it[0]
          s.locals.add v.sym
          c.graph.globalDestructors.add c.genDestroy(v)
          let section = copyNode(n)
          let itCopy = copyNode(it)
          itCopy.add v
          itCopy.add it[1]
          itCopy.add p(ri, c, s, sinkArg)
          section.add itCopy
          result.add section
        elif it.kind == nkIdentDefs and hasDestructor(c, skipPragmaExpr(it[0]).typ):
          for j in 0..<it.len-2:
            let v = skipPragmaExpr(it[j])
            if v.kind == nkSym:
              if sfCompileTime in v.sym.flags: continue
              s.locals.add v.sym
              pVarTopLevel(v, c, s, result)
            if ri.kind != nkEmpty:
              let isGlobalPragma = v.kind == nkSym and
                      {sfPure, sfGlobal} <= v.sym.flags and
                      isInProc

              if isGlobalPragma:
                c.graph.procGlobals.add newTree(nkFastAsgn, v, ri)
              else:
                let value = moveOrCopy(v, ri, c, s, if v.kind == nkSym: {IsDecl} else: {})
                result.add value
            elif ri.kind == nkEmpty and c.inLoop > 0:
              let skipInit = v.kind == nkDotExpr and # Closure var
                             sfNoInit in v[1].sym.flags or
                             # `{.global.}` in a proc: initialized only once
                             v.kind == nkSym and {sfPure, sfGlobal} <= v.sym.flags
              if not skipInit:
                result.add moveOrCopy(v, genDefaultCall(v.typ, c, v.info), c, s, if v.kind == nkSym: {IsDecl} else: {})
        elif it.kind == nkIdentDefs and it.len == 3 and it[0].kind == nkSym and
            sfGlobal notin it[0].sym.flags and ri.kind in exprBranchKinds and
            not isEmptyType(ri.typ):
          # 'var x = if cond: a else: b': the branches produce the value in 'x'
          # directly. Note: 'x' cannot become '.noinit' here as with IC
          # its symbol can be sealed.
          let v = it[0]
          let section = copyNode(n)
          section.add newTree(nkIdentDefs, v, it[1], newNodeI(nkEmpty, it.info))
          result.add section
          # not 'nkFastAsgn': with refc that is a shallow seq/string copy
          # and 'x' would alias the branch's location (bug #26512):
          result.add distributeAsgn(nkAsgn, v, ri, c, s)
        else: # keep the var but transform 'ri':
          var v = copyNode(n)
          var itCopy = copyNode(it)
          for j in 0..<it.len-1:
            itCopy.add it[j]
          var flags = {sfSingleUsedTemp}
          if it.kind == nkIdentDefs and it.len == 3 and it[0].kind == nkSym and
                                        sfGlobal in it[0].sym.flags:
            flags.incl sfGlobal
          itCopy.add p(it[^1], c, s, normal, tmpFlags = flags)
          v.add itCopy
          result.add v
    of nkAsgn, nkFastAsgn, nkSinkAsgn:
      if prevStmt != nil: markFreshDeref(prevStmt, n)
      if hasDestructor(c, n[0].typ) and n[1].kind notin {nkProcDef, nkDo, nkLambda}:
        if n[0].kind in {nkDotExpr, nkCheckedFieldExpr}:
          cycleCheck(n, c)
        assert n[1].kind notin {nkAsgn, nkFastAsgn, nkSinkAsgn}
        var flags = if n.kind == nkSinkAsgn: {IsExplicitSink} else: {}
        if inReturn:
          flags.incl(IsReturn)
        if n[1].kind in exprBranchKinds and aliasesTarget(n[0], n[1]):
          # the branches cannot write to the target directly as they read it:
          let tmp = c.getTemp(s, n[1].typ, n.info, needsInit = true)
          tmp.sym.flags = {sfSingleUsedTemp}
          s.final.add c.genDestroy(tmp)
          result = newTree(nkStmtList, moveOrCopy(tmp, n[1], c, s, {IsDecl}),
                           moveOrCopy(p(n[0], c, s, mode), tmp, c, s, flags))
        else:
          result = moveOrCopy(p(n[0], c, s, mode), n[1], c, s, flags)
      elif isDiscriminantField(n[0]):
        result = c.genDiscriminantAsgn(s, n)
      elif n[1].kind in exprBranchKinds and not aliasesTarget(n[0], n[1]):
        # Distribute the assignment into each branch to avoid
        # creating pointless temporaries for expression-based control flow.
        let dest = p(n[0], c, s, mode)
        result = distributeAsgn(n.kind, dest, n[1], c, s)
      elif isConsumedRefcParam(n[1], c, s):
        result = newTreeI(nkFastAsgn, n.info, p(n[0], c, s, mode), n[1])
      else:
        result = copyNode(n)
        result.add p(n[0], c, s, mode)
        result.add p(n[1], c, s, consumed)
    of nkRaiseStmt:
      result = pRaiseStmt(n, c, s)
    of nkWhileStmt:
      internalError(c.graph.config, n.info, "nkWhileStmt should have been handled earlier")
      result = n
    of nkNone..nkNilLit, nkTypeSection, nkProcDef, nkConverterDef,
       nkMethodDef, nkIteratorDef, nkMacroDef, nkTemplateDef, nkLambda, nkDo,
       nkFuncDef, nkConstSection, nkConstDef, nkIncludeStmt, nkImportStmt,
       nkExportStmt, nkPragma, nkCommentStmt, nkBreakState,
       nkTypeOfExpr, nkMixinStmt, nkBindStmt:
      result = n

    of nkStringToCString, nkCStringToString, nkChckRangeF, nkChckRange64, nkChckRange:
      result = shallowCopy(n)
      for i in 0 ..< n.len:
        result[i] = p(n[i], c, s, normal)
      if n.typ != nil and hasDestructor(c, n.typ):
        if mode == normal:
          result = ensureDestruction(result, n, c, s)

    of nkHiddenSubConv, nkHiddenStdConv, nkConv:
      # we have an "ownership invariance" for all constructors C(x).
      # See the comment for nkBracket construction. If the caller wants
      # to own 'C(x)', it really wants to own 'x' too. If it doesn't,
      # we need to destroy 'x' but the function call handling ensures that
      # already.
      result = copyTree(n)
      if n.typ.skipTypes(abstractInst-{tyOwned}).kind != tyOwned and
          n[1].typ.skipTypes(abstractInst-{tyOwned}).kind == tyOwned:
        # allow conversions from owned to unowned via this little hack:
        let nTyp = n[1].typ
        n[1].typ = n.typ
        result[1] = p(n[1], c, s, mode)
        result[1].typ = nTyp
      else:
        result[1] = p(n[1], c, s, mode)

    of nkObjDownConv, nkObjUpConv:
      result = copyTree(n)
      result[0] = p(n[0], c, s, mode)

    of nkDotExpr:
      result = shallowCopy(n)
      result[0] = p(n[0], c, s, normal)
      for i in 1 ..< n.len:
        result[i] = n[i]
      if mode == sinkArg and hasDestructor(c, n.typ):
        if isAnalysableFieldAccess(n, c.owner) and isLastRead(n, c, s):
          s.wasMoved.add c.genWasMoved(n)
        else:
          result = passCopyToSink(result, c, s)

    of nkBracketExpr, nkAddr, nkHiddenAddr, nkDerefExpr, nkHiddenDeref:
      result = shallowCopy(n)
      for i in 0 ..< n.len:
        result[i] = p(n[i], c, s, normal)
      if mode == sinkArg and hasDestructor(c, n.typ):
        if isAnalysableFieldAccess(n, c.owner) and isLastRead(n, c, s):
          # consider 'a[(g; destroy(g); 3)]', we want to say 'wasMoved(a[3])'
          # without the junk, hence 'c.genWasMoved(n)'
          # and not 'c.genWasMoved(result)':
          s.wasMoved.add c.genWasMoved(n)
        else:
          result = passCopyToSink(result, c, s)

    of nkDefer, nkRange:
      result = shallowCopy(n)
      for i in 0 ..< n.len:
        result[i] = p(n[i], c, s, normal)

    of nkBreakStmt:
      s.needsTry = true
      result = n
    of nkReturnStmt:
      result = shallowCopy(n)
      for i in 0..<n.len:
        result[i] = p(n[i], c, s, mode, inReturn=true)
      s.needsTry = true
    of nkCast:
      result = shallowCopy(n)
      result[0] = n[0]
      result[1] = p(n[1], c, s, mode)
    of nkCheckedFieldExpr:
      result = shallowCopy(n)
      result[0] = p(n[0], c, s, mode)
      for i in 1..<n.len:
        result[i] = n[i]
    of nkGotoState, nkState, nkAsmStmt:
      result = n
    of nkClosedSymChoice, nkOpenSymChoice, nkOpenSym:
      # only in code that runs in the VM: `bindSym` arguments
      result = n
    of nkReplayAction:
      # A `.rod`/NIF replay record. It only ever appears in a NIF-loaded
      # module's TOP-LEVEL statements (the loader prepends the `(replay ...)`
      # entries there); cgen discards it, so pass it through untouched.
      result = n
    of nkYieldStmt:
      # `tryConstExpr` can hand an iterator's expression containing a
      # `yield` to the VM; leave it to vmgen to reject it (recoverably).
      if not c.graph.vmInjecting:
        internalError(c.graph.config, n.info, "cannot inject destructors to node kind: " & $n.kind)
      result = n
    else:
      result = nil
      internalError(c.graph.config, n.info, "cannot inject destructors to node kind: " & $n.kind)

proc sameLocation*(a, b: PNode): bool =
  proc sameConstant(a, b: PNode): bool =
    a.kind in nkLiterals and b.kind in nkLiterals and a.intVal == b.intVal

  const nkEndPoint = {nkSym, nkDotExpr, nkCheckedFieldExpr, nkBracketExpr}
  if a.kind in nkEndPoint and b.kind in nkEndPoint:
    if a.kind == b.kind:
      case a.kind
      of nkSym: a.sym == b.sym
      of nkDotExpr, nkCheckedFieldExpr: sameLocation(a[0], b[0]) and sameLocation(a[1], b[1])
      of nkBracketExpr: sameLocation(a[0], b[0]) and sameConstant(a[1], b[1])
      else: false
    else: false
  else:
    case a.kind
    of nkSym, nkDotExpr, nkCheckedFieldExpr, nkBracketExpr:
      # Reached an endpoint, flip to recurse the other side.
      sameLocation(b, a)
    of nkAddr, nkHiddenAddr, nkDerefExpr, nkHiddenDeref:
      # We don't need to check addr/deref levels or differentiate between the two,
      # since pointers don't have hooks :) (e.g: var p: ptr pointer; p[] = addr p)
      sameLocation(a[0], b)
    of nkObjDownConv, nkObjUpConv: sameLocation(a[0], b)
    of nkHiddenStdConv, nkHiddenSubConv: sameLocation(a[1], b)
    else: false

proc genFieldAccessSideEffects(c: var Con; s: var Scope; dest, ri: PNode; flags: set[MoveOrCopyFlag] = {}): PNode =
  result = newNodeI(nkStmtList, ri.info)
  let newAccess = stabilizeBracketIndex(ri, c, result)
  let snk = c.genSink(s, dest, newAccess, flags)
  result.add snk
  result.add c.genWasMoved(newAccess)

proc ownsData(c: var Con; s: var Scope; orig: PNode; flags: set[MoveOrCopyFlag]): PNode =
  var n = orig
  while true:
    case n.kind
    of nkDotExpr, nkCheckedFieldExpr, nkBracketExpr:
      n = n[0]
    else:
      break
  if n.kind in nkCallKinds and n.typ != nil and hasDestructor(c, n.typ):
    result = newNodeIT(nkStmtListExpr, orig.info, orig.typ)
    let tmp = c.getTemp(s, n.typ, n.info, needsInit = true)
    tmp.sym.flagsImpl.incl sfSingleUsedTemp
    result.add newTree(nkFastAsgn, tmp, copyTree(n))
    s.final.add c.genDestroy(tmp)
    n[] = tmp[]
    result.add copyTree(orig)
  else:
    result = nil

proc isMovableLocation(n: PNode; owner: PSym; viaRef, isGlobal: var bool): bool =
  ## `n` is a field path into a local or global variable, or into the object
  ## that such a non-cursor `ref` variable points to. Destroying another
  ## location cannot free it. That is not true for other derefs: in
  ## `head = move(head.next[])` the destination owns the source.
  ## For a global this assumes that no destructor resets the variable.
  case n.kind
  of nkSym:
    let s = n.sym
    if {sfThread, sfCursor} * s.flags != {}:
      result = false
    elif sfGlobal in s.flags:
      isGlobal = true
      result = s.kind in {skVar, skLet}
    else:
      result = s.owner == owner and
        (s.kind in {skVar, skLet, skTemp, skResult} or isSinkParam(s))
  of nkDotExpr, nkCheckedFieldExpr:
    result = isMovableLocation(n[0], owner, viaRef, isGlobal)
  of nkDerefExpr, nkHiddenDeref:
    viaRef = true
    result = n[0].kind == nkSym and n[0].typ.skipTypes(abstractInst).kind == tyRef and
      isMovableLocation(n[0], owner, viaRef, isGlobal)
  else:
    result = false

proc isPlainPath(n: PNode; viaDeref: var bool): bool =
  var n = n
  while n.kind in {nkDotExpr, nkCheckedFieldExpr, nkDerefExpr, nkHiddenDeref}:
    if n.kind in {nkDerefExpr, nkHiddenDeref}: viaDeref = true
    n = n[0]
  result = n.kind == nkSym

proc genMoveOutOf(c: var Con; s: var Scope; dest, src: PNode; flags: set[MoveOrCopyFlag]): PNode =
  ## `dest = move(src)` as `=sink(dest, src); wasMoved(src)`. The default
  ## lowering moves `src` into a temporary first, a stack copy of the whole
  ## value. Returns nil when the rewrite is not known to be safe.
  var viaRef = false
  var isGlobal = false
  if not isMovableLocation(src, c.owner, viaRef, isGlobal) or not canBeMoved(c, dest.typ) or
      aliases(dest, src) != no or aliases(src, dest) != no:
    return nil
  var needsGuard = viaRef
  if viaRef or isGlobal:
    var destViaDeref = false
    if not isPlainPath(dest, destViaDeref): return nil
    # a `var` parameter or a pointer can refer to the global `src`
    if isGlobal and destViaDeref: needsGuard = true
  result = newTree(nkStmtList, c.genSink(s, dest, src, flags), c.genWasMoved(src))
  if needsGuard:
    # `dest` can be `src` itself, as in `x[] = move(y[])` with `x == y`
    let ptrT = makePtrType(c, src.typ)
    let boolT = getSysType(c.graph, dest.info, tyBool)
    let same = newTreeIT(nkCall, dest.info, boolT,
      newSymNode(getSysMagic(c.graph, dest.info, "==", mEqRef)),
      newTreeIT(nkAddr, dest.info, ptrT, dest), newTreeIT(nkAddr, src.info, ptrT, src))
    let notSame = newTreeIT(nkCall, dest.info, boolT,
      newSymNode(createMagic(c.graph, c.idgen, "not", mNot)), same)
    result = newTree(nkIfStmt, newTree(nkElifBranch, notSame, result))

proc isOwningRefVar(n: PNode): bool =
  ## `n` is a variable that holds a counted reference of its own: the object
  ## it points to stays alive while the destination is destroyed (bug #26850).
  ## A parameter or a cursor borrows it, as does any other path.
  result = n.kind == nkSym and n.typ.skipTypes(abstractInst).kind == tyRef and
    sfCursor notin n.sym.flags and
    (n.sym.kind in {skVar, skLet, skTemp, skResult} or isSinkParam(n.sym))

proc isFreshLocation(dest: PNode): bool =
  ## `x[]` or `x.field` for a `x` that points to a fresh object, see
  ## `markFreshDeref`.
  var n = dest
  while n.kind == nkDotExpr: n = n[0]
  result = n.kind in {nkHiddenDeref, nkDerefExpr} and nfFreshDeref in n.flags

proc hasPlainSink(c: var Con; typ: PType): bool =
  ## `=sink` is the same as `=destroy` plus a bitwise copy.
  let t = typ.skipTypes({tyGenericInst, tyAlias, tySink})
  let op = findOp(c, t, attachedSink)
  # the dynamic type of an inheritable object can differ from `t`
  result = op != nil and sfOverridden notin op.flags and canBeMoved(c, typ) and
    (t.kind != tyObject or isObjLackingTypeField(t))

proc callInPlace(c: var Con; s: var Scope; dest, call: PNode): PNode =
  ## `x[] = f()` for a fresh `x[]`: `=sink(x[], f())` would materialize the
  ## (potentially huge) result in a temporary first (bug #26565). `f` cannot
  ## observe `x[]`, so it can write to it directly. If `f` raises, `x[]` holds
  ## a partial result that is destroyed with `x`; it must not keep the old
  ## value that was already destroyed. Returns nil if this is not possible.
  if isFreshLocation(dest) and hasPlainSink(c, dest.typ):
    c.inPlaceCall = call
    let value = p(call, c, s, consumed)
    result = newTree(nkStmtList, c.genDestroy(dest), c.genWasMoved(dest),
                     newTree(nkFastAsgn, dest, value))
  else:
    result = nil

proc moveOrCopy(dest, ri: PNode; c: var Con; s: var Scope, flags: set[MoveOrCopyFlag] = {}): PNode =
  var ri = ri
  var isEnsureMove = 0
  if ri.kind in nkCallKinds and ri[0].kind == nkSym and ri[0].sym.magic == mEnsureMove:
    ri = ri[1]
    isEnsureMove = 1
  if sameLocation(dest, ri):
    # rule (self-assignment-removal):
    result = newNodeI(nkEmpty, dest.info)
  elif isCursor(dest) or dest.typ.kind in {tyOpenArray, tyVarargs}:
    # hoisted openArray parameters might end up here
    # openArray types don't have a lifted assignment operation (it's empty)
    # bug #22132
    case ri.kind:
    of nkStmtListExpr, nkBlockExpr, nkIfExpr, nkCaseStmt, nkTryStmt:
      template process(child, s): untyped = moveOrCopy(dest, child, c, s, flags)
      # We know the result will be a stmt so we use that fact to optimize
      handleNestedTempl(ri, process, willProduceStmt = true)
    else:
      result = newTree(nkFastAsgn, dest, p(ri, c, s, normal))
  else:
    let ri2 = if ri.kind == nkWhen: ri[1][0] else: ri
    case ri2.kind
    of nkCallKinds:
      if ri2.len == 2 and ri2[0].kind == nkSym and ri2[0].sym.magic == mMove and
          IsDecl notin flags and isEnsureMove == 0:
        let src = if ri2[1].kind in {nkHiddenAddr, nkAddr}: ri2[1][0] else: ri2[1]
        result = genMoveOutOf(c, s, dest, src, flags)
        if result != nil: return
      if ri2 == ri and isEnsureMove == 0:
        result = callInPlace(c, s, dest, ri)
        if result != nil: return
      result = c.genSink(s, dest, p(ri, c, s, consumed), flags)
    of nkBracketExpr:
      if isFullyUnpackedTuple(ri[0]):
        # unpacking of tuple: take over the elements
        result = c.genSink(s, dest, p(ri, c, s, consumed), flags)
      elif isAnalysableFieldAccess(ri, c.owner) and isLastRead(ri, c, s):
        if aliases(dest, ri) == no:
          # Rule 3: `=sink`(x, z); wasMoved(z)
          if isAtom(ri[1]):
            var snk = c.genSink(s, dest, ri, flags)
            result = newTree(nkStmtList, snk, c.genWasMoved(ri))
          else:
            result = genFieldAccessSideEffects(c, s, dest, ri, flags)
        else:
          result = c.genSink(s, dest, destructiveMoveVar(ri, c, s), flags)
      else:
        inc c.inEnsureMove, isEnsureMove
        result = c.genCopy(dest, ri, flags)
        dec c.inEnsureMove, isEnsureMove
        result.add p(ri, c, s, consumed)
        c.finishCopy(result, dest, flags, isFromSink = false)
    of nkBracket:
      # array constructor
      if ri.len > 0 and isDangerousSeq(ri.typ):
        inc c.inEnsureMove, isEnsureMove
        result = c.genCopy(dest, ri, flags)
        dec c.inEnsureMove, isEnsureMove
        result.add p(ri, c, s, consumed)
        c.finishCopy(result, dest, flags, isFromSink = false)
      else:
        result = c.genSink(s, dest, p(ri, c, s, consumed), flags)
    of nkObjConstr, nkTupleConstr, nkClosure, nkCharLit..nkNilLit:
      result = c.genSink(s, dest, p(ri, c, s, consumed), flags)
    of nkSym:
      if isSinkParam(ri.sym) and isLastRead(ri, c, s):
        # Rule 3: `=sink`(x, z); wasMoved(z)
        let snk = c.genSink(s, dest, ri, flags)
        result = newTree(nkStmtList, snk, c.genWasMoved(ri))
      elif ri.sym.kind != skParam and
          isAnalysableFieldAccess(ri, c.owner) and
          isLastRead(ri, c, s) and canBeMoved(c, dest.typ):
        # Rule 3: `=sink`(x, z); wasMoved(z)
        let snk = c.genSink(s, dest, ri, flags)
        result = newTree(nkStmtList, snk, c.genWasMoved(ri))
      else:
        inc c.inEnsureMove, isEnsureMove
        result = c.genCopy(dest, ri, flags)
        dec c.inEnsureMove, isEnsureMove
        result.add p(ri, c, s, consumed)
        c.finishCopy(result, dest, flags, isFromSink = false)
    of nkHiddenSubConv, nkHiddenStdConv, nkConv, nkObjDownConv, nkObjUpConv, nkCast:
      if IsExplicitSink in flags:
        result = c.genSink(s, dest, p(ri, c, s, consumed), flags)
      else:
        result = c.genSink(s, dest, p(ri, c, s, sinkArg), flags)
    of nkStmtListExpr, nkBlockExpr, nkIfExpr, nkCaseStmt, nkTryStmt, nkPragmaBlock:
      template process(child, s): untyped = moveOrCopy(dest, child, c, s, flags)
      # We know the result will be a stmt so we use that fact to optimize
      handleNestedTempl(ri, process, willProduceStmt = true)
    of nkRaiseStmt:
      result = pRaiseStmt(ri, c, s)
    else:
      let isOwnsData = ownsData(c, s, ri2, flags)

      if isOwnsData != nil:
        result = moveOrCopy(dest, isOwnsData, c, s, flags)
      elif isAnalysableFieldAccess(ri, c.owner) and isLastRead(ri, c, s) and
          canBeMoved(c, dest.typ):
        # Rule 3: `=sink`(x, z); wasMoved(z)
        let snk = c.genSink(s, dest, ri, flags)
        result = newTree(nkStmtList, snk, c.genWasMoved(ri))
      elif ri2.kind == nkDerefExpr and IsDecl notin flags and c.inEnsureMove == 0 and isEnsureMove == 0 and
          not isOwningRefVar(ri2[0]):
        # `x = x.next[]`: the source can be kept alive only by `dest`, so
        # `=copy(dest, src)` could free it while it copies it field by
        # field. Copy into a temporary first: `=sink(dest, =dup(src))`
        # (bug #26773).
        result = c.genSink(s, dest, passCopyToSink(ri, c, s, hint = false), flags)
      else:
        inc c.inEnsureMove, isEnsureMove
        result = c.genCopy(dest, ri, flags)
        dec c.inEnsureMove, isEnsureMove
        result.add p(ri, c, s, consumed)
        c.finishCopy(result, dest, flags, isFromSink = false)

when false:
  proc computeUninit(c: var Con) =
    if not c.uninitComputed:
      c.uninitComputed = true
      c.uninit = initIntSet()
      var init = initIntSet()
      discard initialized(c.g, pc = 0, init, c.uninit, int.high)

  proc injectDefaultCalls(n: PNode, c: var Con) =
    case n.kind
    of nkVarSection, nkLetSection:
      for it in n:
        if it.kind == nkIdentDefs and it[^1].kind == nkEmpty:
          computeUninit(c)
          for j in 0..<it.len-2:
            let v = skipPragmaExpr(it[j])
            doAssert v.kind == nkSym
            if c.uninit.contains(v.sym.id):
              it[^1] = genDefaultCall(v.sym.typ, c, v.info)
              break
    of nkNone..nkNilLit, nkTypeSection, nkProcDef, nkConverterDef, nkMethodDef,
        nkIteratorDef, nkMacroDef, nkTemplateDef, nkLambda, nkDo, nkFuncDef:
      discard
    else:
      for i in 0..<n.safeLen:
        injectDefaultCalls(n[i], c)

proc replaceSinkParam(n: PNode, mapping: Table[int, PSym]): PNode =
  case n.kind
  of nkSym:
    if n.sym.id in mapping:
      result = newSymNode(mapping[n.sym.id])
    else:
      result = n
  of nkVarSection, nkLetSection:
    result = copyNode(n)
    newSons(result, n.len)
    for i in 0..<n.len:
      result[i] = copyNode(n[i])
      for j in 0..<n[i].len-1:
        result[i].add n[i][j]
      result[i].add replaceSinkParam(n[i][^1], mapping)
  of {nkNone..nkNilLit}-{nkSym}, nkTypeSection, nkProcDef, nkConverterDef,
      nkMethodDef, nkIteratorDef, nkMacroDef, nkTemplateDef, nkLambda, nkDo,
      nkFuncDef, nkConstSection, nkConstDef, nkIncludeStmt, nkImportStmt,
      nkExportStmt, nkPragma, nkCommentStmt, nkBreakState,
      nkTypeOfExpr, nkMixinStmt, nkBindStmt:
    result = n
  else:
    result = copyNode(n)
    for i in 0..<n.len:
      result.add replaceSinkParam(n[i], mapping)

proc addSinkCopy(c: var Con; s: var Scope; sinkParams: seq[PSym]; n: PNode): PNode =
  result = newNodeI(nkStmtList, n.info)
  var mapping = initTable[int, PSym]()

  var mutated = newSeq[PNode]()
  getPotentialWrites(n, false, mutated)
  var mutatedSet = initIntSet()
  for m in mutated:
    mutatedSet.incl m.sym.id
  for param in sinkParams:
    if param.id in mutatedSet:
      let newSym = newSym(skTemp, getIdent(c.graph.cache, "sinkCopy"), c.idgen, param.owner, n.info)
      newSym.flagsImpl.incl sfFromGeneric
      newSym.typ = param.typ.elementType
      mapping[param.id] = newSym
      let v = newNodeI(nkVarSection, n.info)
      v.addVar(newSymNode(newSym), newSymNode(param))
      result.add v
  if mapping.len > 0:
    result.add replaceSinkParam(n, mapping)
  else:
    result = n

proc injectDestructorCalls*(g: ModuleGraph; idgen: IdGenerator; owner: PSym; n: PNode): PNode =
  when toDebug.len > 0:
    shouldDebug = toDebug == owner.name.s or toDebug == "always"
  if sfGeneratedOp in owner.flags or (owner.kind == skIterator and isInlineIterator(owner.typ)):
    return n
  var c = Con(owner: owner, graph: g, idgen: idgen, body: n, otherUsage: unknownLineInfo)

  if optCursorInference in g.config.options and
      not (g.vmInjecting and optSeqDestructors notin g.config.globalOptions):
    # (the VM manages strings, seqs and NimNodes itself without the hooks
    # that cursor inference relies on, see `hasDestructor`)
    computeCursors(owner, n, g)

  var scope = Scope(body: n)
  let body = p(n, c, scope, normal)

  var sinkParams = newSeq[PSym]()

  if owner.kind in {skProc, skFunc, skMethod, skIterator, skConverter}:
    let params = owner.typ.n
    for i in 1..<params.len:
      let t = params[i].sym.typ
      if isSinkTypeForParam(t):
        let baseType = t.skipTypes({tySink})
        if baseType.kind in {tyString, tySequence, tyArray, tyTuple, tyObject} and
            not isRefcPayload(c, baseType):
          sinkParams.add params[i].sym
        if hasDestructor(c, baseType):
          scope.final.add c.genDestroy(params[i])
  #if optNimV2 in c.graph.config.globalOptions:
  #  injectDefaultCalls(n, c)
  result = optimize processScope(c, scope, body)
  if sinkParams.len > 0:
    result = addSinkCopy(c, scope, sinkParams, result)

  dbg:
    echo ">---------transformed-to--------->"
    echo renderTree(result, {renderIds})

  if g.config.arcToExpand.hasKey(owner.name.s):
    echo "--expandArc: ", owner.name.s
    echo renderTree(result, {renderIr, renderNoComments})
    echo "-- end of expandArc ------------------------"
