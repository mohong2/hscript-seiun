/*
 * hscript-seiun runtime suite: frame model and resource guards (MIT).
 * See LICENSE and NOTICE for details.
 */
package;

import hscript.Expr;
import hscript.Interp;
import hscript.Parser;

/**
 * Two things live here.
 *
 * 1. The frame model. A call no longer copies the creation-time
 *    environment map; it allocates an empty parameter frame and links to the
 *    captured environment. Everything a script can observe about scoping has to
 *    stay exactly the same, including the cases where a closure shares a binding
 *    with the frame that created it.
 *
 * 2. The resource guards: maxCallDepth turns runaway recursion into a
 *    catchable script error instead of a native stack overflow, and the
 *    iteration budget does the same for infinite loops.
 */
class TestRuntime {
	static function parse(code:String):Expr {
		var p = new Parser();
		p.allowTypes = true;
		p.allowJSON = true;
		p.allowMetadata = true;
		return p.parseString(code, "rt.hx");
	}

	static function execute(code:String, ?setup:Interp->Void, ?compiled:Bool):{interp:Interp, err:String} {
		var i = new Interp();
		if (compiled != null)
			i.compiled = compiled;
		if (setup != null)
			setup(i);
		var err:String = null;
		try {
			i.execute(parse(code));
		} catch (e:Dynamic) {
			err = Std.string(e);
		}
		return {interp: i, err: err};
	}

	/** Runs the same source on both backends and compares value, globals and error. */
	static function bothWays(h:TestHarness, code:String, wantValue:Dynamic, name:String, ?setup:Interp->Void, ?varName:String):Void {
		var on = execute(code, setup, true);
		var off = execute(code, setup, false);
		var key = varName == null ? "r" : varName;
		var vOn = on.err != null ? "error=" + on.err : on.interp.variables.get(key);
		var vOff = off.err != null ? "error=" + off.err : off.interp.variables.get(key);
		h.eq(vOff, vOn, name + " [both backends agree, got " + Std.string(vOn) + " vs " + Std.string(vOff) + "]");
		if (wantValue != null)
			h.eq(vOn, wantValue, name + " [value]");
	}

	public static function run(h:TestHarness):Void {
		frameModel(h);
		framesHelpers(h);
		depthGuard(h);
		iterationBudget(h);
	}

	// ---- 1. the frame model ----

	static function frameModel(h:TestHarness):Void {
		// a closure writes through to the binding it captured, not to a copy
		bothWays(h, "var x = 0; function inc() { x = x + 1; } inc(); inc(); var r = x;", 2, "frame: closure mutates captured var");

		// ...but a parameter of the same name shadows it instead of writing through
		bothWays(h, "var a = 1; function f(a) { a = 99; return a; } var got = f(5); var r = a * 100 + got;", 199,
			"frame: parameter shadows captured var");

		// a nested function shares the enclosing function frame bindings
		bothWays(h, "function outer() { var y = 10; function inner() { y = y + 5; } inner(); return y; } var r = outer();", 15,
			"frame: nested function shares enclosing local");

		// recursion: each call gets its own parameter frame, the capture is shared
		bothWays(h, "var total = 0; function sum(k) { if (k <= 0) return total; total = total + k; return sum(k - 1); } var r = sum(4);",
			10, "frame: recursive calls keep their own parameters");

		// the inner closure captures the *parameter* box, the outer global stays put
		bothWays(h, "var v = 1; function f(v) { function g() { v = v + 1; } g(); return v; } var got = f(10); var r = got * 100 + v;",
			1101, "frame: closure over a parameter does not touch the global");

		// two sibling closures created in the same frame share one binding
		bothWays(h, "var c = 0; function incA() { c += 1; } function incB() { c += 10; } incA(); incB(); incA(); var r = c;", 12,
			"frame: sibling closures share the captured binding");

		// parameters are visible to a host callback through getLocal
		var sawParam:Bool = false;
		var sawCaptured:Bool = false;
		var i = new Interp();
		var self:Interp = i;
		i.variables.set("probe", function() {
			var l = self.getLocal("p");
			sawParam = l != null && l.r == 42;
			var c = self.getLocal("shared");
			sawCaptured = c != null && c.r == 7;
		});
		i.execute(parse("var shared = 7; function f(p) { probe(); } f(42);"));
		h.check(sawParam, "frame: getLocal sees a live parameter");
		h.check(sawCaptured, "frame: getLocal sees a captured variable");
		h.check(i.getLocal("shared") == null, "frame: script-level vars live in variables, not in locals");

		// copyLocals() is the flattened view the old code kept in locals
		var flatOk:Bool = false;
		var i2 = new Interp();
		var self2:Interp = i2;
		i2.variables.set("probe", function() {
			var m = self2.copyLocals();
			var p = m.get("p"), c = m.get("shared");
			flatOk = p != null && p.r == 1 && c != null && c.r == 9;
		});
		i2.execute(parse("var shared = 9; function f(p) { probe(); } f(1);"));
		h.check(flatOk, "frame: copyLocals flattens captured + current frame");
	}

	static function framesHelpers(h:TestHarness):Void {
		// a script-level shadowing declaration is still restored when the call returns
		bothWays(h, "var x = 5; function f() { var x = 1; return x; } var got = f(); var r = got * 10 + x;", 15,
			"frame: local var shadows a global and is restored");

		// try/catch leaves no stale binding behind
		bothWays(h, "var e = 3; function f() { try { throw 1; } catch (e) { } return e; } var r = f();", 3,
			"frame: catch variable does not outlive its block");

		// pattern bindings and named local functions are local-only as well: a write
		// to one must not write through to a same-named global (1.5.0 tagged
		// parameters / block vars / loop vars; these boxes still defaulted to 0).
		bothWays(h, "var v = 1; switch (5) { case v: v = 2; } var r = v;", 1,
			"frame: switch binding does not write through to a same-named global");
		bothWays(h, "var f = 1; function g() { function f() return 3; f = null; } g(); var r = f;", 1,
			"frame: named local function does not write through to a same-named global");
	}

	// ---- 2. the depth guard ----

	static function depthGuard(h:TestHarness):Void {
		var run1 = execute("function f() return f(); f();", function(i:Interp) { i.maxCallDepth = 60; });
		h.check(run1.err != null, "depth: runaway recursion raises a script error instead of crashing");
		h.check(run1.err != null && run1.err.indexOf("call depth") >= 0, "depth: message mentions call depth (got " + Std.string(run1.err) + ")");
		h.check(run1.err != null && run1.err.indexOf("maxCallDepth") >= 0, "depth: message points at the knob");

		// a script can catch it, exactly like any other script error
		var caught = execute("var caught = false; function f() return f(); try { f(); } catch (e) { caught = true; }",
			function(i:Interp) { i.maxCallDepth = 40; });
		h.eq(caught.interp.variables.get("caught"), true, "depth: catchable from inside the script");

		// the interpreter is still usable afterwards (depth counter restored)
		var i = new Interp();
		i.maxCallDepth = 40;
		try i.execute(parse("function f() return f(); f();")) catch (e:Dynamic) {}
		i.execute(parse("var r = 6 * 7;"));
		h.eq(i.variables.get("r"), 42, "depth: interpreter recovers after the error");

		// under the limit nothing changes
		bothWays(h, "function f(n) return n <= 0 ? 0 : 1 + f(n - 1); var r = f(20);", 20,
			"depth: recursion under the limit works", function(i:Interp) { i.maxCallDepth = 25; });

		// the limit is enforced, and 0 means unlimited
		var tight = execute("function f(n) return n <= 0 ? 0 : 1 + f(n - 1); var r = f(20);", function(i:Interp) { i.maxCallDepth = 5; });
		h.check(tight.err != null && tight.err.indexOf("call depth") >= 0, "depth: limit enforced");
		var unlimited = execute("function f(n) return n <= 0 ? 0 : 1 + f(n - 1); var r = f(20);", function(i:Interp) { i.maxCallDepth = 0; });
		h.eq(unlimited.err, null, "depth: 0 disables the guard");
		h.eq(unlimited.interp.variables.get("r"), 20, "depth: 0 disables the guard (value)");

		// the default is on and below the measured native ceiling
		var d = new Interp();
		h.check(d.maxCallDepth > 0, "depth: guard on by default (got " + d.maxCallDepth + ")");
		var def = execute("function f() return f(); f();");
		h.check(def.err != null && def.err.indexOf("call depth") >= 0, "depth: default limit protects an unconfigured interpreter");
	}

	// ---- 3. the iteration budget ----

	static function iterationBudget(h:TestHarness):Void {
		// off by default: a normal loop just runs
		bothWays(h, "var n = 0; while (n < 100) n++; var r = n;", 100, "budget: unlimited by default");

		// an armed budget turns an endless loop into an error at the loop line
		var loop = execute("while (true) { }", function(i:Interp) {
			i.maxIterations = 1000;
			i.resetIterations();
		});
		h.check(loop.err != null, "budget: infinite loop is interrupted");
		h.check(loop.err != null && loop.err.indexOf("iteration budget") >= 0, "budget: message mentions the budget (got " + Std.string(loop.err) + ")");

		// one tick per iteration, so a budget of exactly N allows N iterations
		var exact = execute("var n = 0; while (n < 100) n++; var r = n;", function(i:Interp) {
			i.maxIterations = 100;
			i.resetIterations();
		});
		h.eq(exact.err, null, "budget: exactly N iterations fit a budget of N");
		h.eq(exact.interp.variables.get("r"), 100, "budget: loop completed (value)");
		var oneLess = execute("var n = 0; while (n < 100) n++; var r = n;", function(i:Interp) {
			i.maxIterations = 99;
			i.resetIterations();
		});
		h.check(oneLess.err != null && oneLess.err.indexOf("iteration budget") >= 0, "budget: one iteration over the budget errors");

		// every loop form is counted, and resetIterations(budget) overrides the field
		var doWhile = execute("var n = 0; do { n++; } while (n < 50);", function(i:Interp) { i.resetIterations(10); });
		h.check(doWhile.err != null && doWhile.err.indexOf("iteration budget") >= 0, "budget: do-while is counted");
		var forLoop = execute("var s = 0; for (k in 0...50) s += k;", function(i:Interp) { i.resetIterations(10); });
		h.check(forLoop.err != null && forLoop.err.indexOf("iteration budget") >= 0, "budget: for-in is counted");
		var kvLoop = execute("var m = [\"a\" => 1]; var s = 0; for (k => v in m) s += v;", function(i:Interp) { i.resetIterations(0); });
		h.eq(kvLoop.err, null, "budget: a budget of 0 disables the check again");

		// re-arming per callback keeps a healthy script alive across frames
		var i2 = new Interp();
		i2.maxIterations = 200;
		var ast = parse("var n = 0; while (n < 150) n++;");
		var ok = true;
		try {
			for (frame in 0...3) {
				i2.resetIterations();
				i2.execute(ast);
			}
		} catch (e:Dynamic) ok = false;
		h.check(ok, "budget: resetIterations re-arms the budget for the next call");

		// a script may catch the budget error, but the budget stays spent
		var caught = execute("var caught = false; try { while (true) { } } catch (e) { caught = true; }", function(i:Interp) {
			i.maxIterations = 500;
			i.resetIterations();
		});
		h.eq(caught.interp.variables.get("caught"), true, "budget: catchable from inside the script");

		// both backends report the same thing, message included
		var on = execute("while (true) { }", function(i:Interp) { i.resetIterations(300); }, true);
		var off = execute("while (true) { }", function(i:Interp) { i.resetIterations(300); }, false);
		h.eq(off.err, on.err, "budget: both backends report the same error");
	}
}
