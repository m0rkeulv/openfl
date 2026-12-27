package openfl.display._internal;

#if (openfl_rr && (hl || cpp))
import haxe.io.BytesOutput;
import openfl.display.BitmapData;
import openfl.display.BlendMode;
import openfl.display.Tile;
import openfl.display.TileContainer;
import openfl.display.Tilemap;
import openfl.display.Tileset;
import openfl.geom.ColorTransform;
import openfl.geom.Matrix;

/**
	A Tilemap as the bridge's tiles (rust/docs/bridge.md, "Tiles", command 26): its tiles and
	TileContainers flattened into one list, each tile with its rectangle of the tileset's bitmap,
	its whole matrix, alpha, colour transform and blend mode, as OpenFL's renderers join them
	(`CairoTilemap`, `Context3DTilemap`, the flash target's `FlashTilemap`):

	- a tile's matrix: its origin, its own matrix, then its containers' matrices;
	- its alpha: its own times its containers' (all 1 without `tileAlphaEnabled`);
	- its colour transform (with `tileColorTransformEnabled`): its own joined with its
	  containers' as OpenFL joins them, multipliers multiplied and offsets added;
	- its blend mode (with `tileBlendModeEnabled`): its own, else its nearest container's.

	The tilemap's own matrix, alpha, colour transform, blend mode, filters, mask, scroll rectangle
	and cache as bitmap are its node's, as for any object; the tiles are cut to the tilemap's
	width and height. Tile shaders are not drawn (`cannot`).

	The whole tilemap is one command, written only when it changed: a tile marks itself and its
	containers changed (`Tile.__rrDirty`, set with every change OpenFL marks and cleared only
	here), and RRSync compares the tilemap's own settings.
**/
@:access(openfl.display.BitmapData)
@:access(openfl.display.Tile)
@:access(openfl.display.TileContainer)
@:access(openfl.display.Tilemap)
@:access(openfl.display.Tileset)
@:access(openfl.geom.ColorTransform)
class RRTiles
{
	/** The bridge's command. **/
	public static inline var SET_TILES = 26;

	static inline var HAS_ALPHA = 1;
	static inline var HAS_COLOR = 2;
	static inline var HAS_BLEND = 4;
	static inline var NORMAL = 10;

	/** The tilemap's settings that change what its command holds, to compare between walks. **/
	public static function settings(tilemap:Tilemap):Array<Dynamic>
	{
		return [
			tilemap.smoothing,
			tilemap.tileAlphaEnabled,
			tilemap.tileColorTransformEnabled,
			tilemap.tileBlendModeEnabled,
			tilemap.__width,
			tilemap.__height,
			tilemap.__tileset
		];
	}

	/** Whether a tile of the tilemap changed since the last `write`. **/
	public static inline function changed(tilemap:Tilemap):Bool
	{
		return tilemap.__group.__rrDirty;
	}

	var out:BytesOutput;
	var tilemap:Tilemap;
	var count = 0;

	/** The bitmaps the tiles show (kept alive by RRSync while the tilemap is). **/
	public var bitmaps(default, null):Array<BitmapData> = [];

	/** What the tiles hold that the renderer cannot draw, by name. **/
	public var cannot(default, null):Array<String> = [];

	/** Writes `SET_TILES` for the node `id` of `tilemap`: every tile walked, every tile's change mark cleared. **/
	public static function write(out:BytesOutput, id:Int, tilemap:Tilemap):RRTiles
	{
		var tiles = new RRTiles(tilemap);
		out.writeByte(SET_TILES);
		out.writeInt32(id);
		out.writeByte(tilemap.smoothing ? 1 : 0);
		out.writeByte(1);
		out.writeDouble(tilemap.__width);
		out.writeDouble(tilemap.__height);
		tiles.walk(tilemap.__group, new Matrix(), tilemap.__tileset, 1, null, null, true);
		var body = tiles.out.getBytes();
		out.writeInt32(tiles.count);
		out.write(body);
		tilemap.__group.__rrDirty = false;
		return tiles;
	}

	function new(tilemap:Tilemap)
	{
		this.tilemap = tilemap;
		out = new BytesOutput();
		out.bigEndian = false;
	}

	/**
		The tiles of `group` placed by `parent`, with the alpha, colour and blend mode their
		containers give them; `shown` false below a tile that is not drawn (its tiles' marks are
		cleared all the same, so that their next change reaches the top).
	**/
	function walk(group:TileContainer, parent:Matrix, defaultTileset:Tileset, parentAlpha:Float, parentColor:ColorTransform, parentBlend:BlendMode,
			shown:Bool):Void
	{
		for (tile in group.__tiles)
		{
			tile.__rrDirty = false;
			var matrix = new Matrix(1, 0, 0, 1, -tile.originX, -tile.originY);
			matrix.concat(tile.matrix);
			matrix.concat(parent);
			var tileset = tile.tileset != null ? tile.tileset : defaultTileset;
			var alpha = tile.alpha * parentAlpha;
			var drawn = shown && tile.visible && alpha > 0;
			if (!tilemap.tileAlphaEnabled) alpha = 1;
			var color = parentColor;
			if (tilemap.tileColorTransformEnabled && tile.__colorTransform != null)
			{
				color = joined(parentColor, tile.__colorTransform);
			}
			var blend = parentBlend;
			if (tilemap.tileBlendModeEnabled && tile.__blendMode != null) blend = tile.__blendMode;
			if (tile.__shader != null && drawn) note("tile shader");
			if (tile.__length > 0)
			{
				walk(cast tile, matrix, tileset, alpha, color, blend, drawn);
				continue;
			}
			if (!drawn || tileset == null) continue;
			var x:Float, y:Float, width:Float, height:Float;
			if (tile.id == -1)
			{
				var rect = tile.__rect;
				if (rect == null || rect.width <= 0 || rect.height <= 0) continue;
				x = rect.x;
				y = rect.y;
				width = rect.width;
				height = rect.height;
			}
			else
			{
				var data = tileset.__data[tile.id];
				if (data == null) continue;
				x = data.x;
				y = data.y;
				width = data.width;
				height = data.height;
			}
			var bitmapData = tileset.__bitmapData;
			if (bitmapData == null) continue;
			var bitmap = RRBitmaps.idOf(bitmapData);
			if (bitmap < 0)
			{
				// (OpenFL's software renderer draws nothing for it either; the OpenGL one reads its texture)
				note("tileset without readable pixels");
				continue;
			}
			if (bitmaps.indexOf(bitmapData) < 0) bitmaps.push(bitmapData);
			tileOut(bitmap, x, y, width, height, matrix, alpha, color, blend);
		}
	}

	function tileOut(bitmap:Int, x:Float, y:Float, width:Float, height:Float, m:Matrix, alpha:Float, color:ColorTransform, blend:BlendMode):Void
	{
		var mode = blend != null ? (cast blend : Int) : NORMAL;
		var colored = color != null && !color.__isDefault(false);
		var flags = (alpha != 1 ? HAS_ALPHA : 0) | (colored ? HAS_COLOR : 0) | (mode != NORMAL ? HAS_BLEND : 0);
		out.writeInt32(bitmap);
		out.writeByte(flags);
		out.writeFloat(x);
		out.writeFloat(y);
		out.writeFloat(width);
		out.writeFloat(height);
		out.writeDouble(m.a);
		out.writeDouble(m.b);
		out.writeDouble(m.c);
		out.writeDouble(m.d);
		out.writeDouble(m.tx);
		out.writeDouble(m.ty);
		if (alpha != 1) out.writeDouble(alpha);
		if (colored)
		{
			for (v in [
				color.redMultiplier, color.greenMultiplier, color.blueMultiplier, color.alphaMultiplier,
				    color.redOffset,     color.greenOffset,     color.blueOffset,     color.alphaOffset
			])
				out.writeDouble(v);
		}
		if (mode != NORMAL) out.writeByte(mode);
		count++;
	}

	function note(kind:String):Void
	{
		if (cannot.indexOf(kind) < 0) cannot.push(kind);
	}

	/** A container's colour and a tile's joined as OpenFL's tile renderers join them: multipliers multiplied, offsets added. **/
	static function joined(outer:ColorTransform, inner:ColorTransform):ColorTransform
	{
		if (outer == null) return inner;
		return new ColorTransform(outer.redMultiplier * inner.redMultiplier, outer.greenMultiplier * inner.greenMultiplier,
			outer.blueMultiplier * inner.blueMultiplier, outer.alphaMultiplier * inner.alphaMultiplier, outer.redOffset
			+ inner.redOffset,
			outer.greenOffset
			+ inner.greenOffset, outer.blueOffset
			+ inner.blueOffset, outer.alphaOffset
			+ inner.alphaOffset);
	}
}
#end
