package openfl.display._internal;

#if !flash
@:access(openfl.display.DisplayObject)
@:access(openfl.display.SimpleButton)
class CanvasSimpleButton
{
	public static function renderDrawable(simpleButton:SimpleButton, renderer:CanvasRenderer):Void
	{
		if (!simpleButton.__renderable || simpleButton.__worldAlpha <= 0 || simpleButton.__currentState == null) return;

		#if !neko
		// the button's own filters (and cacheAsBitmap) need its cached picture, as any object's
		renderer.__updateCacheBitmap(simpleButton, false);

		if (simpleButton.__cacheBitmap != null && !simpleButton.__isCacheBitmapRender)
		{
			CanvasBitmap.render(simpleButton.__cacheBitmap, renderer);
		}
		else
		{
			renderer.__pushMaskObject(simpleButton);
			renderer.__renderDrawable(simpleButton.__currentState);
			renderer.__popMaskObject(simpleButton);
		}

		renderer.__renderEvent(simpleButton);
		#end
	}

	public static function renderDrawableMask(simpleButton:SimpleButton, renderer:CanvasRenderer):Void
	{
		// var bounds = Rectangle.__pool.get ();
		// simpleButton.__getLocalBounds (bounds);

		// renderer.context.rect (bounds.x, bounds.y, bounds.width, bounds.height);

		// Rectangle.__pool.release (bounds);
		renderer.__renderDrawableMask(simpleButton.__currentState);
	}
}
#end
