package openfl.display._internal;

#if (openfl_rr && (hl || cpp))
import haxe.ds.ObjectMap;
import lime.graphics.Image;
import lime.graphics.PixelFormat;
import openfl.display.BitmapData;

/**
	The ids of the BitmapData objects the Rust renderer draws, and their pixels handed over.

	A BitmapData gets an id the first time a scene names it. Its pixels are copied into the
	library's tree (`bitmap_set`) then and again whenever its Lime image changes (another image
	object, or a higher `version`); in between the tree keeps them, so a frame hands over no
	pixels. One that no scene named for `KEPT_FRAMES` frames is forgotten on both sides.

	A Lime image of a BitmapData on a native target is B, G, R, A premultiplied (OpenFL sets
	BGRA32 and premultiplied in BitmapData's constructor and `__fromImage`); the bridge takes the
	format of the image as it is, R, G, B, A or B, G, R, A, premultiplied or straight.
**/
class RRBitmaps
{
	/** Frames a bitmap is kept without being named. **/
	static inline var KEPT_FRAMES = 120;

	static var entries = new ObjectMap<BitmapData, Entry>();
	static var nextId = 1;
	static var frame = 0;

	/** Ids forgotten since the last frame, for BITMAP_FREE. **/
	public static var freed(default, null):Array<Int> = [];

	/** The id of a BitmapData, its pixels handed over when they changed; -1 when it has none. **/
	public static function idOf(bitmapData:BitmapData):Int
	{
		@:privateAccess var image:Image = bitmapData != null ? bitmapData.image : null;
		if (image == null || image.buffer == null || image.width <= 0 || image.height <= 0) return -1;
		var entry = entries.get(bitmapData);
		if (entry == null)
		{
			entry = new Entry(nextId++);
			entries.set(bitmapData, entry);
		}
		entry.lastFrame = frame;
		if (entry.image != image || entry.version != image.version)
		{
			if (!upload(entry.id, image)) return -1;
			entry.image = image;
			entry.version = image.version;
		}
		return entry.id;
	}

	/** Ends a frame: bitmaps not named for a while are forgotten (their ids land in `freed`). **/
	public static function endFrame():Void
	{
		frame++;
		var gone = [];
		for (bitmapData in entries.keys())
		{
			var entry = entries.get(bitmapData);
			if (frame - entry.lastFrame > KEPT_FRAMES) gone.push(bitmapData);
		}
		for (bitmapData in gone)
		{
			freed.push(entries.get(bitmapData).id);
			entries.remove(bitmapData);
		}
	}

	/** The bridge's format code of an image, after turning an ARGB one to BGRA. **/
	public static function formatOf(image:Image):Int
	{
		if (image.buffer.format == ARGB32) image.format = BGRA32;
		var bgra = image.buffer.format == BGRA32;
		var premultiplied = image.buffer.premultiplied;
		return bgra ? (premultiplied ? 1 : 3) : (premultiplied ? 0 : 2);
	}

	static function upload(id:Int, image:Image):Bool
	{
		return RRBridge.setBitmap(id, image, formatOf(image));
	}
}

private class Entry
{
	public var id:Int;
	public var image:Image = null;
	public var version:Int = -1;
	public var lastFrame:Int = 0;

	public function new(id:Int)
	{
		this.id = id;
	}
}
#end
