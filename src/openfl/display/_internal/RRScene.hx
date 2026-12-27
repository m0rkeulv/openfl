package openfl.display._internal;

#if (openfl_rr && (hl || cpp))
/**
	What a walk of RRSync met, by kind, for the run log; and the plain data of a shape (RRShape,
	RRItem, RRPaint, RRPath) that RREncode writes.
**/
class RRScene
{
	/** The stage's size in pixels (the window's pixels). **/
	public var width:Int;

	public var height:Int;

	/** The stage colour as 0xRRGGBB, and whether the stage is transparent. **/
	public var color:Int;

	public var transparent:Bool;

	/** Edge samples each way in a pixel for the bridge's SET_QUALITY: the stage quality (low 1, medium 2, high and best 4). **/
	public var quality:Int = 4;

	/** How many nodes of each kind the walk made, and what it skipped (for the run log). **/
	public var counts:Map<String, Int> = new Map();

	public function new(width:Int, height:Int, color:Int, transparent:Bool)
	{
		this.width = width;
		this.height = height;
		this.color = color;
		this.transparent = transparent;
	}

	public function count(what:String):Void
	{
		counts.set(what, (counts.exists(what) ? counts.get(what) : 0) + 1);
	}

	/** "group 3, shape 7, skipped bitmap 1" in a stable order. **/
	public function summary():String
	{
		var keys = [for (k in counts.keys()) k];
		keys.sort(Reflect.compare);
		return [for (k in keys) k + " " + counts.get(k)].join(", ");
	}
}

/** What a node draws. **/
#if (haxe_ver >= 4.0) enum #else @:enum #end abstract RRKind(Int) to Int
{
	/** A container: draws its own graphics (if any) under its children. **/
	var GROUP = 0;

	/** A Shape: draws its graphics only. **/
	var SHAPE = 1;

	/** A Bitmap: draws its BitmapData (RRSync sends its id). **/
	var BITMAP = 2;

	/** A TextField: its text from RRText. **/
	var TEXT = 3;

	/** Anything else (a Video, ...): not drawn. **/
	var OTHER = 4;

	/** A Tilemap: its tiles from RRTiles. **/
	var TILEMAP = 5;
}

/**
	A Graphics as the bridge takes it (rust/docs/bridge.md, "A shape"): fills and strokes in the
	order they are drawn, each with a paint and a path. Enumerated values are the Int values of
	OpenFL's own enum abstracts.
**/
class RRShape
{
	public var items:Array<RRItem> = [];

	/** Commands the trial leaves out (bitmap fills, shader fills, triangles, quads, tiles), by name. **/
	public var skipped:Array<String> = [];

	#if !flash
	/** The BitmapData objects its bitmap fills name (RRSync keeps them alive while the shape is kept). **/
	public var bitmaps:Array<openfl.display.BitmapData> = [];
	#end

	public function new() {}
}

class RRItem
{
	/** True for a stroke, false for a fill. **/
	public var stroke:Bool;

	/** Fill: GraphicsPathWinding (0 even-odd, 1 non-zero). **/
	public var winding:Int = 0;

	/** Stroke: width (0 a hairline), LineScaleMode, CapsStyle, JointStyle, miter limit, pixel hinting. **/
	public var width:Float = 0;

	public var scaleMode:Int = 2;
	public var caps:Int = 1;
	public var joints:Int = 2;
	public var miterLimit:Float = 3;
	public var pixelHinting:Bool = false;

	public var paint:RRPaint;

	public var path:RRPath;

	public function new(stroke:Bool, paint:RRPaint, path:RRPath)
	{
		this.stroke = stroke;
		this.paint = paint;
		this.path = path;
	}
}

class RRPaint
{
	/** 0 solid, 1 linear gradient, 2 radial gradient, 3 bitmap. **/
	public var kind:Int;

	/** Bitmap fills: the id RRBitmaps gave the BitmapData, repeat and smooth (the matrix is `matrix`). **/
	public var bitmap:Int = -1;

	public var repeat:Bool = true;
	public var smooth:Bool = false;

	/** Solid: 0xAARRGGBB, straight. **/
	public var color:Int = 0;

	/** Gradients and bitmap fills: the paint's matrix (a, b, c, d, tx, ty); gradients: SpreadMethod, InterpolationMethod, focal ratio. **/
	public var matrix:Array<Float>;

	public var spread:Int = 0;
	public var interpolation:Int = 1;
	public var focal:Float = 0;

	/** Gradients: ratio (0-255) and 0xAARRGGBB per stop. **/
	public var ratios:Array<Int>;

	public var colors:Array<Int>;

	public function new(kind:Int)
	{
		this.kind = kind;
	}

	public static function solid(rgb:Int, alpha:Float):RRPaint
	{
		var p = new RRPaint(0);
		p.color = argb(rgb, alpha);
		return p;
	}

	public static inline function argb(rgb:Int, alpha:Float):Int
	{
		var a = Math.round((alpha < 0 ? 0 : alpha > 1 ? 1 : alpha) * 255);
		return (a << 24) | (rgb & 0xFFFFFF);
	}
}

/** A path: verbs (RRVerb) and their points, in the units of the node. **/
class RRPath
{
	public var verbs:Array<Int> = [];

	public var points:Array<Float> = [];

	public function new() {}

	public inline function isEmpty():Bool
	{
		return verbs.length == 0;
	}

	public function add(verb:RRVerb, ?p:Array<Float>):Void
	{
		verbs.push(verb);
		if (p != null) for (v in p)
			points.push(v);
	}
}

#if (haxe_ver >= 4.0) enum #else @:enum #end abstract RRVerb(Int) to Int
{
	var MOVE = 0;
	var LINE = 1;
	var CURVE = 2;
	var CUBIC = 3;
	var CLOSE = 4;
}
#end
