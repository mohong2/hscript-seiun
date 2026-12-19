/*
 * hscript-seiun differential test-suite for the compiled backend (MIT).
 * See LICENSE and NOTICE for details.
 */
package;

import hscript.Compiler;
import hscript.Expr;
import hscript.Interp;
import hscript.Parser;

/**
 * The compiled backend (hscript.Compiler) and the tree-walking interpreter must
 * be observationally identical: same final values, same globals, same error
 * text (including positions and script stack frames).
 *
 * Every case in this suite is executed twice on the *same* AST - once with
 * Interp.compiled = true and once with it off - and the two observations are
 * compared. Cases deliberately cover both backends: constructs the compiler
 * lowers (arithmetic, calls, loops, switch, try, classes) and constructs it
 * leaves to the interpreter (imports, patterns, map literals, spreads).
 */
class TestCompiled {
	static function newParser():Parser {
		var p = new Parser();
		p.allowTypes = true;
		p.allowJSON = true;
		p.allowMetadata = true;
		return p;
	}

	static function parse(code:String):Expr {
		return newParser().parseString(code, "cmp.hx");
	}

	/** Observes one execution: the returned value, the thrown error, the globals. */
	static function observe(ast:Expr, compiled:Bool):String {
		var i = new Interp();
		i.compiled = compiled;
		var out = "";
		try {
			var v:Dynamic = i.execute(ast);
			out = "value=" + Std.string(v);
		} catch (e:Dynamic) {
			out = "error=" + Std.string(e);
		}
		var keys:Array<String> = [];
		for (k in i.variables.keys())
			if (k != null && k != "null" && k != "true" && k != "false" && k != "trace")
				keys.push(k);
		keys.sort(Reflect.compare);
		for (k in keys) {
			var v:Dynamic = i.variables.get(k);
			out += "\n  " + k + " = " + (Reflect.isFunction(v) ? "<fn>" : Std.string(v));
		}
		return out;
	}

	/** Finds the field list of the first script class in an expression tree. */
	static function findClassFields(e:Expr):Array<Expr> {
		if (e == null)
			return null;
		switch (e.e) {
			case EClass(_, fields, _, _): return fields;
			case EBlock(l):
				if (l != null) for (x in l) { var f = findClassFields(x); if (f != null) return f; }
			case EParent(x), EMeta(_, _, x), ECheckType(x, _): return findClassFields(x);
			default:
		}
		return null;
	}

	/** True when both backends agree on value, globals and errors. */
	static function same(code:String):Bool {
		var ast = parse(code);
		var a = observe(ast, true);
		var b = observe(ast, false);
		if (a != b) {
			trace("  compiled: " + a.split("\n").join(" | "));
			trace("  interp  : " + b.split("\n").join(" | "));
			return false;
		}
		return true;
	}

	static function cases():Array<{name:String, src:String}> {
		return [
			// ---- constants, operators, assignment ----
			{name: "const + arithmetic", src: "var a = 1 + 2 * 3 - 4 / 2; var b = a % 5; var r = a * 100 + b;"},
			{name: "float vs int division", src: "var r = 7 / 2; var i = Std.int(r);"},
			{name: "bitwise and shifts", src: "var r = (5 & 3) | (8 ^ 1); var s = (1 << 4) + (256 >> 2) + (-16 >>> 28);"},
			{name: "string concat", src: 'var r = "a" + 1 + true + 2.5;'},
			{name: "comparisons", src: 'var r = (1 < 2) + (2 <= 2) + (3 > 4) + (4 >= 4) + (1 == 1) + (1 != 2);'},
			{name: "compound assigns", src: "var a = 10; a += 5; a -= 3; a *= 2; a /= 4; a %= 5; a |= 8; a &= 12; a ^= 3; a <<= 2; a >>= 1; var r = a;"},
			{name: "null coalescing", src: "var a = null; var b = a ?? 7; a = 3; var c = a ?? 9; var d = (null ?? null) ?? 11; var r = b + c + d;"},
			{name: "null-safe access", src: "var o = null; var r = [o?.x, o?.f()]; var p = {f: function() return 4}; var q = p?.f();"},
			{name: "unary operators", src: "var a = 5; var b = -a; var c = !true; var d = ~0; var e = a++; var f = ++a; var g = a--; var h = --a; var r = a;"},
			{name: "ternary chains", src: 'var x = 5; var r = x > 10 ? "big" : x > 3 ? "mid" : "small";'},
			{name: "evaluation order", src: "var log = []; function t(v) { log.push(v); return v; } var r = t(1) + t(2) * t(3);"},

			// ---- variables and scope ----
			{name: "shadowing in blocks", src: "var a = 1; { var a = 2; } var r = a;"},
			{name: "var without initialiser", src: "var a; var r = a == null;"},
			{name: "const final", src: "final k = 4; var r = k * 2;"},

			// ---- control flow ----
			{name: "if/else chain", src: "var r = 0; for (i in 0...10) { if (i % 3 == 0) r += 1; else if (i % 3 == 1) r += 10; else r += 100; }"},
			{name: "while + break/continue", src: "var i = 0; var r = 0; while (i < 20) { i++; if (i % 2 == 0) continue; if (i > 15) break; r += i; }"},
			{name: "do..while", src: "var i = 0; var r = 0; do { r += i; i++; } while (i < 5);"},
			{name: "for over array and range", src: "var r = 0; for (v in [1, 2, 3]) r += v; for (i in 0...4) r += i;"},
			{name: "nested loops with break", src: "var r = 0; for (i in 0...5) { for (j in 0...5) { if (j == 3) break; r += 1; } }"},
			{name: "return from inside loop", src: 'function f() { for (i in 0...10) { if (i == 4) return i * 2; } return -1; } var r = f();'},
			{name: "switch literals", src: 'function f(v) { switch (v) { case 1: return "one"; case 2: return "two"; default: return "other"; } } var r = f(1) + f(2) + f(9);'},
			{name: "switch strings + default", src: 'var r = switch ("b") { case "a": 1; case "b": 2; default: 3; };'},
			{name: "switch or-pattern", src: "function f(v) { switch (v) { case 1 | 2 | 3: return 10; default: return 0; } } var r = f(2) + f(7);"},
			{name: "switch guard", src: 'function f(v) { switch (v) { case x if (x > 5): return "big"; default: return "small"; } } var r = f(9) + f(1);'},
			{name: "switch binding", src: "var r = switch (7) { case v: v * 2; };"},
			{name: "switch array pattern (fallback)", src: "var r = switch ([2, 3]) { case [a, b]: a * b; default: 0; };"},
			{name: "switch object pattern (fallback)", src: "var o = {p: {x: 4}}; var r = switch (o) { case {p: {x: v}}: v; default: 0; };"},

			// ---- functions ----
			{name: "function defaults and rest", src: "function f(a, b = 2, ...rest) { var s = a + b; for (v in rest) s += v; return s; } var r = f(1) + f(1, 5) + f(1, 1, 10, 20);"},
			{name: "recursion", src: "function fib(n) return n < 2 ? n : fib(n - 1) + fib(n - 2); var r = fib(10);"},
			{name: "closures capture", src: "function make(n) { return function(x) return x + n; } var add5 = make(5); var r = add5(2);"},
			{name: "closure over loop variable", src: "var fs = []; for (i in 0...3) fs.push(function() return i); var r = fs[0]() + fs[1]() + fs[2]();"},
			{name: "spread call", src: "function f(a, b, c) return a * 100 + b * 10 + c; var args = [1, 2, 3]; var r = f(...args);"},
			{name: "anonymous function iife", src: "var r = (function(a) return a * 3)(4);"},
			{name: "nested functions", src: "var r = 0; function outer() { function inner() { return 2; } return inner() + 1; } r = outer();"},

			// ---- objects and arrays ----
			{name: "object literal + access", src: 'var o = {a: 1, b: "x", c: {d: [1, 2]}}; var r = o.a + o.c.d.length;'},
			{name: "object field function", src: "var o = {v: 3, f: function() return this.v * 2}; var r = o.v;"},
			{name: "object spread (fallback)", src: "var a = {x: 1, y: 2}; var b = {...a, y: 9}; var r = b.x * 10 + b.y;"},
			{name: "array ops", src: "var a = [3, 1, 2]; a.push(4); var r = a.length * 10 + a[0];"},
			{name: "array spread (fallback)", src: "var a = [1, 2]; var b = [0, ...a, 3]; var r = b.length * 10 + b[3];"},
			{name: "map literal (fallback)", src: 'var m = ["a" => 1, "b" => 2]; var r = m.get("a") + m.get("b");'},
			{name: "array comprehension (fallback)", src: "var a = [for (i in 0...4) i * i]; var r = a.length + a[3];"},
			{name: "destructuring (fallback)", src: "var arr = [1, 2]; var [a, b] = arr; var obj = {x: 5, y: 6}; var {x, y} = obj; var r = a + b + x + y;"},

			// ---- errors / try ----
			{name: "try/catch catches throw", src: 'var r = 0; try { throw "boom"; } catch (e) { r = e.length; }'},
			{name: "try/catch flow", src: "function f() { try { return 1; } catch (e) { return 2; } } var r = f();"},
			{name: "return inside try", src: "function f() { try { for (i in 0...5) { if (i == 2) return i; } } catch (e) {} return -1; } var r = f();"},
			{name: "error: unknown variable", src: "var score = 1; var x = scroe;"},
			{name: "error: null access", src: "var o = null; var r = o.field;"},
			{name: "error: missing fn", src: "function inner() return nope; function outer() return inner(); outer();"},

			// ---- classes ----
			{name: "script class basic", src: "class P { public var x = 1; public function new() {} public function get2() return x * 2; } var p = new P(); p.x = 5; var r = p.get2();"},
			{name: "script class inheritance", src: 'class A { public function who() return "a"; } class B extends A { public function who2() return "b"; } var o = new B(); var r = o.who() + o.who2();'},
			{name: "script class statics", src: "class C { static var n = 0; public function new() { n++; } } new C(); new C(); var r = C.n;"},
			{name: "enum + switch on ctor (fallback)", src: "enum E { A(v:Int); B; } var e = A(3); var r = switch (e) { case A(v): v; case B: 0; };"},
			{name: "import + use (fallback)", src: "import Math; var r = Math.max(2, 5);"},
			{name: "cast checked", src: "var v:Dynamic = 3; var r = cast (v, Int) + 1;"},
			{name: "string interpolation", src: 'var x = 2; var r = "v=" + "$${x * 3}";'},
			{name: "regex literal", src: 'var re = ~/a(b+)c/; var m = re.match("xabbbc"); var r = m ? re.matched(1) : "no";'},
			{name: "metadata passthrough", src: "@:keep var a = 2; var r = a;"}
		];
	}

	public static function run(h:TestHarness):Void {
		// 1. observational parity over the whole battery
		for (c in cases())
			h.check(same(c.src), "compiled parity: " + c.name);

		// 2. a cached compiled form must survive being executed again, and the
		//    interpreter must still agree after the compiled run
		var ast = parse("var a = 1; for (i in 0...10) a += i; a;");
		var first = observe(ast, true);
		var second = observe(ast, true);
		var third = observe(ast, false);
		h.check(first == second, "compiled: identical repeat runs");
		h.check(first == third, "compiled: interpreter agrees after a compiled run");

		// 3. invalidate() must drop the memoised form and recompile correctly
		var compiledBefore = ast.cfn != null;
		Compiler.invalidate(ast);
		var dropped = ast.cfn == null;
		var afterInvalidate = observe(ast, true);
		h.check(compiledBefore, "compiled: form is memoised on the AST node");
		h.check(dropped, "compiled: invalidate() clears the memo");
		h.check(afterInvalidate == first, "compiled: recompiled result matches");

		// 3b. invalidate() must also reach into class bodies: EClass is an interpreted
		//     node, but its field expressions are evaluated through exprReturn() and
		//     therefore carry compiled forms of their own.
		var classAst = parse("class C { public function f() return 1; } var r = new C().f();");
		var classBefore = observe(classAst, true);
		var classFields = findClassFields(classAst);
		var fieldCompiled = false;
		if (classFields != null) for (f in classFields) if (f.cfn != null) fieldCompiled = true;
		h.check(fieldCompiled, "compiled: class field bodies are memoised");
		Compiler.invalidate(classAst);
		var fieldStillCompiled = false;
		if (classFields != null) for (f in classFields) if (f.cfn != null) fieldStillCompiled = true;
		h.check(!fieldStillCompiled, "compiled: invalidate() recurses into EClass fields");
		h.check(observe(classAst, true) == classBefore, "compiled: recompiled class result matches");

		// 4. functions are compiled once and reused across interpreters
		var fnAst = parse("function f(x) return x + 1; var r = f(41);");
		h.check(observe(fnAst, true) == observe(fnAst, true), "compiled: function bodies are reusable");

		// 5. toggling the flag on a live interpreter switches backends
		var toggleAst = parse("var n = 0; for (i in 0...5) n += i; n;");
		var i = new Interp();
		var onValue:Dynamic = i.execute(toggleAst);
		i.compiled = false;
		var offValue:Dynamic = i.execute(toggleAst);
		h.check(onValue == offValue && onValue == 10, "compiled: toggling Interp.compiled keeps results");

		// 6. explicit interpreter mode still runs
		var off = new Interp();
		off.compiled = false;
		h.check(off.execute(parse("var r = 1 + 1; r;")) == 2, "interp: explicit interpreter mode still runs");
	}
}
