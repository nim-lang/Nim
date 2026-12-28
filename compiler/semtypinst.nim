#
#
#           The Nim Compiler
#        (c) Copyright 2015 Andreas Rumpf
#
#    See the file "copying.txt", included in this
#    distribution, for details about the copyright.
#

# This module does the instantiation of generic types.

import std / tables

import ast, astalgo, msgs, types, magicsys, semdata, renderer, options,
  lineinfos, modulegraphs, layeredtable, nversion, int128

when defined(nimPreviewSlimSystem):
  import std/assertions

const tfInstClearedFlags = {tfHasMeta, tfUnresolved}

proc checkPartialConstructedType(conf: ConfigRef; info: TLineInfo, t: PType) =
  if t.kind in {tyVar, tyLent} and t.elementType.kind in {tyVar, tyLent}:
    localError(conf, info, "type 'var var' is not allowed")

proc typeClassContains*(t, x: PType; depth = 0): bool =
  ## does the type class `t` (`A | B`, `A and B`, `not A`) contain `x` as
  ## one of its alternatives?
  result = false
  if depth > 100: return true
  for k in t.kids:
    let k = k.skipTypes({tyAlias})
    if k == x or (k.kind in {tyOr, tyAnd, tyNot} and typeClassContains(k, x, depth+1)):
      return true

proc checkConstructedType*(conf: ConfigRef; info: TLineInfo, typ: PType) =
  var t = typ
  var seen: seq[PType] = @[]
  while t.kind == tyDistinct:
    # `type x = distinct x` would make `skipTypes` loop forever (#5282)
    for s in seen:
      if s == t:
        localError(conf, info, "illegal recursion in type '" & typeToString(typ) & "'")
        return
    seen.add t
    t = t.skipModifier
  if t.kind in tyTypeClasses: discard
  elif t.kind in {tyVar, tyLent} and t.elementType.kind in {tyVar, tyLent}:
    localError(conf, info, "type 'var var' is not allowed")
  elif computeSize(conf, t) == szIllegalRecursion or isRecursiveStructuralType(t):
    localError(conf, info, "illegal recursion in type '" & typeToString(t) & "'")
  elif (let st = t.skipTypes({tyGenericInst, tyAlias, tySink}); st.kind == tySet) and
      st.elementType.kind notin {tyGenericParam, tyError} and
      isOrdinalType(st.elementType, allowEnumWithHoles = true) and
      lengthOrd(conf, st.elementType) > toInt128(MaxSetElements):
    # (#8141)
    localError(conf, info, "set is too large; use `std/sets` for ordinal " &
      "types with more than 2^16 elements")

proc searchInstTypes*(g: ModuleGraph; key: PType): PType =
  result = nil
  let genericTyp = key[0]
  if not (genericTyp.kind == tyGenericBody and
      genericTyp.sym != nil): return

  for inst in typeInstCandidates(g, genericTyp.sym, key):
    if inst.id == key.id:
      g.recordIcImplDep(inst)
      return inst
    if inst.kidsLen < key.kidsLen:
      # XXX: This happens for prematurely cached
      # types such as Channel[empty]. Why?
      # See the notes for PActor in handleGenericInvocation
      # if this is return the same type gets cached more than it needs to
      continue
    if not sameFlags(inst, key):
      continue

    block matchType:
      for j in FirstGenericParamAt..<key.kidsLen:
        # XXX sameType is not really correct for nested generics?
        if not compareTypes(inst[j], key[j],
                            flags = {ExactGenericParams, PickyCAliases}):
          break matchType

      g.recordIcImplDep(inst)
      return inst

proc isTypeClassAlias(genericBody: PType): bool =
  ## Is it a generic type class like `Foo[T] = seq[T] or set[T]`, or an alias
  ## of one like `Bar[T] = Foo[T]`? The generic arguments do not determine
  ## what an instantiation of it is bound to.
  var t = genericBody
  var seen: seq[PType] = @[]
  while t.kind == tyGenericBody:
    # `type A[T] = A[T]` is illegal but not reported yet:
    if t in seen: return false
    seen.add t
    t = t.typeBodyImpl.skipTypes({tyAlias})
    if t.kind in {tyGenericInvocation, tyGenericInst}: t = t.genericHead
  result = t.kind in {tyBuiltInTypeClass, tyCompositeTypeClass, tyAnd, tyOr,
                      tyNot, tyAnything}

proc cacheTypeInst(c: PContext; inst: PType): bool =
  ## Returns whether `inst` was cached.
  let gt = inst[0]
  let t = if gt.kind == tyGenericBody: gt.typeBodyImpl else: gt
  if t.kind in {tyStatic, tyError, tyGenericParam} + tyTypeClasses or
      isTypeClassAlias(gt):
    return false
  addToGenericCache(c, gt.sym, inst)
  result = true

type
  TReplTypeVars* = object
    c*: PContext
    typeMap*: LayeredIdTable  # map PType to PType
    symMap*: SymMapping       # map PSym to PSym
    localCache*: TypeMapping  # local cache for remembering already replaced
                              # types during instantiation of meta types
                              # (they are not stored in the global cache)
    info*: TLineInfo
    allowMetaTypes*: bool     # allow types such as seq[Number]
                              # i.e. the result contains unresolved generics
    skipTypedesc*: bool       # whether we should skip typeDescs
    isReturnType*: bool
    owner*: PSym              # where this instantiation comes from
    recursionLimit: int
    probing*: bool            # probing instantiation (e.g. overload resolution):
                              # don't emit diagnostics on failure; signal
                              # failure via errorType/nil return instead

proc replaceTypeVarsTAux(cl: var TReplTypeVars, t: PType, isInstValue = false): PType
proc replaceTypeVarsS(cl: var TReplTypeVars, s: PSym, t: PType): PSym
proc replaceTypeVarsN*(cl: var TReplTypeVars, n: PNode; start=0; expectedType: PType = nil): PNode

proc newTypeMapLayer*(cl: var TReplTypeVars): LayeredIdTable =
  result = newTypeMapLayer(cl.typeMap)

template checkMetaInvariants(cl: TReplTypeVars, t: PType) = # noop code
  when false:
    if t != nil and tfHasMeta in t.flags and
       cl.allowMetaTypes == false:
      echo "UNEXPECTED META ", t.id, " ", instantiationInfo(-1)
      debug t
      writeStackTrace()

proc replaceTypeVarsT*(cl: var TReplTypeVars, t: PType, isInstValue = false): PType =
  result = replaceTypeVarsTAux(cl, t, isInstValue)
  checkMetaInvariants(cl, result)

proc prepareNode*(cl: var TReplTypeVars, n: PNode): PNode =
  ## instantiates a given generic expression, not a type node
  if n.kind == nkSym and n.sym.kind == skType and
      n.sym.typ != nil and n.sym.typ.kind == tyGenericBody:
    # generic body types are allowed as user expressions, see #24090
    return n
  let t = replaceTypeVarsT(cl, n.typ)
  if t != nil and t.kind == tyStatic and t.n != nil:
    return if tfUnresolved in t.flags: prepareNode(cl, t.n)
           else: t.n
  result = copyNode(n)
  result.typ = t
  if result.kind == nkSym:
    result.sym =
      if n.typ != nil and n.typ == n.sym.typ:
        replaceTypeVarsS(cl, n.sym, result.typ)
      else:
        replaceTypeVarsS(cl, n.sym, replaceTypeVarsT(cl, n.sym.typ))
  # we need to avoid trying to instantiate nodes that can have uninstantiated
  # types, like generic proc symbols or raw generic type symbols
  case n.kind
  of nkSymChoices:
    # don't try to instantiate symchoice symbols, they can be
    # generic procs which the compiler will think are uninstantiated
    # because their type will contain uninstantiated params
    for i in 0..<n.len:
      result.add(n[i])
  of nkCallKinds:
    # don't try to instantiate call names since they may be generic proc syms
    # also bracket expressions can turn into calls with symchoice [] and
    # we need to not instantiate the Generic in Generic[int]
    # exception exists for the call name being a dot expression since
    # dot expressions need their LHS instantiated
    assert n.len != 0
    # avoid instantiating generic proc symbols, refine condition if needed:
    let ignoreFirst = n[0].kind notin {nkDotExpr, nkBracketExpr} + nkCallKinds
    let name = n[0].getPIdent
    let ignoreSecond = name != nil and name.s == "[]" and n.len > 1 and
      # generic type instantiation:
      ((n[1].typ != nil and n[1].typ.kind == tyTypeDesc) or
        # generic proc instantiation:
        (n[1].kind == nkSym and n[1].sym.isGenericRoutineStrict))
    if ignoreFirst:
      result.add(n[0])
    else:
      result.add(prepareNode(cl, n[0]))
    if n.len > 1:
      if ignoreSecond:
        result.add(n[1])
      else:
        result.add(prepareNode(cl, n[1]))
    for i in 2..<n.len:
      result.add(prepareNode(cl, n[i]))
  of nkBracketExpr:
    # don't instantiate Generic body type in expression like Generic[T]
    # exception exists for the call name being a dot expression since
    # dot expressions need their LHS instantiated
    assert n.len != 0
    let ignoreFirst = n[0].kind != nkDotExpr and
      # generic type instantiation:
      ((n[0].typ != nil and n[0].typ.kind == tyTypeDesc) or
        # generic proc instantiation:
        (n[0].kind == nkSym and n[0].sym.isGenericRoutineStrict))
    if ignoreFirst:
      result.add(n[0])
    else:
      result.add(prepareNode(cl, n[0]))
    for i in 1..<n.len:
      result.add(prepareNode(cl, n[i]))
  of nkDotExpr:
    # don't try to instantiate RHS of dot expression, it can outright be
    # undeclared, but definitely instantiate LHS
    assert n.len >= 2
    result.add(prepareNode(cl, n[0]))
    result.add(n[1])
    for i in 2..<n.len:
      result.add(prepareNode(cl, n[i]))
  else:
    for i in 0..<n.safeLen:
      result.add(prepareNode(cl, n[i]))

proc replaceObjBranches(cl: TReplTypeVars, n: PNode): PNode =
  result = n
  case n.kind
  of nkNone..nkNilLit:
    discard
  of nkRecWhen:
    var branch: PNode = nil              # the branch to take
    for i in 0..<n.len:
      var it = n[i]
      if it == nil: illFormedAst(n, cl.c.config)
      case it.kind
      of nkElifBranch:
        checkSonsLen(it, 2, cl.c.config)
        var cond = it[0]
        var e = cl.c.semConstExpr(cl.c, cond)
        if e.kind != nkIntLit:
          internalError(cl.c.config, e.info, "ReplaceTypeVarsN: when condition not a bool")
        if e.intVal != 0 and branch == nil: branch = it[1]
      of nkElse:
        checkSonsLen(it, 1, cl.c.config)
        if branch == nil: branch = it[0]
      else: illFormedAst(n, cl.c.config)
    if branch != nil:
      result = replaceObjBranches(cl, branch)
    else:
      result = newNodeI(nkRecList, n.info)
  else:
    for i in 0..<n.len:
      n[i] = replaceObjBranches(cl, n[i])

proc hasValuelessStatics(n: PNode): bool =
  # We should only attempt to call an expression that has no tyStatics
  # As those are unresolved generic parameters, which means in the following
  # The compiler attempts to do `T == 300` which errors since the typeclass `MyThing` lacks a parameter
  #[
    type MyThing[T: static int] = object
      when T == 300:
        a
    proc doThing(_: MyThing)
  ]#
  result = false
  if n.safeLen == 0 and n.kind != nkEmpty: # Some empty nodes can get in here
    if n.typ == nil:
      result = true
    elif n.typ.kind == tyStatic:
      result = true
    elif n.typ.kind == tyTypeDesc:
      # Check if the base type is an unresolved generic parameter.
      # This handles cases where a template containing sizeof(T) is called
      # inside a generic object's when clause - the T needs to be resolved
      # before we can evaluate the condition.
      let base = n.typ.skipTypes({tyTypeDesc})
      if base.kind == tyGenericParam:
        result = true
  else:
    for x in n:
      if hasValuelessStatics(x):
        return true

proc instCustomPragmas(cl: var TReplTypeVars, n: PNode): PNode =
  ## the custom pragmas of a field of a generic object type for an instance:
  ## a type param becomes the type it is bound to, `prepareNode` does the rest
  proc substTypeParams(cl: var TReplTypeVars, n: PNode): PNode =
    case n.kind
    of nkSym:
      result = n
      if n.typ != nil and n.typ.kind == tyTypeDesc and n.typ.len > 0 and
          n.typ.base.kind == tyGenericParam:
        let t = replaceTypeVarsT(cl, n.typ)
        if t.kind == tyTypeDesc and t.base.kind notin {tyGenericParam, tyNone}:
          # the shape `ty(int16)` has outside of a generic:
          result = if t.base.sym != nil: newSymNode(t.base.sym, n.info)
                   else: newNodeI(nkType, n.info)
          result.typ = t
    of nkNone..pred(nkSym), succ(nkSym)..nkNilLit:
      result = n
    else:
      result = shallowCopy(n)
      for i in 0..<n.len: result[i] = substTypeParams(cl, n[i])
  # only the arguments: a call of a pragma template has no value to compute
  result = copyNode(n)
  for it in n:
    if it.kind in nkPragmaCallKinds and it.len > 0:
      var call = copyNode(it)
      call.typ = nil
      call.add it[0]
      for i in 1..<it.len: call.add prepareNode(cl, substTypeParams(cl, it[i]))
      result.add call
    else:
      result.add it

proc resetTypeTestPath(n: PNode): bool =
  # `mIs` is resolved during semantic checking. Reset cached types along the
  # path so nested type tests are checked again after generic substitution.
  result = n.kind in nkCallKinds and n[0].kind == nkSym and
    n[0].sym.magic == mIs
  for i in ord(n.kind in nkCallKinds)..<n.safeLen:
    result = resetTypeTestPath(n[i]) or result
  if result:
    n.typ = nil
    n.flags.excl nfSem

proc replaceTypeVarsN(cl: var TReplTypeVars, n: PNode; start=0; expectedType: PType = nil): PNode =
  if n == nil: return
  result = copyNode(n)
  if n.typ != nil:
    var nodeTyp = n.typ
    if nodeTyp.kind == tyFromExpr:
      # type of node should not be evaluated as a static value
      if nodeTyp.state == Sealed:
        # IC: do not brand the loaded shared original — a tyFromExpr is a
        # placeholder that `replaceTypeVarsT` resolves away, so the copy
        # carries no identity later comparisons could miss (mirrors
        # `instantiateProcType`)
        nodeTyp = copyType(nodeTyp, cl.c.idgen, nodeTyp.owner)
      nodeTyp.incl tfNonConstExpr
    result.typ = replaceTypeVarsT(cl, nodeTyp)
    checkMetaInvariants(cl, result.typ)
  case n.kind
  of nkNone..pred(nkSym), succ(nkSym)..nkNilLit:
    discard
  of nkOpenSymChoice, nkClosedSymChoice: result = n
  of nkSym:
    result.sym =
      if n.typ != nil and n.typ == n.sym.typ:
        replaceTypeVarsS(cl, n.sym, result.typ)
      else:
        replaceTypeVarsS(cl, n.sym, replaceTypeVarsT(cl, n.sym.typ))
    if result.sym.kind == skField and
        (cl.owner == nil or result.sym.owner == cl.owner):
      if result.sym.ast != nil:
        # instantiate default value of object/tuple field
        var n = result.sym.ast
        cl.c.fitDefaultNode(cl.c, n, result.sym.typ)
        result.sym.ast = n
        result.sym.typ = n.typ.skipIntLit(cl.c.idgen)
      elif result.typ != nil:
        # The field SYM can be SHARED across the branches of an `nkRecWhen` (the
        # generic body reuses one `value` PSym, so it carries the LAST branch's
        # type), while the resolved field NODE carries the correct branch type.
        # Sync the sym to the node so the instantiated field's sym-type and
        # node-type agree (else a generic-object instance serializes a field
        # whose sym-type diverges from its node-type -> loader/computeSize crash).
        result.sym.typ = result.typ
      if result.sym.customPragmas != nil:
        # `field {.tag(N).}` in `R[N: static int]` is `tag(2)` in `R[2]`
        result.sym.customPragmas = instCustomPragmas(cl, result.sym.customPragmas)
    # sym type can be nil if was gensym created by macro, see #24048
    if result.sym.typ != nil and result.sym.typ.kind == tyVoid:
      # don't add the 'void' field
      result = newNodeI(nkRecList, n.info)
  of nkRecWhen:
    var branch: PNode = nil              # the branch to take
    for i in 0..<n.len:
      var it = n[i]
      if it == nil: illFormedAst(n, cl.c.config)
      case it.kind
      of nkElifBranch:
        checkSonsLen(it, 2, cl.c.config)
        var cond = prepareNode(cl, it[0])
        if not cond.hasValuelessStatics:
          discard resetTypeTestPath(cond)
          var e = cl.c.semConstExpr(cl.c, cond)
          if e.kind != nkIntLit:
            internalError(cl.c.config, e.info, "ReplaceTypeVarsN: when condition not a bool")
          if e.intVal != 0 and branch == nil: branch = it[1]
      of nkElse:
        checkSonsLen(it, 1, cl.c.config)
        if branch == nil: branch = it[0]
      else: illFormedAst(n, cl.c.config)
    if branch != nil:
      result = replaceTypeVarsN(cl, branch)
    else:
      result = newNodeI(nkRecList, n.info)
  of nkStaticExpr:
    var n = prepareNode(cl, n)
    when false:
      n = reResolveCallsWithTypedescParams(cl, n)
    result = if cl.allowMetaTypes: n
             else: cl.c.semExpr(cl.c, n, {}, expectedType)
    if not cl.allowMetaTypes and expectedType != nil:
      assert result.kind notin nkCallKinds
  else:
    if n.len > 0:
      newSons(result, n.len)
      if start > 0:
        result[0] = n[0]
      for i in start..<n.len:
        result[i] = replaceTypeVarsN(cl, n[i])

proc replaceTypeVarsS(cl: var TReplTypeVars, s: PSym, t: PType): PSym =
  if s == nil: return nil
  # symbol is not our business:
  if cl.owner != nil and s.owner != cl.owner:
    return s

  # XXX: Bound symbols in default parameter expressions may reach here.
  # We cannot process them, because `sym.n` may point to a proc body with
  # cyclic references that will lead to an infinite recursion.
  # Perhaps we should not use a black-list here, but a whitelist instead
  # (e.g. skGenericParam and skType).
  # Note: `s.magic` may be `mType` in an example such as:
  # proc foo[T](a: T, b = myDefault(type(a)))
  if s.kind in routineKinds+{skLet, skConst, skVar} or s.magic != mNone:
    return s

  #result = PSym(idTableGet(cl.symMap, s))
  #if result == nil:
  #[

  We cannot naively check for symbol recursions, because otherwise
  object types A, B would share their fields!

      import tables

      type
        Table[S, T] = object
          x: S
          y: T

        G[T] = object
          inodes: Table[int, T] # A
          rnodes: Table[T, int] # B

      var g: G[string]

  ]#
  # XXX FIXME This causes system.Natural to be duplicated during compilation of system.nim as cl.owner == nil!
  result = copySym(s, cl.c.idgen)
  incl(result.flagsImpl, sfFromGeneric)
  #idTablePut(cl.symMap, s, result)
  setOwner(result, s.owner)
  result.typ = t
  if result.kind != skType:
    result.ast = replaceTypeVarsN(cl, s.ast)

proc lookupTypeVar(cl: var TReplTypeVars, t: PType): PType =
  if tfRetType in t.flags and t.kind == tyAnything:
    # don't bind `auto` return type to a previous binding of `auto`
    return nil
  result = cl.typeMap.lookup(t)
  when defined(icDbgRefc):
    if t.kind in {tyGenericParam, tyTypeDesc}:
      echo "[icBind] lookup ", t.kind, " ", typeToString(t), " itemId=", t.itemId.module, ".",
        t.itemId.item, " bindingId=", t.bindingId.module, ".", t.bindingId.item,
        " state=", t.state, " flags=", t.flags, " -> ",
        (if result != nil: typeToString(result) else: "MISS"),
        " allowMeta=", cl.allowMetaTypes
  if result == nil:
    if cl.allowMetaTypes or tfRetType in t.flags: return
    if not cl.probing:
      localError(cl.c.config, t.sym.info, "cannot instantiate: '" & typeToString(t) & "'")
    result = errorType(cl.c)
    # In order to prevent endless recursions, we must remember
    # this bad lookup and replace it with errorType everywhere.
    # These code paths are only active in "nim check"
    cl.typeMap.put(t, result)
  elif result.kind == tyGenericParam and not cl.allowMetaTypes:
    internalError(cl.c.config, cl.info, "substitution with generic parameter")

proc instCopyType*(cl: var TReplTypeVars, t: PType): PType =
  # XXX: relying on allowMetaTypes is a kludge
  if cl.allowMetaTypes:
    result = t.exactReplica(cl.c.idgen)
  else:
    result = copyType(t, cl.c.idgen, t.owner)
    copyTypeProps(cl.c.graph, cl.c.idgen.module, result, t)
    #cl.typeMap.topLayer.idTablePut(result, t)

  if cl.allowMetaTypes: return
  result.incl tfFromGeneric
  if not (t.kind in tyMetaTypes or
         (t.kind == tyStatic and t.n == nil)):
    result.excl tfInstClearedFlags
  else:
    result.excl tfHasAsgn
  when false:
    if newDestructors:
      result.assignment = nil
      result.destructor = nil
      result.sink = nil

proc handleGenericInvocation(cl: var TReplTypeVars, t: PType): PType =
  # tyGenericInvocation[A, tyGenericInvocation[A, B]]
  # is difficult to handle:
  var body = t.genericHead
  if body.kind != tyGenericBody:
    internalError(cl.c.config, cl.info, "no generic body")
  if t.kidsLen > body.kidsLen or (cl.probing and t.kidsLen != body.kidsLen):
    # Reject malformed arity during error recovery and incomplete invocations
    # during overload probing before walking the body.
    return errorType(cl.c)
  var header = t
  # search for some instantiation here:
  if cl.allowMetaTypes:
    result = getOrDefault(cl.localCache, t.bindingId)
  else:
    result = searchInstTypes(cl.c.graph, t)

  if result != nil and sameFlags(result, t):
    when defined(reportCacheHits):
      echo "Generic instantiation cached ", typeToString(result), " for ", typeToString(t)
    return
  var substituted = false
  for i in FirstGenericParamAt..<t.kidsLen:
    var x = t[i]
    if x.kind == tyGenericParam or (x.kind == tyStatic and x.n == nil):
      # an unresolved `static` parameter such as `n` in `B[n]` must be
      # substituted too, otherwise the cache lookup below is skipped and
      # every instantiation creates a new `B[3]` (bug #26680):
      if x.kind == tyStatic:
        x = cl.typeMap.lookup(x)
        # only a binding to a known value; `n` can also be bound to its
        # base type here (implicit generics like `dot(a: TVector)`):
        if x != nil and not (x.kind == tyStatic and x.n != nil): x = nil
      else:
        x = lookupTypeVar(cl, x)
      if x != nil:
        if cl.probing and x.kind == tyError:
          return x
        if header == t: header = instCopyType(cl, t)
        header[i] = x
        propagateToOwner(header, x)
        substituted = true
    else:
      # Under IC `t` may be a loaded dep type (Sealed/immutable); mutating it
      # would assert, so propagate into a copy. For non-Sealed types keep
      # devel's in-place propagation: unconditionally copying here changes
      # `header != t` and with it the cached-instance lookup below, which
      # regressed non-IC generic instantiations (arraymancer: a cached
      # NimSeqV2 instance with stale flags was returned for a cast target).
      if header == t and t.state == Sealed: header = instCopyType(cl, t)
      propagateToOwner(header, x)

  if substituted:
    # search again after first pass:
    result = searchInstTypes(cl.c.graph, header)
    if result != nil and sameFlags(result, t):
      when defined(reportCacheHits):
        echo "Generic instantiation cached ", typeToString(result), " for ",
          typeToString(t), " header ", typeToString(header)
      return
  elif header == t:
    header = instCopyType(cl, t)

  # The instantiating module owns the instance (and announces it as an offer):
  # the generic body's module (`t.genericHead.owner`) has no business owning a
  # type that references instantiation-site types — that is the IC parent->child
  # heap leak the write-barrier surfaces.
  result = newType(tyGenericInst, cl.c.idgen, cl.c.module, son = header.genericHead)
  # `header` can have `tfHasMeta` from an argument not replaced yet (`seq[K]`).
  # The instance is cached before its body is instantiated, and a type in the
  # body that refers back to it would keep that flag (#27004).
  result.flags = header.flags - tfInstClearedFlags
  # be careful not to propagate unnecessary flags here (don't use rawAddSon)
  # ugh need another pass for deeply recursive generic types (e.g. PActor)
  # we need to add the candidate here, before it's fully instantiated for
  # recursive instantions:
  var cached = false
  if not cl.allowMetaTypes:
    cached = cacheTypeInst(cl.c, result)
  else:
    cl.localCache[t.bindingId] = result

  let oldSkipTypedesc = cl.skipTypedesc
  cl.skipTypedesc = true

  cl.typeMap = newTypeMapLayer(cl)

  for i in FirstGenericParamAt..<t.kidsLen:
    var x = replaceTypeVarsT(cl,
      if header[i].kind == tyGenericInst:
        t[i]
      else:
        header[i])
    if cl.probing and x.kind == tyError:
      return x
    assert x.kind != tyGenericInvocation
    header[i] = x
    propagateToOwner(header, x)
    cl.typeMap.put(body[i-1], x)

  for i in FirstGenericParamAt..<t.kidsLen:
    # if one of the params is not concrete, we cannot do anything
    # but we already raised an error!
    rawAddSon(result, header[i], propagateHasAsgn = false)
  if cached and result.kidsLen > FirstGenericParamAt:
    # it has its generic arguments now, see `addTypeInst`:
    indexTypeInst(cl.c.graph, result[0].sym, result)

  if body.kind == tyError:
    return

  let bbody = last body
  var newbody = replaceTypeVarsT(cl, bbody, isInstValue = true)
  if cl.probing and newbody.kind == tyError:
    return errorType(cl.c)
  cl.skipTypedesc = oldSkipTypedesc

  if not cl.allowMetaTypes and newbody.kind notin tyTypeClasses and
      isTypeClassAlias(body):
    # The type class was bound to a concrete type, so that is the type we want.
    # `Foo[char]` would be ambiguous: it can stand for both `seq[char]` and
    # `set[char]`, but a `tyGenericInst` is identified by its arguments (#25346).
    setToPreviousLayer(cl.typeMap)
    return newbody

  let newbodyFlags = newbody.flags + (t.flags + body.flags - tfInstClearedFlags)
  if newbody.state != Sealed:
    newbody.flags = newbodyFlags
  # else: `newbody` is a type loaded from a dep module (it can even be a
  # builtin like `int` when the generic's body is computed by a macro) and is
  # immutable under IC. Skip the in-place flag accumulation on the shared
  # type; the instance `result` still receives the flags below.
  result.flags = result.flags + newbodyFlags - tfInstClearedFlags

  setToPreviousLayer(cl.typeMap)

  # This is actually wrong: tgeneric_closure fails with this line:
  #newbody.callConv = body.callConv
  # This type may be a generic alias and we want to resolve it here.
  # One step is enough, because the recursive nature of
  # handleGenericInvocation will handle the alias-to-alias-to-alias case
  if newbody.isGenericAlias: newbody = newbody.skipGenericAlias

  rawAddSon(result, newbody)
  checkPartialConstructedType(cl.c.config, cl.info, newbody)
  if not cl.allowMetaTypes:
    let dc = cl.c.graph.getAttachedOp(newbody, attachedDeepCopy)
    if dc != nil and sfFromGeneric notin dc.flags:
      # 'deepCopy' needs to be instantiated for
      # generics *when the type is constructed*:
      cl.c.graph.setAttachedOp(cl.c.module.position, newbody, attachedDeepCopy,
          cl.c.instTypeBoundOp(cl.c, dc, result, cl.info, attachedDeepCopy, 1))
    elif dc == nil and bbody.kind in {tyRef, tyPtr} and
        newbody.kind == bbody.kind and bbody.hasElementType:
      # `SomeObj[T] = ref object`: the `deepCopy` is bound to the object
      # (#14573)
      let dcObj = cl.c.graph.getAttachedOp(bbody.elementType, attachedDeepCopy)
      if dcObj != nil and sfFromGeneric notin dcObj.flags:
        cl.c.graph.setAttachedOp(cl.c.module.position, newbody.elementType,
            attachedDeepCopy,
            cl.c.instTypeBoundOp(cl.c, dcObj, result, cl.info, attachedDeepCopy, 1))
    if newbody.typeInst == nil and newbody.state != Sealed:
      # doAssert newbody.typeInst == nil
      # An IC-loaded (Sealed) `newbody` keeps whatever `typeInst` its defining
      # module serialized; recording this process's first instantiation on the
      # shared type is not possible (and was always first-wins anyway).
      newbody.typeInst = result
      if tfRefsAnonObj in newbody.flags and newbody.kind != tyGenericInst:
        # can come here for tyGenericInst too, see tests/metatype/ttypeor.nim
        # need to look into this issue later
        assert newbody.kind in {tyRef, tyPtr}
        if newbody.last.typeInst != nil:
          #internalError(cl.c.config, cl.info, "ref already has a 'typeInst' field")
          discard
        else:
          newbody.last.typeInst = result
    # DESTROY: adding object|opt for opt[topttree.Tree]
    # sigmatch: Formal opt[=destroy.T] real opt[topttree.Tree]
    # adding myseq for myseq[system.int]
    # sigmatch: Formal myseq[=destroy.T] real myseq[system.int]
    #echo "DESTROY: adding ", typeToString(newbody), " for ", typeToString(result, preferDesc)
    let mm = skipTypes(bbody, abstractPtrs)
    if tfFromGeneric notin mm.flags:
      # bug #5479, prevent endless recursions here:
      incl mm.flagsImpl, tfFromGeneric
      for col, meth in methodsForGeneric(cl.c.graph, mm):
        # we instantiate the known methods belonging to that type, this causes
        # them to be registered and that's enough, so we 'discard' the result.
        discard cl.c.instTypeBoundOp(cl.c, meth, result, cl.info,
          attachedAsgn, col)
      excl mm.flagsImpl, tfFromGeneric

proc eraseVoidParams*(t: PType) =
  # transform '(): void' into '()' because old parts of the compiler really
  # don't deal with '(): void':
  if t.returnType != nil and t.returnType.kind == tyVoid:
    t.setReturnType nil

  for i in FirstParamAt..<t.signatureLen:
    # don't touch any memory unless necessary
    if t.n[i].kind == nkRecList or t[i].kind == tyVoid:
      var pos = i
      for j in i+1..<t.signatureLen:
        if t[j].kind != tyVoid:
          t.n[pos] = t.n[j]
          inc pos
      setLen t.n.sons, pos
      break

proc eraseTupleVoidFields*(t: PType) =
  ## Remove void fields from a named tuple type, compacting both `t.n`
  ## (the field symbol nodes) and `t.sonsImpl` (the child types).
  if t.n == nil: return  # anonymous tuple, nothing to compact
  for i in 0..<t.kidsLen:
    if t.n[i].kind == nkRecList or t[i].kind == tyVoid:
      # found first void field, compact from here
      var pos = i
      for j in i+1..<t.kidsLen:
        if t[j].kind != tyVoid and j < t.n.len and t.n[j].kind != nkRecList:
          t.n[pos] = t.n[j]
          t[pos] = t[j]
          if t.n[pos].kind == nkSym:
            t.n[pos].sym.position = pos
          inc pos
        # else: skip void entries
      setLen t.n.sons, pos
      t.setSonsLen pos
      break

proc skipIntLiteralParams*(t: PType; idgen: IdGenerator) =
  for i, p in t.ikids:
    if p == nil: continue
    let skipped = p.skipIntLit(idgen)
    if skipped != p:
      t[i] = skipped
      if i > 0: t.n[i].sym.typ = skipped

  # when the typeof operator is used on a static input
  # param, the results gets infected with static as well:
  if t.returnType != nil and t.returnType.kind == tyStatic:
    t.setReturnType t.returnType.skipModifier

proc propagateFieldFlags(t: PType, n: PNode) =
  # This is meant for objects and tuples
  # The type must be fully instantiated!
  if n.isNil:
    return
  #internalAssert n.kind != nkRecWhen
  case n.kind
  of nkSym:
    propagateToOwner(t, n.sym.typ)
  of nkRecList, nkRecCase, nkOfBranch, nkElse:
    for son in n:
      propagateFieldFlags(t, son)
  else: discard

proc replaceTypeVarsTAux(cl: var TReplTypeVars, t: PType, isInstValue = false): PType =
  template bailout =
    if (t.sym == nil) or (t.sym != nil and sfGeneratedType in t.sym.flags):
      # In the first case 't.sym' can be 'nil' if the type is a ref/ptr, see
      # issue https://github.com/nim-lang/Nim/issues/20416 for more details.
      # Fortunately for us this works for now because partial ref/ptr types are
      # not allowed in object construction, eg.
      #   type
      #     Container[T] = ...
      #     O = object
      #      val: ref Container
      #
      # In the second case only consider the recursion limit if the symbol is a
      # type with generic parameters that have not been explicitly supplied,
      # typechecking should terminate when generic parameters are explicitly
      # supplied.
      if cl.recursionLimit > 100:
        # bail out, see bug #2509. But note this caching is in general wrong,
        # look at this example where TwoVectors should not share the generic
        # instantiations (bug #3112):
        # type
        #   Vector[N: static[int]] = array[N, float64]
        #   TwoVectors[Na, Nb: static[int]] = (Vector[Na], Vector[Nb])
        result = getOrDefault(cl.localCache, t.bindingId)
        if result != nil: return result
      inc cl.recursionLimit

  result = t
  if t == nil: return

  var et = t
  if t.isConcept:
    et = t.reduceToBase
  const lookupMetas = {tyStatic, tyGenericParam, tyConcept} + tyTypeClasses - {tyAnything}
  if et.kind in lookupMetas or
      (et.kind == tyAnything and tfRetType notin et.flags):
    let lookup = cl.typeMap.lookup(et)
    if lookup != nil: return lookup
    # a `static` that has its value already, like the bound of an inferred
    # `array[n, T]`, is not in the bindings and needs none (#27081)
    if cl.probing and not (et.kind == tyStatic and et.n != nil and
        not containsGenericType(et)):
      return errorType(cl.c)

  case t.kind
  of tyGenericInvocation:
    result = handleGenericInvocation(cl, t)
    if result.kind == tyGenericInst and result.last.kind == tyUserTypeClass:
      result.kind = tyUserTypeClassInst

  of tyGenericBody:
    if cl.allowMetaTypes: return
    if not cl.probing:
      localError(
        cl.c.config,
        cl.info,
        "cannot instantiate: '" &
        typeToString(t, preferDesc) &
        "'; Maybe generic arguments are missing?")
    result = errorType(cl.c)
    #result = replaceTypeVarsT(cl, lastSon(t))

  of tyFromExpr:
    if cl.allowMetaTypes: return
    # This assert is triggered when a tyFromExpr was created in a cyclic
    # way. You should break the cycle at the point of creation by introducing
    # a call such as: `n.typ = makeTypeFromExpr(c, n.copyTree)`
    # Otherwise, the cycle will be fatal for the prepareNode call below
    assert t.n.typ != t
    var n = prepareNode(cl, t.n)
    if n.kind != nkEmpty:
      if tfNonConstExpr in t.flags:
        n = cl.c.semExprWithType(cl.c, n, flags = {efInTypeof})
      else:
        n = cl.c.semConstExpr(cl.c, n)
    if n.typ.kind == tyTypeDesc:
      # XXX: sometimes, chained typedescs enter here.
      # It may be worth investigating why this is happening,
      # because it may cause other bugs elsewhere.
      result = n.typ.skipTypes({tyTypeDesc})
      # result = n.typ.base
    elif tfNonConstExpr in t.flags:
      result = n.typ
    else:
      if n.typ.kind != tyStatic and n.kind != nkType:
        # XXX: In the future, semConstExpr should
        # return tyStatic values to let anyone make
        # use of this knowledge. The patching here
        # won't be necessary then.
        result = newTypeS(tyStatic, cl.c, son = n.typ)
        result.n = n
      else:
        result = n.typ

  of tyInt, tyFloat:
    result = skipIntLit(t, cl.c.idgen)

  of tyTypeDesc:
    let lookup = cl.typeMap.lookup(t)
    if lookup != nil:
      result = lookup
      if result.kind != tyTypeDesc:
        result = makeTypeDesc(cl.c, result)
      elif tfUnresolved in t.flags or cl.skipTypedesc:
        result = result.base
    elif t.elementType.kind != tyNone:
      let inner = replaceTypeVarsT(cl, t.elementType)
      if cl.probing and inner.kind == tyError:
        return inner
      result = makeTypeDesc(cl.c, inner)

  of tyUserTypeClass:
    result = t

  of tyStatic:
    # A resolved string length can still refer to the alias's parameter.
    # Substitute it while the alias's type map is in scope.
    let n = t.n
    if cl.allowMetaTypes and n != nil and n.kind in nkCallKinds and n.len == 2 and
        n[0].kind == nkSym and n[0].sym.magic == mLengthStr and
        n[1].typ != nil and n[1].typ.kind == tyStatic and
        n[1].typ.elementType.kind == tyString and cl.typeMap.lookup(n[1].typ) != nil:
      result = instCopyType(cl, t)
      result.n = prepareNode(cl, n)
      let argument = result.n[1]
      if argument.kind in {nkStrLit..nkTripleStrLit}:
        result.n = newIntNode(nkIntLit, argument.strVal.len)
        result.n.typ = t.base
      return
    if cl.c.matchedConcept != nil:
      # allow concepts to not instantiate statics for now
      # they can't always infer them
      return
    if not containsGenericType(t) and (t.n == nil or t.n.kind in nkLiterals):
      # no need to instantiate
      return
    bailout()
    result = instCopyType(cl, t)
    cl.localCache[t.bindingId] = result
    for i in FirstGenericParamAt..<result.kidsLen:
      var r = result[i]
      if r != nil:
        r = replaceTypeVarsT(cl, r)
        if cl.probing and r.kind == tyError:
          return r
        result[i] = r
        propagateToOwner(result, r)
    result.n = replaceTypeVarsN(cl, result.n)
    if not cl.allowMetaTypes and result.n != nil and
        result.base.kind != tyNone:
      result.n = cl.c.semConstExpr(cl.c, result.n)
      result.n.typ = result.base

  of tyGenericInst, tyUserTypeClassInst:
    bailout()
    result = instCopyType(cl, t)
    cl.localCache[t.bindingId] = result
    for i in FirstGenericParamAt..<result.kidsLen:
      let tmp = replaceTypeVarsT(cl, result[i])
      if cl.probing and tmp.kind == tyError:
        return tmp
      result[i] = tmp
    propagateToOwner(result, result.last)

    let body {.cursor.} = result.last
    if not cl.allowMetaTypes and body != t.last and
        body.typeInst == nil and body.state != Sealed:
      body.typeInst = result

  else:
    if containsGenericType(t) or
        # nominal types as direct generic instantiation values
        # are re-instantiated even if they don't contain generic fields
        (isInstValue and (t.kind in {tyDistinct, tyObject} or isRefPtrObject(t))):
      #if not cl.allowMetaTypes:
      bailout()
      result = instCopyType(cl, t)
      result.size = -1 # needs to be recomputed
      #if not cl.allowMetaTypes:
      cl.localCache[t.bindingId] = result
      let propagateInstValue = isInstValue and isRefPtrObject(t)

      for i, resulti in result.ikids:
        if resulti != nil:
          if resulti.kind == tyGenericBody and not cl.allowMetaTypes:
            localError(cl.c.config, if t.sym != nil: t.sym.info else: cl.info,
              "cannot instantiate '" &
              typeToString(result[i], preferDesc) &
              "' inside of type definition: '" &
              t.owner.name.s & "'; Maybe generic arguments are missing?")
          var r = replaceTypeVarsT(cl, resulti, isInstValue = propagateInstValue)
          if cl.probing and r.kind == tyError:
            return r
          if result.kind == tyObject:
            # carefully coded to not skip the precious tyGenericInst:
            let r2 = r.skipTypes({tyAlias, tySink, tyOwned})
            if r2.kind in {tyPtr, tyRef}:
              r = skipTypes(r2, {tyPtr, tyRef})
          if result.kind != tyProc or i == 0:
            result[i] = r
          if result.kind != tyArray or i != 0:
            propagateToOwner(result, r)
      # bug #4677: Do not instantiate effect lists
      result.n = replaceTypeVarsN(cl, result.n, ord(result.kind==tyProc))
      case result.kind
      of tyArray:
        let idx = result.indexType
        internalAssert cl.c.config, idx.kind != tyStatic
        let idxB = idx.skipTypes({tyGenericInst, tyAlias, tySink})
        if idxB.kind in {tyInt..tyInt64, tyUInt..tyUInt64} and
            lengthOrd(cl.c.config, idxB) > high(uint16).int:
          # like `array[int, T]`, e.g. a value passed to a non-static
          # generic param (#10363)
          localError(cl.c.config, cl.info,
            "index type '" & typeToString(idxB) & "' for array is too large")

      of tyObject, tyTuple:
        propagateFieldFlags(result, result.n)
        if result.kind == tyObject and cl.c.computeRequiresInit(cl.c, result):
          result.incl tfRequiresInit
        if result.kind == tyTuple:
          eraseTupleVoidFields(result)

      of tyProc:
        eraseVoidParams(result)
        skipIntLiteralParams(result, cl.c.idgen)

      of tyRange:
        result.setIndexType result.indexType.skipTypes({tyStatic, tyDistinct})

      else: discard
    else:
      # If this type doesn't refer to a generic type we may still want to run it
      # trough replaceObjBranches in order to resolve any pending nkRecWhen nodes
      result = t

      # Slow path, we have some work to do. CRUCIAL: only ever mutate a type that
      # is LOCAL to the module we are instantiating in (`itemId.module ==
      # idgen.module`). A type loaded from another module's NIF (foreign) already
      # had its object branches resolved when it was originally compiled; mutating
      # it in place here is an old→new heap write that re-homes the loaded type to
      # the instantiation site (its sym then looks owned by the consumer module and
      # loses its `info`, colliding C type names — the libp2p `Message` bug). The
      # prior `state != Sealed` guard was insufficient: a freshly-LOADED type is
      # `Complete`, not `Sealed` (`Sealed` only means "already re-written to a NIF").
      if t.kind == tyRef and t.hasElementType and t.elementType.kind == tyObject and
          t.elementType.n != nil and t.elementType.itemId.module == cl.c.idgen.module.int:
        discard replaceObjBranches(cl, t.elementType.n)

      elif result.n != nil and t.kind == tyObject and result.state != Sealed and
          result.itemId.module == cl.c.idgen.module.int:
        # Invalidate the type size as we may alter its structure
        if result.size != szIllegalRecursion:
          result.size = -1
        result.n = replaceObjBranches(cl, result.n)

proc initTypeVars*(p: PContext, typeMap: LayeredIdTable, info: TLineInfo;
                   owner: PSym): TReplTypeVars =
  result = TReplTypeVars(symMap: initSymMapping(),
            localCache: initTypeMapping(), typeMap: typeMap,
            info: info, c: p, owner: owner)

proc replaceTypesInBody*(p: PContext, pt: LayeredIdTable, n: PNode;
                         owner: PSym, allowMetaTypes = false,
                         fromStaticExpr = false, expectedType: PType = nil): PNode =
  var typeMap = shallowCopy(pt) # use previous bindings without writing to them
  var cl = initTypeVars(p, typeMap, n.info, owner)
  cl.allowMetaTypes = allowMetaTypes
  pushInfoContext(p.config, n.info)
  result = replaceTypeVarsN(cl, n, expectedType = expectedType)
  popInfoContext(p.config)

proc prepareTypesInBody*(p: PContext, pt: LayeredIdTable, n: PNode;
                         owner: PSym = nil): PNode =
  var typeMap = shallowCopy(pt) # use previous bindings without writing to them
  var cl = initTypeVars(p, typeMap, n.info, owner)
  pushInfoContext(p.config, n.info)
  result = prepareNode(cl, n)
  popInfoContext(p.config)

when false:
  # deadcode
  proc replaceTypesForLambda*(p: PContext, pt: TIdTable, n: PNode;
                              original, new: PSym): PNode =
    var typeMap = initLayeredTypeMap(pt)
    var cl = initTypeVars(p, typeMap, n.info, original)
    idTablePut(cl.symMap, original, new)
    pushInfoContext(p.config, n.info)
    result = replaceTypeVarsN(cl, n)
    popInfoContext(p.config)

proc recomputeFieldPositions*(t: PType; obj: PNode; currPosition: var int) =
  if t != nil and t.baseClass != nil:
    let b = skipTypes(t.baseClass, skipPtrs)
    # the base is not an object after an instantiation error (`nim check`)
    if b.kind == tyObject:
      recomputeFieldPositions(b, b.n, currPosition)
  case obj.kind
  of nkRecList:
    for i in 0..<obj.len: recomputeFieldPositions(nil, obj[i], currPosition)
  of nkRecCase:
    recomputeFieldPositions(nil, obj[0], currPosition)
    for i in 1..<obj.len:
      recomputeFieldPositions(nil, lastSon(obj[i]), currPosition)
  of nkSym:
    # A field loaded from the IC cache is already at its final position and must
    # not be mutated; only freshly instantiated fields need (re)positioning.
    if obj.sym.state != Sealed:
      obj.sym.position = currPosition
    inc currPosition
  else: discard "cannot happen"

proc generateTypeInstance*(p: PContext, pt: LayeredIdTable, info: TLineInfo,
                           t: PType, probing = false): PType =
  # Given `t` like Foo[T]
  # pt: Table with type mappings: T -> int
  # Desired result: Foo[int]
  # proc (x: T = 0); T -> int ---->  proc (x: int = 0)
  var typeMap = shallowCopy(pt) # use previous bindings without writing to them
  var cl = initTypeVars(p, typeMap, info, nil)
  cl.probing = probing
  pushInfoContext(p.config, info)
  result = replaceTypeVarsT(cl, t)
  popInfoContext(p.config)
  if result.kind == tyError:
    return nil
  let objType = result.skipTypes(abstractInst)
  if objType.kind == tyObject:
    var position = 0
    recomputeFieldPositions(objType, objType.n, position)

proc prepareMetatypeForSigmatch*(p: PContext, pt: LayeredIdTable, info: TLineInfo,
                                 t: PType): PType =
  var typeMap = shallowCopy(pt) # use previous bindings without writing to them
  var cl = initTypeVars(p, typeMap, info, nil)
  cl.allowMetaTypes = true
  pushInfoContext(p.config, info)
  result = replaceTypeVarsT(cl, t)
  popInfoContext(p.config)

template generateTypeInstance*(p: PContext, pt: LayeredIdTable, arg: PNode,
                               t: PType, probing = false): untyped =
  generateTypeInstance(p, pt, arg.info, t, probing)
