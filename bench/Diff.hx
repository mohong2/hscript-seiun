import hscript.Interp;
import hscript.Parser;

class Diff {
	public static function main() {
		var path = Sys.getEnv("DIFF_SNIPPETS");
		if (path == null || path == "")
			path = "bench/snippets.txt";
		var lines = sys.io.File.getContent(path).split("\n");
		for (i in 0...lines.length) {
			var src = StringTools.trim(lines[i]);
			if (src == "") continue;
			var out = "";
			try {
				var p = new Parser();
				p.allowTypes = true; p.allowJSON = true; p.allowMetadata = true;
				var ast = p.parseString(src, "d.hx");
				var ip = new Interp();
				var v:Dynamic = ip.execute(ast);
				out = "OK " + Std.string(v);
				var keys = [for (k in ip.variables.keys()) if (k != null && k != "null" && k != "true" && k != "false" && k != "trace") k];
				keys.sort(Reflect.compare);
				for (k in keys) {
					var vv:Dynamic = ip.variables.get(k);
					if (!Reflect.isFunction(vv)) out += " | " + k + "=" + Std.string(vv);
				}
			} catch (e:Dynamic) {
				out = "ERR " + Std.string(e);
			}
			Sys.println("#" + i + ": " + out);
		}
	}
}
