package openfl.display._internal;

#if (openfl_rr && (hl || cpp))
/**
	What the Rust renderer's tree counts (rust/docs/bridge.md, "stats"), read through the bridge,
	for the run log and the results: its work (where the time of its calls goes) and its caches
	(entries, bytes, hits, misses, invalidations, evictions). Every counter adds up from the
	tree's making; `since` gives the difference of two readings.
**/
class RRStats
{
	/** The counts now; null without the bridge. **/
	public static function read():Dynamic
	{
		var line = RRBridge.statsLine();
		return line == null ? null : haxe.Json.parse(line);
	}

	/** `now` less `before`, field by field (entries and bytes are kept as they are now: they are not counters). **/
	public static function since(now:Dynamic, before:Dynamic):Dynamic
	{
		if (now == null) return null;
		if (before == null) return now;
		var work:Dynamic = {};
		for (f in Reflect.fields(now.work))
			Reflect.setField(work, f, Reflect.field(now.work, f) - Reflect.field(before.work, f));
		var caches:Dynamic = {};
		for (name in Reflect.fields(now.caches))
		{
			var a:Dynamic = Reflect.field(now.caches, name);
			var b:Dynamic = Reflect.field(before.caches, name);
			var c:Dynamic = {};
			for (f in Reflect.fields(a))
			{
				var gauge = f == "entries" || f == "bytes";
				Reflect.setField(c, f, gauge || b == null ? Reflect.field(a, f) : Reflect.field(a, f) - Reflect.field(b, f));
			}
			Reflect.setField(caches, name, c);
		}
		return {work: work, caches: caches, tree: now.tree};
	}

	/** The work of a reading as "name value" pairs, for a log line. **/
	public static function workLine(counts:Dynamic):String
	{
		if (counts == null) return "";
		return [for (f in Reflect.fields(counts.work)) f + " " + Reflect.field(counts.work, f)].join(", ");
	}

	/** The caches of a reading as rows: name, entries, KB, hits, misses, invalidations, evictions. **/
	public static function cacheRows(counts:Dynamic, ?prefix:String = ""):Array<Array<Dynamic>>
	{
		if (counts == null) return [];
		var rows:Array<Array<Dynamic>> = [];
		var names = Reflect.fields(counts.caches);
		names.sort(Reflect.compare);
		for (name in names)
		{
			var c:Dynamic = Reflect.field(counts.caches, name);
			rows.push([
				prefix + name,
				c.entries,
				Math.round(c.bytes / 1024),
				c.hits,
				c.misses,
				c.invalidations,
				c.evictions
			]);
		}
		return rows;
	}
}
#end
