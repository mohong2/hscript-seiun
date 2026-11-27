/*
 * hscript-seiun functional test-suite (MIT).
 * See LICENSE and NOTICE for details.
 */
package;

import hscript.Bytes;
import hscript.Config;
import hscript.CustomClassHandler;
import hscript.DynamicClass;
import hscript.Expr;
import hscript.Interp;
import hscript.InterpIterator;
import hscript.Parser;
import hscript.Printer;
import hscript.Tools;
import hscript.iris.Iris;
import hscript.iris.utils.UsingEntry;

/**
 * Functional test-suite for hscript-seiun.
 * Run with:
 *   haxe -cp . -cp test -D hscriptPos -D CUSTOM_CLASSES \
 *        --macro hscript.macros.UsingHandler.init() \
 *        --macro hscript.macros.ClassExtendMacro.init() \
 *        -main TestMain --interp
 */
class TestMain {
	static var passed:Int = 0;
	static var failed:Int = 0;

	static function check(cond:Bool, name:String) {
		if (cond) {
			passed++;
			trace('PASS: $name');
		} else {
			failed++;
			trace('FAIL: $name');
		}
	}

	static function eq(a:Dynamic, b:Dynamic, name:String) {
		check(a == b, '$name (got ${Std.string(a)}, want ${Std.string(b)})');
	}

	static function run(code:String, ?setup:Interp->Void):Interp {
		var parser = new Parser();
		parser.allowTypes = true;
		parser.allowJSON = true;
		parser.allowMetadata = true;
		var ast = parser.parseString(code, "test.hx");
		var interp = new Interp();
		if (setup != null)
			setup(interp);
		interp.execute(ast);
		return interp;
	}

	static function runPrepro(code:String, values:Map<String, Dynamic>):Interp {
		var parser = new Parser();
		parser.allowTypes = true;
		for (k in values.keys())
			parser.preprocessorValues.set(k, values.get(k));
		var ast = parser.parseString(code, "test.hx");
		var interp = new Interp();
		interp.execute(ast);
		return interp;
	}

	static function main() {
		touchAll();
		testIrisFeatures();
		testScriptClass();
		testScriptInheritance();
		testStaticShared();
		testErrorHandler();
		testImportFailedCallback();
		testBlocklist();
		testScriptObject();
		testRedirects();
		testUsing();
		testCustomClassExtend();
		testBytesRoundtrip();
		testPrinter();
		testKeyValueFor();
		testPreprocessor();
		testNewSyntax();
		testAdvancedSyntax();

		runSuites();

		trace('== RESULT: $passed passed, $failed failed ==');
		if (failed > 0)
			Sys.exit(1);
	}

	/**
	 * Runs the per-workstream suites through the shared TestHarness and folds
	 * their counters into this runner. Each suite also has its own main() for a
	 * tighter standalone loop, so this list is the only integration point.
	 */
	static function runSuites() {
		var h = new TestHarness();
		TestConformance.run(h);
		TestParserSyntax.run(h);
		TestRuntimeExt.run(h);
		TestMacrosLegacy.run(h);
		TestBytesCompat.run(h);
		TestCompiled.run(h);
		TestRuntime.run(h);
		passed += h.passed;
		failed += h.failed;
		trace('== SUITES: ' + h.summary() + ' ==');
		if (h.failures.length > 0)
			trace('== SUITE FAILURES ==\n  ' + h.failures.join("\n  "));
	}

	static function errorOf(code:String):String {
		try {
			run(code);
			return null;
		} catch (e:Dynamic)
			return Std.string(e);
	}

	/** 1.4.0 additions: regex, spreads, structural patterns, enum abstract. */
	static function testAdvancedSyntax() {
		var i = run('var r = ~/[a-z]+/i.match("HELLO");');
		eq(i.variables.get("r"), true, "regex: literal matches");

		i = run('var re = ~/a(b+)c/; var m = re.match("xabbbc"); var r = m ? re.matched(1) : "no";');
		eq(i.variables.get("r"), "bbb", "regex: capture group");

		i = run('var a = [1, 2]; var b = [0, ...a, 3]; var r = b.length * 10 + b[3];');
		eq(i.variables.get("r"), 43, "spread: array literal");

		i = run('var a = {x: 1, y: 2}; var b = {...a, y: 9}; var r = b.x * 10 + b.y;');
		eq(i.variables.get("r"), 19, "spread: object literal + override");

		i = run('var r = switch ([1, 2]) { case [a, b]: a + b; default: 0; };');
		eq(i.variables.get("r"), 3, "pattern: switch array");

		i = run('var r = switch ([1, 2, 3]) { case [a, ...rest]: a + rest.length; default: 0; };');
		eq(i.variables.get("r"), 3, "pattern: switch array rest");

		i = run('var r = switch ([1, 2, 3]) { case [a, b]: 9; default: 0; };');
		eq(i.variables.get("r"), 0, "pattern: array length must match");

		i = run('var o = {p: {x: 4}}; var r = switch (o) { case {p: {x: v}}: v; default: 0; };');
		eq(i.variables.get("r"), 4, "pattern: nested object");

		i = run('var r = switch ([5, 6]) { case [a, b] if (a > b): 1; case [a, b]: a * 10 + b; default: 0; };');
		eq(i.variables.get("r"), 56, "pattern: array guard falls through");

		i = run('enum abstract Color(Int) { var Red = 1; var Green = 2; } var r = cast (Red, Int) + Color.Green;');
		eq(i.variables.get("r"), 3, "enum abstract: members + qualified access");

		i = run('class Box<T> { public var v = 3; } var r = new Box().v;');
		eq(i.variables.get("r"), 3, "class type params: erased");

		var msg = errorOf('var score = 1; var x = scroe;');
		check(msg != null && msg.indexOf("did you mean 'score'") >= 0, "diagnostics: unknown-variable suggestion");

		msg = errorOf('function inner(x) return nope; function outer() return inner(3); outer();');
		check(msg != null && msg.indexOf("at inner") >= 0 && msg.indexOf("at outer") >= 0,
			"diagnostics: script stack trace");

		msg = errorOf('if (1 > 0 { }');
		check(msg != null && msg.indexOf("expected") >= 0, "diagnostics: expected-token message");
	}

	static function testNewSyntax() {
		// ── string interpolation ──
		var interp = run('var x = 42; var s = "v=$$x";');
		eq(interp.variables.get("s"), "v=42", "interp: $var");

		interp = run('var x = 40; var s = "v=$${x + 2}";');
		eq(interp.variables.get("s"), "v=42", "interp: ${expr}");

		interp = run('var o = {a: 5}; var s = "$${o.a}";');
		eq(interp.variables.get("s"), "5", "interp: ${field}");

		interp = run('var r = "cost: $$$$5";');
		eq(interp.variables.get("r"), "cost: $5", "interp: escaped dollar");

		interp = run('function f(x) return "got: $$x"; var r = f(3);');
		eq(interp.variables.get("r"), "got: 3", "interp: inside function");

		// ── cast ──
		interp = run('var x = "42"; var y = cast(x, String);');
		eq(interp.variables.get("y"), "42", "cast: (x, T)");

		interp = run('var x = "42"; var y = cast x;');
		eq(interp.variables.get("y"), "42", "cast: unchecked form");

		var castError = false;
		run('var x = 42; var y = cast(x, String);', function(i:Interp) {
			i.errorHandler = function(e) castError = true;
		});
		check(castError, "cast: type mismatch raises an error");

		// ── untyped (compile-time hint, evaluates the wrapped expression) ──
		interp = run('untyped (1 + 2); var r = 3;');
		eq(interp.variables.get("r"), 3, "untyped: passes through");

		// ── generic constructor type parameters ──
		interp = run('var a = new Array<Array<Int>>(); a.push([1]); var r = a.length;');
		eq(interp.variables.get("r"), 1, "generic new: nested type params");

		// ── object shorthand ──
		interp = run('var x = 5; var o = {x, y: 2}; var r = o.x + o.y;');
		eq(interp.variables.get("r"), 7, "object shorthand: {x}");

		// ── destructuring declarations ──
		interp = run('var arr = [1,2]; var [a,b] = arr; var c = a + b;');
		eq(interp.variables.get("c"), 3, "destructure: array");

		interp = run('var obj = {x: 1, y: 2}; var {x, y} = obj; var c = x + y;');
		eq(interp.variables.get("c"), 3, "destructure: object");

		interp = run('function f() { var [a,b] = [4,5]; return a + b; } var r = f();');
		eq(interp.variables.get("r"), 9, "destructure: inside function keeps scope");

		// ── spread call / rest args ──
		interp = run('function f(a, b) return a + b; var arr = [1,2]; var r = f(...arr);');
		eq(interp.variables.get("r"), 3, "spread: f(...arr)");

		interp = run('function f(a, ...rest) return a + rest.length; var r = f(1,2,3);');
		eq(interp.variables.get("r"), 3, "rest args: function f(a, ...rest)");

		// ── static members via the class name ──
		interp = run('class M { public static function add(a, b) return a + b; } var r = M.add(1, 2);');
		eq(interp.variables.get("r"), 3, "static: method call via class name");

		interp = run('class S { public static var n:Int = 7; } var r = S.n;');
		eq(interp.variables.get("r"), 7, "static: var read via class name");

		interp = run('class S { public static var n:Int = 7; } S.n = 9; var r = S.n;');
		eq(interp.variables.get("r"), 9, "static: var write via class name");

		// ── switch guards bind the case variable ──
		interp = run('var x = 5; var r = switch(x) { case v if (v > 3): "big"; default: "small"; };');
		eq(interp.variables.get("r"), "big", "switch guard: case v if (v > 3)");

		// ── null-safe call ──
		interp = run('var o = null; var r = o?.f();');
		eq(interp.variables.get("r"), null, "?. call on null returns null");

		// ── optional args with default values ──
		interp = run('function f(?a:Int, b:Int = 2) return a == null ? b : a + b; var r = f();');
		eq(interp.variables.get("r"), 2, "optional args: default value applied");
	}

	static function touchAll() {
		// force every module to be compiled/type-checked
		check(Bytes != null && Config != null
			&& CustomClassHandler != null && DynamicClass != null && Expr != null
			&& Interp != null && InterpIterator != null && Parser != null
			&& Printer != null && Tools != null && Iris != null,
			"all modules load");
	}

	static function testIrisFeatures() {
		var interp = run('
			final greeting:String = "hello";
			function add(a:Int, b:Int):Int return a + b;
			var result = add(2, 3);
			var nilCoalesce = null ?? 42;
			var arr = [1, 2, 3];
			var total = 0;
			for (v in arr) total += v;
			var sum2 = add(4, 5);
		');
		eq(interp.variables.get("result"), 5, "iris: function + typed args");
		eq(interp.variables.get("nilCoalesce"), 42, "iris: null coalescing");
		eq(interp.variables.get("total"), 6, "iris: for loop");
		eq(interp.variables.get("sum2"), 9, "iris: second call");

		// final cannot be reassigned (warning, no crash)
		var warned = false;
		var interp2 = run('final x = 1; x = 2;', function(i:Interp) {
			Iris.logLevel = function(level, v, ?pos) { warned = true; };
		});
		check(warned, "iris: final reassign warns");
		eq(interp2.variables.get("x"), 1, "iris: final stays 1");

		// import with alias
		var interp3 = run('import haxe.ds.StringMap as SM; var v = SM;');
		check(interp3.variables.get("v") != null, "iris: import alias resolves");

		// typedef redirect
		var interp4 = run('typedef MyMath = Math; var v = MyMath;');
		eq(interp4.variables.get("v"), Math, "iris: typedef redirect");

		// enum
		var interp5 = run('
			enum Color { Red; Green; Blue; }
			var c = Color.Red;
		');
		check(interp5.variables.get("c") != null, "iris: enum value");
	}

	static function testScriptClass() {
		var interp = run('
			class Counter {
				var count:Int = 0;
				public function new() { count = 10; }
				public function add(n:Int):Int { count += n; return count; }
				public function get():Int return count;
			}
			var c = new Counter();
			var r1 = c.add(5);
			var r2 = c.get();
			var direct = c.count;
		');
		eq(interp.variables.get("r1"), 15, "class: method adds");
		eq(interp.variables.get("r2"), 15, "class: state persists");
		eq(interp.variables.get("direct"), 15, "class: field read");
	}

	static function testScriptInheritance() {
		var interp = run('
			class Animal {
				var name:String = "animal";
				function speak():String return name;
			}
			class Dog extends Animal {
				function speak():String return "woof-" + name;
			}
			var d = new Dog();
			var s = d.speak();
			var n = d.name;
			var parentSpeak = d.super.speak();
			d.name = "rex";
			var s2 = d.speak();
		');
		eq(interp.variables.get("s"), "woof-animal", "inherit: override method");
		eq(interp.variables.get("n"), "animal", "inherit: inherited field");
		eq(interp.variables.get("parentSpeak"), "animal", "inherit: super chain call");
		eq(interp.variables.get("s2"), "woof-rex", "inherit: field set propagates");
	}

	static function testStaticShared() {
		var interp = run('
			class Counter2 {
				static var instances = 0;
				function new() { instances++; }
				function count():Int return instances;
			}
			var a = new Counter2();
			var b = new Counter2();
			var c1 = a.count();
			var c2 = b.count();
		');
		eq(interp.variables.get("c1"), 2, "static: shared across instances");
		eq(interp.variables.get("c2"), 2, "static: shared across instances (2)");
	}

	static function testErrorHandler() {
		var captured:String = null;
		run('var x = 1 / 0; var y = null.foo;', function(i:Interp) {
			i.errorHandler = function(e) captured = Std.string(e);
		});
		check(captured != null, "errorHandler: captured runtime error (got " + Std.string(captured) + ")");
	}

	static function testImportFailedCallback() {
		var called = false;
		var interp = run('import foo.Bar; var v = Bar;', function(i:Interp) {
			i.importFailedCallback = function(cl:Array<String>):Bool {
				called = cl.join(".") == "foo.Bar";
				if (called)
					i.variables.set("Bar", "LOADED");
				return called;
			};
		});
		check(called, "importFailedCallback: invoked");
		eq(interp.variables.get("v"), "LOADED", "importFailedCallback: fallback variable");
	}

	static function testBlocklist() {
		var captured:String = null;
		run('import haxe.ds.StringMap;', function(i:Interp) {
			i.importBlocklist.push("haxe.ds.StringMap");
			i.errorHandler = function(e) captured = Std.string(e);
		});
		check(captured != null && captured.indexOf("blacklisted") >= 0,
			"blocklist: rejected (got " + Std.string(captured) + ")");

		// blocklist through Iris (hscript-seiun)
		Iris.blocklistImports.push("haxe.ds.IntMap");
		var captured2:String = null;
		run('import haxe.ds.IntMap;', function(i:Interp) {
			i.errorHandler = function(e) captured2 = Std.string(e);
		});
		check(captured2 != null && captured2.indexOf("blacklisted") >= 0,
			"blocklist: Iris.blocklistImports rejected (got " + Std.string(captured2) + ")");
	}

	static function testScriptObject() {
		var obj:Dynamic = {};
		var interp = run('this.foo = 42; var id = this;', function(i:Interp) {
			i.scriptObject = obj;
		});
		eq(obj.foo, 42, "scriptObject: field set");
		eq(interp.variables.get("id"), obj, "scriptObject: this resolves");
	}

	static function testRedirects() {
		var interp = run('var x = 5;', function(i:Interp) {
			Interp.setRedirects.set("Int", function(o, f, v) return v * 2);
		});
		check(interp.variables.get("x") == 5, "redirects: set redirect present");
		Interp.setRedirects = [];
		var interp2 = run('var s = "abc"; var len = s.len;', function(i:Interp) {
			Interp.getRedirects.set("String", function(o, f) return f == "len" ? 3 : null);
		});
		eq(interp2.variables.get("len"), 3, "redirects: get redirect");
		Interp.getRedirects = [];
	}

	static function testUsing() {
		// NOTE: `using StringTools` needs static-method reflection, which is
		// unavailable on the neko --interp target (upstream iris behavior); it
		// works on cpp/real targets. Here we verify the `using` mechanism with
		// a runtime-registered UsingEntry instead.
		Iris.registeredUsingEntries.push(new UsingEntry("TestUsing", function(o:Dynamic, f:String, args:Array<Dynamic>):Dynamic {
			if (f == "doubleIt")
				return Std.string(o) + Std.string(o);
			return null;
		}));
		var interp = run('
			using TestUsing;
			var doubled = "ab".doubleIt();
		');
		eq(interp.variables.get("doubled"), "abab", "using: registered entry");
	}

	static function testCustomClassExtend() {
		#if CUSTOM_CLASSES
		// force the test base class to be compiled so the _HSX shadow exists
		var _:Class<script.TestBaseClass> = script.TestBaseClass;
		var interp = run('
			class MyThing extends script.TestBaseClass {
				public function new() {}
				function greet():String return "child-" + baseValue;
			}
			var t = new MyThing();
			var a = t.baseValue;
			var b = t.double(21);
			var g = t.greet();
			t.baseValue = 250;
			var a2 = t.baseValue;
		');
		eq(interp.variables.get("a"), 100, "macro-class: inherited field");
		eq(interp.variables.get("b"), 42, "macro-class: inherited method");
		eq(interp.variables.get("g"), "child-100", "macro-class: overridden method");
		eq(interp.variables.get("a2"), 250, "macro-class: field set");
		#else
		trace('SKIP: testCustomClassExtend (need -D CUSTOM_CLASSES)');
		#end
	}

	static function testBytesRoundtrip() {
		var parser = new Parser();
		parser.allowTypes = true;
		var ast = parser.parseString('class Foo { var x = 1; function f() return x; } var y = 2;', "test.hx");
		var bytes = Bytes.encode(ast);
		var ast2 = Bytes.decode(bytes);
		var interp = new Interp();
		interp.execute(ast2);
		eq(interp.variables.get("y"), 2, "bytes: plain var survives");
		var interp2 = new Interp();
		interp2.execute(ast2);
		interp2.execute(parser.parseString('var o = new Foo(); var r = o.f();', "test.hx"));
		eq(interp2.variables.get("r"), 1, "bytes: class survives roundtrip");
	}

	static function testPrinter() {
		var parser = new Parser();
		parser.allowTypes = true;
		var ast = parser.parseString('class Foo { public function new() {} function f() return 1; }', "test.hx");
		var str = new Printer().exprToString(ast);
		check(str.indexOf("class Foo") >= 0, "printer: class header (got ${Std.string(str)})");
	}

	static function testKeyValueFor() {
		var interp = run('
			var map = ["a" => 1, "b" => 2, "c" => 3];
			var total = 0;
			var keys = "";
			for (k => v in map) { total += v; keys += k; }
		');
		eq(interp.variables.get("total"), 6, "keyvalue-for: sums values");
		var keys:String = interp.variables.get("keys");
		var arr = keys.split("");
		arr.sort(function(a, b) return a < b ? -1 : 1);
		eq(arr.join(""), "abc", "keyvalue-for: collects all keys (got " + keys + ")");
	}

	static function testPreprocessor() {
		var parser = new Parser();
		parser.allowTypes = true;
		parser.preprocessorValues.set("android", true);
		parser.preprocessorValues.set("debug", false); // presence = defined, like Haxe #if
		var ast = parser.parseString('
			#if android
			var plat = "android";
			#elseif ios
			var plat = "ios";
			#else
			var plat = "other";
			#end
			#if !ios
			var notIos = true;
			#end
			#if windows || linux
			var desktop = true;
			#end
			#if !android
			var notAndroid = true;
			#end
		', "pp.hx");
		var interp = new Interp();
		interp.execute(ast);
		eq(interp.variables.get("plat"), "android", "preprocessor: #if android (elseif/else)");
		eq(interp.variables.get("notIos"), true, "preprocessor: #if !ios");
		eq(interp.variables.get("desktop"), null, "preprocessor: #if windows || linux is false");
		eq(interp.variables.get("notAndroid"), null, "preprocessor: #if !android is false");

		// the historical misspelled alias still works
		var parser2 = new Parser();
		parser2.preprocesorValues.set("ios", true);
		var ast2 = parser2.parseString('#if ios\nvar v = 1;\n#end', "pp2.hx");
		var interp2 = new Interp();
		interp2.execute(ast2);
		eq(interp2.variables.get("v"), 1, "preprocessor: misspelled alias sets values");

		// true branch must win over later elseif/else branches
		var interp3 = runPrepro('
			#if android
			var branch = "a";
			#elseif ios
			var branch = "b";
			#elseif windows
			var branch = "c";
			#else
			var branch = "d";
			#end
		', ["android" => true]);
		eq(interp3.variables.get("branch"), "a", "preprocessor: true branch beats elseif chain");

		// first false, second elseif matches
		var parser4 = new Parser();
		parser4.allowTypes = true;
		parser4.preprocessorValues.set("ios", true);
		var ast4 = parser4.parseString('
			#if android
			var branch = "a";
			#elseif ios
			var branch = "b";
			#else
			var branch = "c";
			#end
		', "pp4.hx");
		var interp4 = new Interp();
		interp4.execute(ast4);
		eq(interp4.variables.get("branch"), "b", "preprocessor: elseif matches after false");

		// nested #if inside both active and skipped regions
		var interp5 = runPrepro('
			#if android
			var outer = "android";
			#if debug
			var inner = "debug";
			#else
			var inner = "release";
			#end
			#else
			#if ios
			var skipped = "ios";
			#end
			var outer = "other";
			#end
		', ["android" => true]);
		eq(interp5.variables.get("outer"), "android", "preprocessor: nested active region");
		eq(interp5.variables.get("inner"), "release", "preprocessor: nested else");
		eq(interp5.variables.get("skipped"), null, "preprocessor: skipped region drops nested #if");
	}
}
