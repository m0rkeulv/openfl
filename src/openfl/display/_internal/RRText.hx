package openfl.display._internal;

#if (openfl_rr && (hl || cpp))
import haxe.io.Bytes;
import haxe.io.BytesOutput;
import openfl.text.Font;
import openfl.text.TextField;
import openfl.text.TextFormat;
import openfl.text._internal.TextEngine;
import openfl.text._internal.TextLayoutGroup;

/**
	The texts of the walk: a TextField as the bridge's text (rust/docs/bridge.md, "Texts"),
	from OpenFL's own layout. OpenFL's TextEngine places every glyph (lines, runs of one format,
	FreeType metrics of Lime's fonts); the Rust renderer draws the glyphs' outlines at those
	places, from the same font files.

	What is drawn follows the Cairo renderer (`CairoTextField.render`): the background, the
	border, the runs with their colours, the selection (a black box under white glyphs), the
	caret, underlines and strikethroughs, the scroll position. Unlike it, the glyphs are cut to
	the field (the player's rule) and not to the box of the text, they stand at their places
	without the half-pixel step Cairo adds for its own sampling, and a glyph OpenFL has no
	outline for still moves the pen.
**/
@:access(lime.text.Font)
@:access(openfl.text.TextField)
@:access(openfl.text._internal.TextEngine)
class RRText
{
	static inline var FONT_FILE = 64;
	static inline var FONT_DATA = 65;
	static inline var SET_TEXT = 66;

	static inline var RECT = 1;
	static inline var FRAME = 2;
	static inline var GLYPHS = 3;

	/** Numbers of the fonts by their key ("file:" path or "asset:" id), the same for the whole run. **/
	static var fontIds:Map<String, Int> = new Map();

	static var fontCount = 0;

	/** The fonts written into the tree so far (it lives as long as the program; `begin` for a new one). **/
	static var written:Map<Int, Bool> = new Map();

	/** The text of a TextField; null when it shows nothing. **/
	public static function of(field:TextField, scene:RRScene):RRTextData
	{
		var engine = field.__textEngine;
		// (as the Cairo renderer: the layout is brought up to date when the field is drawn)
		field.__updateLayout();
		var bounds = engine.bounds;
		if (bounds == null || bounds.width <= 0 || bounds.height <= 0) return null;
		var data = new RRTextData();
		// the walk's matrix is the field's transform; OpenFL draws the field moved by its offset
		var ox = field.__offsetX, oy = field.__offsetY;
		var bx = bounds.x + ox, by = bounds.y + oy;
		if (engine.background) data.pieces.push(RRTextPiece.rect(bx, by, bounds.width, bounds.height, opaque(engine.backgroundColor)));
		if (engine.border)
		{
			data.pieces.push(RRTextPiece.frame(bx + 0.5, by + 0.5, Std.int(bounds.width - 1), Std.int(bounds.height - 1), 1, opaque(engine.borderColor)));
		}
		var inset = engine.border ? 1 : 0;
		data.clip = [bx, by, bounds.width - inset, bounds.height - inset];

		var text = engine.text;
		if (text != null && text != "")
		{
			var scrollX = -field.scrollH;
			var scrollY = 0.0;
			for (i in 0...field.scrollV - 1)
				scrollY -= engine.lineHeights[i];
			var selecting = field.__caretIndex > -1 && engine.selectable && field.__selectionIndex != field.__caretIndex;
			for (group in engine.layoutGroups)
			{
				if (group.lineIndex < field.scrollV - 1) continue;
				if (group.lineIndex > engine.bottomScrollV - 1) break;
				var font = TextEngine.getFontInstance(group.format);
				if (font == null || group.format.size == null) continue;
				var fontId = fontOf(font);
				if (fontId < 0)
				{
					scene.count("text in a font without a file (not drawn)");
					continue;
				}
				var size = Std.int(group.format.size);
				var x0 = group.offsetX + scrollX + ox;
				var baseline = group.offsetY + group.ascent + scrollY + oy;
				var run = RRTextPiece.glyphs(fontId, size, opaque(group.format.color != null ? group.format.color : 0));
				var x = x0, y = baseline;
				for (position in group.positions)
				{
					if (position == null) continue;
					if (position.glyph != 0) run.add(position.glyph, x + position.offset.x, y - position.offset.y);
					x += position.advance.x;
					y -= position.advance.y;
				}
				if (selecting) selection(field, group, run, data, scrollX, scrollY, ox, oy);
				else
					data.pieces.push(run);
				if (field.__caretIndex > -1
					&& engine.selectable
					&& field.__selectionIndex == field.__caretIndex
					&& field.__showCursor
					&& group.startIndex <= field.__caretIndex
					&& group.endIndex >= field.__caretIndex)
				{
					var advance = 0.0;
					for (i in 0...(field.__caretIndex - group.startIndex))
					{
						if (group.positions.length <= i) break;
						advance += group.getAdvance(i);
					}
					var top = 0.0;
					for (i in field.scrollV...(group.lineIndex + 1))
						top += engine.lineHeights[i - 1];
					var cx = Math.floor(group.offsetX + advance) - field.scrollH + ox;
					data.pieces.push(RRTextPiece.rect(cx, top + 2 + oy, 1, TextEngine.getFormatHeight(field.defaultTextFormat) - 3, 0xFF000000));
				}
				lines(group, font, x0, baseline, data);
			}
		}
		return data.pieces.length > 0 ? data : null;
	}

	/**
		The selected part of a run, as the Cairo renderer draws it: a black box from the first
		selected character's boundaries to the last's (2 px beyond a selection that runs on past
		the run), the selected glyphs white over it, the others in the run's colour.
	**/
	static function selection(field:TextField, group:TextLayoutGroup, run:RRTextPiece, data:RRTextData, scrollX:Float, scrollY:Float, ox:Float, oy:Float):Void
	{
		var start = Std.int(Math.min(field.__selectionIndex, field.__caretIndex));
		var end = Std.int(Math.max(field.__selectionIndex, field.__caretIndex));
		if (end <= group.startIndex || start >= group.endIndex)
		{
			data.pieces.push(run);
			return;
		}
		if (start < group.startIndex) start = group.startIndex;
		if (end > group.endIndex) end = group.endIndex;
		var first = field.getCharBoundaries(start);
		var last = null;
		if (end >= group.endIndex)
		{
			last = field.getCharBoundaries(group.endIndex - 1);
			if (last != null) last.x += last.width + 2;
		}
		else
			last = field.getCharBoundaries(end);
		var plain = RRTextPiece.glyphs(run.font, run.size, run.color);
		var selected = RRTextPiece.glyphs(run.font, run.size, 0xFFFFFFFF);
		var g = 0;
		for (i in 0...group.positions.length)
		{
			var position = group.positions[i];
			if (position == null || position.glyph == 0) continue;
			var index = group.startIndex + i;
			(index >= start && index < end ? selected : plain).add(run.glyphIds[g], run.xs[g], run.ys[g]);
			g++;
		}
		data.pieces.push(plain);
		if (first != null && last != null)
		{
			data.pieces.push(RRTextPiece.rect(scrollX + first.x + ox, first.y + scrollY + oy, last.x - first.x, group.height, 0xFF000000));
		}
		data.pieces.push(selected);
	}

	/** Underline and strikethrough of a run, as the Cairo renderer measures them. **/
	static function lines(group:TextLayoutGroup, font:Font, x:Float, baseline:Float, data:RRTextData):Void
	{
		var format = group.format;
		var color = opaque(format.color != null ? format.color : 0);
		if (format.underline)
		{
			var thickness = font.underlineThickness != 0 ? (font.underlineThickness / font.unitsPerEM) * format.size : Math.max(1.0, 0.05 * format.size);
			var position = font.underlinePosition != 0 ? -(font.underlinePosition / font.unitsPerEM) * format.size : Math.floor(group.ascent * 0.185) + 0.5;
			data.pieces.push(RRTextPiece.rect(x, baseline + position - thickness / 2, group.width, thickness, color));
		}
		if (format.strikethrough)
		{
			var thickness = font.strikethroughThickness != 0 ? (font.strikethroughThickness / font.unitsPerEM) * format.size : Math.max(1.0,
				0.05 * format.size);
			var position = font.strikethroughPosition != 0 ? -(font.strikethroughPosition / font.unitsPerEM) * format.size : -group.ascent / 3.0;
			data.pieces.push(RRTextPiece.rect(x, baseline + position - thickness / 2, group.width, thickness, color));
		}
	}

	static inline function opaque(rgb:Int):Int
	{
		return 0xFF000000 | (rgb & 0xFFFFFF);
	}

	/** The number of a font, from its file, its asset or its embedded resource; -1 when it has none of them. **/
	static function fontOf(font:Font):Int
	{
		var key = font.__fontPath != null ? "file:" + font.__fontPath : font.__fontID != null ? "asset:" + font.__fontID : bytesOf(font);
		if (key == null) key = resourceOf(font);
		if (key == null) return -1;
		var id = fontIds.get(key);
		if (id == null)
		{
			id = ++fontCount;
			fontIds.set(key, id);
		}
		return id;
	}

	/** The files of fonts made from bytes (`Font.fromBytes`), by their keys "bytes:<number>". **/
	static var fontBytes:Map<String, Bytes> = new Map();

	static var bytesKeys = new haxe.ds.ObjectMap<Font, String>();

	/** The key of a font made from bytes, "bytes:" and a number of its own; null for another font. **/
	static function bytesOf(font:Font):String
	{
		var bytes = @:privateAccess font.__rrBytes;
		if (bytes == null) return null;
		var key = bytesKeys.get(font);
		if (key == null)
		{
			key = "bytes:" + Lambda.count(fontBytes);
			bytesKeys.set(font, key);
			fontBytes.set(key, bytes);
		}
		return key;
	}

	/** The embedded fonts' resources (Lime's `@:font` keeps a font file as the resource "LIME_font_" and its class) by "name/glyphs/units". **/
	static var resources:Map<String, String> = null;

	/**
		The key of an embedded font: Lime's `@:font` classes load their file from a Haxe resource,
		and OpenFL's font copies only the values read from it. The resource whose font has the same
		family name, number of glyphs and units per em is taken, as "resource:" and its name.
	**/
	static function resourceOf(font:Font):String
	{
		if (resources == null)
		{
			resources = new Map();
			for (name in haxe.Resource.listNames())
			{
				if (!StringTools.startsWith(name, "LIME_font_")) continue;
				var loaded = lime.text.Font.fromBytes(haxe.Resource.getBytes(name));
				if (loaded != null) resources.set(loaded.name + "/" + loaded.numGlyphs + "/" + loaded.unitsPerEM, name);
			}
		}
		var name = resources.get(font.name + "/" + font.numGlyphs + "/" + font.unitsPerEM);
		return name != null ? "resource:" + name : null;
	}

	/** Called by RREncode before a new buffer: no font is in the new tree yet. **/
	public static function begin():Void
	{
		written = new Map();
	}

	/** Writes the fonts a text needs (once per buffer) and SET_TEXT. **/
	public static function encode(out:BytesOutput, node:Int, data:RRTextData):Void
	{
		for (piece in data.pieces)
			if (piece.kind == GLYPHS && !written.exists(piece.font))
			{
				writeFont(out, piece.font);
				written.set(piece.font, true);
			}
		out.writeByte(SET_TEXT);
		out.writeInt32(node);
		if (data.clip == null) out.writeByte(0);
		else
		{
			out.writeByte(1);
			for (v in data.clip)
				out.writeFloat(v);
		}
		out.writeInt32(data.pieces.length);
		for (piece in data.pieces)
		{
			out.writeByte(piece.kind);
			switch (piece.kind)
			{
				case RECT, FRAME:
					for (v in piece.box)
						out.writeFloat(v);
					if (piece.kind == FRAME) out.writeFloat(piece.width);
					out.writeInt32(piece.color);
				default:
					out.writeInt32(piece.font);
					out.writeFloat(piece.size);
					out.writeInt32(piece.color);
					out.writeInt32(piece.glyphIds.length);
					for (i in 0...piece.glyphIds.length)
					{
						out.writeInt32(piece.glyphIds[i]);
						out.writeFloat(piece.xs[i]);
						out.writeFloat(piece.ys[i]);
					}
			}
		}
	}

	static function writeFont(out:BytesOutput, id:Int):Void
	{
		var key:String = null;
		for (k => v in fontIds)
			if (v == id) key = k;
		if (key == null) return;
		if (StringTools.startsWith(key, "file:"))
		{
			var path = Bytes.ofString(key.substr(5));
			out.writeByte(FONT_FILE);
			out.writeInt32(id);
			out.writeInt32(0);
			out.writeInt32(path.length);
			out.write(path);
		}
		else
		{
			var bytes = StringTools.startsWith(key,
				"resource:") ? haxe.Resource.getBytes(key.substr(9)) : StringTools.startsWith(key,
					"bytes:") ? fontBytes.get(key) : lime.utils.Assets.getBytes(key.substr(6));
			if (bytes == null) return;
			out.writeByte(FONT_DATA);
			out.writeInt32(id);
			out.writeInt32(0);
			out.writeInt32(bytes.length);
			out.write(bytes);
		}
	}
}

/** A text as the bridge takes it: a clip (x, y, width, height in the field's units, or null) and its parts in drawing order. **/
class RRTextData
{
	public var clip:Array<Float>;

	public var pieces:Array<RRTextPiece> = [];

	public function new() {}
}

/** One part of a text: a rectangle (1), a frame (2) or a run of glyphs (3); colours 0xAARRGGBB. **/
class RRTextPiece
{
	public var kind:Int;
	public var box:Array<Float>;
	public var width:Float = 0;
	public var color:Int = 0;
	public var font:Int = 0;
	public var size:Float = 0;
	public var glyphIds:Array<Int>;
	public var xs:Array<Float>;
	public var ys:Array<Float>;

	function new(kind:Int)
	{
		this.kind = kind;
	}

	public static function rect(x:Float, y:Float, width:Float, height:Float, color:Int):RRTextPiece
	{
		var p = new RRTextPiece(1);
		p.box = [x, y, width, height];
		p.color = color;
		return p;
	}

	public static function frame(x:Float, y:Float, width:Float, height:Float, lineWidth:Float, color:Int):RRTextPiece
	{
		var p = rect(x, y, width, height, color);
		p.kind = 2;
		p.width = lineWidth;
		return p;
	}

	public static function glyphs(font:Int, size:Float, color:Int):RRTextPiece
	{
		var p = new RRTextPiece(3);
		p.font = font;
		p.size = size;
		p.color = color;
		p.glyphIds = [];
		p.xs = [];
		p.ys = [];
		return p;
	}

	public inline function add(glyph:Int, x:Float, y:Float):Void
	{
		glyphIds.push(glyph);
		xs.push(x);
		ys.push(y);
	}
}
#end
