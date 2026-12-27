package openfl.display._internal;

#if !flash
import openfl.display._internal.DrawCommandBuffer;
import openfl.display._internal.DrawCommandReader;
import openfl.display.Bitmap;
import openfl.display.DisplayObject;
import openfl.display.GradientType;
import openfl.display.Graphics;
import openfl.display.JointStyle;
import openfl.display.LineScaleMode;
import openfl.display.Shape;
import openfl.geom.Matrix;
import openfl.geom.Rectangle;

/**
	9-slice scaling (`scale9Grid`) as the player draws it, for the software renderers (Cairo,
	which also draws the vectors of the OpenGL renderer, and the canvas).

	While a Graphics is drawn or hit-tested (`enter` ... `leave`), an object it belongs to that
	is cut by a grid gets its commands placed by the grid ("placed commands") and a transform
	without its own scale, and the grids are taken off it, so that the renderers draw the placed
	commands as plain vectors: crisp at every scale, lines as wide as any line, fills as any fill.

	The rule, from the player's pictures of OpenFL's render suite (`scale9`, `scale9more`):

	- What is cut: the object's own graphics and the graphics of its child Shapes; a child of
	  another kind (a Sprite, a Bitmap, a text) is scaled plainly.
	- The box that is cut is the box of those shapes' points (ends and control points, the width
	  of lines left out) and of the other children's bounds, in the object's coordinates. Its
	  sides are where plain scaling puts them; the parts between a side and a guide keep their
	  size, the middle takes the rest; where the box is smaller than its two fixed parts, they
	  shrink by one factor.
	- Every point, an end or a control point, is placed by the scale of the cell it lies in (a
	  curve across a guide stays one curve between its placed points).
	- Lines keep their own width. A gradient or bitmap fill is placed as the box of what it
	  covers is: a fill across the whole object is scaled plainly, a fill inside one cell (a
	  picture inside the object) takes that cell's scale.
	- The scale is the object's own: an object with a grid inside a scaled parent is cut by its
	  own scale, and the parent scales the result plainly.
	- Not cut (scaled plainly): a child Shape that `BitmapData.draw` draws alone; an object turned (0.02 degrees or more), skewed or mirrored; a
	  mask or an object inside one; a Bitmap; an object whose grid does not lie inside its box
	  (the player refuses such a grid, ArgumentError #2004); and here also a Graphics with
	  triangles, quads, tiles, shader fills or overrides.

	The cut is kept between draws: the box of the object (`Measure`) until the commands of its
	graphics or of its child Shapes, its children or their matrices change; the axes until the
	box, the grid or the object's own scale change; the placed commands until those, the
	parents' scale or the matrix of a child Shape change, or the commands are drawn anew.
**/
@:access(openfl.display.DisplayObject)
@:access(openfl.display.Graphics)
@:access(openfl.display._internal.DrawCommandBuffer)
@:access(openfl.display._internal.DrawCommandReader)
@:access(openfl.geom.Matrix)
@SuppressWarnings("checkstyle:FieldDocComment")
class Scale9GridCut
{
	private static inline var TINY = 1e-9;

	/** A quarter of an ellipse as a cubic: the control points at this fraction of the radius. **/
	private static inline var KAPPA = 0.5522847498307936;

	/** The point given to `placedPoint`, in the frame of the placed commands. **/
	public static var placedX:Float = 0;

	public static var placedY:Float = 0;

	/**
		The object a running `BitmapData.draw` draws, null without one: it is drawn in its own
		space, without its parent, so that its parent's grid does not cut it.
	**/
	public static var drawnAlone:DisplayObject = null;

	private var active:Bool;
	private var cut:Bool;
	private var placed:DrawCommandBuffer;
	private var placedBounds:Rectangle;
	private var transform:Matrix;
	private var inner:Matrix;
	private var scaleX:Float;
	private var scaleY:Float;
	private var savedGrid:Rectangle;
	private var savedWorldGrid:Rectangle;
	private var savedCommands:DrawCommandBuffer;
	private var savedBounds:Rectangle;
	private var savedTransform:Matrix;

	/** The box the last axes were made from (see `axesOf`). **/
	private var measure:Measure;

	/** The last axes, and what they were made of besides the box. **/
	private var axes:Axes;

	private var axesGrid:Rectangle;
	private var axesScaleX:Float = 0;
	private var axesScaleY:Float = 0;

	/** What the placed commands were made with besides the commands: the axes, the parents' scale, the inner matrix. **/
	private var placedAxes:Axes;

	private var placedParentX:Float = 0;
	private var placedParentY:Float = 0;
	private var placedInner:Matrix;

	/** Whether the commands (`supportedTypes`, `supportedLength`) can be placed. **/
	private var supportedTypes:Array<DrawCommandType>;

	private var supportedLength:Int = -1;
	private var supportedResult:Bool;

	/** The boxes of the fills of the commands (`fillTypes`, `fillLength`) after `fillInner`. **/
	private var fillTypes:Array<DrawCommandType>;

	private var fillLength:Int = -1;
	private var fillInner:Matrix;
	private var fillBoxesKept:Array<Box>;

	private function new()
	{
		transform = new Matrix();
	}

	/**
		Before `graphics` is drawn or hit-tested: false when no grid concerns it (nothing
		changed). Else the grids are taken off its object, and when the object is cut its
		commands, bounds and render transform are those of the placed commands, until `leave`.
	**/
	public static function enter(graphics:Graphics):Bool
	{
		var owner = graphics.__owner;
		if (owner == null) return false;
		var state = graphics.__scale9Cut;
		if (owner.__scale9Grid == null && owner.__worldScale9Grid == null && state == null) return false;
		if (state == null) state = graphics.__scale9Cut = new Scale9GridCut();
		if (state.active) return false;

		var cutBy:DisplayObject = null;
		var inner:Matrix = null;
		if (owner.__scale9Grid != null)
		{
			cutBy = owner;
		}
		else if (owner != drawnAlone
			&& #if (haxe_ver >= 4.2) Std.isOfType #else Std.is #end (owner, Shape)
			&& owner.parent != null
			&& owner.parent.__scale9Grid != null)
		{
			cutBy = owner.parent;
			inner = owner.__transform;
		}
		var axes = cutBy != null ? state.axesOf(cutBy) : null;
		if (axes != null && state.supported(graphics.__commands))
		{
			// the scale of the parents, when they do not turn the object, is taken into the
			// placed commands too, so that a line is as wide across as along under a parent
			// that scales unevenly, as the player draws it
			var r = cutBy.__renderTransform;
			var parentX = r.a / axes.scaleX, parentY = r.d / axes.scaleY;
			if (Math.abs(r.b) < TINY && Math.abs(r.c) < TINY && Math.abs(parentX) > TINY && Math.abs(parentY) > TINY)
			{
				axes.within(Math.abs(parentX), Math.abs(parentY));
			}
			else
			{
				axes.within(1, 1);
			}
		}
		else
		{
			axes = null;
		}

		var changed = state.placedDiffers(axes, inner);
		if (changed) graphics.__softwareDirty = true;
		if (axes != null && (changed || state.placed == null || graphics.__softwareDirty))
		{
			state.place(graphics.__commands, axes, inner);
		}

		state.savedGrid = owner.__scale9Grid;
		state.savedWorldGrid = owner.__worldScale9Grid;
		owner.__scale9Grid = null;
		owner.__worldScale9Grid = null;
		state.cut = axes != null;
		if (state.cut)
		{
			state.inner = inner;
			state.scaleX = axes.frameX();
			state.scaleY = axes.frameY();
			state.transform.setTo(1 / state.scaleX, 0, 0, 1 / state.scaleY, 0, 0);
			state.transform.concat(cutBy.__renderTransform);
			state.savedCommands = graphics.__commands;
			state.savedBounds = graphics.__bounds;
			state.savedTransform = owner.__renderTransform;
			graphics.__commands = state.placed;
			graphics.__bounds = state.placedBounds;
			owner.__renderTransform = state.transform;
		}
		state.active = true;
		return true;
	}

	/** After `enter` gave true: the object as it was. **/
	public static function leave(graphics:Graphics):Void
	{
		var state = graphics.__scale9Cut;
		if (state == null || !state.active) return;
		var owner = graphics.__owner;
		owner.__scale9Grid = state.savedGrid;
		owner.__worldScale9Grid = state.savedWorldGrid;
		if (state.cut)
		{
			graphics.__commands = state.savedCommands;
			graphics.__bounds = state.savedBounds;
			owner.__renderTransform = state.savedTransform;
		}
		state.savedGrid = null;
		state.savedWorldGrid = null;
		state.savedCommands = null;
		state.savedBounds = null;
		state.savedTransform = null;
		state.inner = null;
		state.active = false;
	}

	/**
		Between `enter` and `leave`: a point of the object's coordinates in the frame of the
		commands it is drawn with (`placedX`, `placedY`).
	**/
	public static function placedPoint(graphics:Graphics, x:Float, y:Float):Void
	{
		var state = graphics.__scale9Cut;
		if (state == null || !state.active || !state.cut)
		{
			placedX = x;
			placedY = y;
			return;
		}
		var inner = state.inner;
		if (inner != null)
		{
			var tx = inner.a * x + inner.c * y + inner.tx;
			y = inner.b * x + inner.d * y + inner.ty;
			x = tx;
		}
		placedX = x * state.scaleX;
		placedY = y * state.scaleY;
	}

	/**
		For every fill begun in `commands`, in their order, the box of the points (after `inner`)
		of what is drawn while it is the fill.
	**/
	private static function fillBoxes(commands:DrawCommandBuffer, inner:Matrix):Array<Box>
	{
		var boxes:Array<Box> = [];
		var box:Box = null;
		var data = new DrawCommandReader(commands);
		inline function add(px:Float, py:Float):Void
		{
			if (box != null)
			{
				if (inner != null)
				{
					var tx = inner.a * px + inner.c * py + inner.tx;
					py = inner.b * px + inner.d * py + inner.ty;
					px = tx;
				}
				box.add(px, py);
			}
		}
		for (type in commands.types)
		{
			switch (type)
			{
				case BEGIN_BITMAP_FILL, BEGIN_FILL, BEGIN_GRADIENT_FILL, BEGIN_SHADER_FILL:
					data.skip(type);
					box = new Box();
					boxes.push(box);
				case END_FILL:
					data.skip(type);
					box = null;
				case CUBIC_CURVE_TO:
					var c = data.readCubicCurveTo();
					add(c.controlX1, c.controlY1);
					add(c.controlX2, c.controlY2);
					add(c.anchorX, c.anchorY);
				case CURVE_TO:
					var c = data.readCurveTo();
					add(c.controlX, c.controlY);
					add(c.anchorX, c.anchorY);
				case DRAW_CIRCLE:
					var c = data.readDrawCircle();
					add(c.x - c.radius, c.y - c.radius);
					add(c.x + c.radius, c.y + c.radius);
				case DRAW_ELLIPSE:
					var c = data.readDrawEllipse();
					add(c.x, c.y);
					add(c.x + c.width, c.y + c.height);
				case DRAW_RECT:
					var c = data.readDrawRect();
					add(c.x, c.y);
					add(c.x + c.width, c.y + c.height);
				case DRAW_ROUND_RECT:
					var c = data.readDrawRoundRect();
					add(c.x, c.y);
					add(c.x + c.width, c.y + c.height);
				case LINE_TO:
					var c = data.readLineTo();
					add(c.x, c.y);
				case MOVE_TO:
					var c = data.readMoveTo();
					add(c.x, c.y);
				case MOVE_TO_INTERNAL:
					var c = data.readMoveToInternal();
					add(c.moveX, c.moveY);
				default:
					data.skip(type);
			}
		}
		data.destroy();
		return boxes;
	}

	/** The boxes of `fillBoxes`, kept while the commands and the inner matrix stay the same. **/
	private function keptFillBoxes(commands:DrawCommandBuffer, inner:Matrix):Array<Box>
	{
		if (fillBoxesKept == null
			|| commands.types != fillTypes
			|| commands.types.length != fillLength
			|| !sameMatrix(inner, fillInner))
		{
			fillBoxesKept = fillBoxes(commands, inner);
			fillTypes = commands.types;
			fillLength = commands.types.length;
			fillInner = inner == null ? null : inner.clone();
		}
		return fillBoxesKept;
	}

	/**
		False for commands this cut does not place (triangles, quads, tiles, shader fills,
		overrides); the answer is kept while the commands stay the same (a buffer's list of
		types only grows, and is another list after `clear`).
	**/
	private function supported(commands:DrawCommandBuffer):Bool
	{
		if (commands.types == supportedTypes && commands.types.length == supportedLength) return supportedResult;
		supportedTypes = commands.types;
		supportedLength = commands.types.length;
		supportedResult = true;
		for (type in commands.types)
		{
			switch (type)
			{
				case DRAW_QUADS, DRAW_TILES, DRAW_TRIANGLES, BEGIN_SHADER_FILL, OVERRIDE_BLEND_MODE, OVERRIDE_MATRIX, UNKNOWN:
					supportedResult = false;
					break;
				default:
			}
		}
		return supportedResult;
	}

	/**
		The cut of an object with a grid, null when the player scales it plainly; the axes of the
		last call when the box, the grid and the object's scale are the same.
	**/
	private function axesOf(object:DisplayObject):Axes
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
		if (measure == null || !measure.holds(object))
		{
			measure = Measure.of(object);
		}
		var box = measure.box;
		if (box.empty) return null;
		// the player refuses a grid that does not lie inside the object's bounds
		var half = measure.reach / 2;
		if (grid.x < box.left - half - TINY
			|| grid.y < box.top - half - TINY
			|| grid.right > box.right + half + TINY
			|| grid.bottom > box.bottom + half + TINY) return null;
		if (axes != null && axes.measure == measure && axesScaleX == m.a && axesScaleY == m.d && axesGrid.equals(grid))
		{
			return axes;
		}
		axes = new Axes(new Axis(box.left, box.right, grid.x, grid.right, m.a), new Axis(box.top, box.bottom, grid.y, grid.bottom, m.d), m.a, m.d, measure);
		axesGrid = grid.clone();
		axesScaleX = m.a;
		axesScaleY = m.d;
		return axes;
	}

	/**
		True when the placed commands are to be made anew for these axes (null for no cut) and this
		inner matrix: other axes, another scale of the parents, another inner matrix. Notes them.
	**/
	private function placedDiffers(axes:Axes, inner:Matrix):Bool
	{
		var same = axes == placedAxes
			&& (axes == null || (axes.parentX == placedParentX && axes.parentY == placedParentY && sameMatrix(inner, placedInner)));
		if (same) return false;
		placedAxes = axes;
		if (axes != null)
		{
			placedParentX = axes.parentX;
			placedParentY = axes.parentY;
			placedInner = inner == null ? null : inner.clone();
		}
		return true;
	}

	private static function sameMatrix(a:Matrix, b:Matrix):Bool
	{
		if (a == null || b == null) return a == b;
		return a.a == b.a && a.b == b.b && a.c == b.c && a.d == b.d && a.tx == b.tx && a.ty == b.ty;
	}

	/**
		The placed commands of `commands` (after `inner`, the matrix of a child Shape into the
		object, when given), in the object's coordinates times its scale: the frame its render
		transform without its own scale takes to the stage.
	**/
	private function place(commands:DrawCommandBuffer, axes:Axes, inner:Matrix):Void
	{
		var out = placed != null ? placed : new DrawCommandBuffer();
		out.clear();
		var box = new Box();
		var pad = 0.0;
		var penX = 0.0, penY = 0.0;
		var data = new DrawCommandReader(commands);

		inline function mx(x:Float, y:Float):Float
		{
			return axes.parentX * axes.x.map(inner == null ? x : inner.a * x + inner.c * y + inner.tx);
		}
		inline function my(x:Float, y:Float):Float
		{
			return axes.parentY * axes.y.map(inner == null ? y : inner.b * x + inner.d * y + inner.ty);
		}
		function moveTo(x:Float, y:Float):Void
		{
			var px = mx(x, y), py = my(x, y);
			box.add(px, py);
			out.moveTo(px, py);
		}
		function lineTo(x:Float, y:Float):Void
		{
			var px = mx(x, y), py = my(x, y);
			box.add(px, py);
			out.lineTo(px, py);
		}
		function cubicTo(x1:Float, y1:Float, x2:Float, y2:Float, x:Float, y:Float):Void
		{
			var px1 = mx(x1, y1), py1 = my(x1, y1), px2 = mx(x2, y2), py2 = my(x2, y2), px = mx(x, y), py = my(x, y);
			box.add(px1, py1);
			box.add(px2, py2);
			box.add(px, py);
			out.cubicCurveTo(px1, py1, px2, py2, px, py);
		}
		function ellipse(x:Float, y:Float, w:Float, h:Float):Void
		{
			var rx = w / 2, ry = h / 2, cx = x + rx, cy = y + ry;
			var kx = rx * KAPPA, ky = ry * KAPPA;
			moveTo(cx + rx, cy);
			cubicTo(cx + rx, cy + ky, cx + kx, cy + ry, cx, cy + ry);
			cubicTo(cx - kx, cy + ry, cx - rx, cy + ky, cx - rx, cy);
			cubicTo(cx - rx, cy - ky, cx - kx, cy - ry, cx, cy - ry);
			cubicTo(cx + kx, cy - ry, cx + rx, cy - ky, cx + rx, cy);
			lineTo(cx + rx, cy);
		}
		function rect(x:Float, y:Float, w:Float, h:Float):Void
		{
			moveTo(x, y);
			lineTo(x + w, y);
			lineTo(x + w, y + h);
			lineTo(x, y + h);
			lineTo(x, y);
		}
		function roundRect(x:Float, y:Float, w:Float, h:Float, ew:Float, eh:Float):Void
		{
			var rx = Math.min(Math.abs(ew) / 2, Math.abs(w) / 2),
				ry = Math.min(Math.abs(eh) / 2, Math.abs(h) / 2);
			if (rx <= 0 || ry <= 0)
			{
				rect(x, y, w, h);
				return;
			}
			var kx = rx * KAPPA, ky = ry * KAPPA;
			var r = x + w, b = y + h;
			moveTo(r, b - ry);
			cubicTo(r, b - ry + ky, r - rx + kx, b, r - rx, b);
			lineTo(x + rx, b);
			cubicTo(x + rx - kx, b, x, b - ry + ky, x, b - ry);
			lineTo(x, y + ry);
			cubicTo(x, y + ry - ky, x + rx - kx, y, x + rx, y);
			lineTo(r - rx, y);
			cubicTo(r - rx + kx, y, r, y + ry - ky, r, y + ry);
			lineTo(r, b - ry);
		}
		// a fill's matrix into the object (inner), then as the box of what the fill covers is
		// placed: a fill across the whole object is scaled plainly, a fill inside one cell takes
		// that cell's scale (the player's pictures show both); a line's scaled plainly
		var fills = keptFillBoxes(commands, inner);
		var fillIndex = 0;
		var covered:Box = null;
		function paint(m:Matrix):Matrix
		{
			var placedMatrix = m != null ? m.clone() : new Matrix();
			if (inner != null) placedMatrix.concat(inner);
			if (covered != null && covered.right - covered.left > TINY && covered.bottom - covered.top > TINY)
			{
				var left = axes.parentX * axes.x.map(covered.left),
					right = axes.parentX * axes.x.map(covered.right);
				var top = axes.parentY * axes.y.map(covered.top),
					bottom = axes.parentY * axes.y.map(covered.bottom);
				var scaleX = (right - left) / (covered.right - covered.left),
					scaleY = (bottom - top) / (covered.bottom - covered.top);
				placedMatrix.concat(new Matrix(scaleX, 0, 0, scaleY, left - covered.left * scaleX, top - covered.top * scaleY));
			}
			else
			{
				placedMatrix.scale(axes.frameX(), axes.frameY());
			}
			return placedMatrix;
		}

		// a linear gradient's matrix scaled plainly, as one that Cairo and the canvas place right:
		// they place a linear gradient by the ends of its axis and draw it upright to that axis,
		// which a matrix that scales unevenly turns away from; the gradient with the same colour
		// at every point has an axis upright to its lines of one colour
		function gradient(type:GradientType, m:Matrix):Matrix
		{
			var placedMatrix = paint(m);
			if (type == GradientType.RADIAL) return placedMatrix;
			var det = placedMatrix.a * placedMatrix.d - placedMatrix.b * placedMatrix.c;
			if (Math.abs(det) < TINY) return placedMatrix;
			var gx = placedMatrix.d / det, gy = -placedMatrix.c / det;
			var length = gx * gx + gy * gy;
			placedMatrix.setTo(gx / length, gy / length, -gy / length, gx / length, placedMatrix.tx, placedMatrix.ty);
			return placedMatrix;
		}

		for (type in commands.types)
		{
			switch (type)
			{
				case BEGIN_BITMAP_FILL:
					covered = fillIndex < fills.length ? fills[fillIndex++] : null;
					var c = data.readBeginBitmapFill();
					out.beginBitmapFill(c.bitmap, paint(c.matrix), c.repeat, c.smooth);
				case BEGIN_FILL:
					fillIndex++;
					var c = data.readBeginFill();
					out.beginFill(c.color, c.alpha);
				case BEGIN_GRADIENT_FILL:
					covered = fillIndex < fills.length ? fills[fillIndex++] : null;
					var c = data.readBeginGradientFill();
					out.beginGradientFill(c.type, c.colors, c.alphas, c.ratios, gradient(c.type, c.matrix), c.spreadMethod, c.interpolationMethod,
						c.focalPointRatio);
				case CUBIC_CURVE_TO:
					var c = data.readCubicCurveTo();
					cubicTo(c.controlX1, c.controlY1, c.controlX2, c.controlY2, c.anchorX, c.anchorY);
					penX = c.anchorX;
					penY = c.anchorY;
				case CURVE_TO:
					var c = data.readCurveTo();
					var px1 = mx(c.controlX, c.controlY),
						py1 = my(c.controlX, c.controlY);
					var px = mx(c.anchorX, c.anchorY),
						py = my(c.anchorX, c.anchorY);
					box.add(px1, py1);
					box.add(px, py);
					out.curveTo(px1, py1, px, py);
					penX = c.anchorX;
					penY = c.anchorY;
				case DRAW_CIRCLE:
					var c = data.readDrawCircle();
					ellipse(c.x - c.radius, c.y - c.radius, c.radius * 2, c.radius * 2);
					penX = c.x + c.radius;
					penY = c.y;
				case DRAW_ELLIPSE:
					var c = data.readDrawEllipse();
					ellipse(c.x, c.y, c.width, c.height);
					penX = c.x + c.width;
					penY = c.y + c.height / 2;
				case DRAW_RECT:
					var c = data.readDrawRect();
					rect(c.x, c.y, c.width, c.height);
					penX = c.x;
					penY = c.y;
				case DRAW_ROUND_RECT:
					var c = data.readDrawRoundRect();
					var eh:Float = c.ellipseHeight != null && !Math.isNaN(c.ellipseHeight) ? c.ellipseHeight : c.ellipseWidth;
					roundRect(c.x, c.y, c.width, c.height, c.ellipseWidth, eh);
					penX = c.x + c.width;
					penY = c.y + c.height;
				case END_FILL:
					data.readEndFill();
					out.endFill();
				case LINE_BITMAP_STYLE:
					covered = null;
					var c = data.readLineBitmapStyle();
					out.lineBitmapStyle(c.bitmap, paint(c.matrix), c.repeat, c.smooth);
				case LINE_GRADIENT_STYLE:
					covered = null;
					var c = data.readLineGradientStyle();
					out.lineGradientStyle(c.type, c.colors, c.alphas, c.ratios, gradient(c.type, c.matrix), c.spreadMethod, c.interpolationMethod,
						c.focalPointRatio);
				case LINE_STYLE:
					var c = data.readLineStyle();
					// lines keep their own width against the object's scale; the parents' scale widens them
					var thickness:Null<Float> = c.thickness;
					if (thickness != null && !Math.isNaN(thickness)) thickness *= axes.lineFactor(c.scaleMode);
					out.lineStyle(thickness, c.color, c.alpha, c.pixelHinting, c.scaleMode, c.caps, c.joints, c.miterLimit);
					if (thickness != null && !Math.isNaN(thickness))
					{
						var half = Math.max(thickness, 1) / 2;
						if (c.joints == JointStyle.MITER) half *= Math.max(1, c.miterLimit);
						if (half > pad) pad = half;
					}
				case LINE_TO:
					var c = data.readLineTo();
					lineTo(c.x, c.y);
					penX = c.x;
					penY = c.y;
				case MOVE_TO:
					var c = data.readMoveTo();
					moveTo(c.x, c.y);
					penX = c.x;
					penY = c.y;
				case MOVE_TO_INTERNAL:
					var c = data.readMoveToInternal();
					var px = mx(c.moveX, c.moveY), py = my(c.moveX, c.moveY);
					box.add(px, py);
					out.moveToInternal(px, py, mx(c.fillX, c.fillY), my(c.fillX, c.fillY));
					penX = c.moveX;
					penY = c.moveY;
				case WINDING_EVEN_ODD:
					data.readWindingEvenOdd();
					out.windingEvenOdd();
				case WINDING_NON_ZERO:
					data.readWindingNonZero();
					out.windingNonZero();
				default:
					data.skip(type);
			}
			switch (type)
			{
				case DRAW_CIRCLE, DRAW_ELLIPSE, DRAW_RECT, DRAW_ROUND_RECT:
					// the pen where the figure leaves it, as a new start
					var px = mx(penX, penY), py = my(penX, penY);
					out.moveTo(px, py);
				default:
			}
		}
		data.destroy();
		placed = out;
		placedBounds = box.empty ? new Rectangle() : new Rectangle(box.left - pad, box.top - pad, box.right - box.left + 2 * pad,
			box.bottom - box.top + 2 * pad);
	}
}

/** A box of points, growing. **/
private class Box
{
	public var empty = true;
	public var left = 0.0;
	public var top = 0.0;
	public var right = 0.0;
	public var bottom = 0.0;

	public function new() {}

	public function add(x:Float, y:Float):Void
	{
		if (empty)
		{
			left = right = x;
			top = bottom = y;
			empty = false;
			return;
		}
		if (x < left) left = x;
		if (x > right) right = x;
		if (y < top) top = y;
		if (y > bottom) bottom = y;
	}
}

/** The cut of an object: how each axis is placed, by the object's own scale. **/
@:access(openfl.display.DisplayObject)
@:access(openfl.display.Graphics)
@:access(openfl.display._internal.DrawCommandBuffer)
@:access(openfl.display._internal.DrawCommandReader)
private class Axes
{
	private static inline var TINY = 1e-9;

	public var x:Axis;
	public var y:Axis;
	public var scaleX:Float;
	public var scaleY:Float;

	/** The scale of the object's parents along each axis, taken into the placed commands (1 when they turn it). **/
	public var parentX:Float = 1;

	public var parentY:Float = 1;

	/** The box the axes were made from. **/
	public var measure:Measure;

	public function new(x:Axis, y:Axis, scaleX:Float, scaleY:Float, measure:Measure)
	{
		this.x = x;
		this.y = y;
		this.scaleX = scaleX;
		this.scaleY = scaleY;
		this.measure = measure;
	}

	/** Takes the scale of the parents into the placed commands. **/
	public function within(parentX:Float, parentY:Float):Void
	{
		this.parentX = parentX;
		this.parentY = parentY;
	}

	/** The scale from the object's coordinates to the frame of the placed commands, along x. **/
	public function frameX():Float
	{
		return scaleX * parentX;
	}

	/** The scale from the object's coordinates to the frame of the placed commands, along y. **/
	public function frameY():Float
	{
		return scaleY * parentY;
	}

	/**
		What the parents' scale makes of a line's width in the frame of the placed commands, by
		its scale mode: the width a line of the object would have under the object's and the
		parents' scale together, over the width it has under the object's own.
	**/
	public function lineFactor(scaleMode:LineScaleMode):Float
	{
		return switch (scaleMode)
		{
			case LineScaleMode.NONE: 1;
			case LineScaleMode.HORIZONTAL: parentX;
			case LineScaleMode.VERTICAL: parentY;
			default:
				var x = frameX(), y = frameY();
				Math.sqrt((x * x + y * y) / (scaleX * scaleX + scaleY * scaleY));
		}
	}
}

/**
	The box of an object for its cut: the points of its graphics and its child Shapes (their
	matrices applied) and the bounds of its other children, and the widest line among the
	shapes; with what it was measured from, to tell whether it still holds.
**/
@:access(openfl.display.DisplayObject)
@:access(openfl.display.Graphics)
@:access(openfl.display._internal.DrawCommandBuffer)
@:access(openfl.display._internal.DrawCommandReader)
private class Measure
{
	public var box:Box;
	public var reach:Float;

	private var object:DisplayObject;
	private var graphics:Graphics;
	private var types:Array<DrawCommandType>;
	private var length:Int;

	/** False when a child other than a Shape went into the box: its bounds may change unseen. **/
	private var keepable:Bool;

	private var children:Array<DisplayObject>;
	private var childGraphics:Array<Graphics>;
	private var childTypes:Array<Array<DrawCommandType>>;
	private var childLengths:Array<Int>;
	private var childMatrices:Array<Float>;

	private function new(object:DisplayObject)
	{
		this.object = object;
		box = new Box();
		reach = 0;
		keepable = true;
		children = [];
		childGraphics = [];
		childTypes = [];
		childLengths = [];
		childMatrices = [];
	}

	/** The box of an object as it is now. **/
	public static function of(object:DisplayObject):Measure
	{
		var measure = new Measure(object);
		var box = measure.box;
		var g = object.__graphics;
		measure.graphics = g;
		if (g != null)
		{
			measure.types = g.__commands.types;
			measure.length = g.__commands.types.length;
			measure.reach = Math.max(measure.reach, around(box, g.__commands, null));
		}
		if (object.__children != null)
		{
			for (child in object.__children)
			{
				measure.children.push(child);
				if (#if (haxe_ver >= 4.2) Std.isOfType #else Std.is #end (child, Shape))
				{
					var cg = child.__graphics;
					var t = child.__transform;
					measure.childGraphics.push(cg);
					measure.childTypes.push(cg != null ? cg.__commands.types : null);
					measure.childLengths.push(cg != null ? cg.__commands.types.length : -1);
					for (v in [t.a, t.b, t.c, t.d, t.tx, t.ty])
						measure.childMatrices.push(v);
					if (cg != null) measure.reach = Math.max(measure.reach, around(box, cg.__commands, t));
				}
				else
				{
					measure.keepable = false;
					var r = child.getBounds(object);
					if (r.width > 0 || r.height > 0)
					{
						box.add(r.x, r.y);
						box.add(r.x + r.width, r.y + r.height);
					}
				}
			}
		}
		return measure;
	}

	/**
		True while the box holds for `object`: the same object, the same commands of its graphics
		and of its child Shapes (a buffer's list of types only grows, and is another list after
		`clear`), the same children and the same matrices of the child Shapes.
	**/
	public function holds(object:DisplayObject):Bool
	{
		if (!keepable || object != this.object) return false;
		var g = object.__graphics;
		if (g != graphics) return false;
		if (g != null && (g.__commands.types != types || g.__commands.types.length != length)) return false;
		var count = object.__children == null ? 0 : object.__children.length;
		if (count != children.length) return false;
		for (i in 0...count)
		{
			var child = object.__children[i];
			if (child != children[i]) return false;
			var cg = child.__graphics;
			if (cg != childGraphics[i]) return false;
			if (cg != null && (cg.__commands.types != childTypes[i] || cg.__commands.types.length != childLengths[i])) return false;
			var t = child.__transform, k = i * 6;
			if (t.a != childMatrices[k] || t.b != childMatrices[k + 1] || t.c != childMatrices[k + 2] || t.d != childMatrices[k + 3]
				|| t.tx != childMatrices[k + 4] || t.ty != childMatrices[k + 5]) return false;
		}
		return true;
	}

	/** Adds the points of `commands` (after `inner`) to `box`; gives the widest line's width. **/
	private static function around(box:Box, commands:DrawCommandBuffer, inner:Matrix):Float
	{
		var widest = 0.0;
		var data = new DrawCommandReader(commands);
		inline function add(px:Float, py:Float):Void
		{
			if (inner != null)
			{
				var tx = inner.a * px + inner.c * py + inner.tx;
				py = inner.b * px + inner.d * py + inner.ty;
				px = tx;
			}
			box.add(px, py);
		}
		for (type in commands.types)
		{
			switch (type)
			{
				case CUBIC_CURVE_TO:
					var c = data.readCubicCurveTo();
					add(c.controlX1, c.controlY1);
					add(c.controlX2, c.controlY2);
					add(c.anchorX, c.anchorY);
				case CURVE_TO:
					var c = data.readCurveTo();
					add(c.controlX, c.controlY);
					add(c.anchorX, c.anchorY);
				case DRAW_CIRCLE:
					var c = data.readDrawCircle();
					add(c.x - c.radius, c.y - c.radius);
					add(c.x + c.radius, c.y + c.radius);
				case DRAW_ELLIPSE:
					var c = data.readDrawEllipse();
					add(c.x, c.y);
					add(c.x + c.width, c.y + c.height);
				case DRAW_RECT:
					var c = data.readDrawRect();
					add(c.x, c.y);
					add(c.x + c.width, c.y + c.height);
				case DRAW_ROUND_RECT:
					var c = data.readDrawRoundRect();
					add(c.x, c.y);
					add(c.x + c.width, c.y + c.height);
				case LINE_STYLE:
					var c = data.readLineStyle();
					if (c.thickness != null && !Math.isNaN(c.thickness) && c.thickness > widest) widest = c.thickness;
				case LINE_TO:
					var c = data.readLineTo();
					add(c.x, c.y);
				case MOVE_TO:
					var c = data.readMoveTo();
					add(c.x, c.y);
				case MOVE_TO_INTERNAL:
					var c = data.readMoveToInternal();
					add(c.moveX, c.moveY);
				default:
					data.skip(type);
			}
		}
		data.destroy();
		return widest;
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

	/** A coordinate of the object placed, in the object's coordinates times its scale. **/
	public function map(value:Float):Float
	{
		var cell = !cut ? 1 : value < first ? 0 : value > second ? 2 : 1;
		return scales[cell] * value + moves[cell];
	}

	private static inline function clamp(v:Float, low:Float, high:Float):Float
	{
		return v < low ? low : v > high ? high : v;
	}
}
#end
