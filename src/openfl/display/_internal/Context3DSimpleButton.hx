package openfl.display._internal;

#if !flash
#if !openfl_debug
@:fileXml(' tags="haxe,release" ')
@:noDebug
#end
@:access(openfl.display.DisplayObject)
@:access(openfl.display.SimpleButton)
class Context3DSimpleButton
{
	public static function renderDrawable(simpleButton:SimpleButton, renderer:OpenGLRenderer):Void
	{
		if (!simpleButton.__renderable || simpleButton.__worldAlpha <= 0 || simpleButton.__currentState == null) return;

		// the button's own filters (and cacheAsBitmap) need its cached picture, as any object's
		renderer.__updateCacheBitmap(simpleButton, false);

		if (simpleButton.__cacheBitmap != null && !simpleButton.__isCacheBitmapRender)
		{
			Context3DBitmap.render(simpleButton.__cacheBitmap, renderer);
		}
		else
		{
			renderer.__pushMaskObject(simpleButton);
			renderer.__renderDrawable(simpleButton.__currentState);
			renderer.__popMaskObject(simpleButton);
		}

		renderer.__renderEvent(simpleButton);
	}

	public static function renderDrawableMask(simpleButton:SimpleButton, renderer:OpenGLRenderer):Void
	{
		if (simpleButton.__currentState == null) return;

		renderer.__renderDrawableMask(simpleButton.__currentState);
	}
}
#end
