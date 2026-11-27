import hscript.Interp;
import hscript.Parser;

/** In-process A/B: same AST, same process, alternating compiled/interpreter. */
class Cmp {
	static function newParser():Parser {
		var p = new Parser();
		p.allowTypes = true;
		p.allowJSON = true;
		p.allowMetadata = true;
		return p;
	}

	static function run(ast:hscript.Expr, compiled:Bool):Dynamic {
		var i = new Interp();
		i.compiled = compiled;
		return i.execute(ast);
	}

	static function timeRun(ast:hscript.Expr, compiled:Bool, n:Int):Float {
		var best = 1e9;
		for (_ in 0...3) {
			var t0 = Sys.time();
			for (_ in 0...n) run(ast, compiled);
			var ms = (Sys.time() - t0) * 1000 / n;
			if (ms < best) best = ms;
		}
		return best;
	}

	static function main() {
		var scripts:Array<{name:String, src:String}> = Corpus.all();
		var envFiles:String = Sys.getEnv("EXTRA");
		if (envFiles != null && envFiles != "") {
			var parts:Array<String> = envFiles.split(";");
			for (f in parts)
				if (StringTools.trim(f) != "")
					scripts.push({name: StringTools.trim(f).split("\\").pop(), src: sys.io.File.getContent(StringTools.trim(f))});
		}
		var totOn = 0.0, totOff = 0.0;
		Sys.println("script          interp(ms)  compiled(ms)  speedup   equal");
		for (s in scripts) {
			var ast = newParser().parseString(s.src, s.name + ".hx");
			var n = 20;
			for (_ in 0...4) {
				var t0 = Sys.time();
				for (_ in 0...n) run(ast, false);
				var ms = (Sys.time() - t0) * 1000;
				if (ms <= 0) { n *= 4; continue; }
				var scaled = Std.int(n * 100 / ms);
				if (scaled < 5) scaled = 5;
				if (scaled > 4000) scaled = 4000;
				if (Std.int(Math.abs(scaled - n)) <= Std.int(n * 0.15)) { n = scaled; break; }
				n = scaled;
			}
			var off = timeRun(ast, false, n);
			var on = timeRun(ast, true, n);
			var off2 = timeRun(ast, false, n);
			var on2 = timeRun(ast, true, n);
			if (off2 < off) off = off2;
			if (on2 < on) on = on2;
			var v1:Dynamic = run(ast, false);
			var v2:Dynamic = run(ast, true);
			var equal = Std.string(v1) == Std.string(v2);
			totOn += on;
			totOff += off;
			Sys.println(pad(s.name, 16) + pad(fmt(off), 12) + pad(fmt(on), 14) + pad(fmt(off / on) + "x", 10) + (equal ? "yes" : "NO " + v1 + " vs " + v2));
		}
		Sys.println(pad("TOTAL", 16) + pad(fmt(totOff), 12) + pad(fmt(totOn), 14) + pad(fmt(totOff / totOn) + "x", 10));
	}

	static function fmt(f:Float):String return Std.string(Math.round(f * 1000) / 1000);
	static function pad(s:String, n:Int):String { while (s.length < n) s += " "; return s; }
}
