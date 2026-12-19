# Unreleased — small follow-ups to 1.5.0

- **Depth-0 writes are one map.set.** `LocalVar.scope` now records the map a box is published
  in (2 = variables, 3 = publicVariables, 4 = staticVariables), so `writeIdent` skips the
  three exists() probes for a top-level assignment. A public name that is already owned by
  `variables` keeps the old probe order.
- **The remaining local-only boxes are tagged.** Pattern bindings (switch `case v:`) and
  named local function refs defaulted to scope 0, so assigning to a shadowing binding wrote
  through to a same-named global - the same bug 1.5.0 fixed for parameters. They are scope 1
  now.
- **Script-class instantiation** caches the base-class `Type.getInstanceFields` skip set per
  class and builds the per-instance Interp without `resetVariables()` (`new Interp(true)`), so
  the five global Maps and the trace closure it immediately overwrites are not allocated.
- **`Compiler.invalidate()` recurses into `EClass` field bodies** - they are compiled through
  `exprReturn()` even though `EClass` itself is interpreted.
- Docs: README's stale "not implemented" list (object spread, structural patterns, enum
  abstract) and two FEATURES TODO checkboxes were corrected.
- 656 assertions in the default / no-compiled / linked-frame builds (3 new invalidate checks,
  2 scope write-through regressions).

# 1.5.0 — the compiled backend, linked call frames, and guards that turn crashes into errors

Three steps in one release: a second execution backend that removes the tree walk, a call frame that
stops copying the captured environment, and two runtime guards that turn the two ways a broken mod
used to kill the process into ordinary script errors.

Every previous version optimised *inside* the tree-walking interpreter. The starting observation for
step 1: `Interp.expr` is one ~450-line `switch`, and on the eval target a call into a method that
large is expensive before the node does any work at all - the VM sizes the callee frame from every
local declared anywhere in the method. Measured directly: `interp.expr(EConst(1))` cost **180 ns**,
and `1 + 2` cost **669 ns**, of which roughly 130 ns was the addition itself. Roughly three
quarters of the interpreter's time was dispatch.

## Step 1 — `hscript.Compiler`: AST to closures

- The parser output is lowered into a tree of purpose-built closures: one small closure per AST
  node, with the operator, statement kind and argument count decided **once at compile time**
  instead of on every evaluation.
- Compilation only rearranges control flow. Every value-producing operation still goes through the
  same `Interp` helpers the tree-walker uses (`resolve`, `writeIdent`, `get`, `set`,
  `fcall`, `call`, `cnew`, `increment`, `applyAssignOp`, `makeIterator`, `makeFunction`), so
  scoping, script classes, `super`, property access, import redirects and error message text
  are identical by construction.
- Compiled: constants, identifiers, blocks, `var`, `if`/`else`, `while`, `do..while`, `for`,
  `break`/`continue`/`return`, every binary operator (including `=`, the compound assignments,
  `&&`, `||`, `??`), unary operators and `++`/`--`, field and array reads/writes, calls
  (method calls and spread arguments included), array/object literals, `new`, `throw`,
  `try`/`catch`, ternaries, literal-only `switch`, function literals, `cast (x, T)`, metadata.
- Not compiled (falls back to `Interp.expr` for that whole subtree, so an uncovered construct is
  slower, never different): `import`, `using`, class/enum declarations, map literals
  (`[k => v]`), object/array spread, and `switch` cases that need the pattern machinery
  (bindings, array/object patterns, enum-constructor patterns).
- The compiled form is memoised **on the AST node** (`Expr.cfn`), so the compile cost is paid
  once per parsed script rather than once per execution. Because a compiled node takes the
  interpreter as an argument it is interpreter-agnostic, so it also survives the fresh
  `Interp` instances that hosts create per execution - and the per-instance interpreters that
  script classes create per object.
- `Interp.compiled` (default **on** wherever `-D hscriptPos` is set, which the engine always
  does) chooses the backend per instance and can be flipped at any time.
  `-D hscript_no_compiled` builds the interpreter-only configuration.
- `hscript.Compiler.invalidate(root)` drops a memoised tree - for a host that rewrites an AST
  in place after executing it (hot reload) and does not want to re-parse.
- `Interp.makeFunction` is the function factory now, shared by both backends, so argument
  binding, defaults, rest arguments, capture, `depth` bookkeeping and the script call stack
  exist in exactly one place.

## Step 2 — calls: the captured environment is linked, not copied

Every script call used to run `locals = duplicate(capturedLocals)` — a `Map.copy()` of the
environment that existed where the closure was created. On hxcpp that copy costs about **100 ns per
entry** (measured: 227 ns for two entries, 301 ns for three), and a typical callback closes over its
script's top-level variables, so a call paid hundreds of nanoseconds before its body ran — often
more than the body itself for the `onUpdate`-sized functions that dominate a game frame.

- A call now allocates an **empty frame for its own parameters** and points `frameParent` at the
  creation-time snapshot. Name resolution checks the frame first, then the snapshot, so only a
  *miss* pays the second lookup. Writes still go to the frame, and the `LocalVar` boxes are still
  shared, so a closure keeps mutating the binding it captured (that is a feature, and the suite
  pins it down).
- `locals` therefore holds the current frame only. Three public helpers expose the full view:
  `Interp.getLocal(name)` (frame, then captured environment), `Interp.hasLocal(name)` and
  `Interp.copyLocals()` (the flattened map the interpreter used to keep in `locals`). A host that
  reimplements `resolve` should use `getLocal`; SeiunEngine's `PlayStateInterp` was updated in
  the same change.
- The strategy is chosen **per target** (`Interp.LINK_CAPTURES`) because the trade-off is
  target-specific: on cpp the extra lookup is ~7 ns and the copy it replaces ~100 ns per entry,
  while on eval a *dynamic* map lookup costs more than the copy, so eval/js keep copying and land
  within a few percent of the previous behaviour. `-D hscript_link_captures` /
  `-D hscript_copy_captures` force either one; `TestMain` is green on both (and in a
  `-D hscript_no_compiled` build).
- Script-class instantiation goes through the same flattened view
  (`Interp.copyVisibleLocals`), writing the per-instance boxes straight into the instance map
  instead of materialising an intermediate one.
- No observable semantic change in scoping: the visible name set, parameter shadowing, restoration
  at block/call exit and shared-box mutation are identical, and the whole 649-case suite
  (including the compiled-vs-interpreted differential suite) passes in every configuration.

## Step 3 — runaway scripts: `maxCallDepth` and the iteration budget

Both failure modes used to have no diagnostic at all.

**Stack overflow.** Nested script calls overflowed the native stack with no message and no catchable
error — `STATUS_STACK_OVERFLOW` on Windows, a bare SIGSEGV elsewhere, i.e. the game just
disappears. Measured ceilings on a 1 MB main-thread stack:

| build | nested script calls before the stack is gone |
|---|---|
| compiled backend (cpp) | ~870 |
| tree-walking interpreter (cpp) | ~55 |
| compiled backend (eval) | ~150 |

`Interp.maxCallDepth` (default 256 on native targets, 64 on eval/js, 32 in a
`-D hscript_no_compiled` build — a third of the measured ceiling) turns that into an ordinary
script error with a position and the script call trace, delivered through `errorHandler` like any
other error: `Script call depth exceeded 256 nested script calls in 'f' - this would have
overflowed the native stack.` Set it to 0 for the old unlimited behaviour.

**Infinite loops.** `while (true) {}` in a mod freezes the frame loop forever. Arm a budget once
per frame (or per callback) and a runaway loop raises a script error at the loop's own line:

```haxe
interp.maxIterations = 2_000_000;   // 0 (the default) = no budget
interp.resetIterations();           // once per execute(), or resetIterations(n) per frame
interp.execute(ast);
```

- Every loop form ticks — `while`, `do..while`, `for (x in y)` and `for (k => v in m)` — in both
  backends. A budget of N allows exactly N iterations; loops sample the budget once on entry, so an
  unarmed budget costs nothing per iteration beyond a predictable branch.
- Once exhausted the guard stays disarmed, so a script that catches the error cannot resume the
  loop, and the error is catchable exactly like any other script error.

## Fast paths shared by both backends

- **Field access on anonymous objects** no longer goes through the class / redirect /
  accessor dance: an anon value cannot have a class, cannot be registered in
  `getRedirects` (keyed by class name) and cannot implement `IHScriptCustomBehaviour`, so
  `get`/`set` drop straight to `Reflect.field`/`Reflect.setField`. Script-class instances are
  still recognised by their `__sname__` marker. This is the shape of every script record
  (`{x: 1}`, `{speed: 1.5}`, JSON payloads).
- **Local writes skip the global-scope checks.** `LocalVar` gained a `scope` tag: a parameter,
  block `var`, loop variable or catch variable can never be published in
  `variables`/`publicVariables`/`staticVariables`, so `writeIdent` no longer performs three
  existence lookups for them.
- **`var` reuses the box it just stored** instead of re-reading `locals` to publish it.
- **Script-class instantiation** was the largest remaining cost in class-heavy scripts
  (36 µs per `new` on the eval target). Instantiating now copies the declaring script's scope with native
  `Map.copy()` instead of a per-key Haxe loop over a throw-away intermediate map, filters
  base-class members through a hash set instead of `Array.contains` per key, and caches
  `Type.getInstanceFields` per class instead of re-querying it for every instance.
  Measured: 36 µs -> 29 µs per instantiation on the eval target.
- **A call frame holds only its parameters**: the creation-time environment is linked, not copied
  (step 2), which removes ~100 ns per captured entry from every call on native targets.

## Behaviour changes

- **A shadowing function-local no longer writes through to a same-named global.** In 1.4.0,
  assigning to a parameter or a block `var` whose name also existed in `variables` updated
  the global as well:

      var a = 1;
      function f(a) { a = 99; }
      f(5);
      // 1.4.0: a == 99     1.5.0: a == 1   (Haxe semantics)

  This was a scoping bug, and it is the only behavioural difference a 47-snippet
  cross-version differential (everything from operators and closures to script classes and
  enums) turned up. Script-class *fields* are unaffected: they live at depth 0 and still
  synchronise `locals` with `variables`, which `obj.field` writes and `hset` depend on.
- **`Interp.locals` means the current call frame** (step 2). Hosts that read it directly - a
  `resolve` override, a callback inspecting the script's variables - must use
  `getLocal`/`hasLocal`/`copyLocals` instead. Nothing else in the public surface changed.
- **A recursion guard is on by default** and turns what used to be a hard crash into a script
  error (step 3): `Interp.maxCallDepth`. The loop-iteration budget is opt-in (`maxIterations` is 0
  by default). Both can be disabled with `0`, and the measured ceilings behind the defaults are in
  [docs/COMPAT.md](docs/COMPAT.md).

## Performance

### Step 1: the compiled backend (eval target, 1.4.0 -> 1.5.0)

Measured with the bundled `bench/` harness on the eval target with `-D hscriptPos`, comparing this
tree against a pristine `git archive HEAD` (1.4.0) checkout, alternating between the two trees on
the same machine:

| script | 1.4.0 exec | 1.5.0 exec | change |
| --- | --- | --- | --- |
| gameplay | 1.12 ms | 0.86 ms | **-23%** |
| classheavy | 10.18 ms | 9.01 ms | **-12%** |
| expression | 21.38 ms | 12.81 ms | **-40%** |
| shapes | 2.10 ms | 1.73 ms | **-17%** |
| **four-corpus TOTAL** | **34.78 ms** | **24.42 ms** | **-30%** |

The targeted micro-corpora, which isolate one interpreter path each, move further - they are almost
pure dispatch:

| micro | 1.4.0 exec | 1.5.0 exec | change |
| --- | --- | --- | --- |
| `loop` (operator/loop dispatch) | 24.23 ms | 12.04 ms | **-50%** |
| `call` (script-call overhead) | 27.43 ms | 20.30 ms | -26% |
| `field` (field read/write) | 22.38 ms | 12.91 ms | **-42%** |
| **seven-corpus TOTAL** | **108.81 ms** | **69.66 ms** | **-36%** |

Parse is unchanged (no parser work in this release; the parse columns of the same runs are
18.2 ms vs 19.0 ms, which is inside this host's run-to-run spread - the interpreter-only build of
the *same* tree parsed at 17.9 ms). Interleaved repeats drift by a few points in either direction;
the four-corpus total landed between -27% and -36% across sessions, and the per-corpus ordering never
changed.

For reference, the same tree built with `-D hscript_no_compiled` (interpreter only) measures
104.79 ms on the seven-corpus total - 4% faster than 1.4.0 - so essentially all of the gain above
comes from the compiled backend, not from the shared fast paths.

In-process A/B of the two backends on the same AST (`bench/Cmp.hx`, so machine drift cancels out):
`expression` 1.7x, `shapes` 1.4x, `gameplay` 1.3x, `classheavy` 1.1x - the smaller 1.4.0-vs-1.5.0
delta above is the shared fast paths helping both backends, with the compiled backend adding the
dispatch win on top.

### Step 2: linked call frames (cpp target, within this release)

Measured with [bench/Measure.hx](bench/Measure.hx) (exec only, version-agnostic) on **cpp** - the
target the engine ships - alternating the release with and without the linked frame on one machine,
medians of four interleaved runs. `shapes` is the extreme case: it is the corpus with the most
function literals, i.e. the most calls, which is exactly what step 2 makes cheaper.

| script | compiled backend only | + linked frames | change |
| --- | --- | --- | --- |
| gameplay | 0.241 ms | 0.225 ms | **-6.8%** |
| classheavy | 2.311 ms | 2.111 ms | **-8.7%** |
| expression | 4.882 ms | 4.700 ms | **-3.7%** |
| shapes | 1.087 ms | 0.693 ms | **-36.3%** |
| `bench/micro/call.hx` | 14.200 ms | 12.375 ms | **-12.9%** |
| `bench/micro/loop.hx` | 1.463 ms | 1.578 ms | +7.9% (noise: -1% in two other sessions) |
| `bench/micro/field.hx` | 1.400 ms | 1.414 ms | +1.0% (noise) |
| **four-corpus TOTAL** | **8.52 ms** | **7.73 ms** | **-9.3%** |
| **seven-corpus TOTAL** | **25.58 ms** | **23.10 ms** | **-9.7%** |

On the **eval** target the same step is within ~3% either way (three of seven corpora at or below
zero): an eval-side dynamic map lookup costs more than the `Map.copy()` it replaces, so
`Interp.LINK_CAPTURES` keeps the copy strategy there and only the two guards of step 3 are left.

## Tests

- `test/TestCompiled.hx`: 65 differential assertions. Every case is executed twice on the **same
  AST** - once per backend - and the returned value, the global table and the error text (message,
  position and script stack frames included) are compared. Cases cover both backends, including the
  fallback constructs.
- `test/TestRuntime.hx`: 45 assertions on the frame model - captured-variable writes, parameter
  shadowing, sibling closures sharing one binding, recursion, `getLocal`/`hasLocal`/`copyLocals`
  observed from a host callback - and on both guards: limit enforced, catchable from inside the
  script, interpreter usable afterwards, budget arithmetic at the exact boundary, per-call
  re-arming, and both backends reporting the same message.
- `TestMain` grew from 539 to **649** assertions, all green on Haxe 4.2.5 and 4.3.7 in every
  configuration: default (compiled), `-D hscript_no_compiled` (interpreter only) and
  `-D hscript_link_captures`.
- `TestBytesCompat` still reports 158/158; `hscript.Bytes` caches decode into an AST that the
  compiler lowers like any other.
- CI runs the interpreter-only and the linked-frame builds as separate steps, so a backend or
  strategy regression cannot hide behind the default.
- The engine integration check (`lime build windows -Dno-compilation`) type-checks the whole game
  with zero errors and zero `ClassExtendMacro`/`WDeprecated` warnings, hxcpp compiles
  `src/hscript/{Compiler,Interp,CustomClassHandler}.cpp` cleanly, and the build produces
  `export/release/windows/bin/SeiunEngine.exe`.

## New harnesses

- `bench/Measure.hx` - exec-only, version-agnostic measurement (works against a 1.4.0 tree too,
  which is how the step-1 table was produced).
- `bench/Cmp.hx` - in-process A/B of both backends on the same AST, with a result-equality
  column.
- `bench/Diff.hx` - cross-version behavioural differential: prints value/globals/error for a
  list of snippets so two trees can be diffed.

# 1.4.0 — diagnostics, regex, spreads, structural patterns

Closes the remaining gaps in the script-language surface and turns runtime errors into
something you can actually debug with.

## New syntax

- **Regex literals**: `~/[a-z]+/i` (character classes, escapes and `[a-z]` bodies are
  handled; the flags are passed through). Desugars to `new EReg(body, flags)`, so it works on
  every target and through the `hscript.Bytes` cache.
- **Object spread**: `{...base, x: 1}` merges `base` first and lets later fields win. Works with
  anonymous objects, script-class instances and `Map`s.
- **Array spread**: `[0, ...xs, 9]` (nested and mixed with plain elements).
- **Structural switch patterns**: `case [a, b]:`, `case [a, ...rest]:`, `case {x: v}:`,
  `case {p: {x: v}}:`, literals and `_` compose inside them, and they work with guards and
  or-patterns.
- **`enum abstract`**: `enum abstract Color(Int) { var Red = 1; }` — members resolve
  unqualified (`Red`) and through the enum name (`Color.Red`).
- **Class type parameters**: `class Box<T> { ... }` (erased, as usual for hscript).

## Diagnostics

- Runtime errors now carry the **script call chain**, innermost first:

      test.hx:3: Unknown variable: scroe (did you mean 'score'?)
        at update (test.hx:3)
        at onUpdate (test.hx:9)

  `hscript.Error` gained `hint` and `stack`; `Printer.errorToString` prints both, so an
  `errorHandler` or a `catch` sees the same text. Frames cost three array writes per script call;
  the trace itself is only built when an error is constructed.
- **Typo suggestions** for unknown variables, from a bounded Levenshtein search over the names that
  are actually in scope (it stays silent when nothing is close).
- **Parser errors say what was expected**: `Unexpected token: "{", expected ")"`.

## Performance

Same harness and flags as 1.3.0 (`bench/`, eval + `-D hscriptPos`), plus an hxcpp build to check
that the wins are real on the engine target.

- Binary operators no longer go through a `Map` lookup and an indirect closure call; they are a
  direct `switch` in the interpreter (strings, assignments and `??` included).
- Loop bodies that cannot `break`/`continue`/`return` skip the per-iteration `try`/`catch`
  entirely. The scan is memoised per loop body and stops at nested function literals.
- `resolve()` does one hash lookup on the hit path instead of `exists()` + `get()` for
  variables, imports, publics, statics and script classes.
- Compound assignments (`+=`, `??=`, ...) share one inlined operator switch instead of allocating
  a closure per operator table entry.
- Function calls record a stack frame with three array writes (no allocation).
- `++`/`--` no longer allocate a `setTo` closure on every evaluation; the write-back logic is now
  one shared `writeIdent` used by `=`, compound assignment and `++`/`--`.

## Tests

539 assertions in `TestMain` (was 525) plus 158 in `TestBytesCompat`, all green on Haxe 4.2.5 and
4.3.7. The conformance matrix now reports **27/27** target constructs implemented (was 22/27).

# 1.3.0 — performance, syntax and legacy repairs

This release is a rewrite pass over the whole runtime: the parser and interpreter were profiled and
optimised, the script language was brought closer to Haxe, and a long list of latent bugs that the
Haxe 4.3.7 / OpenFL 9.5.2 / Lime 8 upgrade exposed were fixed.

## Performance

Measured with the new `bench/` harness (`bench/README.md`) on the eval target with `-D hscriptPos`,
which is the configuration the engine always uses. `TOTAL` is the aggregate over the four corpus
scripts; best-of-9 rounds, so the figure is stable to about +/-6%.

| | before | after | change |
| --- | --- | --- | --- |
| parse (TOTAL) | 26.38 ms | 22.12 ms | **-16%** |
| execute (TOTAL) | 63.00 ms | 39.36 ms | **-38%** |

Both columns are medians of the same seven interleaved runs, alternating between a pristine
`git archive HEAD` checkout and the 1.3.0 tree on the same machine, so they are a like-for-like
comparison rather than two measurements taken under different load. Taking the single best run of
each instead of the median gives -11% parse and -38% execute; the machine was a busy desktop, so
treat the parse figure as -11% to -16% and the execute figure as about -38% either way.
The internal goal was -25% parse; it was not reached. The remaining parse cost is structural
(per-token dispatch and one `Expr` allocation per node under `-D hscriptPos`), not micro-fixable.

Parser work:

- String literals without an escape or `$` take a substring fast path instead of allocating a
  `StringBuf` and a closure; the slow path only runs for escapes/interpolation.
  `readString` never builds a closure any more.
- `_token` was a local function inside `token()`, which allocated a closure on every single token;
  it is an ordinary method now.
- The pending-token stack under `-D hscriptPos` is three parallel arrays indexed by depth instead of
  a list of freshly allocated `TokenPos` objects — one allocation removed per pushed token.
- Single-character identifiers and operators are interned and shared instead of being re-sliced.
  Multi-character operators and identifiers are sliced straight out of the source instead of being
  built one `String.fromCharCode` at a time.
- `parseStructure` consults a keyword `Map` before running its 29-case statement switch, and operator
  precedence lookups are hoisted out of the hot paths.
- `-D PERFCOUNT` enables allocation/visit counters for further profiling.

Interpreter work:

- The operator table is built once and shared instead of allocating ~40 closures on every
  `new Interp()`; the entries receive the executing interpreter as an argument.
- Script-class instantiation no longer builds a throw-away shadow parent instance and a second
  `Interp` per inheritance level. One instance is created, ancestor fields are evaluated on it in
  order, and `super` becomes a scope over per-level function snapshots. This is also what makes
  `super.new(...)` initialise the child instance (see the bug list below).
- `resolve()` uses a single `locals.get()` instead of `exists()` + `get()`.

## New syntax

- **Or-patterns** in `switch`: `case 1 | 2:`, `case "a" | "b" if (cond):`. This matches Haxe 4.2+
  switch-pattern syntax. A bitwise OR still works when parenthesised: `case (1 | 2):`.
  **Behaviour change:** `case 1 | 2:` used to be silently parsed as the bitwise OR expression
  `(1 | 2)` and therefore never matched; it is now an or-pattern.
- **Guarded wildcard cases**: `case _ if (cond):` (previously any `_` case was hoisted into the
  switch default, which broke the guard and made a later `default:` a parse error).
- **Destructuring extensions**: rest (`var [a, ...rest] = arr;`), rename (`var {x: y} = obj;`),
  defaults (`var {x = 1} = obj;`), nesting (`var {a: [b, c]} = obj;`), destructuring inside `for`
  (`for ([a, b] in pairs)`), and the assignment form (`[a, b] = f();`, `{x} = obj;`).
- **Generic functions**: `function f<T>(x:T):T`, including class methods. Type parameters are erased
  at parse time, like generic constructor type parameters already were.
- **Map comprehensions**: `[for (k => v in map) k => v]`.
- **Wildcard imports**: `import haxe.ds.*;`.
- **Object spread**: `{...a, b: 1}`.
- Untyped `catch (e)` and the bare empty statement `;`.

## Legacy bug fixes

- **`new ScriptClass(arg)` was completely broken** for script classes without a Haxe base class:
  `Type.createInstance(TemplateClass, args)` threw "Something went wrong" before the script's own
  constructor ran. Script-class constructors with arguments now work, including inherited ones.
- **`super.new(...)`** in a script subclass did not initialise the child instance.
- **`ClassExtendMacro` emitted deprecation warnings that pointed into the macro file itself.**
  Shadow classes generate an `override` + `_HX_SUPER__` forwarder per member, and the generated
  `super.<name>(...)` call carried the macro's own position, so a whole engine build printed five
  `WDeprecated` warnings (`stateSwitched`, `gameStarted`, `sound.group`) attributed to
  `hscript/macros/ClassExtendMacro.hx:239/257`. Deprecated members are now skipped when generating
  the override/forwarder pair; a full engine build reports zero warnings from this file.
  **Behaviour consequence:** a script that overrides a `@:deprecated` member is no longer routed
  through the interpreter and falls back to the Haxe base implementation.
- **`Math`, `Std` and `Map` did not resolve** from scripts (`Unknown variable: Math`,
  `Class not found: Map`). `new Map()` now produces a working map.
- **`hscript.Bytes` (the compiled-script cache) was almost entirely broken.** Fixed: operator
  encode/decode (every operator except `+` either threw or silently decoded as a different one, and
  compound assignment lost its `=`), missing `=>` / `++` / `--` op codes, unguarded switch cases
  (`ifExpr == null` threw), unaliased imports, the 255-string table desync, non-finite floats,
  dropped rest arguments, `EIgnore` stream desync, and the stream/count limits that silently
  truncated long strings. The format is now versioned (leading version byte, loud rejection of
  unknown versions) and additionally carries default argument values and full `CType` data, so a
  cached script behaves identically to a freshly parsed one.
- **`hscript.Async` had never type-checked** (it was dead code that CI never compiled). It now
  compiles and its transforms run.
- **`IrisConfig.localBlocklist` was stored but never enforced** — only the global
  `Iris.blocklistImports` reached the interpreter.
- **`hscript.Printer` dropped or corrupted several node kinds**, found by round-trip tests: switch
  guards (`SwitchCase.ifExpr`) were lost entirely, `switch` was printed without a space before the
  subject, rest arguments were dropped, spread arguments were printed with the wrong fixity,
  `EMeta` varargs printed the wrong expression, `ECheckType` printed `(e :  : T)`, string escaping
  ignored backslash and `$`, `1.0` printed as `1` and re-parsed as an integer, and array-comprehension
  targets were not parenthesised.
- `Tools.mk` / `Tools.map` had no return type annotation, so they produced plain anonymous objects
  rather than `hscript.Expr` instances at runtime.

## Compatibility, testing and tooling

- CI now runs Haxe **4.2.5**, **4.3.7** and `latest`, and runs both `TestMain` and `TestBytesCompat`.
- New test suites: `TestConformance` (broad language regression table), `TestParserSyntax`,
  `TestRuntimeExt`, `TestMacrosLegacy`, `TestBytesCompat`, `TestHarness`.
- New `bench/` harness plus `bench/README.md` (methodology, corpus, acceptance thresholds) and
  `docs/COMPAT.md` (toolchain matrix and cache format contract).
- `docs/FEATURES.md` rewritten as a checkable feature list.

---
# 1.2.0 - package rename

- Renamed the `crowplexus.hscript.*` packages to `hscript.*` and
  `crowplexus.iris.*` to `hscript.iris.*` - packages now start at `hscript`.
- Updated the `CUSTOM_CLASSES` macros, engine integration, tests, docs and CI
  accordingly. Upstream authorship (`crowplexus`) is preserved in NOTICE.

---

# 1.1.0 — Haxe syntax additions

- String interpolation: `"$var"`, `"${expr}"`, `"${obj.field}"`, `$$` escape.
- `cast` in both forms: checked `cast (x, T)` and unchecked `cast x`.
- `untyped` pass-through, generic constructor type parameters
  (`new Array<Int>()`), object shorthand (`{x}`).
- Destructuring declarations: `var [a, b] = arr;`, `var {x, y} = obj;`
  (including inside functions).
- Spread calls (`f(...arr)`) and rest arguments (`function f(a, ...rest)`).
- Static members accessible through the class name (`M.f()`, `S.x = 9`);
  static fields are evaluated once at class declaration.
- Switch guards bind the case variable (`case v if (v > 3):`).
- Fixed: `++`/`--` not writing back to local variables (upstream iris bug),
  optional-argument default values, `?.` null-safe calls, and errors being
  swallowed as "Cannot call null" without `-D hscriptPos`.
- Test suite grew from 48 to 70 assertions.

---

# 1.0.0 — hscript-seiun

- Merged hscript-iris 1.1.3, hscript-improved and hscript-plus into one drop-in
  runtime under the `hscript` / `hscript.iris` packages.
- Script classes (`_HSX` shadow classes), script-to-script inheritance, static/public
  variables, import callbacks/redirects, `scriptObject`, key-value for loops.
- Fixed the runtime preprocessor: `#if` / `#elseif` / `#else` / `#end` now handle
  nested blocks, `elseif` chains and sibling `#if` blocks with Haxe-like semantics.
- Added `Parser.preprocessorValues` (plus the legacy `preprocesorValues` alias) so
  hosts can feed platform/engine defines into scripts.
- Replaced the upstream CI with a test-suite workflow (Haxe latest + 4.3.7, `--interp`).

---

# 1.1.3

- Better `using`s
	- You can now call the `using` statement with most classes
	- You can make your project's classes usable by implementing an interface
		```haxe
		class CoolUtil implements hscript.iris.IrisUsingClass {}
		```
	- Customizable using parsing by using @:irisUsableEntry(forceAny, onlyBasic), arguments are optional
	- You can also prevent a function from being used by adding `@:irisNoUse` over the function.
	- `@:noUsing` will also work for that same purpose, but careful, this also prevents you from using it in source.
	
- Classes imported like `flixel.text.FlxText.FlxTextBorderStyle` are now supported.

# 1.1.2

- Fixed `package;` (unnamed) crashing the script.
- Script Package now gets saved in the parser.

# 1.1.1

- Added `package path;` syntax
	- This gets ignored by the interpreter, its simply there to prevent any issues
- Added `using` keyword
	- Right now, this is sort of limited, as you can only use it with `StringTools` and `Lambda`
- Fixed `#end` preprocessor value
	- Your script will no longer crash if you make a code like
		```haxe
		#if openfl
		trace("project is using the OpenFL library.");
		#end
		```
# 1.1.0

Collaborators in this update:
[Ne_Eo](https://github.com/NeeEoo)

- Added Enumerator support, along with constructors.
	- As of now, some functions in the Standard Library `Type` might not be available for scripted enums.
- Added Typedef support.
- Improved importing.
- Improved error handling.
- ANSI Colour support for the console when printing errors.

# 1.0.2

- Haxe 4.2.5 support

# 1.0.1

- Fix packaging, add changelog to the files, Fix some errors.

# 1.0.0

- Initial Haxelib Release
