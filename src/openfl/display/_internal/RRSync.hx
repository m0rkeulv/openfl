package openfl.display._internal;

#if (openfl_rr && (hl || cpp))
import haxe.ds.ObjectMap;
import haxe.io.Bytes;
import haxe.io.BytesOutput;
import openfl.display.Bitmap;
import openfl.display.BitmapData;
import openfl.display.DisplayObject;
import openfl.display.Graphics;
import openfl.display.IBitmapDrawable;
import openfl.display.RRRenderer;
import openfl.display.Shape;
import openfl.display.SimpleButton;
import openfl.display.Stage;
import openfl.display.Tilemap;
import openfl.filters.ShaderFilter;
import openfl.media.Video;
import openfl.geom.ColorTransform;
import openfl.geom.Matrix;
import openfl.text.TextField;
import openfl.display._internal.RRScene;

/**
	Keeps the Rust renderer's tree in step with OpenFL's display list, sending only what changed
	(rust/docs/bridge.md, version 4).

	Every DisplayObject the walk meets has one node of the tree for the life of the program (until
	no frame and no draw met it for `KEPT_STAMPS` walks), the same for the stage's frames and for
	`BitmapData.draw`. A walk compares each object with what it sent last and writes commands only
	for what differs:
	- matrix, colour transform, alpha, blend mode, visibility, cache as bitmap, scroll rectangle,
	  filters (their bytes) and children: compared with the values sent;
	- a Graphics: sent again only when OpenFL marked it changed (`Graphics.__rrDirty`, set with
	  `__dirty` and cleared by this walk alone, so that an OpenGL window and BitmapData.draw by RR
	  do not take each other's changes) or it is another Graphics;
	- a TextField: laid out and sent again only when OpenFL marked it changed (`TextField.__rrDirty`,
	  set with `__dirty`);
	- a Bitmap: its BitmapData's id (RRBitmaps hands new pixels over when the image changed),
	  smoothing and snapping.
	A mask is the mask object's own node, placed by `SET_MASK_PLACED` in the coordinates of the
	masked object's parent. A draw names the source's node with `SET_SOURCE` (the draw's matrix,
	colour transform and blend mode in place of the source's own, its mask left out); a
	BitmapData source has a node of its own.

	Fonts and bitmap pixels cross the bridge once and again only when they change (RRText,
	RRBitmaps).
**/
@:access(openfl.display.DisplayObject)
@:access(openfl.display.Graphics)
@:access(openfl.display.SimpleButton)
@:access(openfl.display.Stage)
@:access(openfl.text.TextField)
@:access(openfl.geom.ColorTransform)
@:access(openfl.geom.Transform)
class RRSync
{
	/** Walks (frames and draws) a node is kept without being met. **/
	static inline var KEPT_STAMPS = 120;

	/** Walks between two looks for nodes to forget. **/
	static inline var SWEEP_EVERY = 30;

	static inline var NODE_NEW = 1;
	static inline var NODE_FREE = 2;
	static inline var SET_ROOT = 3;
	static inline var SET_CHILDREN = 4;
	static inline var SET_MATRIX = 5;
	static inline var SET_COLOR_TRANSFORM = 6;
	static inline var SET_ALPHA = 7;
	static inline var SET_BLEND_MODE = 8;
	static inline var SET_VISIBLE = 9;
	static inline var SET_SHAPE = 10;
	static inline var CLEAR_CONTENT = 11;
	static inline var SET_BACKGROUND = 12;
	static inline var SET_QUALITY = 14;
	static inline var BITMAP_FREE = 16;
	static inline var SET_BITMAP = 17;
	static inline var SET_FILTERS = 18;
	static inline var SET_MASK = 19;
	static inline var SET_SCROLL_RECT = 20;
	static inline var SET_CACHE_AS_BITMAP = 21;
	static inline var SET_TARGET = 22;
	static inline var SET_SOURCE = 23;
	static inline var SET_MASK_PLACED = 24;

	/** BlendMode.SHADER's value: a program for the graphics card, which the renderer does not run. **/
	static inline var SHADER_BLEND = 13;

	static var states = new ObjectMap<DisplayObject, NodeState>();

	static var IDENTITY = new Matrix();
	static var bitmapSources = new ObjectMap<BitmapData, NodeState>();
	static var nextId = 1;
	static var stamp = 0;
	static var out:BytesOutput;

	/** What the last walk met, by kind, for the run log (RRScene's counts). **/
	public static var counts(default, null):RRScene = new RRScene(0, 0, 0, false);

	/**
		What the last walk met that the renderer cannot draw (a Video, a shader, triangles, ...),
		each kind once in the order met; empty when it can draw everything it met. A
		`BitmapData.draw` whose source holds any of it is handed back to OpenFL whole (RRBridge).
	**/
	public static var cannot(default, null):Array<String> = [];

	/** Commands sent so far, for the run log. **/
	public static var nodesMade(default, null) = 0;

	public static var contentsSent(default, null) = 0;

	/** A frame of the stage: what changed since the last walk, the stage as the root, the background filled with the stage colour. **/
	public static function frame(stage:Stage):Bytes
	{
		begin(stage.color & 0xFFFFFF, stage.__transparent);
		for (id in RRBitmaps.freed)
		{
			out.writeByte(BITMAP_FREE);
			out.writeInt32(id);
		}
		RRBitmaps.freed.resize(0);
		var root = sync(stage, true);
		out.writeByte(SET_ROOT);
		out.writeInt32(root.id);
		quality(stage);
		out.writeByte(SET_BACKGROUND);
		out.writeByte(1);
		out.writeInt32(stage.__transparent ? 0 : (0xFF000000 | (stage.color & 0xFFFFFF)));
		out.writeByte(SET_TARGET);
		out.writeByte(0);
		out.writeByte(0);
		out.writeByte(0);
		return end();
	}

	/**
		A `BitmapData.draw`: what changed since the last walk, the source's node named as the draw's
		source with the call's matrix, colour transform and blend mode, the bitmap's pixels kept under
		it, `opaque` when the bitmap has no alpha, cut to `clip` (x, y, width, height) when not null.
		Null when the source cannot be drawn (a BitmapData without pixels).
	**/
	public static function draw(source:IBitmapDrawable, m:Matrix, colorTransform:ColorTransform, blendMode:Int, smoothing:Bool, opaque:Bool,
			clip:Array<Float>):Bytes
	{
		begin(0, true);
		var node:NodeState;
		if (#if (haxe_ver >= 4.2) Std.isOfType #else Std.is #end (source, BitmapData))
		{
			var bitmapData:BitmapData = cast source;
			var id = RRBitmaps.idOf(bitmapData);
			if (id < 0)
			{
				out = null;
				return null;
			}
			node = bitmapSources.get(bitmapData);
			if (node == null)
			{
				node = made();
				bitmapSources.set(bitmapData, node);
			}
			node.stamp = stamp;
			bitmap(node, id, smoothing, 2);
		}
		else
			node = sync(cast source, false);
		out.writeByte(SET_SOURCE);
		out.writeInt32(node.id);
		writeMatrix(m);
		var c = colorTransform;
		var values:Array<Float> = c == null ? [1.0, 1, 1, 1, 0, 0, 0, 0] : [
			c.redMultiplier, c.greenMultiplier, c.blueMultiplier, c.alphaMultiplier,
			    c.redOffset,     c.greenOffset,     c.blueOffset,     c.alphaOffset
		];
		for (v in values)
			out.writeDouble(v);
		out.writeByte(blendMode);
		quality(openfl.Lib.current.stage);
		out.writeByte(SET_BACKGROUND);
		out.writeByte(0);
		out.writeInt32(0);
		out.writeByte(SET_TARGET);
		out.writeByte(1);
		out.writeByte(opaque ? 1 : 0);
		if (clip == null) out.writeByte(0);
		else
		{
			out.writeByte(1);
			for (v in clip)
				out.writeDouble(v);
		}
		return end();
	}

	/** A summary of what the last walk met, for the run log. **/
	public static function summary():String
	{
		return counts.summary();
	}

	static function begin(color:Int, transparent:Bool):Void
	{
		stamp++;
		out = new BytesOutput();
		out.bigEndian = false;
		counts = new RRScene(0, 0, color, transparent);
		cannot = [];
	}

	/** Notes a kind the renderer cannot draw (once per walk), for `cannot` and the run log. **/
	static function cannotDraw(kind:String):Void
	{
		if (cannot.indexOf(kind) < 0) cannot.push(kind);
		counts.count(kind + " (not drawn)");
	}

	/** Whether a command the shape walk left out is one the renderer cannot draw (a gradient's stops past 15 are drawn, the first 15). **/
	static function undrawn(skipped:String):Bool
	{
		return !StringTools.startsWith(skipped, "gradient");
	}

	static function end():Bytes
	{
		if (stamp % SWEEP_EVERY == 0) sweep();
		var bytes = out.getBytes();
		out = null;
		return bytes;
	}

	static function quality(stage:Stage):Void
	{
		out.writeByte(SET_QUALITY);
		out.writeByte(stage == null ? 4 : switch (stage.quality)
		{
			case LOW: 1;
			case MEDIUM: 2;
			default: 4;
		});
	}

	/** Forgets the nodes no walk met for KEPT_STAMPS walks (their objects left the display list or were never drawn again). **/
	static function sweep():Void
	{
		var gone = [];
		for (object in states.keys())
			if (stamp - states.get(object).stamp > KEPT_STAMPS) gone.push(object);
		for (object in gone)
		{
			out.writeByte(NODE_FREE);
			out.writeInt32(states.get(object).id);
			states.remove(object);
		}
		var goneBitmaps = [];
		for (bitmapData in bitmapSources.keys())
			if (stamp - bitmapSources.get(bitmapData).stamp > KEPT_STAMPS) goneBitmaps.push(bitmapData);
		for (bitmapData in goneBitmaps)
		{
			out.writeByte(NODE_FREE);
			out.writeInt32(bitmapSources.get(bitmapData).id);
			bitmapSources.remove(bitmapData);
		}
	}

	static function made():NodeState
	{
		var node = new NodeState(nextId++);
		out.writeByte(NODE_NEW);
		out.writeInt32(node.id);
		nodesMade++;
		return node;
	}

	/**
		Brings the node of `object` and of everything below it up to date; `stageRoot` for the stage
		of a frame (its matrix is its render transform). `cut` is the 9-slice cut of the object's
		parent (RRNine): a Shape under it is placed by it, its matrix taken into its points.
	**/
	static function sync(object:DisplayObject, stageRoot:Bool, ?cut:RRNine):NodeState
	{
		var node = states.get(object);
		if (node == null)
		{
			node = made();
			node.owner = object;
			states.set(object, node);
		}
		node.stamp = stamp;
		var id = node.id;
		// (a SimpleButton shows its current state as its one child, as OpenFL's renderers draw it)
		var shown = children(object);
		var kind:RRKind = if (shown != null) GROUP else if (#if (haxe_ver >= 4.2) Std.isOfType #else Std.is #end (object, Shape)) SHAPE else
			if (#if (haxe_ver >= 4.2) Std.isOfType #else Std.is #end (object, Bitmap)) BITMAP else
				if (#if (haxe_ver >= 4.2) Std.isOfType #else Std.is #end (object, TextField)) TEXT else
					if (#if (haxe_ver >= 4.2) Std.isOfType #else Std.is #end (object, Tilemap)) TILEMAP else OTHER;
		counts.count(switch (kind)
		{
			case GROUP: "group";
			case SHAPE: "shape";
			case BITMAP: "bitmap";
			case TEXT: "text";
			case TILEMAP: "tilemap";
			default: "other (not drawn)";
		});
		if (#if (haxe_ver >= 4.2) Std.isOfType #else Std.is #end (object, Video)) cannotDraw("Video");
		if (object.__shader != null) cannotDraw("shader");

		var inner:Matrix = null;
		if (cut != null && kind != SHAPE) cut = null;
		var m = stageRoot ? object.__renderTransform : object.__transform;
		if (cut != null)
		{
			// (its matrix goes into its points: the cut places them in its parent's coordinates)
			inner = m;
			m = IDENTITY;
		}
		var own = kind == GROUP || kind == SHAPE ? RRNine.of(object, o -> plainShape(o, o.__graphics)) : null;
		if (own != null) counts.count("scale9Grid");
		if (node.fresh || m.a != node.a || m.b != node.b || m.c != node.c || m.d != node.d || m.tx != node.tx || m.ty != node.ty)
		{
			node.a = m.a;
			node.b = m.b;
			node.c = m.c;
			node.d = m.d;
			node.tx = m.tx;
			node.ty = m.ty;
			out.writeByte(SET_MATRIX);
			out.writeInt32(id);
			writeMatrix(m);
		}
		var ct = object.__objectTransform != null ? object.__objectTransform.__colorTransform : null;
		if (ct != null && ct.__isDefault(false)) ct = null;
		if (ct == null)
		{
			if (node.color != null)
			{
				node.color = null;
				writeColor(id, [1.0, 1, 1, 1, 0, 0, 0, 0]);
			}
		}
		else
		{
			// the alpha multiplier goes over as the node's alpha (OpenFL keeps it in both)
			var values = [
				ct.redMultiplier, ct.greenMultiplier, ct.blueMultiplier,            1,
				    ct.redOffset,     ct.greenOffset,     ct.blueOffset, ct.alphaOffset
			];
			if (node.color == null || !same(values, node.color))
			{
				node.color = values;
				writeColor(id, values);
			}
		}
		if (node.fresh ? object.__alpha != 1 : object.__alpha != node.alpha)
		{
			out.writeByte(SET_ALPHA);
			out.writeInt32(id);
			out.writeDouble(object.__alpha);
		}
		node.alpha = object.__alpha;
		var blend = object.__blendMode != null ? (cast object.__blendMode : Int) : 10;
		if (blend == SHADER_BLEND) cannotDraw("BlendMode.SHADER");
		if (node.fresh ? blend != 10 : blend != node.blend)
		{
			out.writeByte(SET_BLEND_MODE);
			out.writeInt32(id);
			out.writeByte(blend);
		}
		node.blend = blend;
		// a mask is not drawn itself
		var visible = object.__visible && !object.__isMask;
		if (node.fresh ? !visible : visible != node.visible)
		{
			out.writeByte(SET_VISIBLE);
			out.writeInt32(id);
			out.writeByte(visible ? 1 : 0);
		}
		node.visible = visible;

		switch (kind)
		{
			case GROUP, SHAPE:
				graphics(node, object.__graphics, own != null ? own : cut, own != null ? null : inner);
			case BITMAP:
				var b:Bitmap = cast object;
				bitmap(node, RRBitmaps.idOf(b.bitmapData), b.smoothing, b.pixelSnapping != null ? (cast b.pixelSnapping : Int) : 1);
			case TEXT:
				text(node, cast object);
			case TILEMAP:
				tiles(node, cast object);
			default:
		}

		filters(node, object.__filters);
		var cached = object.__cacheAsBitmap;
		if (node.fresh ? cached : cached != node.cache)
		{
			out.writeByte(SET_CACHE_AS_BITMAP);
			out.writeInt32(id);
			out.writeByte(cached ? 1 : 0);
		}
		node.cache = cached;
		var r = object.__scrollRect;
		var scroll = r == null ? null : [r.x, r.y, r.width, r.height];
		if (r != null) counts.count("scrollRect");
		if ((scroll == null) != (node.scroll == null) || (scroll != null && !same(scroll, node.scroll)))
		{
			out.writeByte(SET_SCROLL_RECT);
			out.writeInt32(id);
			if (scroll == null) out.writeByte(0);
			else
			{
				out.writeByte(1);
				for (v in scroll)
					out.writeDouble(v);
			}
		}
		node.scroll = scroll;
		if (cached) counts.count("cacheAsBitmap");

		mask(node, object);

		if (shown != null)
		{
			var ids = [for (child in shown) sync(child, false, own).id];
			if (node.children == null || !sameInts(ids, node.children))
			{
				out.writeByte(SET_CHILDREN);
				out.writeInt32(id);
				out.writeInt32(ids.length);
				for (c in ids)
					out.writeInt32(c);
				node.children = ids;
			}
		}
		node.fresh = false;
		return node;
	}

	/** The children a node has: a container's, or a SimpleButton's current state; null for a leaf. **/
	static function children(object:DisplayObject):Array<DisplayObject>
	{
		if (object.__children != null) return object.__children;
		if (#if (haxe_ver >= 4.2) Std.isOfType #else Std.is #end (object, SimpleButton))
		{
			var state = (cast object : SimpleButton).__currentState;
			return state == null ? [] : [state];
		}
		return null;
	}

	/** The node's content from a Graphics: sent when OpenFL marked it changed (or it is another one); its bitmap fills kept alive. **/
	static function graphics(node:NodeState, graphics:Graphics, cut:RRNine, inner:Matrix):Void
	{
		graphicsContent(node, graphics, cut, inner);
		if (node.cannot != null) for (kind in node.cannot)
			cannotDraw(kind);
	}

	/**
		The shape of a Graphics as RRWalk makes it, before a 9-slice cut: kept on the node of its
		owner while the Graphics does not change (so that a cut whose scale changes does not walk
		the commands again).
	**/
	static function plainShape(owner:DisplayObject, graphics:Graphics):RRShape
	{
		var node = states.get(owner);
		if (node != null && node.plain != null && node.plainGraphics == graphics && !graphics.__rrDirty) return node.plain;
		var shape = RRWalk.shape(graphics);
		if (node != null)
		{
			node.plain = shape;
			node.plainGraphics = graphics;
		}
		return shape;
	}

	static function graphicsContent(node:NodeState, graphics:Graphics, cut:RRNine, inner:Matrix):Void
	{
		if (graphics == null)
		{
			node.cannot = null;
			if (node.content)
			{
				out.writeByte(CLEAR_CONTENT);
				out.writeInt32(node.id);
				node.content = false;
			}
			node.graphics = null;
			node.fillBitmaps = null;
			return;
		}
		var cutKey:Array<Float> = cut == null ? null : cut.key.concat(inner == null ? [] : [inner.a, inner.b, inner.c, inner.d, inner.tx, inner.ty]);
		var sameCut = cutKey == null ? node.cutKey == null : node.cutKey != null && same(cutKey, node.cutKey);
		if (graphics != node.graphics || graphics.__rrDirty || !sameCut)
		{
			var shape = cut == null ? RRWalk.shape(graphics) : plainShape(node.owner, graphics);
			if (cut != null) shape = cut.place(shape, inner);
			node.cutKey = cutKey;
			for (s in shape.skipped)
				counts.count(s + " (not drawn)");
			var undrawnKinds = [for (s in shape.skipped) if (undrawn(s)) s];
			node.cannot = undrawnKinds.length > 0 ? undrawnKinds : null;
			graphics.__rrDirty = false;
			// (no other renderer reads the flag when RR draws the window, as after the Cairo renderer)
			if (RRRenderer.drawsWindow) graphics.__dirty = false;
			node.graphics = graphics;
			node.fillBitmaps = shape.bitmaps.length > 0 ? shape.bitmaps : null;
			contentsSent++;
			if (shape.items.length > 0)
			{
				out.writeByte(SET_SHAPE);
				out.writeInt32(node.id);
				RREncode.writeShape(out, shape);
				node.content = true;
			}
			else if (node.content)
			{
				out.writeByte(CLEAR_CONTENT);
				out.writeInt32(node.id);
				node.content = false;
			}
		}
		else if (node.fillBitmaps != null)
		{
			// the fills name their bitmaps by id: keep them (and hand over new pixels when they changed)
			for (b in node.fillBitmaps)
				RRBitmaps.idOf(b);
		}
	}

	/** The node's content as a bitmap of the store; sent when it differs from what was sent. **/
	static function bitmap(node:NodeState, id:Int, smoothing:Bool, snapping:Int):Void
	{
		if (id < 0)
		{
			if (node.content)
			{
				out.writeByte(CLEAR_CONTENT);
				out.writeInt32(node.id);
				node.content = false;
			}
			node.bitmap = -1;
			return;
		}
		if (!node.content || id != node.bitmap || smoothing != node.smoothing || snapping != node.snapping)
		{
			out.writeByte(SET_BITMAP);
			out.writeInt32(node.id);
			out.writeInt32(id);
			out.writeByte(smoothing ? 1 : 0);
			out.writeByte(snapping);
			node.content = true;
			node.bitmap = id;
			node.smoothing = smoothing;
			node.snapping = snapping;
		}
	}

	/**
		The node's content from a Tilemap (RRTiles): all its tiles in one command, sent when a tile
		changed (`Tile.__rrDirty`), the tilemap's own settings differ, or a tileset's bitmap got
		another id; its bitmaps kept alive.
	**/
	static function tiles(node:NodeState, tilemap:Tilemap):Void
	{
		var settings = RRTiles.settings(tilemap);
		var ids = node.tileBitmaps == null ? null : [for (b in node.tileBitmaps) RRBitmaps.idOf(b)];
		var same = node.tileSettings != null && ids != null && sameInts(ids, node.tileIds) && settings.length == node.tileSettings.length;
		if (same) for (i in 0...settings.length)
			if (settings[i] != node.tileSettings[i]) same = false;
		if (same && !RRTiles.changed(tilemap))
		{
			if (node.cannot != null) for (kind in node.cannot)
				cannotDraw(kind);
			return;
		}
		var written = RRTiles.write(out, node.id, tilemap);
		contentsSent++;
		node.content = true;
		node.tileSettings = settings;
		node.tileBitmaps = written.bitmaps;
		node.tileIds = [for (b in written.bitmaps) RRBitmaps.idOf(b)];
		node.cannot = written.cannot.length > 0 ? written.cannot : null;
		if (node.cannot != null) for (kind in node.cannot)
			cannotDraw(kind);
	}

	/** The node's content from a TextField: laid out and sent when OpenFL marked the field changed. **/
	static function text(node:NodeState, field:TextField):Void
	{
		if (node.textSent && !field.__rrDirty && !field.__layoutDirty) return;
		var data = RRText.of(field, counts);
		field.__rrDirty = false;
		if (RRRenderer.drawsWindow) field.__dirty = false;
		node.textSent = true;
		contentsSent++;
		if (data != null)
		{
			RRText.encode(out, node.id, data);
			node.content = true;
		}
		else if (node.content)
		{
			out.writeByte(CLEAR_CONTENT);
			out.writeInt32(node.id);
			node.content = false;
		}
	}

	/** The filters as the bridge's bytes, sent when they differ from what was sent. **/
	static function filters(node:NodeState, list:Array<openfl.filters.BitmapFilter>):Void
	{
		var bytes:Bytes = null;
		if (list != null && list.length > 0)
		{
			counts.count("filters");
			var written = new BytesOutput();
			written.bigEndian = false;
			var count = 0;
			for (f in list)
				if (RRFilters.write(written, f)) count++;
				else
					cannotDraw(#if (haxe_ver >= 4.2) Std.isOfType #else Std.is #end (f, ShaderFilter) ? "ShaderFilter" : Type.getClassName(Type.getClass(f)));
			if (count > 0)
			{
				var all = new BytesOutput();
				all.writeByte(count);
				all.write(written.getBytes());
				bytes = all.getBytes();
			}
		}
		if (bytes == null && node.filters == null) return;
		if (bytes != null && node.filters != null && bytes.compare(node.filters) == 0) return;
		out.writeByte(SET_FILTERS);
		out.writeInt32(node.id);
		if (bytes == null) out.writeByte(0);
		else
			out.write(bytes);
		node.filters = bytes;
	}

	/** The mask: the mask object's node, placed in the coordinates of the masked object's parent. **/
	static function mask(node:NodeState, object:DisplayObject):Void
	{
		var maskObject = object.__mask;
		if (maskObject == null)
		{
			if (node.mask >= 0)
			{
				out.writeByte(SET_MASK);
				out.writeInt32(node.id);
				out.writeInt32(-1);
				node.mask = -1;
				node.maskMatrix = null;
			}
			return;
		}
		counts.count("mask");
		var maskNode = sync(maskObject, false);
		var placed = maskObject.__renderTransform.clone();
		var parent = object.parent;
		if (parent != null)
		{
			var back = parent.__renderTransform.clone();
			back.invert();
			placed.concat(back);
		}
		var values = [placed.a, placed.b, placed.c, placed.d, placed.tx, placed.ty];
		if (maskNode.id != node.mask || node.maskMatrix == null || !same(values, node.maskMatrix))
		{
			out.writeByte(SET_MASK_PLACED);
			out.writeInt32(node.id);
			out.writeInt32(maskNode.id);
			for (v in values)
				out.writeDouble(v);
			node.mask = maskNode.id;
			node.maskMatrix = values;
		}
	}

	static function writeMatrix(m:Matrix):Void
	{
		if (m == null)
		{
			for (v in [1.0, 0, 0, 1, 0, 0])
				out.writeDouble(v);
			return;
		}
		out.writeDouble(m.a);
		out.writeDouble(m.b);
		out.writeDouble(m.c);
		out.writeDouble(m.d);
		out.writeDouble(m.tx);
		out.writeDouble(m.ty);
	}

	static function writeColor(id:Int, values:Array<Float>):Void
	{
		out.writeByte(SET_COLOR_TRANSFORM);
		out.writeInt32(id);
		for (v in values)
			out.writeDouble(v);
	}

	static function same(a:Array<Float>, b:Array<Float>):Bool
	{
		if (a.length != b.length) return false;
		for (i in 0...a.length)
			if (a[i] != b[i]) return false;
		return true;
	}

	static function sameInts(a:Array<Int>, b:Array<Int>):Bool
	{
		if (a.length != b.length) return false;
		for (i in 0...a.length)
			if (a[i] != b[i]) return false;
		return true;
	}
}

/** What was sent for one node. **/
private class NodeState
{
	public var id:Int;

	/** The walk that met it last. **/
	public var stamp:Int = 0;

	/** True until its first values went over. **/
	public var fresh:Bool = true;

	public var a:Float = 1;
	public var b:Float = 0;
	public var c:Float = 0;
	public var d:Float = 1;
	public var tx:Float = 0;
	public var ty:Float = 0;

	/** The colour transform sent (8 values, its alpha multiplier 1), null for none. **/
	public var color:Array<Float>;

	public var alpha:Float = 1;
	public var blend:Int = 10;
	public var visible:Bool = true;

	/** Whether the node has content now. **/
	public var content:Bool = false;

	public var graphics:Graphics;

	/** What its graphics hold that the renderer cannot draw (shader fills, triangles, ...), by name; null for nothing. **/
	public var cannot:Array<String>;

	public var fillBitmaps:Array<BitmapData>;

	/** A tilemap's settings, bitmaps and their ids as sent (RRTiles); null before. **/
	public var tileSettings:Array<Dynamic>;

	public var tileBitmaps:Array<BitmapData>;
	public var tileIds:Array<Int>;

	/** The object the node is of (for its plain shape under a 9-slice cut). **/
	public var owner:DisplayObject;

	/** Its graphics' shape before a 9-slice cut, and which Graphics it is of (RRSync.plainShape). **/
	public var plain:RRShape;

	public var plainGraphics:Graphics;

	/** The cut its shape was placed by when sent (RRNine's key and the inner matrix), null for none. **/
	public var cutKey:Array<Float>;

	public var bitmap:Int = -1;
	public var smoothing:Bool = false;
	public var snapping:Int = 1;
	public var textSent:Bool = false;
	public var filters:Bytes;
	public var cache:Bool = false;
	public var scroll:Array<Float>;
	public var mask:Int = -1;
	public var maskMatrix:Array<Float>;
	public var children:Array<Int>;

	public function new(id:Int)
	{
		this.id = id;
	}
}
#end
