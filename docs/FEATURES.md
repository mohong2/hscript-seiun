# FEATURES

Legend: `[x]` implemented and covered by the test-suite, `[ ]` not implemented.

## Performance

- [x] **Compiled execution backend** (`hscript.Compiler`): every AST node is lowered to a
      purpose-built closure, so a script no longer pays the tree-walker's 450-line dispatch
      switch per node. Falls back to the interpreter for anything it does not lower, and the
      compiled form is memoised on the AST node (`Expr.cfn`) so it survives every
      `execute()` and every fresh `Interp`
- [x] Differential test-suite (`test/TestCompiled.hx`): 65 cases executed through both backends,
      comparing values, globals and error text (positions and script stack frames included)
- [x] `-D hscript_no_compiled`: builds the interpreter-only configuration; the same 656
      assertions pass in both modes
- [x] Interp: anonymous-object fast path for field reads/writes (no class/redirect/property
      dance for `{x: 1}`-shaped data)
- [x] Interp: function-local boxes carry a scope tag (`LocalVar.scope`), so assignments to
      parameters and block locals skip the three global-scope lookups
- [x] Interp: `var` reuses the box it just stored instead of re-reading `locals`
- [x] Script classes: instantiation copies scopes with native `Map.copy()`, skips base-class
      members through a hash set, and caches `Type.getInstanceFields` per class
- [x] Call frames no longer copy the captured environment: a call installs an empty parameter
      frame and links the creation-time snapshot (`frameParent`), removing a `Map.copy()` of
      ~100 ns per captured entry from every call in both backends
- [x] `Interp.getLocal` / `hasLocal` / `copyLocals`: the full visible-name view, for hosts that
      reimplement `resolve` or poke at `locals`
- [x] Parser: string-literal fast path (no StringBuf/closure when a literal has no escape or `$`)
- [x] Parser: interned single-character ident/operator tokens; array-backed pending-token stack under `-D hscriptPos`
- [x] Parser: keyword pre-filter before the 29-case statement switch; operator/identifier slicing instead of per-char `String.fromCharCode`
- [x] Interp: shared operator table (no ~40 closures allocated per `Interp`), zero-arg call allocation avoided, single-lookup `resolve`
- [x] Interp: script-class instantiation no longer builds a second instance + interpreter per inheritance level
- [x] `-D PERFCOUNT` counters in `Parser` for allocation-level profiling
- [x] `bench/` harness with a representative corpus, best-of-rounds timing and A/B comparison (see `bench/README.md`)
- [ ] Bytecode cache: `hscript.Bytes` round-trips all supported syntax, but is not wired into any loader path
- [ ] Compiler: lower the remaining fallback constructs (map literals, spreads, pattern switch)
- [ ] Compiler: slot-resolved locals (a frame array instead of the name-keyed map)

## Language / Haxe syntax

- [x] Imports, import aliases (`import Foo as Bar`), packages, wildcard imports (`import haxe.ds.*;`)
- [x] Regex literals `~/pattern/flags` (desugared to `new EReg(...)`)
- [x] `using` keyword (registered using-entries and macro-level `IrisUsingClass`)
- [x] `final` constants
- [x] Enums (including constructors with arguments) and typedefs (incl. redirects)
- [x] Null coalescing `??` / `??=` and null-safe access `?.` / `?.()`
- [x] String interpolation `"$var"`, `"${expr}"`, `"$$"` escape
- [x] `cast` (checked `cast (x, T)` and unchecked `cast x`) and `untyped`
- [x] Generic constructor type parameters (`new Array<Int>()`) and generic function type parameters (`function f<T>(x:T)`)
- [x] Object shorthand (`{x}`)
- [x] Object spread (`{...a, b: 1}`)
- [x] Destructuring declarations: `var [a, b] = arr;`, `var {x, y} = obj;`
- [x] Destructuring extensions: rest (`[a, ...rest]`), rename (`{x: y}`), defaults (`{x = 1}`), nesting, in `for (... in ...)`,
      and the assignment form (`[a, b] = f();`, `{x} = obj;`)
- [x] Spread calls (`f(...arr)`) and rest arguments (`function f(a, ...rest)`)
- [x] Array comprehensions and key-value map comprehensions (`[for (k => v in m) k => v]`)
- [x] Switch: comma-separated values, `|` or-patterns, variable binding (`case v:`), guards (`case v if (v > 3):`),
      guarded wildcard (`case _ if (cond):`)
- [x] Key-value for loops (`for (k => v in map)`)
- [x] Static members via the class name (`M.f()`, `S.x = 9`)
- [x] Access modifiers (public/private/static/override/dynamic/inline — parsed and honoured for static/public)
- [x] Untyped `catch (e)`
- [x] Empty statement (`;`)

## Script classes

- [x] Script classes (`class Foo { ... }`) and `new` with constructor arguments
- [x] Script-to-script inheritance with `super.method()` and `super.new()` binding to the child instance
- [x] `class Foo extends EngineClass` via the CUSTOM_CLASSES `_HSX` shadow classes
- [x] Shared `static` variables, `publicVariables`, `scriptObject`

## Runtime / host integration

- [x] `errorHandler`, `importFailedCallback`, `importBlocklist` (global + per-`IrisConfig`), `importRedirects`
- [x] `getRedirects` / `setRedirects`, `@:bypassAccessor`
- [x] Runtime preprocessor (`#if` / `#elseif` / `#else` / `#end`, `!` / `&&` / `||`, nesting)
- [x] `Math`, `Std` and `Map` resolve from scripts
- [x] `hscript.Bytes` compiled-script cache (versioned format; round-trips the supported syntax)
- [x] `hscript.Async` type-checks and transforms (was dead code before 1.3.0)
- [x] Haxe 4.2.5 through 4.3.7, verified in CI
- [x] `Interp.maxCallDepth`: runaway recursion raises a catchable script error instead of a
      native stack overflow (per-target defaults chosen from measured ceilings, 0 = unlimited)
- [x] `Interp.maxIterations` + `resetIterations()`: a per-frame loop-iteration budget, so
      `while (true) {}` in a mod fails as a script error at the loop's line instead of freezing
      the game; ticks `while` / `do..while` / `for` / key-value `for` in both backends

## Diagnostics

- [x] Script call-chain stack traces on runtime errors (`Error.stack`, innermost first)
- [x] "did you mean" suggestions for unknown variables (`Error.hint`)
- [x] Parser errors that name the expected token
- [x] Error positions (`origin:line`) on every runtime error

## Macro hygiene

- [x] `ClassExtendMacro` skips `@:deprecated` members, so shadow classes no longer emit `WDeprecated` warnings
      that point into the macro file itself

---

## TODO

- [x] Object spread `{...a, b: 1}` (not Haxe syntax - a deliberate superset extension)
- [x] Array literal spread `[...a, 2]` (not Haxe syntax)
- [ ] Multiple typed `catch` clauses (Haxe parity gap; a single typed or untyped catch works)
- [x] Class type parameters `class Box<T>` (erased)
- [ ] `interface` declarations and `implements` clauses (Haxe parity gap)
- [x] `enum abstract` (members + `Color.Member`)
- [ ] `abstract` declarations
- [x] Switch array/object patterns `case [a, b]:` / `case {x: v}:` (incl. `...rest`, nesting, literals)
- [ ] Sandboxing
- [ ] Wire `hscript.Bytes` into a loader path so the cache actually saves parse time at runtime
- [ ] `hscript.Checker` static analysis
