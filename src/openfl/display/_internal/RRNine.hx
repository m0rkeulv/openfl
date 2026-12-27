package openfl.display._internal;

#if (openfl_rr && (hl || cpp))
import openfl.display.Bitmap;
import openfl.display.DisplayObject;
import openfl.display.Shape;
import openfl.geom.Matrix;
import openfl.geom.Rectangle;
import openfl.display._internal.RRScene;

/**
	9-slice scaling (`scale9Grid`) as the player draws it, for the Rust renderer: the shapes of an
	object with a grid are placed by the grid before they are sent (RRSync), so that the tree
	draws them as any shape.

	The rule, from the player's pictures of the render suite's `scale9` and `scale9more` scenes
	(built for the flash target) and Mina's `nine_slice.rs`, which was measured the same way:

	- What is cut: the object's own graphics and the graphics of its child Shapes; a child of
	  another kind (a Sprite, a Bitmap, a text) is scaled plainly.
	- The box that is cut is the box of those shapes' points (ends and control points, the width
	  of lines left out) and of the other children's bounds, in the object's coordinates. Its
	  sides are where plain scaling puts them; the parts between a side and a guide keep their
	  size on the stage, the middle takes the rest; where the box is smaller than its two fixed
	  parts, they shrink by one factor.
	- Every point, an end or a control point, is placed by the scale of the cell it lies in (a
	  curve across a guide stays one curve between its placed points), then divided by the
	  object's scale, which the object's matrix puts back.
	- Lines keep their own width: their width divided by what the object's scale makes of it
	  for their scale mode. A gradient or bitmap fill is placed as the box of what it covers
	  is placed: a fill across the whole object is scaled plainly, one inside a cell (a picture
	  inside the object) takes that cell's scale; a line's gradient or bitmap is scaled plainly.
	- The scale is the object's own matrix's: an object with a grid inside a scaled parent is
	  cut by its own scale, and the parent scales the result plainly.
	- Not cut (scaled plainly): an object turned (0.02 degrees or more, as OpenFL has it),
	  skewed or mirrored; a mask and an object inside one; a Bitmap (the player ignores its
	  grid); and an object whose grid does not lie inside its box (the player refuses such a
	  grid, ArgumentError #2004).
**/
@:access(openfl.display.DisplayObject)
@:access(openfl.display.Graphics)
class RRNine
{
	static inline var TINY = 1e-9;

	var x:Axis;
	var y:Axis;
	var scaleX:Float;
	var scaleY:Float;

	/** What the cut depends on besides the shapes themselves (scale, grid, box), to compare between walks. **/
	public var key(default, null):Array<Float>;

	function new(x:Axis, y:Axis, scaleX:Float, scaleY:Float, key:Array<Float>)
	{
		this.x = x;
		this.y = y;
		this.scaleX = scaleX;
		this.scaleY = scaleY;
		this.key = key;
	}

	/**
		The cut of an object, null when it is scaled plainly. `plain` gives the shape of an
		object's graphics as RRWalk makes it (unplaced), for the box.
	**/
	public static function of(object:DisplayObject, plain:DisplayObject->RRShape):RRNine
	{
		var grid = object.__scale9Grid;
		if (grid == null || object.__isMask || #if (haxe_ver >= 4.2) Std.isOfType #else Std.is #end (object, Bitmap)) return null;
		var m = object.__transform;
		var turned = Math.abs(m.b) > TINY || Math.abs(m.c) > TINY || Math.abs(object.__rotation) >= 0.02;
		if (turned || m.a <= 0 || m.d <= 0) return null;
		// (nor inside a mask: the player scales an object with a grid in a mask plainly)
		var up = object.parent;
		while (up != null)
		{
			if (up.__isMask) return null;
			up = up.parent;
		}
		var box:Array<Float> = null;
		var reach = 0.0;
		if (object.__graphics != null)
		{
			var shape = plain(object);
			box = around(box, shape, null);
			reach = Math.max(reach, widest(shape));
		}
		if (object.__children != null) for (child in object.__children)
		{
			if (#if (haxe_ver >= 4.2) Std.isOfType #else Std.is #end (child, Shape))
			{
				if (child.__graphics == null) continue;
				var shape = plain(child);
				box = around(box, shape, child.__transform);
				reach = Math.max(reach, widest(shape));
			}
			else
			{
				var r:Rectangle = child.getBounds(object);
				if (r.width > 0 || r.height > 0) box = union(box, [r.x, r.y, r.x + r.width, r.y + r.height]);
			}
		}
		if (box == null) return null;
		// (the player refuses a grid that does not lie inside the object's bounds)
		var half = reach / 2;
		if (grid.x < box[0] - half - TINY || grid.y < box[1] - half - TINY || grid.right > box[2] + half + TINY || grid.bottom > box[3]
			+ half
			+ TINY) return null;
		var key = [
			m.a,
			m.d,
			grid.x,
			grid.y,
			grid.width,
			grid.height,
			box[0],
			box[1],
			box[2],
			box[3]
		];
		return new RRNine(new Axis(box[0], box[2], grid.x, grid.right, m.a), new Axis(box[1], box[3], grid.y, grid.bottom, m.d), m.a, m.d, key);
	}

	/**
		A shape placed by the cut: its points (after `inner`, the matrix of a child Shape into the
		object, when given) placed by their cells and divided by the object's scale, its lines'
		widths divided by what the scale makes of them, its gradients and bitmaps moved by `inner`.
	**/
	public function place(shape:RRShape, inner:Matrix):RRShape
	{
		var placed = new RRShape();
		placed.skipped = shape.skipped;
		placed.bitmaps = shape.bitmaps;
		for (item in shape.items)
		{
			var placedPaint = item.stroke ? paint(item.paint, inner) : byBox(paint(item.paint, inner), item.path, inner);
			var copy = new RRItem(item.stroke, placedPaint, path(item.path, inner));
			copy.winding = item.winding;
			copy.width = item.stroke ? item.width / factor(item.scaleMode) : item.width;
			copy.scaleMode = item.scaleMode;
			copy.caps = item.caps;
			copy.joints = item.joints;
			copy.miterLimit = item.miterLimit;
			copy.pixelHinting = item.pixelHinting;
			placed.items.push(copy);
		}
		return placed;
	}

	/** What the object's scale makes of a line's width, by LineScaleMode (0 horizontal, 1 none, 2 normal, 3 vertical). **/
	function factor(scaleMode:Int):Float
	{
		return switch (scaleMode)
		{
			case 0: scaleX;
			case 1: 1;
			case 3: scaleY;
			default: Math.sqrt(scaleX * scaleX + scaleY * scaleY) / Math.sqrt(2);
		}
	}

	function path(p:RRPath, inner:Matrix):RRPath
	{
		var out = new RRPath();
		out.verbs = p.verbs;
		var points = p.points;
		var i = 0;
		while (i + 1 < points.length)
		{
			var px = points[i], py = points[i + 1];
			if (inner != null)
			{
				var tx = inner.a * px + inner.c * py + inner.tx;
				py = inner.b * px + inner.d * py + inner.ty;
				px = tx;
			}
			out.points.push(x.map(px) / scaleX);
			out.points.push(y.map(py) / scaleY);
			i += 2;
		}
		return out;
	}

	/**
		A fill's gradient or bitmap placed as the box of what it covers (`path`, after `inner`)
		is placed: that box taken to where the cells put its sides, divided by the object's
		scale. Unchanged where that is plain scaling, which the object's matrix does already.
	**/
	function byBox(p:RRPaint, path:RRPath, inner:Matrix):RRPaint
	{
		if (p == null || p.matrix == null) return p;
		var covered = around(null, single(path), inner);
		if (covered == null || covered[2] - covered[0] < TINY || covered[3] - covered[1] < TINY) return p;
		var left = x.map(covered[0]) / scaleX,
			right = x.map(covered[2]) / scaleX;
		var top = y.map(covered[1]) / scaleY,
			bottom = y.map(covered[3]) / scaleY;
		var sx = (right - left) / (covered[2] - covered[0]),
			sy = (bottom - top) / (covered[3] - covered[1]);
		var tx = left - covered[0] * sx, ty = top - covered[1] * sy;
		if (Math.abs(sx - 1) < TINY && Math.abs(sy - 1) < TINY && Math.abs(tx) < TINY && Math.abs(ty) < TINY) return p;
		var g = new Matrix(p.matrix[0], p.matrix[1], p.matrix[2], p.matrix[3], p.matrix[4], p.matrix[5]);
		g.concat(new Matrix(sx, 0, 0, sy, tx, ty));
		var copy = copied(p);
		copy.matrix = [g.a, g.b, g.c, g.d, g.tx, g.ty];
		return copy;
	}

	/** A shape of one item that is this path, for `around`. **/
	static function single(path:RRPath):RRShape
	{
		var shape = new RRShape();
		shape.items.push(new RRItem(false, null, path));
		return shape;
	}

	/** A copy of a paint, its matrix shared until it is set. **/
	static function copied(p:RRPaint):RRPaint
	{
		var copy = new RRPaint(p.kind);
		copy.bitmap = p.bitmap;
		copy.repeat = p.repeat;
		copy.smooth = p.smooth;
		copy.color = p.color;
		copy.matrix = p.matrix;
		copy.spread = p.spread;
		copy.interpolation = p.interpolation;
		copy.focal = p.focal;
		copy.ratios = p.ratios;
		copy.colors = p.colors;
		return copy;
	}

	static function paint(p:RRPaint, inner:Matrix):RRPaint
	{
		if (inner == null || p == null || p.matrix == null) return p;
		var g = new Matrix(p.matrix[0], p.matrix[1], p.matrix[2], p.matrix[3], p.matrix[4], p.matrix[5]);
		g.concat(inner);
		var copy = copied(p);
		copy.matrix = [g.a, g.b, g.c, g.d, g.tx, g.ty];
		return copy;
	}

	/** The box (left, top, right, bottom) of a shape's points placed by `inner`, joined with `box`. **/
	static function around(box:Array<Float>, shape:RRShape, inner:Matrix):Array<Float>
	{
		for (item in shape.items)
		{
			var points = item.path.points;
			var i = 0;
			while (i + 1 < points.length)
			{
				var px = points[i], py = points[i + 1];
				if (inner != null)
				{
					var tx = inner.a * px + inner.c * py + inner.tx;
					py = inner.b * px + inner.d * py + inner.ty;
					px = tx;
				}
				box = union(box, [px, py, px, py]);
				i += 2;
			}
		}
		return box;
	}

	static function widest(shape:RRShape):Float
	{
		var most = 0.0;
		for (item in shape.items)
			if (item.stroke && item.width > most) most = item.width;
		return most;
	}

	static function union(box:Array<Float>, other:Array<Float>):Array<Float>
	{
		if (box == null) return other;
		return [
			Math.min(box[0], other[0]),
			Math.min(box[1], other[1]),
			Math.max(box[2], other[2]),
			Math.max(box[3], other[3])
		];
	}
}

/** How one axis of the object is placed: in three cells, each a scale and a move. **/
private class Axis
{
	var first:Float;
	var second:Float;
	var cut:Bool;
	var scales:Array<Float>;
	var moves:Array<Float>;

	/** The axis of a box from `low` to `high` with guides at `g0` and `g1`, for an object scaled by `scale` along it. **/
	public function new(low:Float, high:Float, g0:Float, g1:Float, scale:Float)
	{
		first = clamp(Math.min(g0, g1), low, high);
		second = clamp(Math.max(g0, g1), low, high);
		cut = second - first >= 1e-9;
		if (!cut)
		{
			scales = [scale, scale, scale];
			moves = [0, 0, 0];
			return;
		}
		var before = first - low, behind = high - second;
		var room = (high - low) * scale;
		var corners = before + behind;
		var shrink = corners > room ? room / corners : 1;
		var firstTo = low * scale + before * shrink;
		var secondTo = high * scale - behind * shrink;
		var middle = (secondTo - firstTo) / (second - first);
		scales = [shrink, middle, shrink];
		moves = [firstTo - shrink * first, firstTo - middle * first, secondTo - shrink * second];
	}

	public function map(value:Float):Float
	{
		var cell = !cut ? 1 : value < first ? 0 : value > second ? 2 : 1;
		return scales[cell] * value + moves[cell];
	}

	static inline function clamp(v:Float, low:Float, high:Float):Float
	{
		return v < low ? low : v > high ? high : v;
	}
}
#end
