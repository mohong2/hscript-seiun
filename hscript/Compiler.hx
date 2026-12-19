/*
 * hscript-seiun — SeiunEngine's merged HaxeScript runtime (MIT).
 * See LICENSE and NOTICE for details.
 */
package hscript;

import haxe.Constraints.IMap;
import hscript.Expr;
import hscript.Tools;
import hscript.Interp;
import hscript.Interp.LocalVar;

/**
 * Compiled execution backend ("fast path") for hscript.Interp.
 *
 * Interp.expr is a tree-walking evaluator: every AST node is one call into a
 * ~450-line switch, and a call into a method that large is expensive on some
 * targets - the eval VM sizes the callee frame from every local declared
 * anywhere in the method, which measured ~180 ns of pure per-node overhead
 * before the node did any work at all.
 *
 * Compiler lowers an AST into a tree of purpose-built closures instead: one
 * tiny closure per node, no dispatch switch, and the operator / statement kind
 * is chosen once at compile time instead of on every evaluation.
 *
 * ## Correctness strategy
 *
 * Compilation only rearranges control flow. Every value-producing operation
 * still goes through the very same Interp helpers the tree-walker uses
 * (resolve, writeIdent, get, set, fcall, call, cnew, increment,
 * applyAssignOp, makeIterator, makeFunction, ...), so scoping, script
 * classes, super, property access, import redirects, error messages and script
 * stack traces are identical by construction.
 *
 * Anything this class does not compile falls back to Interp.expr for that
 * whole subtree, so an uncovered construct is merely slower, never different.
 *
 * The compiled form is memoised on the AST node itself (Expr.cfn): the cost is
 * paid once per parsed script, and because a compiled node takes the
 * interpreter as an argument it stays valid across the fresh Interp instances
 * a host creates per execution (and per script-class instance).
 *
 * ## Coverage
 *
 * Compiled: constants, identifiers, blocks, var, if/else, while, do..while,
 * for, break/continue/return, most binary operators (including =, the compound
 * assignments, &&, ||, ??), unary operators, field and array reads/writes,
 * calls (including method calls and spread arguments), array/object literals,
 * new, throw, try/catch, ternaries, literal-only switch, function literals,
 * cast (x, T) and metadatas.
 *
 * Falls back to the tree-walker: imports, using, class and enum declarations,
 * map literals ([k => v]), object/array spread, destructuring or enum patterns
 * in switch.
 *
 * @see hscript.Interp.compiled
 */
#if hscriptPos
/**
 * Positions are required: the compiled backend mirrors the interpreter's
 * `curExpr` bookkeeping for error positions and script call frames, and the
 * memoisation slot (`Expr.cfn`) only exists on the position-aware AST class.
 * Without -D hscriptPos the library falls back to the tree-walking
 * interpreter (`Interp.compiled` is false there).
 */
class Compiler {
	public static inline var VERSION = "1.5.0";

	/**
	 * Compiles e (memoised on the node) into a closure that evaluates it
	 * against the interpreter it is called with.
	 */
	public static function compile(e: Expr): Interp -> Dynamic {
		var c: Interp -> Dynamic = e.cfn;
		if (c != null)
			return c;
		c = build(e);
		e.cfn = c;
		return c;
	}

	/**
	 * Drops the memoised compiled form of e and (recursively) of its children.
	 * Call this after mutating an AST that has already been executed, e.g. from
	 * a hot-reload path that rewrites a tree in place.
	 */
	public static function invalidate(e: Expr): Void {
		if (e == null)
			return;
		e.cfn = null;
		switch (e.e) {
			case EBlock(l): if (l != null) for (x in l) invalidate(x);
			case EParent(x), EMeta(_, _, x), ECheckType(x, _), EUnop(_, _, x), EThrow(x),
				EVar(_, _, x, _, _, _):
				invalidate(x);
			case EField(x, _, _): invalidate(x);
			case EBinop(_, a, b), EArray(a, b), EWhile(a, b), EDoWhile(a, b), EFor(_, a, b, _):
				invalidate(a); invalidate(b);
			case ECall(c2, args):
				invalidate(c2);
				if (args != null) for (a in args) invalidate(a);
			case EIf(c2, a, b):
				invalidate(c2); invalidate(a); invalidate(b);
			case EArrayDecl(l): if (l != null) for (x in l) invalidate(x);
			case ENew(_, params): if (params != null) for (x in params) invalidate(x);
			case ETry(x, _, _, c2): invalidate(x); invalidate(c2);
			case EObject(fl): if (fl != null) for (f in fl) invalidate(f.e);
			case ETernary(c2, a, b): invalidate(c2); invalidate(a); invalidate(b);
			case ESwitch(x, cases, def):
				invalidate(x);
				if (cases != null) for (cs in cases) { if (cs.values != null) for (v in cs.values) invalidate(v); invalidate(cs.expr); invalidate(cs.ifExpr); }
				invalidate(def);
			case EFunction(_, body, _, _, _, _, _): invalidate(body);
			case EClass(_, fields, _, _):
				// Class bodies are evaluated through exprReturn(), which uses the
				// compiled forms of their field expressions - so they are part of
				// the memoised tree even though EClass itself is an interpreted node.
				if (fields != null) for (f in fields) invalidate(f);
			case EReturn(x): invalidate(x);
			default:
		}
	}

	static inline function isMapValue(o: Dynamic): Bool {
		return (o is IMap);
	}

	static inline function getMap(map: Dynamic, key: Dynamic): Dynamic {
		return cast(map, IMap<Dynamic, Dynamic>).get(key);
	}

	static inline function setMap(map: Dynamic, key: Dynamic, value: Dynamic): Void {
		cast(map, IMap<Dynamic, Dynamic>).set(key, value);
	}

	// ---------------------------------------------------------------- build

	/** Lowers one node. The result never re-enters the compiler at runtime. */
	static function build(e: Expr): Interp -> Dynamic {
		var fn: Interp -> Dynamic = switch (e.e) {
			case EConst(c):
				var v: Dynamic = switch (c) {
					case CInt(i): i;
					case CFloat(f): f;
					case CString(s): s;
					#if !haxe3
					case CInt32(i): i;
					#end
				};
				function(i) return v;

			case EIdent(id):
				function(i) {
					i.curExpr = e;
					return i.resolve(id);
				};

			case EParent(x):
				compile(x);

			case EBlock(list):
				buildBlock(list);

			case EField(x, f, s):
				buildField(e, x, f, s);

			case EBinop(op, a, b):
				buildBinop(e, op, a, b);

			case EUnop(op, prefix, x):
				buildUnop(e, op, prefix, x);

			case ECall(callee, params):
				buildCall(e, callee, params);

			case EIf(c2, a, b):
				buildIf(e, c2, a, b);

			case EWhile(c2, body):
				buildWhile(e, c2, body);

			case EDoWhile(c2, body):
				buildDoWhile(e, c2, body);

			case EFor(v, it, body, ithv):
				buildFor(e, v, it, body, ithv);

			case EVar(name, _, v, isConst, isPublic, isStatic):
				buildVar(e, name, v, isConst, isPublic, isStatic);

			case EBreak:
				function(i) return i.signalBreak();

			case EContinue:
				function(i) return i.signalContinue();

			case EReturn(v):
				if (v == null) function(i) return i.signalReturn(null);
				else {
					var fv = compile(v);
					function(i) {
						i.curExpr = e;
						return i.signalReturn(fv(i));
					};
				}

			case EArray(arr, index):
				buildArrayAccess(e, arr, index);

			case EArrayDecl(list):
				buildArrayDecl(e, list);

			case ENew(cl, params):
				var fargs = buildArgs(params);
				function(i) {
					i.curExpr = e;
					return i.cnew(cl, fargs(i));
				};

			case EThrow(x):
				var fx = compile(x);
				function(i): Dynamic {
					i.curExpr = e;
					throw fx(i);
				};

			case ETry(body, vname, _, ecatch):
				buildTry(e, body, vname, ecatch);

			case EObject(fields):
				buildObject(e, fields);

			case ETernary(c2, a, b):
				buildTernary(e, c2, a, b);

			case ESwitch(subject, cases, def):
				buildSwitch(e, subject, cases, def);

			case EFunction(params, body, name, _, isPublic, isStatic, isOverride):
				function(i) {
					i.curExpr = e;
					return i.makeFunction(params, body, name, isPublic, isStatic, isOverride);
				};

			case ECheckType(x, t):
				var fx = compile(x);
				function(i) {
					i.curExpr = e;
					var v: Dynamic = fx(i);
					switch (t) {
						case CTPath(p):
							var target = p.pack.concat([p.name]).join(".");
							var cl = Tools.getClass(target);
							if (cl != null && v != null && !Std.isOfType(v, cl))
								i.error(ECustom("Cast error: " + Std.string(v) + " cannot be cast to " + target));
						default:
					}
					return v;
				};

			case EDirectValue(value):
				var v: Dynamic = value;
				function(i) return v;

			case EMeta(_, _, x):
				compile(x);

			case EIgnore(_):
				function(i) return null;

			// --- interpreted fallbacks ------------------------------------
			// These mutate interpreter-wide state (imports, class/enum
			// registries) or need the pattern machinery in Interp; running the
			// tree-walker on that subtree is both simpler and exactly
			// equivalent.
			case EImport(_, _), EUsing(_), EClass(_, _, _, _), EEnum(_, _):
				function(i) return i.expr(e);
		};
		return fn;
	}

	// ------------------------------------------------------------- helpers

	static function buildBlock(list: Array<Expr>): Interp -> Dynamic {
		if (list == null || list.length == 0)
			return function(i) return null;
		var fns = [for (x in list) compile(x)];
		switch (fns.length) {
			case 1:
				var f0 = fns[0];
				return function(i) {
					var old = i.declared.length;
					var v: Dynamic = f0(i);
					i.restore(old);
					return v;
				};
			case 2:
				var f0 = fns[0], f1 = fns[1];
				return function(i) {
					var old = i.declared.length;
					f0(i);
					var v: Dynamic = f1(i);
					i.restore(old);
					return v;
				};
			default:
				return function(i) {
					var old = i.declared.length;
					var v: Dynamic = null;
					for (f in fns)
						v = f(i);
					i.restore(old);
					return v;
				};
		}
	}

	static function buildField(e: Expr, x: Expr, f: String, s: Bool): Interp -> Dynamic {
		var fo = compile(x);
		if (s)
			return function(i) {
				i.curExpr = e;
				var o = fo(i);
				return o == null ? null : i.get(o, f);
			};
		return function(i) {
			i.curExpr = e;
			return i.get(fo(i), f);
		};
	}

	static function buildArrayAccess(e: Expr, arr: Expr, index: Expr): Interp -> Dynamic {
		var fa = compile(arr), fi = compile(index);
		return function(i) {
			i.curExpr = e;
			var a: Dynamic = fa(i);
			var k: Dynamic = fi(i);
			return isMapValue(a) ? getMap(a, k) : a[k];
		};
	}

	static function buildTernary(e: Expr, c: Expr, a: Expr, b: Expr): Interp -> Dynamic {
		var fc = compile(c), fa = compile(a), fb = compile(b);
		return function(i) {
			i.curExpr = e;
			return fc(i) == true ? fa(i) : fb(i);
		};
	}

	static function buildIf(e: Expr, c: Expr, a: Expr, b: Expr): Interp -> Dynamic {
		var fc = compile(c), fa = compile(a);
		if (b == null)
			return function(i) {
				i.curExpr = e;
				return fc(i) == true ? fa(i) : null;
			};
		var fb = compile(b);
		return function(i) {
			i.curExpr = e;
			return fc(i) == true ? fa(i) : fb(i);
		};
	}

	static function buildWhile(e: Expr, c: Expr, body: Expr): Interp -> Dynamic {
		var fc = compile(c), fb = compile(body);
		if (Interp.maySignal(body))
			return function(i) {
				i.curExpr = e;
				var old = i.declared.length;
				var tick = i.iterationsLeft >= 0;
				while (fc(i) == true) {
					if (tick) i.tickIterations(e);
					try {
						fb(i);
					} catch (err: Stop) {
						switch (err) {
							case SContinue:
							case SBreak: break;
							case SReturn: throw err;
						}
					}
				}
				i.restore(old);
				return null;
			};
		return function(i) {
			i.curExpr = e;
			var old = i.declared.length;
			var tick = i.iterationsLeft >= 0;
			while (fc(i) == true) {
				if (tick) i.tickIterations(e);
				fb(i);
			}
			i.restore(old);
			return null;
		};
	}

	static function buildDoWhile(e: Expr, c: Expr, body: Expr): Interp -> Dynamic {
		var fc = compile(c), fb = compile(body);
		if (Interp.maySignal(body))
			return function(i) {
				i.curExpr = e;
				var old = i.declared.length;
				var tick = i.iterationsLeft >= 0;
				do {
					if (tick) i.tickIterations(e);
					try {
						fb(i);
					} catch (err: Stop) {
						switch (err) {
							case SContinue:
							case SBreak: break;
							case SReturn: throw err;
						}
					}
				} while (fc(i) == true);
				i.restore(old);
				return null;
			};
		return function(i) {
			i.curExpr = e;
			var old = i.declared.length;
			var tick = i.iterationsLeft >= 0;
			do {
				if (tick) i.tickIterations(e);
				fb(i);
			} while (fc(i) == true);
			i.restore(old);
			return null;
		};
	}

	static function buildFor(e: Expr, name: String, it: Expr, body: Expr, ithv: String): Interp -> Dynamic {
		var fit = compile(it), fb = compile(body);
		var isKeyValue = ithv != null;
		if (Interp.maySignal(body))
			return function(i) {
				i.curExpr = e;
				var old = i.declared.length;
				i.declared.push({n: name, old: i.getLocal(name)});
				if (isKeyValue)
					i.declared.push({n: ithv, old: i.getLocal(ithv)});
				var iter = i.makeIterator(fit(i), isKeyValue);
				var hasNext = iter.hasNext, next = iter.next;
				var tick = i.iterationsLeft >= 0;
				while (hasNext()) {
					if (tick) i.tickIterations(e);
					var nv: Dynamic = next();
					if (isKeyValue)
						i.locals.set(ithv, {r: nv.key, const: false, scope: 1});
					i.locals.set(name, {r: isKeyValue ? nv.value : nv, const: false, scope: 1});
					try {
						fb(i);
					} catch (err: Stop) {
						switch (err) {
							case SContinue:
							case SBreak: break;
							case SReturn: throw err;
						}
					}
				}
				i.restore(old);
				return null;
			};
		return function(i) {
			i.curExpr = e;
			var old = i.declared.length;
			i.declared.push({n: name, old: i.getLocal(name)});
			if (isKeyValue)
				i.declared.push({n: ithv, old: i.getLocal(ithv)});
			var iter = i.makeIterator(fit(i), isKeyValue);
			var hasNext = iter.hasNext, next = iter.next;
			var tick = i.iterationsLeft >= 0;
			while (hasNext()) {
				if (tick) i.tickIterations(e);
				var nv: Dynamic = next();
				if (isKeyValue)
					i.locals.set(ithv, {r: nv.key, const: false, scope: 1});
				i.locals.set(name, {r: isKeyValue ? nv.value : nv, const: false, scope: 1});
				fb(i);
			}
			i.restore(old);
			return null;
		};
	}

	static function buildTry(e: Expr, body: Expr, vname: String, ecatch: Expr): Interp -> Dynamic {
		var fb = compile(body), fc = compile(ecatch);
		return function(i) {
			i.curExpr = e;
			var old = i.declared.length;
			var oldTry = i.inTry;
			var oldTrace = i.traceDepth;
			try {
				i.inTry = true;
				var v: Dynamic = fb(i);
				i.restore(old);
				i.inTry = oldTry;
				return v;
			} catch (err: Stop) {
				i.inTry = oldTry;
				throw err;
			} catch (err: Dynamic) {
				i.restore(old);
				i.inTry = oldTry;
				i.traceDepth = oldTrace;
				i.declared.push({n: vname, old: i.getLocal(vname)});
				i.locals.set(vname, {r: err, const: false, scope: 1});
				var v: Dynamic = fc(i);
				i.restore(old);
				return v;
			}
		};
	}

	static function buildObject(e: Expr, fields: Array<ObjectDecl>): Interp -> Dynamic {
		if (fields == null || fields.length == 0)
			return function(i) return {};
		for (f in fields)
			if (f.name == Tools.OBJECT_SPREAD)
				return function(i) return i.expr(e);
		var names = [for (f in fields) f.name];
		var fns = [for (f in fields) compile(f.e)];
		return function(i) {
			i.curExpr = e;
			var o = {};
			for (k in 0...names.length)
				i.set(o, names[k], fns[k](i));
			return o;
		};
	}

	static function buildArrayDecl(e: Expr, list: Array<Expr>): Interp -> Dynamic {
		if (list == null || list.length == 0)
			return function(i) return [];
		// map literals, spreads and anything else unusual stay interpreted
		for (x in list)
			switch (Tools.expr(x)) {
				case EBinop("=>", _, _), EUnop("...", _, _):
					return function(i) return i.expr(e);
				default:
			}
		var fns = [for (x in list) compile(x)];
		switch (fns.length) {
			case 1:
				var f0 = fns[0];
				return function(i) {
					i.curExpr = e;
					return [f0(i)];
				};
			case 2:
				var f0 = fns[0], f1 = fns[1];
				return function(i) {
					i.curExpr = e;
					return [f0(i), f1(i)];
				};
			case 3:
				var f0 = fns[0], f1 = fns[1], f2 = fns[2];
				return function(i) {
					i.curExpr = e;
					return [f0(i), f1(i), f2(i)];
				};
			default:
				return function(i) {
					i.curExpr = e;
					var a: Array<Dynamic> = [];
					for (f in fns)
						a.push(f(i));
					return a;
				};
		}
	}

	/** Argument-list lowering shared by f(...) and new T(...). */
	static function buildArgs(params: Array<Expr>): Interp -> Array<Dynamic> {
		var fns = [];
		var spread = [];
		var anySpread = false;
		if (params != null)
			for (p in params)
				switch (Tools.expr(p)) {
					case EUnop("...", _, sp):
						fns.push(compile(sp));
						spread.push(true);
						anySpread = true;
					default:
						fns.push(compile(p));
						spread.push(false);
				}
		if (!anySpread)
			switch (fns.length) {
				case 0:
					return function(i) return [];
				case 1:
					var f0 = fns[0];
					return function(i) return [f0(i)];
				case 2:
					var f0 = fns[0], f1 = fns[1];
					return function(i) return [f0(i), f1(i)];
				case 3:
					var f0 = fns[0], f1 = fns[1], f2 = fns[2];
					return function(i) return [f0(i), f1(i), f2(i)];
				default:
					return function(i) {
						var a: Array<Dynamic> = [];
						for (f in fns)
							a.push(f(i));
						return a;
					};
			}
		return function(i) {
			var a: Array<Dynamic> = [];
			for (k in 0...fns.length) {
				if (spread[k]) {
					var v: Dynamic = fns[k](i);
					if (v == null)
						i.error(EInvalidAccess("..."));
					var arr: Array<Dynamic> = cast v;
					for (x in arr)
						a.push(x);
				} else
					a.push(fns[k](i));
			}
			return a;
		};
	}

	static function buildCall(e: Expr, callee: Expr, params: Array<Expr>): Interp -> Dynamic {
		var fargs = buildArgs(params);
		switch (Tools.expr(callee)) {
			case EField(objExpr, f, s):
				var fo = compile(objExpr);
				return function(i) {
					i.curExpr = e;
					var args: Array<Dynamic> = fargs(i);
					var o = fo(i);
					if (o == null) {
						if (!s)
							i.error(EInvalidAccess(f));
						return null;
					}
					return i.fcall(o, f, args);
				};
			default:
				var fc2 = compile(callee);
				return function(i) {
					i.curExpr = e;
					var args: Array<Dynamic> = fargs(i);
					var c: Dynamic = fc2(i);
					if (c is CustomClassHandler.ScriptSuper) {
						// Haxe-style super(...) inside a constructor: super is a
						// scope, not a function, so run the parent level's own new.
						var superCtor: Dynamic = cast(c, CustomClassHandler.ScriptSuper).findMethod("new");
						return superCtor == null ? null : i.call(null, superCtor, args);
					}
					return i.call(null, c, args);
				};
		}
	}

	static function buildUnop(e: Expr, op: String, prefix: Bool, x: Expr): Interp -> Dynamic {
		switch (op) {
			case "!":
				var fx = compile(x);
				return function(i) {
					i.curExpr = e;
					return fx(i) != true;
				};
			case "-":
				var fx = compile(x);
				return function(i) {
					i.curExpr = e;
					return -fx(i);
				};
			case "~":
				var fx = compile(x);
				return function(i) {
					i.curExpr = e;
					#if (neko && !haxe3)
					return haxe.Int32.complement(fx(i));
					#else
					return ~fx(i);
					#end
				};
			case "++":
				return function(i) {
					i.curExpr = e;
					return i.increment(x, prefix, 1);
				};
			case "--":
				return function(i) {
					i.curExpr = e;
					return i.increment(x, prefix, -1);
				};
			default:
				return function(i) {
					i.curExpr = e;
					return i.error(EInvalidOp(op));
				};
		}
	}

	static function buildBinop(e: Expr, op: String, a: Expr, b: Expr): Interp -> Dynamic {
		switch (op) {
			case "=":
				return buildAssign(e, a, b);
			case "+=", "-=", "*=", "/=", "%=", "&=", "|=", "^=", "<<=", ">>=", ">>>=", "??=":
				return buildCompound(e, op, a, b);
			case "&&":
				var fa = compile(a), fb = compile(b);
				return function(i) {
					i.curExpr = e;
					return fa(i) == true && fb(i) == true;
				};
			case "||":
				var fa = compile(a), fb = compile(b);
				return function(i) {
					i.curExpr = e;
					return fa(i) == true || fb(i) == true;
				};
			case "??":
				var fa = compile(a), fb = compile(b);
				return function(i) {
					i.curExpr = e;
					var v: Dynamic = fa(i);
					return v == null ? fb(i) : v;
				};
			case "...":
				return function(i) {
					i.curExpr = e;
					return new InterpIterator(i, a, b);
				};
			case "+":
				var fa = compile(a), fb = compile(b);
				return function(i) {
					i.curExpr = e;
					return fa(i) + fb(i);
				};
			case "-":
				var fa = compile(a), fb = compile(b);
				return function(i) {
					i.curExpr = e;
					return fa(i) - fb(i);
				};
			case "*":
				var fa = compile(a), fb = compile(b);
				return function(i) {
					i.curExpr = e;
					return fa(i) * fb(i);
				};
			case "/":
				var fa = compile(a), fb = compile(b);
				return function(i) {
					i.curExpr = e;
					return fa(i) / fb(i);
				};
			case "%":
				var fa = compile(a), fb = compile(b);
				return function(i) {
					i.curExpr = e;
					return fa(i) % fb(i);
				};
			case "&":
				var fa = compile(a), fb = compile(b);
				return function(i) {
					i.curExpr = e;
					return fa(i) & fb(i);
				};
			case "|":
				var fa = compile(a), fb = compile(b);
				return function(i) {
					i.curExpr = e;
					return fa(i) | fb(i);
				};
			case "^":
				var fa = compile(a), fb = compile(b);
				return function(i) {
					i.curExpr = e;
					return fa(i) ^ fb(i);
				};
			case "<<":
				var fa = compile(a), fb = compile(b);
				return function(i) {
					i.curExpr = e;
					return fa(i) << fb(i);
				};
			case ">>":
				var fa = compile(a), fb = compile(b);
				return function(i) {
					i.curExpr = e;
					return fa(i) >> fb(i);
				};
			case ">>>":
				var fa = compile(a), fb = compile(b);
				return function(i) {
					i.curExpr = e;
					return fa(i) >>> fb(i);
				};
			case "<":
				var fa = compile(a), fb = compile(b);
				return function(i) {
					i.curExpr = e;
					return fa(i) < fb(i);
				};
			case ">":
				var fa = compile(a), fb = compile(b);
				return function(i) {
					i.curExpr = e;
					return fa(i) > fb(i);
				};
			case "<=":
				var fa = compile(a), fb = compile(b);
				return function(i) {
					i.curExpr = e;
					return fa(i) <= fb(i);
				};
			case ">=":
				var fa = compile(a), fb = compile(b);
				return function(i) {
					i.curExpr = e;
					return fa(i) >= fb(i);
				};
			case "==":
				var fa = compile(a), fb = compile(b);
				return function(i) {
					i.curExpr = e;
					return fa(i) == fb(i);
				};
			case "!=":
				var fa = compile(a), fb = compile(b);
				return function(i) {
					i.curExpr = e;
					return fa(i) != fb(i);
				};
			default:
				// anything the language gains later keeps working: the
				// interpreter owns the semantics of unknown operators
				return function(i) {
					i.curExpr = e;
					return i.binop(op, a, b);
				};
		}
	}

	/** lhs = rhs: evaluates the right-hand side first, exactly like Interp.assign. */
	static function buildAssign(e: Expr, lhs: Expr, rhs: Expr): Interp -> Dynamic {
		var fr = compile(rhs);
		switch (lhs.e) {
			case EIdent(id):
				return function(i) {
					i.curExpr = e;
					var v: Dynamic = fr(i);
					i.writeIdent(id, i.getLocal(id), v);
					return v;
				};
			case EField(oe, f, s):
				var fo = compile(oe);
				return function(i) {
					i.curExpr = e;
					var v: Dynamic = fr(i);
					var o = fo(i);
					if (o == null) {
						if (!s)
							i.error(EInvalidAccess(f));
						return null;
					}
					return i.set(o, f, v);
				};
			case EArray(ae, ie):
				var fa = compile(ae), fi = compile(ie);
				return function(i) {
					i.curExpr = e;
					var v: Dynamic = fr(i);
					var a: Dynamic = fa(i);
					var k: Dynamic = fi(i);
					if (isMapValue(a))
						setMap(a, k, v);
					else
						a[k] = v;
					return v;
				};
			default:
				return function(i) {
					i.curExpr = e;
					return i.error(EInvalidOp("="));
				};
		}
	}

	/** lhs += rhs and friends: the current value is read before the right side. */
	static function buildCompound(e: Expr, op: String, lhs: Expr, rhs: Expr): Interp -> Dynamic {
		var fr = compile(rhs);
		switch (lhs.e) {
			case EIdent(id):
				return function(i) {
					i.curExpr = e;
					var l: Dynamic = i.getLocal(id);
					var v: Dynamic = Interp.applyAssignOp(op, (l == null) ? i.resolve(id) : l.r, fr(i));
					i.writeIdent(id, l, v);
					return v;
				};
			case EField(oe, f, s):
				var fo = compile(oe);
				return function(i) {
					i.curExpr = e;
					var o = fo(i);
					if (o == null) {
						if (!s)
							i.error(EInvalidAccess(f));
						return null;
					}
					var v: Dynamic = Interp.applyAssignOp(op, i.get(o, f), fr(i));
					return i.set(o, f, v);
				};
			case EArray(ae, ie):
				var fa = compile(ae), fi = compile(ie);
				return function(i) {
					i.curExpr = e;
					var a: Dynamic = fa(i);
					var k: Dynamic = fi(i);
					if (isMapValue(a)) {
						var v: Dynamic = Interp.applyAssignOp(op, getMap(a, k), fr(i));
						setMap(a, k, v);
						return v;
					}
					var v: Dynamic = Interp.applyAssignOp(op, a[k], fr(i));
					a[k] = v;
					return v;
				};
			default:
				return function(i) {
					i.curExpr = e;
					return i.error(EInvalidOp(op));
				};
		}
	}

	/** var declaration: publishes at depth 0 and tracks the scope like Interp.expr. */
	static function buildVar(e: Expr, name: String, v: Expr, isConst: Bool, isPublic: Bool, isStatic: Bool): Interp -> Dynamic {
		var fv = v == null ? null : compile(v);
		return function(i) {
			i.curExpr = e;
			if (i.depth == 0 && isStatic == true) {
				// truly shared: don't shadow with a per-instance local
				if (!i.staticVariables.exists(name))
					i.staticVariables.set(name, (fv == null) ? null : fv(i));
				return null;
			}
			i.declared.push({n: name, old: i.getLocal(name)});
			var sc = 1;
			if (i.depth == 0) {
				// Same owner tag as Interp.expr's EVar: a public name already owned by
				// variables keeps the legacy probe path (see LocalVar.scope).
				sc = isPublic ? (i.variables.exists(name) ? 0 : 3) : 2;
			}
			var box: LocalVar = {r: (fv == null) ? null : fv(i), const: isConst, scope: sc};
			i.locals.set(name, box);
			if (i.depth == 0) {
				(isPublic ? i.publicVariables : i.variables).set(name, box.r);
			}
			return null;
		};
	}

	/**
	 * switch over literal / enum-value alternatives only.
	 *
	 * Anything with a binding (case v:), a structural pattern (case [a, b]:,
	 * case {x: v}:) or an enum-constructor pattern (case E.B(v):) is handled by
	 * the interpreter, which owns the pattern-matching rules - see
	 * Interp.expr, ESwitch.
	 */
	static function buildSwitch(e: Expr, subject: Expr, cases: Array<SwitchCase>, def: Expr): Interp -> Dynamic {
		var fsub = compile(subject);
		var plain = true;
		if (cases != null)
			for (c in cases) {
				if (c.values == null)
					continue;
				for (v in c.values)
					switch (Tools.expr(v)) {
						case EConst(_), EField(_, _, _), EParent(_), EIdent("_"):
						default: plain = false;
					}
			}
		if (!plain)
			return function(i) return i.expr(e);

		var lowered = [];
		if (cases != null)
			for (c in cases) {
				var vals = [], wilds = [];
				for (v in c.values) {
					var isWild = switch (Tools.expr(v)) {
						case EIdent("_"): true;
						default: false;
					};
					wilds.push(isWild);
					vals.push(isWild ? null : compile(v));
				}
				lowered.push({
					vals: vals,
					wilds: wilds,
					body: compile(c.expr),
					guard: c.ifExpr == null ? null : compile(c.ifExpr)
				});
			}
		var fdef = def == null ? null : compile(def);
		return function(i) {
			i.curExpr = e;
			var val: Dynamic = fsub(i);
			for (c in lowered) {
				var old = i.declared.length;
				var matched = false;
				for (k in 0...c.vals.length) {
					var valueMatched = c.wilds[k] ? true : (c.vals[k](i) == val);
					if (valueMatched && (c.guard == null || c.guard(i) == true)) {
						matched = true;
						break;
					}
				}
				if (matched) {
					var r: Dynamic = c.body(i);
					i.restore(old);
					return r;
				}
				i.restore(old);
			}
			return fdef == null ? null : fdef(i);
		};
	}
}
#end
