package openfl.display._internal;

#if (openfl_rr && (hl || cpp))
import haxe.io.Bytes;
import lime.graphics.Image;
import openfl.display.BitmapData;
import openfl.display.DisplayObject;
import openfl.display.IBitmapDrawable;
import openfl.display.BlendMode;
import openfl.geom.ColorTransform;
import openfl.filters.BitmapFilter;
import openfl.geom.Matrix;
import openfl.geom.Point;
import openfl.geom.Rectangle;
import openfl.display.RRRenderer.RRTarget;

/**
	OpenFL's way to the Rust renderer (RR), with -Dopenfl_rr on HashLink and hxcpp.

	One tree of the library (rr.hdll on HashLink, rr.ndll on hxcpp: RRNative) lives as long as the
	program; without the library (`ready()` false) nothing here draws and OpenFL draws as before. Each frame of a software window sends what
	changed in the display list since the last walk (RRSync: the tree is kept, the bitmaps and
	fonts too) and is drawn into the window's pixels (B, G, R, A premultiplied: format 1).
	`BitmapData.draw` goes the same way into the bitmap's pixels (`drawInto`, OpenFL's
	`BitmapData.__drawHook`), and `BitmapData.applyFilter` through `applyFilter`.

	A failed call of the bridge is printed once with its words; with -Dopenfl_rr_log what the
	walk found is printed whenever that changes.
**/
@:access(openfl.display.BitmapData)
@:access(openfl.display.IBitmapDrawable)
@:access(openfl.display.DisplayObject)
class RRBridge
{
	static var lastSummary:String = null;
	static var failed = false;
	static var toldNotReady = false;

	#if openfl_rr_log
	/** The kinds the run log named already (each once). **/
	static var loggedKinds = new Map<String, Bool>();
	#end

	/** The tree's handle; 0 before it is made. **/
	static var tree:Int = 0;

	/**
		Whether the renderer's library is there and of the binding's version (`RRNative.ready`). When
		it is not, the program draws the old way (Cairo, or OpenFL's own filters) and says so once.
	**/
	public static function ready():Bool
	{
		if (RRNative.ready()) return true;
		if (!toldNotReady)
		{
			toldNotReady = true;
			Sys.println('rr: the Rust renderer is not used, drawn the old way: ${RRNative.whyNot()}');
		}
		return false;
	}

	static function ensureTree():Bool
	{
		if (tree > 0) return true;
		if (!ready()) return false;
		var made = RRNative.treeNew();
		if (made <= 0)
		{
			fail("tree_new", made);
			return false;
		}
		tree = made;
		// a new tree holds no font yet
		RRText.begin();
		return true;
	}

	/** Hands a bitmap's pixels to the tree (see RRBitmaps): the image's view of its buffer, its length from the view. **/
	public static function setBitmap(id:Int, image:Image, format:Int):Bool
	{
		if (!ensureTree()) return false;
		var data = image.buffer.data;
		var stride = image.buffer.stride;
		var start = data.byteOffset + image.offsetY * stride + image.offsetX * 4;
		var code = RRNative.bitmapSet(tree, id, data.buffer, start, data.byteOffset + data.byteLength, image.width, image.height, stride, format);
		if (code != 0)
		{
			fail("bitmap_set", code);
			return false;
		}
		return true;
	}

	static function apply(bytes:Bytes):Bool
	{
		if (!ensureTree()) return false;
		var code = RRNative.treeApply(tree, bytes);
		if (code != 0)
		{
			fail("tree_apply", code);
			return false;
		}
		return true;
	}

	/** A frame of the stage into the window's pixels: what changed since the last walk (RRSync), then the draw. **/
	public static function drawStage(stage:openfl.display.Stage, width:Int, height:Int, target:RRTarget):Void
	{
		// a new tree holds nothing: the sync starts anew with it
		if (!ensureTree()) return;
		var bytes = RRSync.frame(stage);
		RRBitmaps.endFrame();
		#if openfl_rr_log
		// (a software window has no other renderer to hand these to: they are left out)
		for (kind in RRSync.cannot)
			if (!loggedKinds.exists(kind))
			{
				loggedKinds.set(kind, true);
				Sys.println('rr: $kind is not drawn by the Rust renderer: the software window leaves it out');
			}
		#end
		#if openfl_rr_log
		var summary = RRSync.summary();
		if (summary != lastSummary)
		{
			lastSummary = summary;
			Sys.println('rr: stage ${width}x${height}, window ${target.width}x${target.height} pitch ${target.pitch}'
				+ (target.pixels == null ? " (no pixels)" : "")
				+ ': $summary; ${bytes.length} bytes of commands');
		}
		#end
		if (target.pixels == null) return;
		if (!apply(bytes)) return;
		var code = RRNative.treeDrawWindow(tree, target, 1);
		if (code != 0) fail("tree_draw_address", code);
	}

	/**
		`BitmapData.draw` through the Rust renderer (OpenFL's `BitmapData.__drawHook`): true when it
		drew, false to leave the draw to OpenFL (no bridge, or a bitmap that cannot be read).
	**/
	public static function drawInto(target:BitmapData, source:IBitmapDrawable, matrix:Matrix, colorTransform:ColorTransform, blendMode:BlendMode,
			clipRect:Rectangle, smoothing:Bool):Bool
	{
		var image:Image = target.image;
		if (!target.readable || image == null || image.buffer == null || image.buffer.data == null) return false;
		var object:DisplayObject = #if (haxe_ver >= 4.2) Std.isOfType #else Std.is #end (source, DisplayObject) ? cast source : null;
		var wasVisible = object == null || object.visible;
		if (object != null) object.visible = true;
		source.__update(false, true);
		var mode = blendMode != null ? (cast blendMode : Int) : 10;
		var clip = clipRect != null ? [clipRect.x, clipRect.y, clipRect.width, clipRect.height] : null;
		if (!ensureTree()) return false;
		var bytes = RRSync.draw(source, matrix, colorTransform, mode, smoothing, !target.transparent, clip);
		if (object != null && !wasVisible) object.visible = false;
		if (bytes == null) return false;
		// (the tree takes what changed either way, so that it stays in step with the display list)
		if (!apply(bytes)) return false;
		// what the renderer cannot draw goes back to OpenFL whole, before anything is drawn:
		// OpenFL draws the call as it does without the renderer, never half and half
		if (RRSync.cannot.length > 0)
		{
			#if openfl_rr_log
			var kinds = RRSync.cannot.join(", ");
			if (!loggedKinds.exists("draw " + kinds))
			{
				loggedKinds.set("draw " + kinds, true);
				Sys.println('rr: BitmapData.draw of a source with $kinds is drawn by OpenFL');
			}
			#end
			return false;
		}
		var format = RRBitmaps.formatOf(image);
		var data = image.buffer.data;
		var stride = image.buffer.stride;
		var start = data.byteOffset + image.offsetY * stride + image.offsetX * 4;
		var code = RRNative.treeDraw(tree, data.buffer, start, data.byteOffset + data.byteLength, image.width, image.height, stride, format);
		if (code != 0)
		{
			fail("tree_draw", code);
			return false;
		}
		image.dirty = true;
		image.version++;
		return true;
	}

	/**
		`BitmapData.applyFilter` through the Rust renderer (OpenFL's `BitmapData.__applyFilterHook`):
		true when it applied the filter, false to leave it to OpenFL (no bridge, a filter the bridge
		does not know, a bitmap that cannot be read).
	**/
	public static function applyFilter(target:BitmapData, source:BitmapData, sourceRect:Rectangle, destPoint:Point, filter:BitmapFilter):Bool
	{
		var image:Image = target.image;
		if (image == null || image.buffer == null || image.buffer.data == null || sourceRect == null || destPoint == null) return false;
		var written = new haxe.io.BytesOutput();
		written.bigEndian = false;
		if (!RRFilters.write(written, filter)) return false;
		var sourceId = RRBitmaps.idOf(source);
		if (sourceId < 0) return false;
		var call = new haxe.io.BytesOutput();
		call.bigEndian = false;
		call.writeInt32(sourceId);
		call.writeInt32(Math.round(sourceRect.x));
		call.writeInt32(Math.round(sourceRect.y));
		call.writeInt32(Math.round(sourceRect.width));
		call.writeInt32(Math.round(sourceRect.height));
		call.writeInt32(Math.round(destPoint.x));
		call.writeInt32(Math.round(destPoint.y));
		call.writeByte(1);
		call.write(written.getBytes());
		var bytes = call.getBytes();
		var format = RRBitmaps.formatOf(image);
		var data = image.buffer.data;
		var stride = image.buffer.stride;
		var start = data.byteOffset + image.offsetY * stride + image.offsetX * 4;
		if (!ensureTree()) return false;
		var code = RRNative.filterApply(tree, data.buffer, start, data.byteOffset + data.byteLength, image.width, image.height, stride, format, bytes);
		if (code != 0)
		{
			fail("filter_apply", code);
			return false;
		}
		image.dirty = true;
		image.version++;
		return true;
	}

	/** What the tree counted so far (rust/docs/bridge.md, "stats"): one line of JSON; null without the bridge or a tree. **/
	public static function statsLine():String
	{
		if (tree <= 0) return null;
		var line = RRNative.stats(tree);
		if (line == null) fail("stats", RRNative.ERR_HANDLE);
		return line;
	}

	static function fail(what:String, code:Int):Void
	{
		if (failed) return;
		failed = true;
		Sys.println('rr: $what failed with $code: ${RRNative.lastError()}');
	}
}
#end
