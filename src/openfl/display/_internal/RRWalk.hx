package openfl.display._internal;

#if (openfl_rr && (hl || cpp))
import openfl.display.BitmapData;
import openfl.display.GradientType;
import openfl.display.Graphics;
import openfl.display.InterpolationMethod;
import openfl.display.SpreadMethod;
import openfl.display._internal.DrawCommandReader;
import openfl.geom.Matrix;
import openfl.display._internal.RRScene;

/**
	A Graphics as the bridge's shape (RRShape): solid, gradient and bitmap fills, lines and their
	gradients and bitmaps, paths, rectangles, circles, ellipses, rounded rectangles. Shader fills and
	triangles are recorded as present but not described. The display list itself is walked by
	RRSync, which keeps the tree between frames.

	It reads OpenFL's private fields (`@:access`), as a renderer of OpenFL would.
**/
@:access(openfl.display.DisplayObject)
@:access(openfl.display.Graphics)
@:access(openfl.display.Stage)
@:access(openfl.display._internal.DrawCommandBuffer)
@:access(openfl.display._internal.DrawCommandReader)
@:access(openfl.geom.ColorTransform)
@:access(openfl.geom.Transform)
class RRWalk
{
	static function matrix(m:Matrix):Array<Float>
	{
		return m == null ? [1, 0, 0, 1, 0, 0] : [m.a, m.b, m.c, m.d, m.tx, m.ty];
	}

	/** The commands of a Graphics as the bridge's fills and strokes (see `ShapeBuilder`). **/
	public static function shape(graphics:Graphics):RRShape
	{
		var b = new ShapeBuilder();
		var commands = graphics.__commands;
		var data = new DrawCommandReader(commands);
		for (type in commands.types)
		{
			switch (type)
			{
				case BEGIN_FILL:
					var c = data.readBeginFill();
					b.beginFill(RRPaint.solid(c.color, c.alpha));
				case BEGIN_GRADIENT_FILL:
					var c = data.readBeginGradientFill();
					b.beginFill(gradient(b.shape, c.type, c.colors, c.alphas, c.ratios, c.matrix, c.spreadMethod, c.interpolationMethod, c.focalPointRatio));
				case BEGIN_BITMAP_FILL:
					var c = data.readBeginBitmapFill();
					if (c.bitmap != null) b.shape.bitmaps.push(c.bitmap);
					b.beginFill(bitmapPaint(c.bitmap, c.matrix, c.repeat, c.smooth));
				case BEGIN_SHADER_FILL:
					b.shape.skipped.push(Std.string(type).toLowerCase());
					data.skip(type);
					b.beginFill(null);
				case END_FILL:
					data.readEndFill();
					b.endFill();
				case LINE_STYLE:
					var c = data.readLineStyle();
					if (c.thickness == null || Math.isNaN(c.thickness)) b.lineStyle(null);
					else
					{
						var style = new RRItem(true, RRPaint.solid(c.color, c.alpha), null);
						style.width = c.thickness;
						style.pixelHinting = c.pixelHinting;
						style.scaleMode = c.scaleMode != null ? (cast c.scaleMode : Int) : 2;
						style.caps = c.caps != null ? (cast c.caps : Int) : 1;
						style.joints = c.joints != null ? (cast c.joints : Int) : 2;
						style.miterLimit = c.miterLimit;
						b.lineStyle(style);
					}
				case LINE_GRADIENT_STYLE:
					var c = data.readLineGradientStyle();
					b.linePaint(gradient(b.shape, c.type, c.colors, c.alphas, c.ratios, c.matrix, c.spreadMethod, c.interpolationMethod, c.focalPointRatio));
				case LINE_BITMAP_STYLE:
					var c = data.readLineBitmapStyle();
					if (c.bitmap != null) b.shape.bitmaps.push(c.bitmap);
					b.linePaint(bitmapPaint(c.bitmap, c.matrix, c.repeat, c.smooth));
				case MOVE_TO:
					var c = data.readMoveTo();
					b.moveTo(c.x, c.y);
				case MOVE_TO_INTERNAL:
					var c = data.readMoveToInternal();
					b.moveTo(c.moveX, c.moveY);
				case LINE_TO:
					var c = data.readLineTo();
					b.segment(LINE, [c.x, c.y]);
				case CURVE_TO:
					var c = data.readCurveTo();
					b.segment(CURVE, [c.controlX, c.controlY, c.anchorX, c.anchorY]);
				case CUBIC_CURVE_TO:
					var c = data.readCubicCurveTo();
					b.segment(CUBIC, [c.controlX1, c.controlY1, c.controlX2, c.controlY2, c.anchorX, c.anchorY]);
				case DRAW_RECT:
					var c = data.readDrawRect();
					b.closed(x -> rect(x, c.x, c.y, c.width, c.height), c.x, c.y);
				case DRAW_CIRCLE:
					var c = data.readDrawCircle();
					b.closed(x -> ellipse(x, c.x - c.radius, c.y - c.radius, c.radius * 2, c.radius * 2), c.x + c.radius, c.y);
				case DRAW_ELLIPSE:
					var c = data.readDrawEllipse();
					b.closed(x -> ellipse(x, c.x, c.y, c.width, c.height), c.x + c.width, c.y + c.height / 2);
				case DRAW_ROUND_RECT:
					var c = data.readDrawRoundRect();
					var eh:Float = c.ellipseHeight != null && !Math.isNaN(c.ellipseHeight) ? c.ellipseHeight : c.ellipseWidth;
					b.closed(x -> roundRect(x, c.x, c.y, c.width, c.height, c.ellipseWidth, eh), c.x + c.width, c.y + c.height);
				case WINDING_EVEN_ODD:
					data.readWindingEvenOdd();
					b.winding = 0;
				case WINDING_NON_ZERO:
					data.readWindingNonZero();
					b.winding = 1;
				default:
					// triangles, quads, tiles, overrides
					b.shape.skipped.push(Std.string(type).toLowerCase());
					data.skip(type);
			}
		}
		data.destroy();
		b.finish();
		return b.shape;
	}

	static function gradient(shape:RRShape, type:GradientType, colors:Array<Int>, alphas:Array<Float>, ratios:Array<Int>, m:Matrix, spread:SpreadMethod,
			interpolation:InterpolationMethod, focal:Float):RRPaint
	{
		var p = new RRPaint(type == RADIAL ? 2 : 1);
		p.matrix = matrix(m);
		p.spread = spread != null ? (cast spread : Int) : 0;
		p.interpolation = interpolation != null ? (cast interpolation : Int) : 1;
		p.focal = type == RADIAL && !Math.isNaN(focal) ? focal : 0;
		p.ratios = [];
		p.colors = [];
		var n = colors == null ? 0 : colors.length;
		if (n > 15)
		{
			shape.skipped.push("gradient stops over 15");
			n = 15;
		}
		var last = 0;
		for (i in 0...n)
		{
			var r = ratios != null && i < ratios.length ? ratios[i] : 0;
			r = r < last ? last : r > 255 ? 255 : r;
			last = r;
			p.ratios.push(r);
			p.colors.push(RRPaint.argb(colors[i], alphas != null && i < alphas.length ? alphas[i] : 1));
		}
		return p;
	}

	static function bitmapPaint(bitmap:BitmapData, m:Matrix, repeat:Bool, smooth:Bool):RRPaint
	{
		var p = new RRPaint(3);
		p.bitmap = RRBitmaps.idOf(bitmap);
		p.matrix = matrix(m);
		p.repeat = repeat;
		p.smooth = smooth;
		return p.bitmap < 0 ? null : p;
	}

	static function rect(p:RRPath, x:Float, y:Float, w:Float, h:Float):Void
	{
		p.add(MOVE, [x, y]);
		p.add(LINE, [x + w, y]);
		p.add(LINE, [x + w, y + h]);
		p.add(LINE, [x, y + h]);
		p.add(CLOSE);
	}

	/** A quarter of an ellipse as a cubic: the control points at this fraction of the radius. **/
	static inline var KAPPA = 0.5522847498307936;

	static function ellipse(p:RRPath, x:Float, y:Float, w:Float, h:Float):Void
	{
		var rx = w / 2, ry = h / 2, cx = x + rx, cy = y + ry;
		var kx = rx * KAPPA, ky = ry * KAPPA;
		p.add(MOVE, [cx + rx, cy]);
		p.add(CUBIC, [cx + rx, cy + ky, cx + kx, cy + ry, cx, cy + ry]);
		p.add(CUBIC, [cx - kx, cy + ry, cx - rx, cy + ky, cx - rx, cy]);
		p.add(CUBIC, [cx - rx, cy - ky, cx - kx, cy - ry, cx, cy - ry]);
		p.add(CUBIC, [cx + kx, cy - ry, cx + rx, cy - ky, cx + rx, cy]);
		p.add(CLOSE);
	}

	/** ellipseWidth and ellipseHeight are the corner ellipse's diameters, as in drawRoundRect. **/
	static function roundRect(p:RRPath, x:Float, y:Float, w:Float, h:Float, ew:Float, eh:Float):Void
	{
		var rx = Math.min(Math.abs(ew) / 2, Math.abs(w) / 2),
			ry = Math.min(Math.abs(eh) / 2, Math.abs(h) / 2);
		if (rx <= 0 || ry <= 0)
		{
			rect(p, x, y, w, h);
			return;
		}
		var kx = rx * KAPPA, ky = ry * KAPPA;
		var r = x + w, b = y + h;
		p.add(MOVE, [r, b - ry]);
		p.add(CUBIC, [r, b - ry + ky, r - rx + kx, b, r - rx, b]);
		p.add(LINE, [x + rx, b]);
		p.add(CUBIC, [x + rx - kx, b, x, b - ry + ky, x, b - ry]);
		p.add(LINE, [x, y + ry]);
		p.add(CUBIC, [x, y + ry - ky, x + rx - kx, y, x + rx, y]);
		p.add(LINE, [r - rx, y]);
		p.add(CUBIC, [r - rx + kx, y, r, y + ry - ky, r, y + ry]);
		p.add(CLOSE);
	}
}

/**
	Turns the drawing commands of a Graphics into fills and strokes in drawing order. A fill
	collects the path drawn while it is current and is laid down when the fill ends (endFill,
	the next begin*Fill, or the end of the commands); the strokes drawn so far are laid down over
	it then, and also when the line style changes. This is the order OpenFL's software renderer
	draws in (fills under the lines drawn with them).
**/
private class ShapeBuilder
{
	public var shape(default, null) = new RRShape();

	/** GraphicsPathWinding of the fills (OpenFL's default: even-odd). **/
	public var winding = 0;

	var fill:RRPaint = null;
	var fillPath = new RRPath();
	var fillOpen = false;

	var line:RRItem = null;
	var strokePath = new RRPath();
	var strokeOpen = false;
	var strokeDrawn = false;

	var penX = 0.0;
	var penY = 0.0;

	public function new() {}

	public function beginFill(paint:RRPaint):Void
	{
		flushFill();
		flushStroke();
		fill = paint;
	}

	public function endFill():Void
	{
		flushFill();
		flushStroke();
		fill = null;
	}

	public function lineStyle(style:RRItem):Void
	{
		flushStroke();
		line = style;
	}

	public function linePaint(paint:RRPaint):Void
	{
		if (line == null) return;
		flushStroke();
		line = copyStyle(line, paint);
	}

	public function moveTo(x:Float, y:Float):Void
	{
		penX = x;
		penY = y;
		fillOpen = false;
		strokeOpen = false;
	}

	/** A segment from the pen; `p` ends with the new pen position. **/
	public function segment(verb:RRVerb, p:Array<Float>):Void
	{
		if (fill != null)
		{
			if (!fillOpen) fillPath.add(MOVE, [penX, penY]);
			fillOpen = true;
			fillPath.add(verb, p);
		}
		if (line != null)
		{
			if (!strokeOpen) strokePath.add(MOVE, [penX, penY]);
			strokeOpen = true;
			strokePath.add(verb, p);
			strokeDrawn = true;
		}
		penX = p[p.length - 2];
		penY = p[p.length - 1];
	}

	/** A closed figure (rectangle, ellipse, ...) added to the fill and the stroke; the pen goes to (x, y). **/
	public function closed(figure:RRPath->Void, x:Float, y:Float):Void
	{
		if (fill != null) figure(fillPath);
		if (line != null)
		{
			figure(strokePath);
			strokeDrawn = true;
		}
		fillOpen = false;
		strokeOpen = false;
		penX = x;
		penY = y;
	}

	public function finish():Void
	{
		flushFill();
		flushStroke();
	}

	function flushFill():Void
	{
		if (fill != null && !fillPath.isEmpty())
		{
			var item = new RRItem(false, fill, fillPath);
			item.winding = winding;
			shape.items.push(item);
		}
		fillPath = new RRPath();
		fillOpen = false;
	}

	function flushStroke():Void
	{
		if (line != null && line.paint != null && strokeDrawn)
		{
			var item = copyStyle(line, line.paint);
			item.path = strokePath;
			shape.items.push(item);
		}
		strokePath = new RRPath();
		strokeOpen = false;
		strokeDrawn = false;
	}

	static function copyStyle(style:RRItem, paint:RRPaint):RRItem
	{
		var item = new RRItem(true, paint, null);
		item.width = style.width;
		item.scaleMode = style.scaleMode;
		item.caps = style.caps;
		item.joints = style.joints;
		item.miterLimit = style.miterLimit;
		item.pixelHinting = style.pixelHinting;
		return item;
	}
}
#end
