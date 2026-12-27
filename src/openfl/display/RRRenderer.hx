package openfl.display;

#if (openfl_rr && (hl || cpp))
import openfl.display._internal.RRBridge;

/**
	The Rust renderer (RR) as the renderer of a software window: chosen by `Stage` in place of
	`CairoRenderer` when the project is built with `-Dopenfl_rr` (HashLink and hxcpp) and the
	library is there (`RRBridge.ready`). Each frame of the stage, with the window's pixels, goes to
	`RRBridge`, which sends what changed in the display list since the last frame (`RRSync`) to the
	library `rr` and has it drawn there.

	With `-Dopenfl_rr` `BitmapData.draw` and `BitmapData.applyFilter` go through RR as well,
	whatever draws the window (see `BitmapData.__drawHook`).
**/
@:access(openfl.display.DisplayObjectRenderer)
@:access(openfl.display.Stage)
@:access(lime.ui.Window)
class RRRenderer extends DisplayObjectRenderer
{
	/** True once a stage draws its window with RR (no other renderer reads the display list's change flags then). **/
	public static var drawsWindow(default, null):Bool = false;

	/** Frames handed to RR so far. **/
	public var frames(default, null):Int = 0;

	@:noCompletion private var __width:Int = 0;
	@:noCompletion private var __height:Int = 0;

	public function new()
	{
		super();

		__type = CUSTOM;
		drawsWindow = true;
	}

	@:noCompletion private override function __resize(width:Int, height:Int):Void
	{
		__width = width;
		__height = height;
	}

	// RR fills the whole picture, the stage colour included
	@:noCompletion private override function __clear():Void {}

	@:noCompletion private override function __render(object:IBitmapDrawable):Void
	{
		if (!#if (haxe_ver >= 4.2) Std.isOfType #else Std.is #end (object, Stage)) return;
		var stage:Stage = cast object;
		frames++;
		RRBridge.drawStage(stage, __width, __height, RRTarget.window(stage));
	}
}

/** The pixels a frame is drawn into: the window's, as Lime locked them for its software surface. **/
@:access(lime.ui.Window)
class RRTarget
{
	/** The address Lime's lock gave (null when there is no software window). **/
	public var pixels:Dynamic;

	public var width:Int;
	public var height:Int;

	/** Bytes per row. **/
	public var pitch:Int;

	public function new(pixels:Dynamic, width:Int, height:Int, pitch:Int)
	{
		this.pixels = pixels;
		this.width = width;
		this.height = height;
		this.pitch = pitch;
	}

	public static function window(stage:Stage):RRTarget
	{
		var lock:Dynamic = Reflect.field(stage.window.__backend, "cacheLock");
		if (lock == null) return new RRTarget(null, 0, 0, 0);
		return new RRTarget(lock.pixels, lock.width, lock.height, lock.pitch);
	}
}
#end
