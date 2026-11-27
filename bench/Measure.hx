import hscript.Interp;
import hscript.Parser;

/** Version-agnostic exec-only measurement: prints one line per corpus. */
class Measure {
	static function newParser():Parser {
		var p = new Parser();
		p.allowTypes = true;
		p.allowJSON = true;
		p.allowMetadata = true;
		return p;
	}

	public static function main() {
		var scripts:Array<{name:String, src:String}> = Corpus.all();
		var envFiles:String = Sys.getEnv("EXTRA");
		if (envFiles != null && envFiles != "") {
			var parts:Array<String> = envFiles.split(";");
			for (f in parts)
				if (StringTools.trim(f) != "")
					scripts.push({name: StringTools.trim(f).split("\\").pop(), src: sys.io.File.getContent(StringTools.trim(f))});
		}
		for (s in scripts) {
			var ast = newParser().parseString(s.src, s.name + ".hx");
			var n = 20;
			for (_ in 0...4) {
				var t0 = Sys.time();
				for (_ in 0...n) new Interp().execute(ast);
				var ms = (Sys.time() - t0) * 1000;
				if (ms <= 0) { n *= 4; continue; }
				var scaled = Std.int(n * 100 / ms);
				if (scaled < 5) scaled = 5;
				if (scaled > 4000) scaled = 4000;
				if (Std.int(Math.abs(scaled - n)) <= Std.int(n * 0.15)) { n = scaled; break; }
				n = scaled;
			}
			var best = 1e9;
			for (_ in 0...5) {
				var t0 = Sys.time();
				for (_ in 0...n) new Interp().execute(ast);
				var ms = (Sys.time() - t0) * 1000 / n;
				if (ms < best) best = ms;
			}
			Sys.println(s.name + " " + best);
		}
	}
}
