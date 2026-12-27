package openfl.display._internal;

#if (openfl_rr && (hl || cpp))
import haxe.io.BytesOutput;
import openfl.display._internal.RRScene;

/**
	Writes a shape (RRShape) in the bridge's format (rust/docs/bridge.md, "A shape"): its items,
	paints and paths. The commands around it are RRSync's.
**/
class RREncode
{
	/** Writes a shape's values (after SET_SHAPE and its node), for RRSync. **/
	public static function writeShape(out:BytesOutput, s:RRShape):Void
	{
		shape(out, s);
	}

	static function shape(out:BytesOutput, s:RRShape):Void
	{
		out.writeInt32(s.items.length);
		for (item in s.items)
		{
			if (item.stroke)
			{
				out.writeByte(2);
				out.writeDouble(item.width);
				out.writeByte(item.scaleMode);
				out.writeByte(item.caps);
				out.writeByte(item.joints);
				out.writeDouble(item.miterLimit);
				out.writeByte(item.pixelHinting ? 1 : 0);
			}
			else
			{
				out.writeByte(1);
				out.writeByte(item.winding);
			}
			paint(out, item.paint);
			path(out, item.path);
		}
	}

	static function paint(out:BytesOutput, p:RRPaint):Void
	{
		out.writeByte(p.kind);
		if (p.kind == 0)
		{
			out.writeInt32(p.color);
			return;
		}
		if (p.kind == 3)
		{
			out.writeInt32(p.bitmap);
			for (v in p.matrix)
				out.writeDouble(v);
			out.writeByte(p.repeat ? 1 : 0);
			out.writeByte(p.smooth ? 1 : 0);
			return;
		}
		for (v in p.matrix)
			out.writeDouble(v);
		out.writeByte(p.spread);
		out.writeByte(p.interpolation);
		out.writeDouble(p.focal);
		out.writeByte(p.ratios.length);
		for (i in 0...p.ratios.length)
		{
			out.writeByte(p.ratios[i]);
			out.writeInt32(p.colors[i]);
		}
	}

	static function path(out:BytesOutput, p:RRPath):Void
	{
		out.writeInt32(p.verbs.length);
		var i = 0;
		for (v in p.verbs)
		{
			out.writeByte(v);
			var n = switch (v)
			{
				case 0, 1: 2;
				case 2: 4;
				case 3: 6;
				default: 0;
			}
			for (_ in 0...n)
				out.writeFloat(p.points[i++]);
		}
	}
}
#end
