import sem, cgen, modulegraphs, ast, llstream, parser, msgs,
       lineinfos, reorder, options, semdata, cgendata, modules, pathutils,
       packages, syntaxes, depends, vm, pragmas, idents, lookups, wordrecg, modulepaths,
       liftdestructors, nifgen

when not defined(nimKochBootstrap):
  import vmdef
  import ast2nif
  import nifstreams
  import "../dist/nimony/src/lib" / bitabs

import pipelineutils
import icprof

import ../dist/checksums/src/checksums/sha1

when not defined(leanCompiler):
  import jsgen, docgen2

import std/[syncio, objectdollar, assertions, tables, strutils, strtabs, sets, intsets]
import renderer
import transf, injectdestructors, astalgo
import ic/replayer

proc setPipeLinePass*(graph: ModuleGraph; pass: PipelinePass) =
  graph.pipelinePass = pass

proc processPipeline(graph: ModuleGraph; semNode: PNode; bModule: PPassContext): PNode =
  case graph.pipelinePass
  of CgenPass:
    result = semNode
    if bModule != nil:
      genTopLevelStmt(BModule(bModule), result)
  of NifgenPass:
    result = semNode
    if bModule != nil:
      genTopLevelNif(bModule, result)
  of JSgenPass:
    when not defined(leanCompiler):
      result = processJSCodeGen(bModule, semNode)
    else:
      result = nil
  of GenDependPass:
    result = addDotDependency(bModule, semNode)
  of SemPass:
    # Return the semantic node for cmdM (NIF generation needs it)
    # For regular check, we don't need the result
    if graph.config.cmd == cmdM:
      result = semNode
    else:
      result = graph.emptyNode
  of Docgen2Pass, Docgen2TexPass:
    when not defined(leanCompiler):
      result = processNode(bModule, semNode)
    else:
      result = nil
  of Docgen2JsonPass:
    when not defined(leanCompiler):
      result = processNodeJson(bModule, semNode)
    else:
      result = nil
  of EvalPass, InterpreterPass:
    result = interpreterCode(bModule, semNode)
  of NonePass:
    raiseAssert "use setPipeLinePass to set a proper PipelinePass"

proc processImplicitImports*(graph: ModuleGraph; implicits: seq[string], nodeKind: TNodeKind,
                             m: PSym, ctx: PContext, bModule: PPassContext, idgen: IdGenerator;
                             topLevelStmts: PNode) =
  # XXX fixme this should actually be relative to the config file!
  let relativeTo = toFullPath(graph.config, m.info)
  for module in items(implicits):
    # implicit imports should not lead to a module importing itself
    if m.position != resolveMod(graph.config, module, relativeTo).int32:
      var importStmt = newNodeI(nodeKind, m.info)
      var str = newStrNode(nkStrLit, module)
      str.info = m.info
      importStmt.add str
      message(graph.config, importStmt.info, hintProcessingStmt, $idgen[])
      let semNode = semWithPContext(ctx, importStmt)
      if semNode == nil:
        break
      let top = processPipeline(graph, semNode, bModule)
      if top == nil:
        break
      if topLevelStmts != nil:
        topLevelStmts.add top

proc prePassPragma(c: PContext; s: PNode) =
  var key = if s.kind in nkPragmaCallKinds and s.len > 1: s[0] else: s
  if key.kind in {nkBracketExpr, nkCast} or key.kind notin nkIdentKinds:
    return
  let ident = whichKeyword(considerQuotedIdent(c, key))
  case ident
  of wReorder:
    pragmaNoForward(c, s, flag = sfReorder)
  of wExperimental:
    if isTopLevel(c) and s.kind in nkPragmaCallKinds and s.len == 2:
      let name = c.semConstExpr(c, s[1])
      case name.kind
      of nkStrLit, nkRStrLit, nkTripleStrLit:
        try:
          let feature = parseEnum[Feature](name.strVal)
          if feature == codeReordering:
            c.features.incl feature
            c.module.incl sfReorder
        except ValueError:
          discard
      else:
        discard
  else:
    discard

proc prePass*(c: PContext; n: PNode) =
  for son in n:
    if son.kind == nkPragma:
      for s in son:
        try:
          prePassPragma(c, s)
        except ERecoverableError:
          discard "already reported, `nim check` goes on (#8799)"

proc setupBackend(graph: ModuleGraph; module: PSym; idgen: IdGenerator): PPassContext =
  result =
    case graph.pipelinePass
    of CgenPass:
      setupCgen(graph, module, idgen)
    of JSgenPass:
      when not defined(leanCompiler):
        setupJSgen(graph, module, idgen)
      else:
        nil
    of EvalPass, InterpreterPass:
      setupEvalGen(graph, module, idgen)
    of GenDependPass:
      setupDependPass(graph, module, idgen)
    of Docgen2Pass:
      when not defined(leanCompiler):
        openHtml(graph, module, idgen)
      else:
        nil
    of Docgen2TexPass:
      when not defined(leanCompiler):
        openTex(graph, module, idgen)
      else:
        nil
    of Docgen2JsonPass:
      when not defined(leanCompiler):
        openJson(graph, module, idgen)
      else:
        nil
    of SemPass:
      nil
    of NifgenPass:
      setupNifgen(graph, module, idgen)
    of NonePass:
      raiseAssert "use setPipeLinePass to set a proper PipelinePass"

proc newTopLevelStmts(graph: ModuleGraph; module: PSym): PNode =
  result =
    if {optCompress, optGenBif} * graph.config.globalOptions != {} or
        graph.config.cmd == cmdM:
      newNodeI(nkStmtList, module.info)
    else:
      nil

proc finishPipelineModule(graph: ModuleGraph; module: PSym; idgen: IdGenerator;
                          ctx: PContext; bModule: PPassContext; topLevelStmts: PNode) =
  let finalNode = closePContext(graph, ctx, nil)
  case graph.pipelinePass
  of CgenPass:
    if bModule != nil:
      let m = BModule(bModule)
      finalCodegenActions(graph, m, finalNode)
      if graph.dispatchers.len > 0:
        let ctx = preparePContext(graph, module, idgen)
        for disp in getDispatchers(graph):
          let retTyp = disp.typ.returnType
          if retTyp != nil:
            # TODO: properly semcheck the code of dispatcher?
            createTypeBoundOps(graph, ctx, retTyp, disp.ast.info, idgen)
          genProcLvl3(m, disp)
        discard closePContext(graph, ctx, nil)
  of JSgenPass:
    when not defined(leanCompiler):
      discard finalJSCodeGen(graph, bModule, finalNode)
  of EvalPass, InterpreterPass:
    discard interpreterCode(bModule, finalNode)
  of SemPass, GenDependPass:
    discard
  of Docgen2Pass, Docgen2TexPass:
    when not defined(leanCompiler):
      discard closeDoc(graph, bModule, finalNode)
  of Docgen2JsonPass:
    when not defined(leanCompiler):
      discard closeJson(graph, bModule, finalNode)
  of NifgenPass:
    closeNif(graph, bModule, finalNode)
  of NonePass:
    raiseAssert "use setPipeLinePass to set a proper PipelinePass"

  when not defined(nimKochBootstrap):
    # For cmdM: only write NIF for the main module, not for imported modules
    # (imported modules should be loaded from existing NIF files). Members of the
    # current strongly-connected import group (`--icGroup`) are the exception:
    # they are compiled from source here, so each must write its own NIF.
    let shouldWriteNif =
      if graph.config.errorCounter > 0:
        # Never persist an artifact built from erroneous AST. `nim m` does exit
        # non-zero, but its outputs would still land on disk NEWER than their
        # inputs, so nifmake sees the rule as satisfied on the next run: the
        # build then "succeeds" from a poisoned NIF — a silently wrong binary,
        # or an internal error once codegen meets an `nkError` body. Leaving the
        # outputs missing keeps the rule dirty so it re-fires and re-reports.
        false
      elif graph.config.ideActive:
        # nimsuggest (cmdM): persist NIF for cleanly-compiled, SAVED modules so
        # later queries load them instead of recompiling. Never persist the
        # actively edited buffer (it may hold unsaved/incomplete code) nor a
        # module that failed to compile — that would poison the cache.
        graph.config.cmd == cmdM and graph.config.errorCounter == 0 and
          graph.config.m.fileInfos[module.position].dirtyFile.isEmpty
      else:
        ({optCompress, optGenBif} * graph.config.globalOptions != {}) or
        (graph.config.cmd == cmdM and
         (sfMainModule in module.flags or
          (graph.config.icGroup.len > 0 and
           toFullPath(graph.config, module.position.FileIndex) in graph.config.icGroup)))
    if shouldWriteNif and not graph.config.isDefined("nimscript"):
      topLevelStmts.add finalNode
      # Collect replay actions from both pragma computations and VM state diff
      var replayActions: seq[PNode] = @[]
      # Get pragma-recorded replay actions (compile, link, passC, passL, etc.)
      if graph.nifReplayActions.hasKey(module.position.int32):
        replayActions.add graph.nifReplayActions[module.position.int32]
      # Also get VM state diff (macro cache operations)
      if graph.vm != nil:
        for (m, n) in PCtx(graph.vm).vmstateDiff:
          if m == module:
            replayActions.add n

      # NeedsImpl edge recording: which modules' bodies this process consumed
      # at compile time (VM/getImpl). For an --icGroup cycle every member gets
      # the union; intra-group entries are filtered by the writer.
      var implDeps: seq[int] = @[]
      for id in graph.icImplDeps: implDeps.add id
      # Generic-instance OFFERS: every instance THIS module created, so a
      # consumer reuses it rather than re-instantiating in its own scope (which
      # cannot see symbols visible only at the generic's definition site — e.g.
      # a distinct type's `==`). See ast2nif.writeNifModule / moduleFromNifFile.
      var genericOffers: seq[tuple[generic, inst: PSym;
                                   concreteTypes: seq[PType]; genericParamsCount: int]] = @[]
      for genItemId, instList in graph.procInstCache:
        for inst in instList:
          if inst.sym != nil and inst.sym.itemId.module == module.position and
              inst.sym.instantiatedFrom != nil and inst.compilesId == 0:
            # `concreteTypes` is pre-sized to `paramsLen+gp.len`; a tail slot can
            # stay nil (e.g. fewer materialized params than `paramsLen`). Such an
            # offer can't be serialized — skip it (the consumer re-instantiates,
            # the prior behaviour) rather than emit a nil type reference.
            var hasNil = false
            for ct in inst.concreteTypes:
              if ct == nil: hasNil = true; break
            if not hasNil:
              genericOffers.add (inst.sym.instantiatedFrom, inst.sym,
                                 inst.concreteTypes, inst.genericParamsCount)
      # Generic TYPE-instance OFFERS: every `tyGenericInst` THIS module created,
      # so a consumer reuses its baked structure (array bounds etc.) rather than
      # re-instantiating with a scope-divergent bound. See ast2nif.writeNifModule.
      var typeOffers: seq[tuple[generic: PSym; inst: PType]] = @[]
      for genItemId, instList in graph.typeInstCache:
        for inst in instList:
          if inst != nil and inst.itemId.module == module.position and
              inst.kidsLen > 0 and inst[0] != nil and
              inst[0].kind == tyGenericBody and inst[0].sym != nil:
            typeOffers.add (inst[0].sym, inst)
      # The module's REAL resolved direct imports (incl. macro/template-generated
      # ones with no surviving syntactic node). Passed to writeNifModule so the
      # NIF `deps` section is complete (the backend closure walk needs it), and
      # reused below for the `.s.deps` sidecar (frontend graph re-derivation).
      let resolvedImportDeps = graph.importDeps.getOrDefault(module.position.FileIndex, @[])
      # The frontend's highest used itemId (max of the sym and type counters):
      # the backend seeds its id minting ABOVE this so closure envs / RTTI hooks
      # never share a `toId` with a frontend sym/type. See ast2nif `(unusedid)`.
      let firstUnusedId = max(idgen.symId, idgen.typeId)
      var expansions: seq[(PSym, TLineInfo)] = @[]
      discard graph.nifExpansions.take(module.position.int32, expansions)
      # The module symbol's own backend-relevant flags. `sfInjectDestructors` is
      # set by sempass2 when the module's TOP-LEVEL statements need the
      # destructor pass; `moduleFromNifFile` builds a fresh module PSym, so
      # without persisting it `cgen.genTopLevelStmt` skipped
      # `injectDestructorCalls` and top-level locals were never destroyed.
      let moduleFlags =
        if sfInjectDestructors in module.flags: ModFlagInjectDestructors else: 0'i32
      timed tWriteNif:
        writeNifModule(graph.config, module.position.int32, topLevelStmts, graph.opsLog,
                       replayActions, implDeps,
                       genericOffers, typeOffers, resolvedImportDeps, firstUnusedId,
                       expansions, moduleFlags,
                       reexportedLocalSyms(graph, module),
                       orderedInterface(graph, module),
                       orderedInterface(graph, module, hidden = true))
      # The module's REAL direct imports (incl. macro-generated) for `nim ic`'s
      # graph re-derivation; see ast2nif.writeSemDeps / semdata.addImportFileDep.
      var semDepPaths: seq[string] = @[]
      for f in resolvedImportDeps:
        semDepPaths.add toFullPath(graph.config, f)
      writeSemDeps(graph.config, module.position.int32, semDepPaths)

proc withoutCyclicPragma(n: PNode; cyclic: var bool): PNode =
  ## The module path of an import, without its pragmas. Like
  ## `importer.splitPragmas`, but it leaves `n` alone: the pragma of
  ## `dir/m {.cyclic.}` belongs to the last part of the path.
  if n.kind == nkPragmaExpr and n.len == 2 and n[1].kind == nkPragma:
    for p in n[1]:
      if p.kind == nkIdent and whichKeyword(p.ident) == wCyclic: cyclic = true
    result = n[0]
  elif n.kind in {nkInfix, nkPrefix} and n.len > 0:
    result = copyTree(n)
    result[^1] = withoutCyclicPragma(n[^1], cyclic)
  else:
    result = n

proc cyclicImportTarget(c: PContext; x: PNode; result: var seq[FileIndex]) =
  var x = x
  var cyclic = false
  if x.kind == nkInfix and x.len == 3 and x[0].kind == nkIdent and
      x[0].ident.s == "as":
    discard withoutCyclicPragma(x[2], cyclic) # `m as alias {.cyclic.}`
    x = x[1] # `m {.cyclic.} as alias`
  let path = withoutCyclicPragma(x, cyclic)
  if cyclic:
    let f = checkModuleName(c.config, path, doLocalError = false)
    if f != InvalidFileIdx and f != c.module.fileIdx:
      result.add f

proc cyclicImportTargets(c: PContext; n: PNode): seq[FileIndex] =
  ## The modules that `n`'s top-level `import m {.cyclic.}` statements refer to.
  ## Only these are considered for a cycle group; an `import` produced by a
  ## macro or nested in a `when` is checked in order like any other statement.
  result = @[]
  for it in n:
    case it.kind
    of nkImportStmt:
      for x in it:
        if x.kind in {nkInfix, nkPrefix} and x[^1].kind == nkBracket:
          # `dir/[a {.cyclic.}, b as c]`, see `importer.evalImport`:
          var imp = copyNode(x)
          for i in 0..<x.len-1: imp.add x[i]
          imp.add newNode(nkEmpty)
          for y in x[^1]:
            if y.kind == nkInfix and y.len == 3 and y[0].kind == nkIdent and
                y[0].ident.s == "as":
              imp[^1] = y[1]
              cyclicImportTarget(c, newTreeI(nkInfix, y.info, y[0], imp, y[2]), result)
            else:
              imp[^1] = y
              cyclicImportTarget(c, imp, result)
        else:
          cyclicImportTarget(c, x, result)
    of nkFromStmt, nkImportExceptStmt:
      if it.len > 0: cyclicImportTarget(c, it[0], result)
    else: discard

type
  CycleMember = object
    module: PSym
    idgen: IdGenerator
    ctx: PContext
    bModule: PPassContext
    code: PNode
    topLevelStmts: PNode
    options: TOptions
    notes, warningAsErrors: TNoteKinds
      # like `options`: the module's `{.warning[X]: off.}` and the like
      # survive the phases of the other modules

proc parseModuleFile(graph: ModuleGraph; fileIdx: FileIndex): PNode =
  result = newNodeI(nkStmtList, newLineInfo(fileIdx, 1, 1))
  let filename = toFullPathConsiderDirty(graph.config, fileIdx)
  let s = llStreamOpen(filename, fmRead)
  if s == nil:
    rawMessage(graph.config, errCannotOpenFile, filename.string)
    return
  var p: Parser = default(Parser)
  syntaxes.openParser(p, fileIdx, s, graph.cache, graph.config)
  checkFirstLineIndentation(p)
  while true:
    let n = parseTopLevelStmt(p)
    if n.kind == nkEmpty: break
    result.add n
  closeParser(p)

proc openCycleMember(graph: ModuleGraph; fileIdx: FileIndex; fromModule: PSym): CycleMember =
  ## Like the start of `processPipelineModuleImpl`: the module of a cycle group
  ## gets its context and backend, but sem only runs once the whole group is known.
  let module = newModule(graph, fileIdx)
  if fileIdx == graph.config.projectMainIdx2: module.incl sfMainModule
  onProcessing(graph, fileIdx, "import", fromModule = fromModule)
  let path = toFullPath(graph.config, fileIdx)
  if fileExists(AbsoluteFile path):
    graph.cachedFiles[path] = $secureHashFile(path)
  graph.addDep(fromModule, fileIdx)
  prepareConfigNotes(graph, module)
  let idgen = idGeneratorFromModule(module)
  result = CycleMember(module: module, idgen: idgen,
    ctx: preparePContext(graph, module, idgen),
    bModule: setupBackend(graph, module, idgen),
    topLevelStmts: newTopLevelStmts(graph, module),
    options: graph.config.options)
  if not belongsToStdlib(graph, module):
    processImplicitImports graph, graph.config.implicitImports, nkImportStmt, module,
      result.ctx, result.bModule, idgen, result.topLevelStmts
    processImplicitImports graph, graph.config.implicitIncludes, nkIncludeStmt, module,
      result.ctx, result.bModule, idgen, result.topLevelStmts
  result.code = parseModuleFile(graph, fileIdx)
  prePass(result.ctx, result.code)
  if sfReorder in module.flags or codeReordering in graph.config.features:
    result.code = reorder(graph, result.code, module)
  result.notes = graph.config.notes
  result.warningAsErrors = graph.config.warningAsErrors

proc lowerRoutineForCheck(graph: ModuleGraph; idgen: IdGenerator; s: PSym)

proc lowerReferencedForCheck(graph: ModuleGraph; idgen: IdGenerator; n: PNode) =
  ## The backends generate a routine when the lowered code of another one refers
  ## to it, and only then. Follow the references the same way, across modules
  ## (`nifbackend.setNestedClosureBodies` does it for nested routines in the
  ## per-module IC backend). A definition is not a reference: its routine is
  ## lowered when something refers to it.
  if n == nil: return
  case n.kind
  of nkProcDef, nkFuncDef, nkMethodDef, nkConverterDef, nkIteratorDef,
      nkTemplateDef, nkMacroDef:
    discard "not a reference"
  of nkSym:
    let s = n.sym
    if s != nil and s.kind in routineKinds:
      if sfDispatcher in s.flags:
        # a call of a method: the dispatcher refers to every method of its group
        for entry in graph.methods:
          if entry.dispatcher == s:
            for m in entry.methods:
              if m != nil: lowerRoutineForCheck(graph, idgen, m)
      else:
        lowerRoutineForCheck(graph, idgen, s)
  else:
    for i in 0..<n.safeLen:
      lowerReferencedForCheck(graph, idgen, n[i])

proc lowerRoutineForCheck(graph: ModuleGraph; idgen: IdGenerator; s: PSym) =
  ## What `cgen.genProcLvl3` and `jsgen.genProc` do with a routine before they
  ## emit it: lambda lifting, `transf` and, when sempass2 asked for it, the
  ## destructor injection. Only their errors matter: the lowered body is kept
  ## to find the routines it refers to. The routines of the standard library are
  ## left alone, as is a routine that was lowered already, by whichever module
  ## got to it first.
  if not isConcreteRoutine(s) or belongsToStdlib(graph, getModule(s)) or
      graph.checkLowered.containsOrIncl(s.id):
    return
  var body = transformBody(graph, idgen, s, {})
  if sfInjectDestructors in s.flags:
    body = injectDestructorCalls(graph, idgen, s, body)
  lowerReferencedForCheck(graph, idgen, body)

proc semErrors(graph: ModuleGraph): int =
  ## Errors reported so far, those of `checkLowering` excluded.
  graph.config.errorCounter - graph.checkLoweringErrors

proc checkLowering(graph: ModuleGraph; idgen: IdGenerator; module: PSym; n: PNode) =
  ## `nim c` reports some errors only when it lowers a routine for the backend:
  ## lambda lifting rejects an illegal capture, `injectDestructorCalls` an
  ## unavailable `=copy`. `nim check` lowers the routines that `nim c` would
  ## generate, starting from the top level of `module`, so that it reports them
  ## as well; a routine that nothing refers to is left alone, as in `nim c`.
  ## `nim c` runs no backend after a type error, and the AST that type checking
  ## leaves behind is not fit for lowering: nothing is lowered once a type error
  ## was reported. nimsuggest also runs as `cmdCheck`, but it goes on after an
  ## error without counting it, on code that is being edited, and it runs often:
  ## it does not lower.
  if graph.config.cmd != cmdCheck or graph.config.ideActive or
      semErrors(graph) != 0 or belongsToStdlib(graph, module):
    return
  let errorsBefore = graph.config.errorCounter
  var top = transformStmt(graph, idgen, module, n)
  if sfInjectDestructors in module.flags:
    top = injectDestructorCalls(graph, idgen, module, top)
  lowerReferencedForCheck(graph, idgen, top)
  inc graph.checkLoweringErrors, graph.config.errorCounter - errorsBefore

proc semCycleGroup(graph: ModuleGraph; root: var CycleMember): PNode =
  ## `root` contains `import m {.cyclic.}` statements: it and the modules that
  ## are reachable via such imports form a cycle group. Every module of the
  ## group runs through the `CyclePhase`s before any module continues with the
  ## next phase. Afterwards the modules are finished one by one in the order a
  ## recursive import would finish them: the root comes last and its
  ## remaining statements are returned to the caller.
  var members = @[move root]
  members[0].notes = graph.config.notes
  members[0].warningAsErrors = graph.config.warningAsErrors
  let rootIdx = members[0].module.fileIdx
  graph.cycleGroups[rootIdx] = rootIdx
  var memberIdx = initTable[FileIndex, int]()
  memberIdx[rootIdx] = 0
  var imports: seq[seq[int]] = @[] # the members a member imports, in order
  # the import chain from the root to a member, for the import stack
  # (`importer.myImportModule` reports import cycles with it):
  var importChain: seq[seq[FileIndex]] = @[@[]]
  var i = 0
  while i < members.len:
    imports.add @[]
    for f in cyclicImportTargets(members[i].ctx, members[i].code):
      let k = memberIdx.getOrDefault(f, -1)
      if k >= 0:
        imports[i].add k
      # a module that exists already is not part of this group; it is
      # imported like any other module, and so is a precompiled one:
      elif graph.getModule(f) == nil and not loadsFromNif(graph, f):
        graph.cycleGroups[f] = rootIdx
        memberIdx[f] = members.len
        imports[i].add members.len
        importChain.add importChain[i] & f
        graph.importStack.add importChain[^1]
        members.add openCycleMember(graph, f, members[i].module)
        graph.importStack.setLen(graph.importStack.len - importChain[^1].len)
    inc i

  # the order in which a recursive import would finish the modules: depth
  # first, a module after the modules it imports; the root comes last.
  var finishOrder: seq[int] = @[]
  var visited = newSeq[bool](members.len)
  proc visit(k: int; imports: seq[seq[int]]; visited: var seq[bool];
             finishOrder: var seq[int]) =
    visited[k] = true
    for j in imports[k]:
      if not visited[j]: visit(j, imports, visited, finishOrder)
    finishOrder.add k
  visit(0, imports, visited, finishOrder)

  template withMember(m: var CycleMember; body: untyped) =
    # the owner stack is shared by all contexts and the last opened member
    # is on top of it:
    pushOwner(m.ctx, m.module)
    graph.config.options = m.options
    graph.config.notes = m.notes
    graph.config.warningAsErrors = m.warningAsErrors
    let chain = importChain[memberIdx[m.module.fileIdx]]
    graph.importStack.add chain
    body
    graph.importStack.setLen(graph.importStack.len - chain.len)
    m.options = graph.config.options
    m.notes = graph.config.notes
    m.warningAsErrors = graph.config.warningAsErrors
    popOwner(m.ctx)

  var ctxs: seq[PContext] = @[]
  for m in mitems(members):
    ctxs.add m.ctx
    for p in members:
      if p.ctx != m.ctx: m.ctx.cyclePartners.add p.ctx
  let prevDemand = graph.demandCycleBody
  graph.demandCycleBody = proc (prc: PSym; forEffects: bool): bool =
    demandCycleBody(ctxs, prc, forEffects)

  for phase in [cpHeaderPragmas, cpImports, cpTypesLeft, cpTypesRight, cpTypesFinal,
                cpUnnamedImports, cpDecls, cpExports, cpUnnamedImports, cpFromImports]:
    for m in mitems(members):
      withMember m:
        semCyclePhase(m.ctx, m.code, phase)

  for k in finishOrder:
    if k == 0: continue # the root's statements are returned to the caller
    let m = addr members[k]
    withMember m[]:
      let semNode = semWithPContext(m.ctx, m.code)
      # the module is about to be closed and its code generated, which can
      # require the deferred bodies of the other modules:
      for p in m.ctx.cyclePartners: drainBodyTasks(p)
      let top = processPipeline(graph, semNode, m.bModule)
      if top != nil and m.topLevelStmts != nil:
        m.topLevelStmts.add top
      if graph.pipelinePass == SemPass:
        checkLowering(graph, m.idgen, m.module, semNode)
      finishPipelineModule(graph, m.module, m.idgen, m.ctx, m.bModule, m.topLevelStmts)

  root = move members[0]
  withMember root:
    result = semWithPContext(root.ctx, root.code)
  graph.demandCycleBody = prevDemand

proc processPipelineModuleImpl(graph: ModuleGraph; module: PSym; idgen: IdGenerator;
                    stream: PLLStream): bool =
  if graph.stopCompile(): return true
  var
    p: Parser = default(Parser)
    s: PLLStream
    fileIdx = module.fileIdx

  prepareConfigNotes(graph, module)
  let ctx = preparePContext(graph, module, idgen)
  let bModule = setupBackend(graph, module, idgen)

  if stream == nil:
    let filename = toFullPathConsiderDirty(graph.config, fileIdx)
    s = llStreamOpen(filename, fmRead)
    if s == nil:
      rawMessage(graph.config, errCannotOpenFile, filename.string)
      return false
    graph.interactive = false
  else:
    s = stream
    graph.interactive = stream.kind == llsStdIn

  when defined(nimsuggest):
    let filename = toFullPathConsiderDirty(graph.config, fileIdx).string
    msgs.setHash(graph.config, fileIdx, $sha1.secureHashFile(filename))

  var topLevelStmts = newTopLevelStmts(graph, module)
  while true:
    syntaxes.openParser(p, fileIdx, s, graph.cache, graph.config)

    if not belongsToStdlib(graph, module) or (belongsToStdlib(graph, module) and module.name.s == "distros"):
      # XXX what about caching? no processing then? what if I change the
      # modules to include between compilation runs? we'd need to track that
      # in ROD files. I think we should enable this feature only
      # for the interactive mode.
      if module.name.s != "nimscriptapi":
        processImplicitImports graph, graph.config.implicitImports, nkImportStmt, module, ctx, bModule, idgen, topLevelStmts
        processImplicitImports graph, graph.config.implicitIncludes, nkIncludeStmt, module, ctx, bModule, idgen, topLevelStmts

    checkFirstLineIndentation(p)
    block processCode:
      if graph.stopCompile(): break processCode
      var n = parseTopLevelStmt(p)
      if n.kind == nkEmpty: break processCode
      # read everything, no streaming possible
      var sl = newNodeI(nkStmtList, n.info)
      sl.add n
      while true:
        var n = parseTopLevelStmt(p)
        if n.kind == nkEmpty: break
        sl.add n

      prePass(ctx, sl)
      if sfReorder in module.flags or codeReordering in graph.config.features:
        sl = reorder(graph, sl, module)
      if graph.pipelinePass != EvalPass:
        message(graph.config, sl.info, hintProcessingStmt, $idgen[])
      var semNode: PNode
      if fileIdx notin graph.cycleGroups and cyclicImportTargets(ctx, sl).len > 0:
        var root = CycleMember(module: module, idgen: idgen, ctx: ctx, bModule: bModule,
          code: sl, topLevelStmts: topLevelStmts, options: graph.config.options)
        semNode = semCycleGroup(graph, root)
      else:
        semNode = semWithPContext(ctx, sl)
      let top = processPipeline(graph, semNode, bModule)
      if top != nil and topLevelStmts != nil:
        topLevelStmts.add top
      if graph.pipelinePass == SemPass:
        checkLowering(graph, idgen, module, semNode)

    closeParser(p)
    if s.kind != llsStdIn: break
  finishPipelineModule(graph, module, idgen, ctx, bModule, topLevelStmts)
  result = true

proc processPipelineModule*(graph: ModuleGraph; module: PSym; idgen: IdGenerator;
                    stream: PLLStream): bool =
  ## `tSemModule` (doc/parallel_compiler.md §1) is a whole module pass: parse,
  ## header sem, bodies, codegen. `SemBodyms / SemModulems` is then the share of
  ## a module that the plan proposes to move off the critical path, and
  ## `Modulems - SemBodyms` is what stays sequential.
  ##
  ## Outermost-only because this proc is re-entrant: under a classic build an
  ## import compiles its module from inside the importer's pass, so the
  ## outermost activation is the whole frontend and nested modules are folded
  ## into it. Under `--ic:on` each `nim m` process compiles one module and the
  ## outermost activation is that module — which is the row §1.2 tabulates.
  timedOutermost(tSemModule):
    result = processPipelineModuleImpl(graph, module, idgen, stream)

proc loadedDefSym(defs: PNode): PSym =
  ## The defined symbol of a let/var entry as it loads back from a NIF: the
  ## section child is a bare `nkSym` (the `(sd …)` reference), but be defensive
  ## about the from-source shapes too (`nkIdentDefs`, a pragma-wrapped name).
  case defs.kind
  of nkSym: result = defs.sym
  of nkPragmaExpr:
    result = if defs.len > 0: loadedDefSym(defs[0]) else: nil
  of nkIdentDefs, nkConstDef:
    result = if defs.len > 0: loadedDefSym(defs[0]) else: nil
  else: result = nil

proc initLoadedCompileTimeGlobals(graph: ModuleGraph; module: PSym; topLevel: PNode) =
  ## Eagerly initialize the compile-time globals (`let/var {.compileTime.}`) of a
  ## module restored from a NIF. In a normal sem these VM slots are filled by
  ## `setupCompileTimeVar` (semstmts) as the section is semchecked; a NIF-loaded
  ## module is never semchecked, so without this a macro or compile-time proc that
  ## reads such a global finds a nil slot. The lazy `vmgen.genGlobalInit` fallback
  ## is order-fragile across proc boundaries (it emits the init at the first
  ## VM-gen'd reference, which need not be the first one executed), so the init has
  ## to happen here, once, before any of the module's code can run. The symbol's
  ## own `ast` is the `nkIdentDefs` (initializer included); re-wrap it in a section
  ## exactly as semstmts does and hand it to the same evaluator.
  if topLevel == nil: return
  let idgen = idGeneratorFromModule(module)
  for stmt in topLevel:
    if stmt.kind notin {nkLetSection, nkVarSection}: continue
    for defs in stmt:
      let s = loadedDefSym(defs)
      if s != nil and s.kind in {skLet, skVar} and
         {sfCompileTime, sfGlobal} <= s.flags and
         s.ast != nil and s.ast.kind == nkIdentDefs:
        var sect = newNodeI(stmt.kind, s.info)
        sect.add s.ast
        setupCompileTimeVar(module, idgen, graph, sect)

proc finalizeLoadedModules(graph: ModuleGraph) =
  ## Apply the VM-level load effects of every module just loaded from a NIF —
  ## direct import OR dep-of-a-dep, both collected in `graph.pendingNifInit` by the
  ## loader (modulegraphs.moduleFromNifFile / loadTransitiveHooks). This is the ONE
  ## place that knows what loading a module does to global VM state, so a
  ## transitively-reached module (which never passes through this proc's caller)
  ## gets identical treatment. Modules are in dependency order (deps before
  ## dependents), which is the correct macro-cache replay order.
  ##   1. macro-cache replay: std/macrocache put/inc/add/incl recorded in the
  ##      module's top level (pragma replay actions are a backend concern, skipped).
  ##   2. eager `{.compileTime.}` global init (see initLoadedCompileTimeGlobals).
  ## To add a new per-load effect, extend this proc — do not add a parallel buffer.
  if graph.pendingNifInit.len == 0: return
  for (m, topLevel) in graph.pendingNifInit:
    if topLevel == nil: continue
    var replayList = newNodeI(nkStmtList, m.info)
    for n in topLevel:
      if n.kind == nkReplayAction and n.len >= 1 and n[0].kind == nkStrLit and
         n[0].strVal in ["put", "inc", "add", "incl"]:
        replayList.add n
    if replayList.len > 0:
      replayStateChanges(m, graph, replayList)
    initLoadedCompileTimeGlobals(graph, m, topLevel)
  graph.pendingNifInit.setLen 0

proc compilePipelineModule*(graph: ModuleGraph; fileIdx: FileIndex; flags: TSymFlags; fromModule: PSym = nil): PSym =
  var flags = flags
  if fileIdx == graph.config.projectMainIdx2: flags.incl sfMainModule
  result = graph.getModule(fileIdx)

  template processModuleAux(moduleStatus) =
    when defined(icDbg):
      block:
        let dbgf = open("/tmp/defdbg.txt", fmAppend)
        dbgf.writeLine toFullPath(graph.config, fileIdx) &
          " nimStackTraceOverride=" & $isDefined(graph.config, "nimStackTraceOverride") &
          " nimscript=" & $isDefined(graph.config, "nimscript") &
          " optCompress=" & $(optCompress in graph.config.globalOptions) &
          " cmd=" & $graph.config.cmd
        dbgf.close()
    onProcessing(graph, fileIdx, moduleStatus, fromModule = fromModule)
    var s: PLLStream = nil
    if sfMainModule in flags:
      if graph.config.projectIsStdin: s = stdin.llStreamOpen
      elif graph.config.projectIsCmd: s = llStreamOpen(graph.config.cmdInput)
    discard processPipelineModule(graph, result, idGeneratorFromModule(result), s)
    when defined(nimsuggest):
      if graph.config.ideActive:
        graph.setSuggestDataComplete(fileIdx, not (graph.config.ideCmd in {ideSug, ideCon} and
          fileIdx == graph.config.m.trackPos.fileIndex))
  if result == nil:
    when not defined(nimKochBootstrap):
      # For cmdM: load imports from NIF files (but compile the main module from
      # source). The members of the `--icGroup` fall through below: that
      # resolves the cycle in-memory, the same way the non-incremental compiler
      # handles recursive module imports.
      if sfMainModule notin flags and loadsFromNif(graph, fileIdx):
        let precomp = moduleFromNifFile(graph, fileIdx)
        if precomp.module == nil:
          if graph.config.ideActive:
            # nimsuggest bootstrap: this import has no precompiled NIF yet (cold
            # cache, or it was invalidated). Don't error — fall through to the
            # source-compile path below; the pass-close emits a fresh NIF so the
            # next query loads it instead of recompiling.
            discard
          else:
            let nifPath = toNifFilename(graph.config, fileIdx)
            # Macro-generated imports (e.g. chronicles' parseStmt("import
            # chronicles/textlines") driven by the chronicles_sinks define) are
            # invisible to the static scanner, so this module's NIF was never
            # built. The importer already recorded this import via
            # addImportFileDep, so flush every module's `.s.deps`: `nim ic` reads
            # it, re-derives the graph with the missing node + edge, and reruns
            # the frontend. The same happens for an import the scanner deferred
            # because its `when` guard was undecidable before sem.
            for importer, deps in graph.importDeps.pairs:
              var paths: seq[string] = @[]
              for f in deps: paths.add toFullPath(graph.config, f)
              writeSemDeps(graph.config, importer.int32, paths)
            if graph.config.icProject.len > 0:
              # Run by the `nim ic` driver: this process cannot finish sem
              # without the import, but the import is recorded now, so the
              # driver schedules it and reruns this module. That is not a user
              # error; stop quietly instead of printing an `Error:` (and the
              # follow-up diagnostics of an aborted sem) on an ordinary cold
              # build. Exiting 0 keeps nifmake from reporting a failed command
              # and lets the rest of the round proceed. This module's stale NIF
              # is removed so nothing loads it; its absence tells the driver the
              # round is incomplete. The driver fails the build itself if
              # discovery cannot make progress.
              removeFile(AbsoluteFile toNifFilename(graph.config, graph.config.projectMainIdx))
              msgQuit(0)
            globalError(graph.config, unknownLineInfo,
              "nim m requires precompiled NIF for import: " & toFullPath(graph.config, fileIdx) &
              " (expected: " & nifPath & ")")
            return nil  # Don't fall through to compile from source
        else:
          # Module successfully loaded from NIF file - use it and skip processing
          result = precomp.module
          if sfSystemModule in flags:
            graph.systemModule = result
          partialInitModule(result, graph, fileIdx, AbsoluteFile(toFullPath(graph.config, fileIdx)))
          # Apply the VM-level load effects of this module AND every dep it pulled in
          # (moduleFromNifFile recorded them all in graph.pendingNifInit): macro-cache
          # replay (else a NIF-loaded module's macro cache is lost — e.g.
          # nim-serialization flavor registration) and eager `{.compileTime.}` global
          # init. Uniform for direct and transitive deps — see finalizeLoadedModules.
          finalizeLoadedModules(graph)
          return result  # Return early, don't process from source
    let path = toFullPath(graph.config, fileIdx)
    let filename = AbsoluteFile path
    # it could be a stdinfile/cmdfile
    if fileExists(filename) and not graph.config.projectIsStdin:
      graph.cachedFiles[path] = $secureHashFile(path)
    if result == nil:
      result = newModule(graph, fileIdx)
      result.incl flags
      registerModule(graph, result)
      processModuleAux("import")
    else:
      if sfSystemModule in flags:
        graph.systemModule = result
      if sfMainModule in flags and graph.config.cmd == cmdM:
        result.incl flags
        registerModule(graph, result)
        processModuleAux("import")
      partialInitModule(result, graph, fileIdx, filename)
  elif graph.isDirty(result):
    result.excl sfDirty
    # reset module fields:
    initStrTables(graph, result)
    result.ast = nil
    processModuleAux("import(dirty)")
    graph.markClientsDirty(fileIdx)

proc importPipelineModule(graph: ModuleGraph; s: PSym, fileIdx: FileIndex): PSym =
  # this is called by the semantic checking phase
  assert graph.config != nil
  result = compilePipelineModule(graph, fileIdx, {}, s)
  graph.addDep(s, fileIdx)
  # keep track of import relationships
  if graph.config.hcrOn:
    graph.importDeps.mgetOrPut(FileIndex(s.position), @[]).add(fileIdx)
  #if sfSystemModule in result.flags:
  #  localError(result.info, errAttemptToRedefine, result.name.s)
  # restore the notes for outer module:
  graph.config.notes =
    if graph.config.belongsToProjectPackage(s) or isDefined(graph.config, "booting"): graph.config.mainPackageNotes
    else: graph.config.foreignPackageNotes

proc connectPipelineCallbacks*(graph: ModuleGraph) =
  graph.includeFileCallback = modules.includeModule
  graph.importModuleCallback = importPipelineModule

proc compilePipelineSystemModule*(graph: ModuleGraph) =
  if graph.systemModule == nil:
    graph.withinSystem = true
    connectPipelineCallbacks(graph)
    graph.config.m.systemFileIdx = fileInfoIdx(graph.config,
        graph.config.libpath / RelativeFile"system.nim")
    discard graph.compilePipelineModule(graph.config.m.systemFileIdx, {sfSystemModule})
    graph.withinSystem = false

proc compilePipelineProject*(graph: ModuleGraph; projectFileIdx = InvalidFileIdx) =
  connectPipelineCallbacks(graph)
  let conf = graph.config
  wantMainModule(conf)
  configComplete(graph)

  let systemFileIdx = fileInfoIdx(conf, conf.libpath / RelativeFile"system.nim")
  let projectFile = if projectFileIdx == InvalidFileIdx: conf.projectMainIdx else: projectFileIdx
  conf.projectMainIdx2 = projectFile

  var packSym = getPackage(graph, projectFile)
  if graph.config.cmd in {cmdM, cmdNifC} and graph.config.icProject.len > 0:
    # per-module IC children: the process' project file is the MODULE being
    # compiled, which would make its package the "main package" and unfilter
    # foreign-package diagnostics (a vendored package's hintAsError promotion
    # then aborts builds the whole-program compilation accepts). Use the
    # original project, forwarded by deps.nim via --icproject.
    packSym = getPackage(graph, fileInfoIdx(graph.config, AbsoluteFile graph.config.icProject))
  graph.config.mainPackageId = packSym.getPackageId
  graph.importStack.add projectFile

  if projectFile == systemFileIdx:
    graph.withinSystem = true
    discard graph.compilePipelineModule(projectFile, {sfMainModule, sfSystemModule})
    graph.withinSystem = false
  elif graph.config.cmd == cmdM:
    # For cmdM: load system.nim from NIF first, then compile the main module
    connectPipelineCallbacks(graph)
    # Record the main module so the IC loader won't materialise duplicate stubs
    # for its own symbols when a dependency (e.g. system) re-exports them.
    setIcMainModule(projectFile)
    graph.config.m.systemFileIdx = fileInfoIdx(graph.config,
        graph.config.libpath / RelativeFile"system.nim")
    when not defined(nimKochBootstrap):
      # Don't clobber an already-compiled system: nimsuggest's NimScript config
      # evaluation compiles `system` into this same graph before we get here.
      if graph.systemModule == nil:
        let precomp = moduleFromNifFile(graph, graph.config.m.systemFileIdx)
        graph.systemModule = precomp.module
      if graph.systemModule == nil:
        if graph.config.ideActive:
          # nimsuggest bootstrap: no system NIF yet — compile it from source
          # (the pass-close emits it), then continue with the main module.
          graph.compilePipelineSystemModule()
        else:
          let nifPath = toNifFilename(graph.config, graph.config.m.systemFileIdx)
          localError(graph.config, unknownLineInfo,
            "nim m requires precompiled NIF for system module (expected: " & nifPath & ")")
          return
      # Apply system's (and its deps') load effects now: the main module is
      # compiled from source and never re-enters the moduleFromNifFile drain for
      # system, so without this its macro-cache / CT globals would wait until the
      # first NIF import is processed. See finalizeLoadedModules.
      finalizeLoadedModules(graph)
    discard graph.compilePipelineModule(projectFile, {sfMainModule})
  else:
    graph.compilePipelineSystemModule()
    discard graph.compilePipelineModule(projectFile, {sfMainModule})
