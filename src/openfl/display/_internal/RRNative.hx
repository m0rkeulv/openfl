package openfl.display._internal;

#if (openfl_rr && (hl || cpp))
import haxe.io.Bytes;

#if cpp
@:cppFileCode('
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>

// The natives of RRNative: result, name (the C function is rr_<name>), arguments.
#define RR_NATIVES(X) \\
	X(int, version, (void)) \\
	X(int, tree_new, (void)) \\
	X(int, tree_free, (int tree)) \\
	X(int, tree_apply, (int tree, const unsigned char *commands, int length)) \\
	X(int, tree_draw, (int tree, unsigned char *pixels, int length, int offset, int width, int height, int stride, int format)) \\
	X(int, tree_draw_address, (int tree, double address, int length, int width, int height, int stride, int format)) \\
	X(int, last_error, (unsigned char *buffer, int capacity)) \\
	X(int, bitmap_set, (int tree, int id, const unsigned char *pixels, int length, int offset, int width, int height, int stride, int format)) \\
	X(int, stats, (int tree, unsigned char *buffer, int capacity)) \\
	X(int, filter_apply, (int tree, unsigned char *pixels, int length, int offset, int width, int height, int stride, int format, const unsigned char *call, int call_length))

#define RR_POINTER(result, name, arguments) static result (*rr_##name) arguments = 0;
RR_NATIVES(RR_POINTER)

// 0 when every function was found; else what was missing (a constant string).
static const char *rr_load_library()
{
	static wchar_t path[32768];
	DWORD length = GetModuleFileNameW(NULL, path, 32768 - 16);
	if (length == 0 || length >= 32768 - 16) return "the program\'s folder is not known";
	wchar_t *slash = wcsrchr(path, L\'\\\\\');
	if (slash == NULL) return "the program\'s folder is not known";
	wcscpy(slash + 1, L"rr.ndll");
	DWORD before = 0;
	BOOL quiet = SetThreadErrorMode(SEM_FAILCRITICALERRORS | SEM_NOOPENFILEERRORBOX, &before);
	HMODULE library = LoadLibraryExW(path, NULL, LOAD_WITH_ALTERED_SEARCH_PATH);
	if (quiet) SetThreadErrorMode(before, NULL);
	if (library == NULL) return "rr.ndll beside the program could not be loaded";
	#define RR_FIND(result, name, arguments) \\
		rr_##name = (result (*) arguments)(void *)GetProcAddress(library, "rr_" #name); \\
		if (rr_##name == 0) return "rr.ndll has no function rr_" #name;
	RR_NATIVES(RR_FIND)
	return 0;
}
')
#end

/**
	The binding of the Rust renderer's library (rust/docs/bridge.md, version 7), for HashLink and
	for hxcpp. For the trial it lives here; phase 3 of the plan moves it to the Lime fork as
	lime.graphics.rr.

	Callers use the public functions here, never the natives (they are private): every buffer
	goes over as the Haxe object that knows its length (a `haxe.io.Bytes`, or the window's lock),
	and the binding hands the library that length beside the pointer. The width, height, stride,
	offset or count a caller states is then checked by the library against the bytes that are
	really there: numbers that do not fit are refused with an error code, never read or written
	past the end. Trees are handles (an `Int` above zero), checked by the library on every call:
	a freed, twice freed or invented one is refused.

	Every function returns `OK` (0) or a negative error code (below); `lastError()` gives the words
	of the last error of the calling thread. Call `ready()` before anything else: false means the
	library is not there or not of this binding's version, and nothing of it may be called.

	The library is the same file on both targets: `rr.hdll`, which HashLink loads by the natives'
	names, and, for hxcpp, a copy named `rr.ndll` beside the program (Lime copies it there for
	`<ndll name="rr" />`), which `ready()` loads when it is first asked. A program
	without it, or with a library it cannot use, draws the old way and says so in one line.

	**To add a function:** one native below (its `@:hlNative` name for HashLink, its `@:native`
	name for hxcpp: `rr_` and the same name) and one line in the list `RR_NATIVES` above
	the class (hxcpp: its C type); then a public function here that hands each buffer over
	with its length.
**/
class RRNative
{
	public static inline var OK = 0;

	/** Null bytes where bytes are needed. **/
	public static inline var ERR_NULL = -1;

	/** A size, stride, offset, length or format that does not fit the bytes handed over. **/
	public static inline var ERR_ARGUMENT = -2;

	/** A command buffer that cannot be read. **/
	public static inline var ERR_COMMAND = -3;

	/** A command about a node that cannot be done. **/
	public static inline var ERR_NODE = -4;

	/** The drawing failed. **/
	public static inline var ERR_DRAW = -5;

	/** A bug of the library (a caught panic); the tree it happened in must be freed. **/
	public static inline var ERR_PANIC = -6;

	/** A tree handle that names no tree (freed, never made) or one another call uses. **/
	public static inline var ERR_HANDLE = -7;

	/** Past a limit of the library (a size, a count, a depth) or of the machine's memory. **/
	public static inline var ERR_LIMIT = -8;

	/** The version of the library's API this binding is written for. **/
	public static inline var VERSION = 7;

	static var checked = false;
	static var usable = false;
	static var why:String = null;

	/**
		Whether the library is there and of this binding's version: asked once, then remembered.
		When it is not, `whyNot()` says why, and nothing else here may be called.
	**/
	public static function ready():Bool
	{
		if (checked) return usable;
		checked = true;
		#if cpp
		why = load();
		if (why != null) return false;
		#end
		var found = rr_version();
		if (found != VERSION)
		{
			why = 'the library has version $found, this binding wants $VERSION';
			return false;
		}
		usable = true;
		return true;
	}

	/** Why `ready()` is false (null while it is true or not asked yet). **/
	public static function whyNot():String
	{
		return why;
	}

	/** The version of the library's API. **/
	public static function version():Int
	{
		return rr_version();
	}

	/** A new, empty tree: its handle (above zero), or a negative error code. **/
	public static function treeNew():Int
	{
		return rr_tree_new();
	}

	/** Frees a tree and everything it holds; `ERR_HANDLE` for a handle that names no tree. **/
	public static function treeFree(tree:Int):Int
	{
		return rr_tree_free(tree);
	}

	/** Applies all the bytes of `commands` (rust/docs/bridge.md, "Commands"). **/
	public static function treeApply(tree:Int, commands:Bytes):Int
	{
		if (commands == null) return rr_tree_apply(tree, nothing(), 0);
		return rr_tree_apply(tree, pointer(commands), commands.length);
	}

	/**
		Draws the tree into a picture of `width` by `height` pixels, rows `stride` bytes apart, in
		`format`, that starts `start` bytes into `bytes`. `end`, when not below zero, is where the
		bytes the picture may use end (the end of an image's view of a larger buffer); the length
		of `bytes` otherwise. The library checks the stated numbers against those bytes.
	**/
	public static function treeDraw(tree:Int, bytes:Bytes, start:Int, end:Int, width:Int, height:Int, stride:Int, format:Int):Int
	{
		if (bytes == null) return rr_tree_draw(tree, nothing(), 0, start, width, height, stride, format);
		return rr_tree_draw(tree, pointer(bytes), limit(bytes, end), start, width, height, stride, format);
	}

	/**
		Draws the tree into the window's pixels as Lime's lock gives them (`pixels`, an address, and
		`width`, `height`, `pitch`): the whole locked picture, `pitch * height` bytes.
	**/
	public static function treeDrawWindow(tree:Int, lock:
		{
			pixels:Dynamic,
			width:Int,
			height:Int,
			pitch:Int
		}, format:Int):Int
	{
		if (lock == null || lock.pixels == null) return rr_tree_draw_address(tree, 0.0, 0, 0, 0, 0, format);
		var address:Float = lock.pixels;
		var length = lock.pitch * lock.height;
		if (lock.pitch < 0 || lock.height < 0 || (lock.height > 0 && Std.int(length / lock.height) != lock.pitch)) length = -1;
		return rr_tree_draw_address(tree, address, length, lock.width, lock.height, lock.pitch, format);
	}

	/** Keeps a copy of a bitmap's pixels in the tree under `id`: the picture as for `treeDraw`. **/
	public static function bitmapSet(tree:Int, id:Int, bytes:Bytes, start:Int, end:Int, width:Int, height:Int, stride:Int, format:Int):Int
	{
		if (bytes == null) return rr_bitmap_set(tree, id, nothing(), 0, start, width, height, stride, format);
		return rr_bitmap_set(tree, id, pointer(bytes), limit(bytes, end), start, width, height, stride, format);
	}

	/**
		`BitmapData.applyFilter`: applies the filters `call` names (rust/docs/bridge.md,
		"filter_apply") from a bitmap of the tree into the picture, as for `treeDraw`. `call` must
		not be `bytes`.
	**/
	public static function filterApply(tree:Int, bytes:Bytes, start:Int, end:Int, width:Int, height:Int, stride:Int, format:Int, call:Bytes):Int
	{
		var callBytes = call == null ? nothing() : pointer(call);
		var callLength = call == null ? 0 : call.length;
		if (bytes == null) return rr_filter_apply(tree, nothing(), 0, start, width, height, stride, format, callBytes, callLength);
		return rr_filter_apply(tree, pointer(bytes), limit(bytes, end), start, width, height, stride, format, callBytes, callLength);
	}

	/** The words of the last error of this thread ("" when there was none). **/
	public static function lastError():String
	{
		var capacity = 1024;
		var buffer = Bytes.alloc(capacity);
		var length = rr_last_error(pointer(buffer), capacity);
		if (length <= 0) return "";
		return buffer.getString(0, length < capacity ? length : capacity);
	}

	/** What the tree counts (rust/docs/bridge.md, "stats"): one line of JSON; null on an error. **/
	public static function stats(tree:Int):String
	{
		var capacity = 1 << 16;
		while (true)
		{
			var buffer = Bytes.alloc(capacity);
			var length = rr_stats(tree, pointer(buffer), capacity);
			if (length < 0) return null;
			if (length <= capacity) return buffer.getString(0, length);
			capacity = length;
		}
	}

	/** The bytes of `bytes` a picture may use: up to `end` when it is given, never past the end. **/
	static function limit(bytes:Bytes, end:Int):Int
	{
		return end < 0 || end > bytes.length ? bytes.length : end;
	}

	/**
		Where the bytes of `bytes` start, for the length of the call it is handed to. On hxcpp the
		pointer is the base of the bytes' array: it stays where it is for the call, since the
		collector stops the world only when every thread is at a safe point or has said it holds
		no Haxe objects (`hx::EnterGCFreeZone`), which a native call of this binding never does,
		and does not move objects unless built with `HXCPP_GC_MOVING`; and `bytes` is on the
		caller's stack, so it is not collected either.
	**/
	static inline function pointer(bytes:Bytes):NativeBytes
	{
		#if hl
		return hl.Bytes.fromBytes(bytes);
		#else
		return cpp.NativeArray.address(bytes.getData(), 0).raw;
		#end
	}

	/** No bytes (handed over with a length of 0). **/
	static inline function nothing():NativeBytes
	{
		#if hl
		return null;
		#else
		return untyped __cpp__("(unsigned char *)0");
		#end
	}

	#if cpp
	/**
		hxcpp: finds `rr.ndll` beside the program and its functions, by name, once (`rr_load_library`
		above). A missing file, a file that is no library for this machine, or a missing function is
		an answer, never a window of the system: the system is told not to show one for this load
		(for this thread, and only while it loads). Null when everything was found; else why not.
	**/
	static function load():String
	{
		var missing:cpp.ConstCharStar = untyped __cpp__("rr_load_library()");
		if (untyped __cpp__("{0} == 0", missing)) return null;
		return missing.toString();
	}
	#end

	// The natives: HashLink finds `@:hlNative("rr", name)` in rr.hdll (as `hlp_<name>`, with its
	// type; its natives need a body, which never runs); hxcpp calls the `@:native` names, the
	// pointers `load` found in rr.ndll (there they are `extern`: no body).
	@:hlNative("rr", "version") @:native("rr_version") static #if cpp extern #end function rr_version():Int #if hl return 0 #end;

	@:hlNative("rr", "tree_new") @:native("rr_tree_new") static #if cpp extern #end function rr_tree_new():Int #if hl return 0 #end;

	@:hlNative("rr", "tree_free") @:native("rr_tree_free") static #if cpp extern #end function rr_tree_free(tree:Int):Int #if hl return 0 #end;

	@:hlNative("rr", "tree_apply") @:native("rr_tree_apply") static #if cpp extern #end function rr_tree_apply(tree:Int, commands:NativeBytes,
			length:Int):Int #if hl return 0 #end;

	@:hlNative("rr", "tree_draw") @:native("rr_tree_draw") static #if cpp extern #end function rr_tree_draw(tree:Int, pixels:NativeBytes, length:Int,
			offset:Int, width:Int, height:Int, stride:Int, format:Int):Int #if hl return 0 #end;

	@:hlNative("rr", "tree_draw_address") @:native("rr_tree_draw_address") static #if cpp extern #end function rr_tree_draw_address(tree:Int, address:Float,
			length:Int, width:Int, height:Int, stride:Int, format:Int):Int #if hl return 0 #end;

	@:hlNative("rr", "last_error") @:native("rr_last_error") static #if cpp extern #end function rr_last_error(buffer:NativeBytes,
			capacity:Int):Int #if hl return 0 #end;

	@:hlNative("rr", "bitmap_set") @:native("rr_bitmap_set") static #if cpp extern #end function rr_bitmap_set(tree:Int, id:Int, pixels:NativeBytes,
			length:Int, offset:Int, width:Int, height:Int, stride:Int, format:Int):Int #if hl return 0 #end;

	@:hlNative("rr", "stats") @:native("rr_stats") static #if cpp extern #end function rr_stats(tree:Int, buffer:NativeBytes,
			capacity:Int):Int #if hl return 0 #end;

	@:hlNative("rr", "filter_apply") @:native("rr_filter_apply") static #if cpp extern #end function rr_filter_apply(tree:Int, pixels:NativeBytes, length:Int,
			offset:Int, width:Int, height:Int, stride:Int, format:Int, call:NativeBytes, callLength:Int):Int #if hl return 0 #end;
}

/** A buffer as the natives take it: HashLink's bytes, or a C pointer on hxcpp. **/
private typedef NativeBytes = #if hl hl.Bytes #else cpp.RawPointer<cpp.UInt8> #end;
#end
