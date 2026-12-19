# hscript-seiun

[![CI](https://github.com/mohong2/hscript-seiun/actions/workflows/main.yml/badge.svg)](https://github.com/mohong2/hscript-seiun/actions/workflows/main.yml)

[English](README.md) | [中文](README_zh-CN.md)

A **super-combined HaxeScript runtime** for SeiunEngine — built on
[hscript-iris](https://github.com/crowplexus/hscript-iris) 1.1.3 as the base, fused
with [hscript-improved](https://github.com/FNF-CNE-Devs/hscript-improved) and
[hscript-plus](https://github.com/DleanJeans/hscript-plus).
All three are MIT-licensed; attribution is kept in [NOTICE](NOTICE).

Packages start at `hscript`: the merged runtime lives in `hscript.*`
(`hscript.Parser`, `hscript.Interp`, ...), with the iris utilities under
`hscript.iris.*`. The upstream `crowplexus` prefix is gone.

## Features

### From hscript-iris

- `import` + aliases (`import Foo as Bar`), `package`, `using`
- `final` constants, `enum`, `typedef` redirects
- null coalescing `??` / `??=`
- improved error handling and `showPosOnLog`
- for-loop iterator caching and other performance/memory optimizations

### From hscript-improved (FNF-CNE-Devs)

- **Script classes**: `class Foo { ... }`, `new Foo()`, fields/methods/`this`
- **CUSTOM_CLASSES macro**: script classes can `extends` engine classes
  (e.g. `class MySprite extends FlxSprite`); `_HSX` shadow classes are generated at
  compile time and engine methods can be overridden at runtime
- `scriptObject` (parent binding, `this` resolution)
- `static` / `public` variables and functions (`staticVariables` / `publicVariables`,
  `allowStaticVariables` / `allowPublicVariables`)
- `errorHandler`, `importFailedCallback`, `importBlocklist`, `importRedirects`
- `getRedirects` / `setRedirects`, `@:bypassAccessor`
- `_HSC` shadow classes for `Abstract` / `Enum` (UsingHandler macro)

### From hscript-plus

- **Script-to-script inheritance**: `class Dog extends Animal {}` (both script
  classes), instances are Dynamic objects with a `__sname__` + `super` chain;
  method overrides, inherited fields and `super.method()` all work
- access modifiers: `public` / `private` / `static` / `override` / `dynamic` / `inline`

### Merge extras

- **Compiled backend** (`hscript.Compiler`): the AST is lowered to closures for execution, on by
  default, with a per-instance `Interp.compiled` switch and an interpreter-only build define
- **Runtime guards**: `Interp.maxCallDepth` turns runaway recursion into a catchable script error
  instead of a native stack overflow, and `Interp.maxIterations` + `resetIterations()` stop a
  runaway loop at its own line instead of freezing the game
- **Linked call frames**: a call no longer copies the captured environment (`getLocal`/`copyLocals`
  expose the full name view)
- Key-value for loops: `for (k => v in map)`
- Script-class static variables are truly shared across instances
- Class-field assignment syncs locals and the variable table, so `obj.field`
  always reads the freshest value

### Haxe syntax additions

- **String interpolation**: `"v=$x"`, `"v=${x + 2}"`, `"${obj.field}"`;
  `$$` is the escaped dollar, just like Haxe
- **`cast`**: both `cast (x, T)` (checked against resolvable classes, raises
  "Cast error" on mismatch) and `cast x` (unchecked)
- **`untyped`**: parsed and evaluated as the wrapped expression
- **Generic constructor type parameters**: `new Array<Int>()`,
  `new Array<Array<Int>>()` (types are discarded, like a compile-time concept)
- **Object shorthand** (Haxe 4): `{x}` means `{x: x}`
- **Destructuring declarations** (Haxe 4):
  `var [a, b] = arr;` and `var {x, y} = obj;`
- **Spread calls** and **rest args**: `f(...arr)` and `function f(a, ...rest)`
- **Static members via the class name**: `M.staticMethod()`, `S.staticVar`,
  `S.staticVar = 9` — static fields are evaluated once at class declaration
- **Switch guards**: `case v if (v > 3):` binds `v` to the switched value
- **Or-patterns** (Haxe 4.2+ style): `case 1 | 2:`, `case "a" | "b" if (cond):`.
  A parenthesised bitwise OR still works: `case (1 | 2):`
- **Guarded wildcard cases**: `case _ if (cond):`
- **Destructuring extensions**: rest (`var [a, ...rest] = arr;`), rename
  (`var {x: y} = obj;`), defaults (`var {x = 1} = obj;`), nesting
  (`var {a: [b, c]} = obj;`), destructuring in `for ([a, b] in pairs)`, and the
  assignment form (`[a, b] = f();`, `{x} = obj;`)
- **Generic functions**: `function f<T>(x:T):T` (type parameters are erased)
- **Map comprehensions**: `[for (k => v in map) k => v]`
- **Regex literals**: `~/[a-z]+/i` — sugar for `new EReg(body, flags)`
- **Object spread**: `{...base, x: 1}` (later fields win; objects, script classes and maps)
- **Array spread**: `[0, ...xs, 9]`
- **Structural switch patterns**: `case [a, b]:`, `case [a, ...rest]:`, `case {x: v}:`,
  `case {p: {x: v}}:` — nestable, composable with literals, `_`, guards and or-patterns
- **`enum abstract`**: `enum abstract Color(Int) { var Red = 1; }`; `Red` and `Color.Red` both work
- **Class type parameters**: `class Box<T> { ... }` (erased)
- **Wildcard imports**: `import haxe.ds.*;`
- Untyped `catch (e)` and the bare empty statement `;`

Also fixed while testing: `++`/`--` on local variables, default values for
optional arguments, `?.` null-safe calls, and error propagation without
`-D hscriptPos`.

**Behaviour change in 1.3.0:** `case 1 | 2:` used to be parsed as the bitwise OR
expression `(1 | 2)` and therefore never matched anything. It is now an
or-pattern, matching Haxe. Write `case (1 | 2):` if you really mean the bitwise
OR.

## Diagnostics

Runtime errors carry the script call chain and, for typos, a suggestion:

    test.hx:3: Unknown variable: scroe (did you mean 'score'?)
      at update (test.hx:3)
      at onUpdate (test.hx:9)

- `hscript.Error` gained `hint` (the suggestion) and `stack` (innermost-first
  `name (file:line)` frames); `Printer.errorToString` prints both, so an `errorHandler`
  or a host `catch` sees the same text.
- Frames are three array writes per script call and the trace is only materialised when an error
  is built.
- Parser errors say what was expected: `Unexpected token: "{", expected ")"`.
- Unknown variables are matched against the in-scope names with a bounded Levenshtein search.

## Compiled backend

Scripts are executed by `hscript.Compiler` by default: the AST is lowered into a tree of
purpose-built closures instead of being walked by one 450-line `switch` per node. Compilation
only rearranges control flow - every value-producing operation still goes through the same
`Interp` helpers - so scripts behave identically. Anything the compiler does not lower
(`import`, `using`, class/enum declarations, map literals, spreads, pattern `switch`) falls back
to the interpreter for that subtree.

```haxe
interp.compiled = true;   // default when -D hscriptPos is set (the engine always sets it)
interp.compiled = false;  // tree-walking interpreter
```

`-D hscript_no_compiled` builds the interpreter-only configuration; CI runs the full suite both
ways. `test/TestCompiled.hx` executes every case through both backends on the same AST and
compares values, globals and error text. A host that rewrites an AST in place after executing it
should call `hscript.Compiler.invalidate(root)`; `hscript.Bytes` and `hscript.Printer` are
unaffected (the compiled form lives in a runtime-cache field on `Expr`, not in `ExprDef`).

## Runtime guards

Two script bugs used to be fatal at the process level. Both now arrive as ordinary script errors
through `errorHandler`, with a position and the script call trace.

```haxe
var interp = new hscript.Interp();

// 1. runaway recursion. Nested script calls used to overflow the native stack with no
//    message at all (~870 frames on cpp with the compiled backend, ~55 with the
//    tree-walker). This turns it into a catchable error instead.
interp.maxCallDepth = 256;        // default: 256 native / 64 eval-js / 32 interpreter-only build
                                  // 0 = unlimited

// 2. runaway loops. `while (true) {}` in a mod freezes the frame loop forever.
interp.maxIterations = 2_000_000; // 0 (default) = no budget
interp.resetIterations();         // arm once per execute(), or resetIterations(n) per frame
interp.execute(ast);
```

- Every loop form ticks in both backends (`while`, `do..while`, `for (x in y)`,
  `for (k => v in m)`); a budget of N allows exactly N iterations. Loops sample the budget once
  on entry, so an unarmed budget costs nothing per iteration but a predictable branch.
- Both guards are catchable inside the script. An exhausted budget stays disarmed, so catching
  it does not let the loop resume.
- This release also changed what `Interp.locals` means: it holds the current call frame only. Use
  `interp.getLocal(name)` / `hasLocal(name)` / `copyLocals()` if you reimplement `resolve`
  or read locals from a host callback.
- Measured ceilings, the choice of defaults and the raw numbers are in
  [docs/COMPAT.md](docs/COMPAT.md#recursion-ceilings).

## Performance

Two steps of this release are measured separately, because they target different costs.

### The compiled backend (eval target)

1.5.0 is a **-30% execution-time** release on the four-corpus total (-36% across the seven
corpora that include the micro-benchmarks), with parse unchanged. Measured interleaved against a
pristine `git archive HEAD` 1.4.0 checkout, eval target, `-D hscriptPos`, medians of two runs
each; per-corpus detail and the method are in [bench/README.md](bench/README.md):

| script | 1.4.0 | 1.5.0 | change |
| --- | --- | --- | --- |
| gameplay | 1.12 ms | 0.86 ms | **-23%** |
| classheavy | 10.18 ms | 9.01 ms | **-12%** |
| expression | 21.38 ms | 12.81 ms | **-40%** |
| shapes | 2.10 ms | 1.73 ms | **-17%** |
| **four-corpus TOTAL** | **34.78 ms** | **24.42 ms** | **-30%** |

(The same tree built with `-D hscript_no_compiled` measures 104.79 ms on the seven-corpus total,
i.e. 4% faster than 1.4.0 - almost all of the gain is the compiled backend.)

### Linked call frames (cpp target)

The remaining cost of a call was `locals = duplicate(capturedLocals)` - a `Map.copy()` of the
environment captured where the closure was created, ~100 ns per entry on hxcpp. It is now linked
instead of copied, so a frame only holds its own parameters. On the **cpp** target (what the engine
ships), alternating the release with and without the linked frame on one machine, medians of four
runs, exec only:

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

`shapes` is the extreme case: it is the corpus with the most function literals, i.e. the most
calls, which is exactly what the linked frame makes cheaper.

On the **eval** target the same change is within ~3% either way (three of seven corpora at or below
zero): an eval-side dynamic map lookup costs more than the `Map.copy()` it replaces, so
`Interp.LINK_CAPTURES` keeps the copy strategy there and only the two guards are left, which cost
one branch per loop iteration and two field reads per call. Force either strategy with
`-D hscript_link_captures` / `-D hscript_copy_captures`; the test-suite runs green on both.

Where it comes from:

- **node dispatch**: a script no longer pays a call into the 450-line evaluator per AST node
  (`interp.expr(EConst(1))` alone measured 180 ns on eval) - one small closure call instead;
- **field access** on anonymous objects skips the class/redirect/accessor lookup;
- **local writes** to parameters and block locals skip three global-scope lookups
  (`LocalVar.scope`);
- **script-class instantiation** copies scopes with `Map.copy()`, filters base-class members
  through a hash set and caches `Type.getInstanceFields` per class (34 µs -> 27 µs per `new`);
- `var` reuses the box it just created instead of re-reading `locals`;
- a **call frame** holds only its parameters - the creation-time environment is linked
  (`frameParent`), not copied, which removes ~100 ns per captured entry per call.

1.3.0 was the profiled rewrite that produced the previous large step: Measured with the
bundled `bench/` harness on the eval target with `-D hscriptPos` (the engine's
configuration); see [bench/README.md](bench/README.md) for the methodology,
corpus and acceptance thresholds.

| | before | after | change |
| --- | --- | --- | --- |
| parse (TOTAL) | 26.38 ms | 22.12 ms | **-16%** |
| execute (TOTAL) | 63.00 ms | 39.36 ms | **-38%** |

Both columns are medians of seven interleaved runs that alternate between a pristine
`git archive HEAD` checkout and the 1.3.0 tree on the same machine, so the comparison is
like-for-like. Using the single best run of each instead gives -11% parse and -38% execute.

Highlights: a substring fast path for string literals, no closure allocation in
the tokenizer, an array-backed pending-token stack instead of per-token
`TokenPos` objects, interned single-character tokens, a shared operator table
instead of ~40 closures per `Interp`, and a single-instance script-class
instantiation path instead of building a shadow parent instance and a second
interpreter per inheritance level.

`bench/micro/` holds tiny targeted corpora (`loop`, `call`, `field`, `tiny`) used to isolate one
interpreter path at a time; pass them with `BENCH_FILES` (see [bench/README.md](bench/README.md)).

Run it yourself:

```powershell
$env:BENCH_LABEL='mine'
haxe -cp . -cp bench -D hscriptPos -D CUSTOM_CLASSES `
  --macro "hscript.macros.UsingHandler.init()" `
  --macro "hscript.macros.ClassExtendMacro.init()" -main Bench --interp
$env:BENCH_COMPARE='baseline,mine'
haxe -cp . -cp bench -D hscriptPos -D CUSTOM_CLASSES `
  --macro "hscript.macros.UsingHandler.init()" `
  --macro "hscript.macros.ClassExtendMacro.init()" -main Bench --interp
```

## Runtime preprocessor (`#if`)

Scripts get Haxe-style **conditional execution** (parsed at runtime — this is not
compile-time conditional compilation):

```haxe
#if android
var plat = "android";
#elseif ios
var plat = "ios";
#else
var plat = "other";
#end
```

Supports `#if` / `#elseif` / `#else` / `#end`, `!`, `&&`, `||` and parentheses.
A key counts as "defined" when it is **present** in `Parser.preprocessorValues`
(the value is irrelevant — same semantics as Haxe `#if`); nested `#if` blocks and
multi-branch `#elseif` chains pair correctly.

Engine hosts (e.g. SeiunEngine's `HScript`) inject platform keys by default:
`android` / `ios` / `windows` / `linux` / `mac` / `web` / `html5` /
`desktop` / `mobile` / `sys`, plus `engine` / `engineName` / `hscript`.
Custom keys are easy to add:

```haxe
parser.preprocessorValues.set("myFeature", true);
```

The historical misspelled alias `preprocesorValues` (missing an "s") still works,
and writes to it are synced into `preprocessorValues`.

## Installation

```bat
haxelib git hscript-seiun https://github.com/mohong2/hscript-seiun.git
```

or, for local development:

```bat
haxelib dev hscript-seiun <path-to-repo>
```

Then, in `project.xml`:

```xml
<haxelib name="hscript-seiun"/>
<!-- optional: enable script classes extending engine classes -->
<define name="CUSTOM_CLASSES"/>
```

The `extraParams.hxml` at the repo root automatically injects the two compile-time
macros (`UsingHandler.init()` / `ClassExtendMacro.init()`), so no manual setup is
needed. See [docs/SETUP.md](docs/SETUP.md) for Haxe / OpenFL / Flixel examples.

## Testing

```bat
haxe -cp . -cp test -D hscriptPos -D CUSTOM_CLASSES ^
  --macro hscript.macros.UsingHandler.init() ^
  --macro hscript.macros.ClassExtendMacro.init() ^
  -main TestMain --interp
```

The default run exercises the compiled backend; add `-D hscript_no_compiled` to run the same
suite against the interpreter alone (both configurations report **656 passed, 0 failed**).

Covers: iris syntax, script classes, script-to-script inheritance, shared statics,
error handlers, import callbacks, blocklist, scriptObject, redirects, `using`,
macro-extended classes (extends engine classes), Bytes roundtrip, Printer,
key-value for loops, the runtime `#if` preprocessor, and a differential
compiled-vs-interpreted suite (`test/TestCompiled.hx`).
Test indices are also runnable standalone, e.g.
`-main TestConformance`, `-main TestParserSyntax`, `-main TestRuntimeExt`,
`-main TestMacrosLegacy`, `-main TestBytesCompat`.
Run the whole thing on Haxe 4.2.5 as well as 4.3.7 — both are supported and CI
covers both.

Benchmarks and the engine-level verification procedure are documented in
[bench/README.md](bench/README.md); the toolchain/cache matrix is in
[docs/COMPAT.md](docs/COMPAT.md).

## Configuration (macro scope)

`hscript.Config` controls the package prefixes scanned by the two macros
(defaults aligned with SeiunEngine's own package layout):

- `ALLOWED_CUSTOM_CLASSES`: packages whose classes get `_HSX` shadows
  (default `flixel/openfl/script/states/substates/backend/options/editors/mohong`)
- `ALLOWED_ABSTRACT_AND_ENUM`: packages whose abstracts/enums get `_HSC` shadows
- `DISALLOW_CUSTOM_CLASSES` / `DISALLOW_ABSTRACT_AND_ENUM`: module-level blocklist

**Warning:** do **not** add whole packages like `haxe` or `lime` — the macros would
process std classes and can break abstracts such as `haxe.Int64`; add specific
classes instead.

## Known limitations (inherited from upstream)

- `using StringTools;` (and `using` of a script class) works on the eval target as of
  1.3.0 - verified by probe. The upstream note about static-method reflection only
  applies to the neko target.
- Still missing (tracked in [docs/FEATURES.md](docs/FEATURES.md)): `interface`
  declarations / `implements` clauses, multiple typed `catch` clauses, and `abstract`
  declarations. Object spread, structural switch patterns and `enum abstract` were
  added in 1.3.0 and are no longer limitations.
- `hscript.Checker` static analysis is not wired into the runtime and has no test
  coverage.
- `hscript.Bytes` round-trips every supported construct and its format is now
  versioned, but nothing in the engine loads a cached script yet, so the cache does
  not currently save parse time at runtime. Decoding costs roughly a third of the
  parse phase; see [docs/COMPAT.md](docs/COMPAT.md).
- `import some.pkg.*;` resolves lazily: a Haxe runtime cannot enumerate a package, so a
  mistyped package prefix is accepted by `import` and fails on first use of one of its
  identifiers (`Unknown variable`) rather than at the `import` itself.
- In an or-pattern, an identifier alternative is a catch-all that matches any value and is
  tried left to right, so `case v | 5:` always matches through `v`. The guard only sees
  bindings made by the alternative that matched, which is why
  `case 5 | x if (x == 5):` raises `Unknown variable: x`.
- Script classes that override a `@:deprecated` base-class member fall back to the
  Haxe implementation; the shadow-class macro no longer generates a forwarding
  override for deprecated members (this is what removed the engine's `WDeprecated`
  warnings).

## License

MIT. This library is a merged derivative of four MIT projects:
hscript / hscript-iris / hscript-improved / hscript-plus.
Copyright and attribution are documented in [NOTICE](NOTICE) and [LICENSE](LICENSE).
