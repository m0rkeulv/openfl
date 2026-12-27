package openfl.display._internal;

#if (openfl_rr && (hl || cpp))
import haxe.io.BytesOutput;
import openfl.filters.BevelFilter;
import openfl.filters.BlurFilter;
import openfl.filters.ColorMatrixFilter;
import openfl.filters.ConvolutionFilter;
import openfl.filters.DisplacementMapFilter;
import openfl.filters.DropShadowFilter;
import openfl.filters.GlowFilter;
import openfl.filters.GradientBevelFilter;
import openfl.filters.GradientGlowFilter;

/**
	OpenFL's filters in the bridge's byte format (rust/docs/bridge.md, "Filters"): a kind byte
	and the filter's numbers. A filter the bridge does not know (a ShaderFilter) is left out.
**/
class RRFilters
{
	static inline var BLUR = 1;
	static inline var DROP_SHADOW = 2;
	static inline var GLOW = 3;
	static inline var BEVEL = 4;
	static inline var GRADIENT_GLOW = 5;
	static inline var GRADIENT_BEVEL = 6;
	static inline var COLOR_MATRIX = 7;
	static inline var CONVOLUTION = 8;
	static inline var DISPLACEMENT_MAP = 9;

	/** Writes one filter; false when the bridge does not know it (nothing is written then). **/
	public static function write(out:BytesOutput, filter:Dynamic):Bool
	{
		if (#if (haxe_ver >= 4.2) Std.isOfType #else Std.is #end (filter, BlurFilter))
		{
			var f:BlurFilter = cast filter;
			out.writeByte(BLUR);
			blur(out, f.blurX, f.blurY, f.quality);
		}
		else if (#if (haxe_ver >= 4.2) Std.isOfType #else Std.is #end (filter, DropShadowFilter))
		{
			var f:DropShadowFilter = cast filter;
			out.writeByte(DROP_SHADOW);
			blur(out, f.blurX, f.blurY, f.quality);
			out.writeDouble(f.strength);
			out.writeDouble(f.angle);
			out.writeDouble(f.distance);
			out.writeInt32(f.color & 0xFFFFFF);
			out.writeDouble(f.alpha);
			out.writeByte(f.knockout ? 1 : 0);
			out.writeByte(f.inner ? 1 : 0);
			out.writeByte(f.hideObject ? 1 : 0);
		}
		else if (#if (haxe_ver >= 4.2) Std.isOfType #else Std.is #end (filter, GlowFilter))
		{
			var f:GlowFilter = cast filter;
			out.writeByte(GLOW);
			blur(out, f.blurX, f.blurY, f.quality);
			out.writeDouble(f.strength);
			out.writeInt32(f.color & 0xFFFFFF);
			out.writeDouble(f.alpha);
			out.writeByte(f.knockout ? 1 : 0);
			out.writeByte(f.inner ? 1 : 0);
		}
		else if (#if (haxe_ver >= 4.2) Std.isOfType #else Std.is #end (filter, BevelFilter))
		{
			var f:BevelFilter = cast filter;
			out.writeByte(BEVEL);
			blur(out, f.blurX, f.blurY, f.quality);
			out.writeDouble(f.strength);
			out.writeDouble(f.angle);
			out.writeDouble(f.distance);
			out.writeInt32(f.highlightColor & 0xFFFFFF);
			out.writeDouble(f.highlightAlpha);
			out.writeInt32(f.shadowColor & 0xFFFFFF);
			out.writeDouble(f.shadowAlpha);
			out.writeByte(placement(f.type));
			out.writeByte(f.knockout ? 1 : 0);
		}
		else if (#if (haxe_ver >= 4.2) Std.isOfType #else Std.is #end (filter, GradientGlowFilter))
		{
			// (typed: on HashLink a Dynamic read of a property skips its getter)
			var f:GradientGlowFilter = cast filter;
			out.writeByte(GRADIENT_GLOW);
			gradient(out, f.blurX, f.blurY, f.quality, f.strength, f.angle, f.distance, f.type, f.knockout, f.colors, f.alphas, f.ratios);
		}
		else if (#if (haxe_ver >= 4.2) Std.isOfType #else Std.is #end (filter, GradientBevelFilter))
		{
			var f:GradientBevelFilter = cast filter;
			out.writeByte(GRADIENT_BEVEL);
			gradient(out, f.blurX, f.blurY, f.quality, f.strength, f.angle, f.distance, f.type, f.knockout, f.colors, f.alphas, f.ratios);
		}
		else if (#if (haxe_ver >= 4.2) Std.isOfType #else Std.is #end (filter, ConvolutionFilter))
		{
			var f:ConvolutionFilter = cast filter;
			var columns = f.matrixX < 0 ? 0 : f.matrixX > 255 ? 255 : f.matrixX;
			var rows = f.matrixY < 0 ? 0 : f.matrixY > 255 ? 255 : f.matrixY;
			var m:Array<Float> = f.matrix;
			if (columns * rows > 1024) return false;
			out.writeByte(CONVOLUTION);
			out.writeByte(columns);
			out.writeByte(rows);
			for (i in 0...columns * rows)
				out.writeDouble(m != null && i < m.length ? m[i] : 0);
			out.writeDouble(f.divisor);
			out.writeDouble(f.bias);
			out.writeByte(f.preserveAlpha ? 1 : 0);
			out.writeByte(f.clamp ? 1 : 0);
			out.writeInt32(f.color & 0xFFFFFF);
			out.writeDouble(f.alpha);
		}
		else if (#if (haxe_ver >= 4.2) Std.isOfType #else Std.is #end (filter, DisplacementMapFilter))
		{
			var f:DisplacementMapFilter = cast filter;
			var map = RRBitmaps.idOf(f.mapBitmap);
			if (map < 0) return false;
			out.writeByte(DISPLACEMENT_MAP);
			out.writeInt32(map);
			out.writeDouble(f.mapPoint != null ? f.mapPoint.x : 0);
			out.writeDouble(f.mapPoint != null ? f.mapPoint.y : 0);
			out.writeByte(f.componentX);
			out.writeByte(f.componentY);
			out.writeDouble(f.scaleX);
			out.writeDouble(f.scaleY);
			out.writeByte(switch (Std.string(f.mode).toLowerCase())
			{
				case "clamp": 1;
				case "ignore": 2;
				case "color": 3;
				default: 0;
			});
			out.writeInt32(f.color & 0xFFFFFF);
			out.writeDouble(f.alpha);
		}
		else if (#if (haxe_ver >= 4.2) Std.isOfType #else Std.is #end (filter, ColorMatrixFilter))
		{
			var f:ColorMatrixFilter = cast filter;
			out.writeByte(COLOR_MATRIX);
			var m:Array<Float> = f.matrix;
			for (i in 0...20)
				out.writeDouble(m != null && i < m.length ? m[i] : 0);
		}
		else
			return false;
		return true;
	}

	static function gradient(out:BytesOutput, blurX:Float, blurY:Float, quality:Int, strength:Float, angle:Float, distance:Float, type:Dynamic, knockout:Bool,
			colors:Array<Int>, alphas:Array<Float>, ratios:Array<Int>):Void
	{
		blur(out, blurX, blurY, quality);
		out.writeDouble(strength);
		out.writeDouble(angle);
		out.writeDouble(distance);
		out.writeByte(placement(type));
		out.writeByte(knockout ? 1 : 0);
		var n = colors == null ? 0 : colors.length;
		if (alphas == null || alphas.length < n) n = alphas == null ? 0 : alphas.length;
		if (ratios == null || ratios.length < n) n = ratios == null ? 0 : ratios.length;
		if (n > 255) n = 255;
		out.writeByte(n);
		for (i in 0...n)
		{
			out.writeInt32(colors[i] & 0xFFFFFF);
			out.writeDouble(alphas[i]);
			var r = ratios[i];
			out.writeByte(r < 0 ? 0 : r > 255 ? 255 : r);
		}
	}

	static function blur(out:BytesOutput, x:Float, y:Float, quality:Int):Void
	{
		out.writeDouble(x);
		out.writeDouble(y);
		out.writeByte(quality < 0 ? 0 : quality > 15 ? 15 : quality);
	}

	/** BitmapFilterType as the bridge's byte: 0 full, 1 inner, 2 outer (a String on some targets, an Int on others). **/
	static function placement(type:Dynamic):Int
	{
		var name = Std.string(type).toLowerCase();
		return switch (name)
		{
			case "inner", "1": 1;
			case "outer", "2": 2;
			default: 0;
		}
	}
}
#end
