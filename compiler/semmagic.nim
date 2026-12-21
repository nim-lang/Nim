#
#
#           The Nim Compiler
#        (c) Copyright 2015 Andreas Rumpf
#
#    See the file "copying.txt", included in this
#    distribution, for details about the copyright.
#

# This include file implements the semantic checking for magics.
# included from sem.nim

proc semObjConstr(c: PContext, n: PNode, flags: TExprFlags; expectedType: PType = nil): PNode


proc addDefaultFieldForNew(c: PContext, n: PNode): PNode =
  result = n
  let typ = result[1].typ # new(x)
  if typ.skipTypes({tyGenericInst, tyAlias, tySink}).kind == tyRef and typ.skipTypes({tyGenericInst, tyAlias, tySink})[0].kind == tyObject:
    var asgnExpr = newTree(nkObjConstr, newNodeIT(nkType, result[1].info, typ))
    asgnExpr.typ = typ
    var t = typ.skipTypes({tyGenericInst, tyAlias, tySink})[0]
    while true:
      asgnExpr.sons.add defaultFieldsForTheUninitialized(c, t.n, false)
      let base = t.baseClass
      if base == nil:
        break
      t = skipTypes(base, skipPtrs)

    if asgnExpr.sons.len > 1:
      result = newTree(nkAsgn, result[1], asgnExpr)

proc semAddr(c: PContext; n: PNode): PNode =
  result = newNodeI(nkAddr, n.info)
  let x = semExprWithType(c, n)
  if x.kind == nkSym:
    x.sym.flagsImpl.incl(sfAddrTaken)
  let aa = isAssignable(c, x)
  if aa notin {arLValue, arLocalLValue, arAddressableConst, arLentValue} and
     (aa != arDiscriminant or c.inUncheckedAssignSection <= 0):
    localError(c.config, n.info, errExprHasNoAddress)
  result.add x
  result.typ = makePtrType(c, x.typ.skipTypes({tySink}))

proc semTypeOf(c: PContext; n: PNode): PNode =
  let typExpr = semTypeOfImpl(c, n)
  result = newNodeI(nkTypeOfExpr, n.info)
  result.add typExpr
  if typExpr.typ.kind == tyFromExpr:
    typExpr.typ.incl tfNonConstExpr
  var t = typExpr.typ
  if t.kind == tyStatic:
    let base = t.skipTypes({tyStatic})
    if c.inGenericContext > 0 and base.containsGenericType:
      t = makeTypeFromExpr(c, copyTree(typExpr))
      t.incl tfNonConstExpr
    else:
      t = base
  result.typ = makeTypeDesc(c, t)

type
  SemAsgnMode = enum asgnNormal, noOverloadedSubscript, noOverloadedAsgn

proc semAsgn(c: PContext, n: PNode; mode=asgnNormal): PNode
proc semSubscript(c: PContext, n: PNode, flags: TExprFlags, afterOverloading = false): PNode

proc semArrGet(c: PContext; n: PNode; flags: TExprFlags): PNode =
  result = newNodeI(nkBracketExpr, n.info)
  for i in 1..<n.len: result.add(n[i])
  result = semSubscript(c, result, flags, afterOverloading = true)
  if result.isNil:
    let x = copyTree(n)
    x[0] = newIdentNode(getIdent(c.cache, "[]"), n.info)
    if c.inGenericContext > 0:
      for i in 0..<n.len:
        let a = n[i]
        if a.typ != nil and a.typ.kind in {tyGenericParam, tyFromExpr}:
          # expression is compiled early in a generic body
          result = semGenericStmt(c, x)
          result.typ = makeTypeFromExpr(c, copyTree(result))
          result.typ.incl tfNonConstExpr
          return
    let s = # extract sym from first arg
      if n.len > 1:
        if n[1].kind == nkSym: n[1].sym
        elif n[1].kind in nkSymChoices + {nkOpenSym} and n[1].len != 0:
          n[1][0].sym
        else: nil
      else: nil
    if s != nil and s.kind in routineKinds:
      # this is a failed generic instantiation
      # semSubscript should already error but this is better for cascading errors
      result = explicitGenericInstError(c, n)
    else:
      bracketNotFoundError(c, x, flags)
      result = errorNode(c, n)

proc semArrPut(c: PContext; n: PNode; flags: TExprFlags): PNode =
  let a = n[1].skipHiddenAddr
  if n.len > 3 and a.typ != nil and a.typ.skipTypes(abstractInst).kind in {tyPtr, tyRef}:
    # `p[i] = x` dereferences `p`, also when written as `[]=`(p, i, x)
    # like templates do (#7272):
    var call = newNodeI(nkCall, n.info)
    call.add newIdentNode(getIdent(c.cache, "[]="), n.info)
    call.add newDeref(a)
    for i in 2..<n.len: call.add n[i]
    return semExprNoType(c, call)
  # rewrite `[]=`(a, i, x)  back to ``a[i] = x``.
  let b = newNodeI(nkBracketExpr, n.info)
  b.add(n[1].skipHiddenAddr)
  for i in 2..<n.len-1: b.add(n[i])
  result = newNodeI(nkAsgn, n.info, 2)
  result[0] = b
  result[1] = n.lastSon
  result = semAsgn(c, result, noOverloadedSubscript)

proc semAsgnOpr(c: PContext; n: PNode; k: TNodeKind): PNode =
  result = newNodeI(k, n.info, 2)
  result[0] = n[1]
  result[1] = n[2]
  result = semAsgn(c, result, noOverloadedAsgn)

proc semIsPartOf(c: PContext, n: PNode, flags: TExprFlags): PNode =
  var r = isPartOf(n[1], n[2])
  result = newIntNodeT(toInt128(ord(r)), n, c.idgen, c.graph)

proc expectIntLit(c: PContext, n: PNode): int =
  let x = c.semConstExpr(c, n)
  case x.kind
  of nkIntLit..nkInt64Lit: result = int(x.intVal)
  else:
    result = 0
    localError(c.config, n.info, errIntLiteralExpected)

proc semInstantiationInfo(c: PContext, n: PNode): PNode =
  result = newNodeIT(nkTupleConstr, n.info, n.typ)
  let idx = expectIntLit(c, n[1])
  let useFullPaths = expectIntLit(c, n[2])
  let info = getInfoContext(c.config, idx)
  var filename = newNodeIT(nkStrLit, n.info, getSysType(c.graph, n.info, tyString))
  filename.strVal = if useFullPaths != 0: toFullPath(c.config, info) else: toFilename(c.config, info)
  var line = newNodeIT(nkIntLit, n.info, getSysType(c.graph, n.info, tyInt))
  line.intVal = toLinenumber(info)
  var column = newNodeIT(nkIntLit, n.info, getSysType(c.graph, n.info, tyInt))
  column.intVal = toColumn(info)
  # filename: string, line: int, column: int
  result.add(newTree(nkExprColonExpr, n.typ.n[0], filename))
  result.add(newTree(nkExprColonExpr, n.typ.n[1], line))
  result.add(newTree(nkExprColonExpr, n.typ.n[2], column))

proc toNode(t: PType, i: TLineInfo): PNode =
  result = newNodeIT(nkType, i, t)

const
  # these are types that use the bracket syntax for instantiation
  # they can be subjected to the type traits `genericHead` and
  # `Uninstantiated`
  tyUserDefinedGenerics* = {tyGenericInst, tyGenericInvocation,
                            tyUserTypeClassInst}

  tyMagicGenerics* = {tySet, tySequence, tyArray, tyOpenArray}

  tyGenericLike* = tyUserDefinedGenerics +
                   tyMagicGenerics +
                   {tyCompositeTypeClass}

proc uninstantiate(t: PType): PType =
  result = case t.kind
    of tyMagicGenerics: t
    of tyUserDefinedGenerics: t.base
    of tyCompositeTypeClass: uninstantiate t.firstGenericParam
    else: t

proc getTypeDescNode(c: PContext; typ: PType, sym: PSym, info: TLineInfo): PNode =
  var resType = newType(tyTypeDesc, c.idgen, sym)
  rawAddSon(resType, typ)
  result = toNode(resType, info)

proc buildBinaryPredicate(kind: TTypeKind; c: PContext; context: PSym; a, b: sink PType): PType =
  result = newType(kind, c.idgen, context)
  result.rawAddSon a
  result.rawAddSon b

proc buildNotPredicate(c: PContext; context: PSym; a: sink PType): PType =
  result = newType(tyNot, c.idgen, context, a)

proc evalTypeTrait(c: PContext; traitCall: PNode, operand: PType, context: PSym): PNode =
  const skippedTypes = {tyTypeDesc, tyAlias, tySink}
  let trait = traitCall[0]
  internalAssert c.config, trait.kind == nkSym
  var operand = operand.skipTypes(skippedTypes)

  template operand2: PType =
    traitCall[2].typ.skipTypes({tyTypeDesc})

  if operand.kind == tyGenericParam or (traitCall.len > 2 and operand2.kind == tyGenericParam):
    return traitCall  ## too early to evaluate

  let s = trait.sym.name.s
  case s
  of "or", "|":
    return buildBinaryPredicate(tyOr, c, context, operand, operand2).toNode(traitCall.info)
  of "and":
    return buildBinaryPredicate(tyAnd, c, context, operand, operand2).toNode(traitCall.info)
  of "not":
    return buildNotPredicate(c, context, operand).toNode(traitCall.info)
  of "typeToString":
    var prefer = preferTypeName
    if traitCall.len >= 2:
      let preferStr = traitCall[2].strVal
      prefer = parseEnum[TPreferedDesc](preferStr)
    result = newStrNode(nkStrLit, operand.typeToString(prefer))
    result.typ = getSysType(c.graph, traitCall[1].info, tyString)
    result.info = traitCall.info
  of "name", "$":
    result = newStrNode(nkStrLit, operand.typeToString(preferTypeName))
    result.typ = getSysType(c.graph, traitCall[1].info, tyString)
    result.info = traitCall.info
  of "arity":
    result = newIntNode(nkIntLit, operand.len - ord(operand.kind==tyProc))
    result.typ = newType(tyInt, c.idgen, context)
    result.info = traitCall.info
  of "genericHead":
    var arg = operand
    case arg.kind
    of tyGenericInst:
      result = getTypeDescNode(c, arg.base, operand.owner, traitCall.info)
    # of tySequence: # this doesn't work
    #   var resType = newType(tySequence, operand.owner)
    #   result = toNode(resType, traitCall.info) # doesn't work yet
    else:
      localError(c.config, traitCall.info, "expected generic type, got: type $2 of kind $1" % [arg.kind.toHumanStr, typeToString(operand)])
      result = newType(tyError, c.idgen, context).toNode(traitCall.info)
  of "stripGenericParams":
    result = uninstantiate(operand).toNode(traitCall.info)
  of "supportsCopyMem":
    result = newIntNodeT(toInt128(ord(supportsCopyMem(operand))), traitCall, c.idgen, c.graph)
  of "canFormCycles":
    result = newIntNodeT(toInt128(ord(types.canFormAcycle(c.graph, operand))), traitCall, c.idgen, c.graph)
  of "hasDefaultValue":
    result = newIntNodeT(toInt128(ord(not operand.requiresInit)), traitCall, c.idgen, c.graph)
  of "hasNonZeroDefault":
    # true if `default(T)` is not the all-zero bit pattern (field default values)
    let cond = defaultNodeField(c, traitCall[1], operand, false) != nil
    result = newIntNodeT(toInt128(ord(cond)), traitCall, c.idgen, c.graph)
  of "isNamedTuple":
    var operand = operand.skipTypes({tyGenericInst})
    let cond = operand.kind == tyTuple and operand.n != nil
    result = newIntNodeT(toInt128(ord(cond)), traitCall, c.idgen, c.graph)
  of "tupleLen":
    var operand = operand.skipTypes({tyGenericInst, tyAlias})
    assert operand.kind == tyTuple, $operand.kind
    result = newIntNodeT(toInt128(operand.len), traitCall, c.idgen, c.graph)
  of "distinctBase":
    var arg = operand.skipTypes(skippedTypes)
    let rec = semConstExpr(c, traitCall[2]).intVal != 0
    while true:
      let distinctArg = arg.skipTypes(skippedTypes + {tyGenericInst})
      if distinctArg.kind != tyDistinct:
        break
      arg = distinctArg.base.skipTypes(skippedTypes)
      if not rec: break
    result = getTypeDescNode(c, arg, operand.owner, traitCall.info)
  of "rangeBase":
    # return the base type of a range type
    var arg = operand.skipTypes({tyGenericInst})
    if arg.kind == tyRange:
      arg = arg.base
    result = getTypeDescNode(c, arg, operand.owner, traitCall.info)
  of "isCyclic":
    var operand = operand.skipTypes({tyGenericInst})
    let isCyclic = canFormAcycle(c.graph, operand)
    result = newIntNodeT(toInt128(ord(isCyclic)), traitCall, c.idgen, c.graph)
  else:
    localError(c.config, traitCall.info, "unknown trait: " & s)
    result = newNodeI(nkEmpty, traitCall.info)

proc semTypeTraits(c: PContext, n: PNode): PNode =
  checkMinSonsLen(n, 2, c.config)
  let t = n[1].typ
  internalAssert c.config, t != nil and t.skipTypes({tyAlias}).kind == tyTypeDesc
  if t.len > 0:
    # This is either a type known to sem or a typedesc
    # param to a regular proc (again, known at instantiation)
    result = evalTypeTrait(c, n, t, getCurrOwner(c))
  else:
    # a typedesc variable, pass unmodified to evals
    result = n

proc semOrd(c: PContext, n: PNode): PNode =
  result = n
  let parType = n[1].typ
  if isOrdinalType(parType, allowEnumWithHoles=true):
    discard
  else:
    localError(c.config, n.info, errOrdinalTypeExpected % typeToString(parType, preferDesc))
    result.typ = errorType(c)

proc semBindSym(c: PContext, n: PNode): PNode =
  result = copyNode(n)
  result.add(n[0])

  let sl = semConstExpr(c, n[1])
  if sl.kind notin {nkStrLit, nkRStrLit, nkTripleStrLit}:
    return localErrorNode(c, n, n[1].info, errStringLiteralExpected)

  let isMixin = semConstExpr(c, n[2])
  if isMixin.kind != nkIntLit or isMixin.intVal < 0 or
      isMixin.intVal > high(TSymChoiceRule).int:
    return localErrorNode(c, n, n[2].info, errConstExprExpected)

  let id = newIdentNode(getIdent(c.cache, sl.strVal), n.info)
  let s = qualifiedLookUp(c, id, {checkUndeclared})
  if s != nil:
    # we need to mark all symbols:
    var sc = symChoice(c, id, s, TSymChoiceRule(isMixin.intVal))
    if not (c.inStaticContext > 0 or getCurrOwner(c).isCompileTimeProc):
      # inside regular code, bindSym resolves to the sym-choice
      # nodes (see tinspectsymbol)
      return sc
    result.add(sc)
  else:
    errorUndeclaredIdentifier(c, n[1].info, sl.strVal)

proc opBindSym(c: PContext, scope: PScope, n: PNode, isMixin: int, info: PNode): PNode =
  if n.kind notin {nkStrLit, nkRStrLit, nkTripleStrLit, nkIdent}:
    return localErrorNode(c, n, info.info, errStringOrIdentNodeExpected)

  if isMixin < 0 or isMixin > high(TSymChoiceRule).int:
    return localErrorNode(c, n, info.info, errConstExprExpected)

  let id = if n.kind == nkIdent: n
    else: newIdentNode(getIdent(c.cache, n.strVal), info.info)

  let tmpScope = c.currentScope
  c.currentScope = scope
  let s = qualifiedLookUp(c, id, {checkUndeclared})
  if s != nil:
    # we need to mark all symbols:
    result = symChoice(c, id, s, TSymChoiceRule(isMixin))
  else:
    result = nil
    errorUndeclaredIdentifier(c, info.info, if n.kind == nkIdent: n.ident.s
      else: n.strVal)
  c.currentScope = tmpScope

proc semDynamicBindSym(c: PContext, n: PNode): PNode =
  # inside regular code, bindSym resolves to the sym-choice
  # nodes (see tinspectsymbol)
  if not (c.inStaticContext > 0 or getCurrOwner(c).isCompileTimeProc):
    return semBindSym(c, n)

  if c.graph.vm.isNil:
    setupGlobalCtx(c.module, c.graph, c.idgen)

  let
    vm = PCtx c.graph.vm
    # cache the current scope to
    # prevent it lost into oblivion
    scope = c.currentScope

  # cannot use this
  # vm.config.features.incl dynamicBindSym

  # The lookup runs in the scope of the call. A routine's AST can also run in
  # a process that did not sem check its module (IC): the call is identified by
  # its module and its number in the module (the node can be copied), and such
  # a process rebuilds the scopes of the module's calls from their
  # `bindSymScopeRecord` (`bindSymScopeFromRecord`).
  let site = c.bindSymScopes.len
  c.bindSymScopes.add scope
  vm.bindSymModules[c.module.position] =
    proc (site: int; name: PNode; rule: int; info: PNode): PNode =
      opBindSym(c, c.bindSymScopes[site], name, rule, info)

  result = copyNode(n)
  for x in n: result.add x
  result.add n # info node
  result.add newTree(nkPar, newSymNode(c.module, n.info),
                     newIntTypeNode(site, c.graph.getSysType(n.info, tyInt)))

proc bindSymScopeRecord*(c: PContext): tuple[imports: seq[PSym]; scopes: PNode] =
  ## The scopes of the dynamic `bindSym` calls of the module of `c`, for a
  ## process that did not sem check the module (`bindSymScopeFromRecord`):
  ## the modules it imports, and the scopes, nil if it has no such calls.
  ## They are taken when the module is complete, as another module that runs
  ## the calls in this process sees them:
  ## 0. the symbols of the top-level scope
  ## 1. the pure enum fields that need no qualification (`c.pureEnumFields`)
  ## 2. for each import, of the module `imports[i]`: `{.all.}`, the
  ##    `ImportMode`, the symbols of an `importSet`, the names of an
  ##    `importSet` or an `importExcept`
  ## 3. for each call, by its number: its local scopes, the innermost first
  result = (@[], nil)
  if c.bindSymScopes.len == 0: return
  proc byName(s: PSym): bool =
    # modules are never the result of a lookup by name
    s.kind notin {skModule, skPackage}
  proc symsOf(tab: TStrTable): PNode =
    result = newNode(nkBracket)
    for s in items(tab):
      if byName(s): result.add newSymNode(s, unknownLineInfo)
  var rec = newTree(nkStmtList, symsOf(c.topLevelScope.symbols), symsOf(c.pureEnumFields))
  var imports = newNode(nkBracket)
  for im in c.imports:
    var syms = newNode(nkBracket)
    var names = newNode(nkBracket)
    if im.mode != importAll:
      # the sets hold ids; of the names, only the module's own can change a lookup
      var seen = initIntSet()
      for s in modulegraphs.allSyms(c.graph, im.m):
        var inNames = false
        case im.mode
        of importAll: discard
        of importSet:
          if s.id in im.imported and byName(s): syms.add newSymNode(s, unknownLineInfo)
          inNames = s.name.id in im.importedNames
        of importExcept:
          inNames = s.name.id in im.exceptSet
        if inNames and not seen.containsOrIncl(s.name.id):
          names.add newStrNode(nkStrLit, s.name.s)
    # the module, not the alias that the import made for it
    let m = c.graph.getModule(FileIndex im.m.position)
    result.imports.add(if m != nil: m else: im.m)
    imports.add newTree(nkBracket,
      newIntNode(nkIntLit, ord(optImportHidden in im.m.options)),
      newIntNode(nkIntLit, ord(im.mode)), syms, names)
  rec.add imports
  var sites = newNode(nkBracket)
  for scope in c.bindSymScopes:
    var scopes = newNode(nkBracket)
    for local in localScopesFrom(c, scope):
      scopes.add symsOf(local.symbols)
    sites.add scopes
  rec.add sites
  result.scopes = rec

proc bindSymScopeFromRecord*(graph: ModuleGraph; module: PSym;
                             record: tuple[imports: seq[PSym]; scopes: PNode]): BindSymLookup =
  ## The dynamic `bindSym` calls of a `module` that this process did not sem
  ## check: their scopes rebuilt from the module's `bindSymScopeRecord`.
  let rec = record.scopes
  if rec.len != 4 or rec[2].len != record.imports.len:
    return proc (site: int; name: PNode; rule: int; info: PNode): PNode =
      localError(graph.config, info.info,
                 "dynamic 'bindSym': the scopes of module " & module.name.s & " are invalid")
      result = nil
  let c = newContext(graph, module)
  # the symbols that lookup creates (a symchoice's type, an `{.all.}` module)
  # belong to the module that runs the macro
  c.idgen = PCtx(graph.vm).idgen
  c.moduleScope = openScope(c)
  c.moduleScope.addSym(module)
  c.topLevelScope = openScope(c)
  for s in rec[0]: strTableAdd(c.topLevelScope.symbols, s.sym)
  for s in rec[1]: strTableAdd(c.pureEnumFields, s.sym)
  for i, it in rec[2]:
    # the imports as `addImport` left them; not `importAllSymbols` & co,
    # which record converters
    let m = if it[0].intVal != 0:
              importModuleAs(c, newIdentNode(record.imports[i].name, module.info),
                             record.imports[i], importHidden = true, trackUnusedImport = false)
            else: record.imports[i]
    case ImportMode(it[1].intVal)
    of importAll:
      c.imports.add ImportedModule(m: m, mode: importAll)
    of importSet:
      var im = ImportedModule(m: m, mode: importSet, imported: initIntSet(),
                              importedNames: initIntSet())
      for s in it[2]: im.imported.incl s.sym.id
      for x in it[3]: im.importedNames.incl getIdent(graph.cache, x.strVal).id
      c.imports.add im
    of importExcept:
      var im = ImportedModule(m: m, mode: importExcept, exceptSet: initIntSet())
      for x in it[3]: im.exceptSet.incl getIdent(graph.cache, x.strVal).id
      c.imports.add im
  var sites: seq[PScope] = @[]
  for scopes in rec[3]:
    var scope = c.topLevelScope
    for i in countdown(scopes.len-1, 0):
      scope = PScope(parent: scope, symbols: initStrTable(),
                     depthLevel: scope.depthLevel + 1)
      for s in scopes[i]: strTableAdd(scope.symbols, s.sym)
    sites.add scope
  result = proc (site: int; name: PNode; rule: int; info: PNode): PNode =
    c.idgen = PCtx(graph.vm).idgen
    if site >= sites.len:
      localError(graph.config, info.info,
                 "dynamic 'bindSym': no scope for call " & $site & " of module " & module.name.s)
      return nil
    opBindSym(c, sites[site], name, rule, info)

proc semShallowCopy(c: PContext, n: PNode, flags: TExprFlags): PNode

proc semOf(c: PContext, n: PNode): PNode =
  if n.len == 3:
    n[1] = semExprWithType(c, n[1])
    n[2] = semExprWithType(c, n[2], {efDetermineType})
    #restoreOldStyleType(n[1])
    #restoreOldStyleType(n[2])
    let a = skipTypes(n[1].typ, abstractPtrs)
    let b = skipTypes(n[2].typ, abstractPtrs)
    let x = skipTypes(n[1].typ, abstractPtrs-{tyTypeDesc})
    let y = skipTypes(n[2].typ, abstractPtrs-{tyTypeDesc})

    if x.kind == tyTypeDesc or y.kind != tyTypeDesc:
      localError(c.config, n.info, "'of' takes object types")
    elif b.kind != tyObject or a.kind != tyObject:
      localError(c.config, n.info, "'of' takes object types")
    else:
      let diff = inheritanceDiff(a, b)
      # | returns: 0 iff `a` == `b`
      # | returns: -x iff `a` is the x'th direct superclass of `b`
      # | returns: +x iff `a` is the x'th direct subclass of `b`
      # | returns: `maxint` iff `a` and `b` are not compatible at all
      if diff <= 0:
        # optimize to true:
        message(c.config, n.info, hintConditionAlwaysTrue, renderTree(n))
        result = newIntNode(nkIntLit, 1)
        result.info = n.info
        result.typ = getSysType(c.graph, n.info, tyBool)
        return result
      elif diff == high(int):
        if commonSuperclass(a, b) == nil:
          localError(c.config, n.info, "'$1' cannot be of this subtype" % typeToString(a))
        else:
          message(c.config, n.info, hintConditionAlwaysFalse, renderTree(n))
          result = newIntNode(nkIntLit, 0)
          result.info = n.info
          result.typ = getSysType(c.graph, n.info, tyBool)
  else:
    localError(c.config, n.info, "'of' takes 2 arguments")
  n.typ = getSysType(c.graph, n.info, tyBool)
  result = n

proc semUnown(c: PContext; n: PNode): PNode =
  proc unownedType(c: PContext; t: PType): PType =
    case t.kind
    of tyTuple:
      var elems = newSeq[PType](t.len)
      var someChange = false
      for i in 0..<t.len:
        elems[i] = unownedType(c, t[i])
        if elems[i] != t[i]: someChange = true
      if someChange:
        result = newType(tyTuple, c.idgen, t.owner)
        # we have to use 'rawAddSon' here so that type flags are
        # properly computed:
        for e in elems: result.rawAddSon(e)
      else:
        result = t
    of tyOwned: result = t.elementType
    of tySequence, tyOpenArray, tyArray, tyVarargs, tyVar, tyLent,
       tyGenericInst, tyAlias:
      let b = unownedType(c, t[^1])
      if b != t[^1]:
        result = copyType(t, c.idgen, t.owner)
        copyTypeProps(c.graph, c.idgen.module, result, t)

        result[^1] = b
        result.excl tfHasOwned
      else:
        result = t
    else:
      result = t

  result = copyTree(n[1])
  result.typ = unownedType(c, result.typ)
  # little hack for injectdestructors.nim (see bug #11350):
  #result[0].typ = nil

proc turnFinalizerIntoDestructor(c: PContext; orig: PSym; info: TLineInfo): PSym =
  # We need to do 2 things: Replace n.typ which is a 'ref T' by a 'var T' type.
  # Replace nkDerefExpr by nkHiddenDeref
  # nkDeref is for 'ref T':  x[].field
  # nkHiddenDeref is for 'var T': x<hidden deref [] here>.field
  proc transform(c: PContext; n: PNode; old, fresh: PType; oldParam, newParam: PSym): PNode =
    if n == nil: return nil # incomplete AST after an error under `nim check`
    result = shallowCopy(n)
    if sameTypeOrNil(n.typ, old):
      result.typ = fresh
    if n.kind == nkSym and n.sym == oldParam:
      result.sym = newParam
    for i in 0 ..< safeLen(n):
      result[i] = transform(c, n[i], old, fresh, oldParam, newParam)
    #if n.kind == nkDerefExpr and sameType(n[0].typ, old):
    #  result =

  result = copySym(orig, c.idgen)
  result.info = info
  result.incl sfFromGeneric
  setOwner(result, orig)
  let origParamType = orig.typ.firstParamType
  let newParamType = makeVarType(result, origParamType.skipTypes(abstractPtrs), c.idgen)
  let oldParam = orig.typ.n[1].sym
  let newParam = newSym(skParam, oldParam.name, c.idgen, result, result.info)
  newParam.typ = newParamType
  # proc body:
  result.ast = transform(c, orig.ast, origParamType, newParamType, oldParam, newParam)
  # proc signature:
  result.typ = newProcType(result.info, c.idgen, result)
  result.typ.addParam newParam
  # `transform` only rewrites the PARAMETER, so the copied AST still names `orig`
  # at `namePos`. Make the definition name itself, the invariant every other
  # routine AST keeps: the NIF writer re-derives a routine's serialized AST from
  # `ast[namePos].sym.ast` (ast2nif's `nkProcDef` branch), so a stale name node
  # made this proc serialize `orig`'s body — whose parameter belongs to `orig`.
  # Lambda lifting then saw the body's parameter as a variable captured from
  # another proc and aborted with "internal error: environment misses: x".
  if result.ast != nil and result.ast.safeLen > namePos:
    result.ast[namePos] = newSymNode(result, result.info)

proc semQuantifier(c: PContext; n: PNode): PNode =
  checkSonsLen(n, 2, c.config)
  openScope(c)
  result = newNodeIT(n.kind, n.info, n.typ)
  result.add n[0]
  let args = n[1]
  assert args.kind == nkArgList
  for i in 0..args.len-2:
    let it = args[i]
    var valid = false
    if it.kind == nkInfix:
      let op = considerQuotedIdent(c, it[0])
      if op.id == ord(wIn):
        let v = newSymS(skForVar, it[1], c)
        styleCheckDef(c, v)
        onDef(it[1].info, v)
        let domain = semExprWithType(c, it[2], {efWantIterator})
        v.typ = domain.typ
        valid = true
        addDecl(c, v)
        result.add newTree(nkInfix, it[0], newSymNode(v), domain)
    if not valid:
      localError(c.config, n.info, "<quantifier> 'in' <range> expected")
  result.add forceBool(c, semExprWithType(c, args[^1]))
  closeScope(c)

proc semOld(c: PContext; n: PNode): PNode =
  if n[1].kind == nkHiddenDeref:
    n[1] = n[1][0]
  if n[1].kind != nkSym or n[1].sym.kind != skParam:
    localError(c.config, n[1].info, "'old' takes a parameter name")
  elif n[1].sym.owner != getCurrOwner(c):
    localError(c.config, n[1].info, n[1].sym.name.s & " does not belong to " & getCurrOwner(c).name.s)
  result = n

proc semNewFinalize(c: PContext; n: PNode): PNode =
  # Make sure the finalizer procedure refers to a procedure
  if n[^1].kind == nkSym and n[^1].sym.kind notin {skProc, skFunc}:
    localError(c.config, n.info, "finalizer must be a direct reference to a proc")
  elif optTinyRtti in c.config.globalOptions:
    let nfin = skipConvCastAndClosure(n[^1])
    let fin = case nfin.kind
      of nkSym: nfin.sym
      of nkLambda, nkDo: nfin[namePos].sym
      else:
        localError(c.config, n.info, "finalizer must be a direct reference to a proc")
        nil
    if fin != nil:
      if fin.kind notin {skProc, skFunc}:
        # calling convention is checked in codegen
        localError(c.config, n.info, "finalizer must be a direct reference to a proc")

      # check if we converted this finalizer into a destructor already:
      let t = whereToBindTypeHook(c, fin.typ.firstParamType.skipTypes(abstractInst+{tyRef}))
      if t != nil and getAttachedOp(c.graph, t, attachedDestructor) != nil and
          getAttachedOp(c.graph, t, attachedDestructor).owner == fin:
        discard "already turned this one into a finalizer"
      else:
        if fin.instantiatedFrom != nil and fin.instantiatedFrom != fin.owner: #undo move
          setOwner(fin, fin.instantiatedFrom)

        if fin.typ[1].skipTypes(abstractInst).kind != tyRef:
          bindTypeHook(c, fin, n, attachedDestructor)
        else:
          let wrapperSym = newSym(skProc, getIdent(c.graph.cache, fin.name.s & "FinalizerWrapper"), c.idgen, fin.owner, fin.info)
          let selfSymNode = newSymNode(copySym(fin.ast[paramsPos][1][0].sym, c.idgen))
          selfSymNode.typ = fin.typ.firstParamType
          wrapperSym.flagsImpl.incl sfUsed

          let wrapper = c.semExpr(c, newProcNode(nkProcDef, fin.info, body = newTree(nkCall, newSymNode(fin), selfSymNode),
            params = nkFormalParams.newTree(c.graph.emptyNode,
                    newTree(nkIdentDefs, selfSymNode, newNodeIT(nkType,
                    fin.ast[paramsPos][1][1].info, fin.typ.firstParamType), c.graph.emptyNode)
                    ),
            name = newSymNode(wrapperSym), pattern = fin.ast[patternPos],
            genericParams = fin.ast[genericParamsPos], pragmas = fin.ast[pragmasPos], exceptions = fin.ast[miscPos]), {})

          var transFormedSym = turnFinalizerIntoDestructor(c, wrapperSym, wrapper.info)
          setOwner(transFormedSym, fin)
          if c.config.backend == backendCpp or sfCompileToCpp in c.module.flags:
            let origParamType = transFormedSym.ast[bodyPos][1].typ
            let selfSymbolType = makePtrType(c, origParamType.skipTypes(abstractPtrs))
            let selfPtr = newNodeI(nkHiddenAddr, transFormedSym.ast[bodyPos][1].info)
            selfPtr.add transFormedSym.ast[bodyPos][1]
            selfPtr.typ = selfSymbolType
            transFormedSym.ast[bodyPos][1] = c.semExpr(c, selfPtr)
          bindTypeHook(c, transFormedSym, n, attachedDestructor)
  result = addDefaultFieldForNew(c, n)

proc semPrivateAccess(c: PContext, n: PNode): PNode =
  let t = n[1].typ.elementType.toObjectFromRefPtrGeneric
  if t.kind == tyObject:
    assert t.sym != nil
    c.currentScope.allowPrivateAccess.add t.sym
  result = newNodeIT(nkEmpty, n.info, getSysType(c.graph, n.info, tyVoid))

proc checkDefault(c: PContext, n: PNode): PNode =
  result = n
  c.config.internalAssert result[1].typ.kind == tyTypeDesc
  let constructed = result[1].typ.base
  if constructed.requiresInit:
    message(c.config, n.info, warnUnsafeDefault, typeToString(constructed))

proc isEmptyOrNone(t: PType, closure: RootRef): bool =
  result = t.kind in {tyEmpty, tyNone}

proc checkSizeOfType(c: PContext; n: PNode) =
  ## Reports a `sizeof`/`alignof` call that could not be folded and whose
  ## type has no layout: the backend cannot generate code for unbound
  ## generic parameters, type classes or the `empty` type of `[]` (#22431).
  ## Inside generic bodies the type is only known after instantiation.
  if c.inGenericContext == 0:
    let t = n[1].typ.skipTypes({tyTypeDesc, tyStatic})
    if t.containsGenericType or iterOverType(t, isEmptyOrNone, nil):
      localError(c.config, n.info, "cannot evaluate '$1' of a non concrete type: '$2'" %
        [n[0].sym.name.s, typeToString(t)])

proc magicsAfterOverloadResolution(c: PContext, n: PNode,
                                   flags: TExprFlags; expectedType: PType = nil): PNode =
  ## This is the preferred code point to implement magics.
  ## ``c`` the current module, a symbol table to a very good approximation
  ## ``n`` the ast like it would be passed to a real macro
  ## ``flags`` Some flags for more contextual information on how the
  ## "macro" is calld.

  case n[0].sym.magic
  of mAddr:
    checkSonsLen(n, 2, c.config)
    result = semAddr(c, n[1])
  of mTypeOf:
    result = semTypeOf(c, n)
  of mSizeOf:
    result = foldSizeOf(c.config, n, n)
    if result == n: checkSizeOfType(c, n)
  of mAlignOf:
    result = foldAlignOf(c.config, n, n)
    if result == n: checkSizeOfType(c, n)
  of mOffsetOf:
    result = foldOffsetOf(c.config, n, n)
  of mArrGet:
    result = semArrGet(c, n, flags)
  of mArrPut:
    result = semArrPut(c, n, flags)
  of mAsgn:
    case n[0].sym.name.s
    of "=", "=copy":
      result = replaceHookMagic(c, n, attachedAsgn)
    of "=sink":
      result = replaceHookMagic(c, n, attachedSink)
    else:
      result = semShallowCopy(c, n, flags)
  of mIsPartOf: result = semIsPartOf(c, n, flags)
  of mTypeTrait: result = semTypeTraits(c, n)
  of mAstToStr:
    result = newStrNodeT(renderTree(n[1], {renderNoComments}), n, c.graph)
    result.typ = getSysType(c.graph, n.info, tyString)
  of mInstantiationInfo: result = semInstantiationInfo(c, n)
  of mOrd: result = semOrd(c, n)
  of mOf: result = semOf(c, n)
  of mHigh, mLow: result = semLowHigh(c, n, n[0].sym.magic)
  of mShallowCopy: result = semShallowCopy(c, n, flags)
  of mNBindSym:
    if dynamicBindSym notin c.features:
      result = semBindSym(c, n)
    else:
      result = semDynamicBindSym(c, n)
  of mProcCall:
    result = n
    result.typ = n[1].typ
  of mDotDot:
    result = n
  of mPlugin:
    let plugin = getPlugin(c.cache, n[0].sym)
    if plugin.isNil:
      localError(c.config, n.info, "cannot find plugin " & n[0].sym.name.s)
      result = n
    else:
      result = plugin(c, n)
  of mNew:
    if n[0].sym.name.s == "unsafeNew": # special case for unsafeNew
      result = n
    else:
      result = addDefaultFieldForNew(c, n)
  of mNewFinalize:
    result = semNewFinalize(c, n)
  of mDestroy:
    result = replaceHookMagic(c, n, attachedDestructor)
  of mTrace:
    result = replaceHookMagic(c, n, attachedTrace)
  of mDup:
    result = replaceHookMagic(c, n, attachedDup)
  of mWasMoved:
    result = replaceHookMagic(c, n, attachedWasMoved)
  of mUnown:
    result = semUnown(c, n)
  of mExists, mForall:
    result = semQuantifier(c, n)
  of mOld:
    result = semOld(c, n)
  of mSetLengthSeq, mSetLengthSeqUninit:
    result = n
    let seqType = result[1].typ.skipTypes({tyPtr, tyRef, # in case we had auto-dereferencing
                                           tyVar, tyGenericInst, tyOwned, tySink,
                                           tyAlias, tyUserTypeClassInst})
    if seqType.kind == tySequence and seqType.base.requiresInit:
      message(c.config, n.info, warnUnsafeSetLen, typeToString(seqType.base))
  of mDefault:
    result = checkDefault(c, n)
    let typ = result[^1].typ.skipTypes({tyTypeDesc})
    let defaultExpr = defaultNodeField(c, result[^1], typ, false)
    if defaultExpr != nil:
      result = defaultExpr
  of mZeroDefault:
    result = checkDefault(c, n)
  of mIsolate:
    if not checkIsolate(n[1]):
      localError(c.config, n.info, "expression cannot be isolated: " & $n[1])
    result = n
  of mPrivateAccess:
    result = semPrivateAccess(c, n)
  of mArrToSeq:
    result = n
    if result.typ != nil and expectedType != nil and result.typ.kind == tySequence and
        expectedType.kind == tySequence and result.typ.elementType.kind == tyEmpty:
      result.typ = expectedType # type inference for empty sequence # bug #21377
  of mEnsureMove:
    result = n
    if n[1].kind in {nkStmtListExpr, nkBlockExpr,
              nkIfExpr, nkCaseStmt, nkTryStmt}:
      localError(c.config, n.info, "Nested expressions cannot be moved: '" & $n[1] & "'")
  of mMove:
    result = n
    if isCursor(n[1]):
      localError(c.config, n.info, errFailedMove,
        "cannot move cursor '" & $n[1] & "'; a cursor does not own its value")
  else:
    result = n
