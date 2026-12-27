

// self contained helper functions without global dependencies




#import "Basic";
#import,file "modules/mybasic.jai";
#import,file "modules/mywindows.jai";
#import "Window_Creation";
#import "String";


Mouse: struct {

  Point :: struct {x: s32; y: s32;}

  pos :: (hwnd: HWND) -> Point {
    x, y := get_mouse_pointer_position(hwnd, false);
    pos: Point = ---;
    pos.x = xx x;
    pos.y = xx y;
    return pos;
  }

  pos_global :: () -> Point {
    p: POINT = ---;
    GetCursorPos(*p);
    pos: Point = ---;
    pos.x = p.x;
    pos.y = p.y;
    return pos;
  }
}

// Monitor.size(hwnd) memoizes the size the first time it's called.
// this probably has issues with multiple monitors
Monitor: struct {

  _size: struct {w, h: s32;};
  size :: (hwnd: HWND) -> type_of(_size) { ensure_init(hwnd); return Monitor._size; }

  init :: (hwnd: HWND) {
    info: MONITORINFO = ---;
    info.cbSize = size_of(type_of(info));
    success := GetMonitorInfoW(MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST), *info);
    if !success  die("failed to get monitor size");

    Monitor._size.w = info.rcMonitor.right - info.rcMonitor.left;
    Monitor._size.h = info.rcMonitor.bottom - info.rcMonitor.top;
  }

  ensure_init :: (hwnd: HWND) {
    if Monitor._size.w != 0  return;
    Monitor.init(hwnd);
  }
}

set_window_pos_to_mouse :: (hwnd: HWND) {

  hwnd_rect: RECT;
  GetWindowRect(hwnd, *hwnd_rect);
  window_width  := hwnd_rect.right - hwnd_rect.left;
  window_height := hwnd_rect.bottom - hwnd_rect.top;

  mouse := Mouse.pos_global();

  x := mouse.x;
  too_far_left_amount := cast(s32)( x + window_width - Monitor.size(hwnd).w );
  if too_far_left_amount > 0 then x -= too_far_left_amount;

  y := mouse.y;
  too_far_down_amount := cast(s32)( y + window_height - Monitor.size(hwnd).h );
  if too_far_down_amount > 0 then y -= too_far_down_amount;

  SetWindowPos(hwnd, HWND_TOPMOST, x, y, xx window_width, xx window_height, SWP_FRAMECHANGED);
}

send_paste :: () {
  inputs: [4]INPUT;
  for *input: inputs input.type = .INPUT_KEYBOARD;

  inputs[0].ki.wVk = VK_CONTROL;

  inputs[1].ki.wVk = #char "V";

  inputs[2].ki.wVk = #char "V";
  inputs[2].ki.dwFlags = KEYEVENTF_KEYUP;

  inputs[3].ki.wVk = VK_CONTROL;
  inputs[3].ki.dwFlags = KEYEVENTF_KEYUP;

  SendInput(inputs.count, inputs.data, size_of(INPUT));
}

utc_to_time_ago :: (oldutc: int) -> string {
  push_tallocator();

  utc_diff := getutc() - oldutc;

  builder: String_Builder;

  for (struct {label: string; seconds: int;}).[
    .{"years",   60*60*24*7*52},
    .{"weeks",   60*60*24*7},
    .{"days",    60*60*24},
    .{"hours",   60*60},
    .{"mins",    60},
    // .{"secs",    1},
  ] {
    count := utc_diff / it.seconds;
    if count {
      label := it.label;
      if count == 1 then label.count -= 1;
      print_to_builder(*builder, "% % ", count, label);
      utc_diff -= count*it.seconds;
    }
  }

  str := builder_to_string(*builder);
  if !str.count then return tprint("% secs ago", utc_diff);
  str = tprint("%ago", str);
  return str;
}


#import "lz4";
compress :: (str: string) -> string {
  compressed := talloc_string(LZ4_compressBound(xx str.count));

  bytes_written := LZ4_compress_default(str.data, compressed.data, xx str.count, xx compressed.count);

  if bytes_written <= 0 die("compress error");
  compressed.count = bytes_written;
  return compressed;
}
// decompress is one of the most common reasons this app crashes.
// either because we didn't allocate enough bytes, or because we're decompressing an empty string
// so now this function deals with those cases
decompress_high_watermark := 1024 * 1024;
decompress :: (compressed: string) -> string {
  if compressed == "" return "";

  decompressed := talloc_string(decompress_high_watermark);
  bytes_written := LZ4_decompress_safe(compressed.data, decompressed.data, xx compressed.count, xx decompressed.count);

  if bytes_written < 0 {

    // only try to resize if we haven't hit a sane limit
    if decompress_high_watermark > 100 * 1024 * 1024 {
      mylog("Decompression failed: Data corrupt or too large.", compressed.count);
      decompress_high_watermark = 1024 * 1024; // reset watermark
      return "";
    }

    decompress_high_watermark *= 2;
    return decompress(compressed);
  }

  decompressed.count = bytes_written;
  return decompressed;
}

to_lower :: (p: *string) {
  str := p.*;
  for 0..str.count-1 str[it] = to_lower(str[it]);
}


// register hotkey using a string like alt+shift+1 instead of vk key codes
myregisterhotkey :: (hwnd: HWND, id: s32, hotkeystring: string) -> bool {
  // hotkeystring could be readonly data, to_lower tries to mutate it, so we need a copy so we don't crash
  hotkeystring_lower := copy_string(hotkeystring,, temp);
  to_lower(*hotkeystring_lower);

  parts := split(hotkeystring_lower, "+");
  mod_parts := parts; mod_parts.count -= 1; // ["alt", "shift"]
  hotkey_part := parts[parts.count-1]; // "1"

  // parse the hotkey_mod
  hotkey_mod: u32 = MOD_NOREPEAT;
  for part: mod_parts {
    if part[0] == {
      case #char "c"; hotkey_mod |= MOD_CONTROL;
      case #char "a"; hotkey_mod |= MOD_ALT;
      case #char "s"; hotkey_mod |= MOD_SHIFT;
      case #char "w"; hotkey_mod |= MOD_WIN;
    }
  }

  // parse the hotkey_vk
  hotkey_vk := string_to_vk(hotkey_part);

  return xx RegisterHotKey(hwnd, id, hotkey_mod, hotkey_vk);
}

// wish there was a better way to do this ...
string_to_vk :: (str: string) -> VK: u32 {

  to_lower(*str);

  if str == {
    case "tab"            ; return VK_TAB;
    case "clear"          ; return VK_CLEAR;
    case "return"         ; return VK_RETURN;
    case "enter"          ; return VK_RETURN;
    case "shift"          ; return VK_SHIFT;
    case "control"        ; return VK_CONTROL;
    case "menu"           ; return VK_MENU;
    case "pause"          ; return VK_PAUSE;
    case "capital"        ; return VK_CAPITAL;
    case "caps"           ; return VK_CAPITAL;
    case "capslock"       ; return VK_CAPITAL;
    case "kana"           ; return VK_KANA;
    case "hangul"         ; return VK_HANGUL;
    case "junja"          ; return VK_JUNJA;
    case "final"          ; return VK_FINAL;
    case "hanja"          ; return VK_HANJA;
    case "kanji"          ; return VK_KANJI;
    case "escape"         ; return VK_ESCAPE;
    case "esc"            ; return VK_ESCAPE;
    case "convert"        ; return VK_CONVERT;
    case "nonconvert"     ; return VK_NONCONVERT;
    case "accept"         ; return VK_ACCEPT;
    case "modechange"     ; return VK_MODECHANGE;
    case "space"          ; return VK_SPACE;
    case "prior"          ; return VK_PRIOR;
    case "next"           ; return VK_NEXT;
    case "end"            ; return VK_END;
    case "home"           ; return VK_HOME;
    case "left"           ; return VK_LEFT;
    case "up"             ; return VK_UP;
    case "right"          ; return VK_RIGHT;
    case "down"           ; return VK_DOWN;
    case "select"         ; return VK_SELECT;
    case "print"          ; return VK_PRINT;
    case "execute"        ; return VK_EXECUTE;
    case "snapshot"       ; return VK_SNAPSHOT;
    case "insert"         ; return VK_INSERT;
    case "delete"         ; return VK_DELETE;
    case "del"            ; return VK_DELETE;
    case "help"           ; return VK_HELP;

    case "lwin"           ; return VK_LWIN;
    case "rwin"           ; return VK_RWIN;
    case "apps"           ; return VK_APPS;
    case "sleep"          ; return VK_SLEEP;
    case "numpad0"        ; return VK_NUMPAD0;
    case "numpad1"        ; return VK_NUMPAD1;
    case "numpad2"        ; return VK_NUMPAD2;
    case "numpad3"        ; return VK_NUMPAD3;
    case "numpad4"        ; return VK_NUMPAD4;
    case "numpad5"        ; return VK_NUMPAD5;
    case "numpad6"        ; return VK_NUMPAD6;
    case "numpad7"        ; return VK_NUMPAD7;
    case "numpad8"        ; return VK_NUMPAD8;
    case "numpad9"        ; return VK_NUMPAD9;
    case "num0"           ; return VK_NUMPAD0;
    case "num1"           ; return VK_NUMPAD1;
    case "num2"           ; return VK_NUMPAD2;
    case "num3"           ; return VK_NUMPAD3;
    case "num4"           ; return VK_NUMPAD4;
    case "num5"           ; return VK_NUMPAD5;
    case "num6"           ; return VK_NUMPAD6;
    case "num7"           ; return VK_NUMPAD7;
    case "num8"           ; return VK_NUMPAD8;
    case "num9"           ; return VK_NUMPAD9;
    case "multiply"       ; return VK_MULTIPLY;
    case "add"            ; return VK_ADD;
    case "separator"      ; return VK_SEPARATOR;
    case "subtract"       ; return VK_SUBTRACT;
    case "decimal"        ; return VK_DECIMAL;
    case "divide"         ; return VK_DIVIDE;
    case "f1"             ; return VK_F1;
    case "f2"             ; return VK_F2;
    case "f3"             ; return VK_F3;
    case "f4"             ; return VK_F4;
    case "f5"             ; return VK_F5;
    case "f6"             ; return VK_F6;
    case "f7"             ; return VK_F7;
    case "f8"             ; return VK_F8;
    case "f9"             ; return VK_F9;
    case "f10"            ; return VK_F10;
    case "f11"            ; return VK_F11;
    case "f12"            ; return VK_F12;
    case "f13"            ; return VK_F13;
    case "f14"            ; return VK_F14;
    case "f15"            ; return VK_F15;
    case "f16"            ; return VK_F16;
    case "f17"            ; return VK_F17;
    case "f18"            ; return VK_F18;
    case "f19"            ; return VK_F19;
    case "f20"            ; return VK_F20;
    case "f21"            ; return VK_F21;
    case "f22"            ; return VK_F22;
    case "f23"            ; return VK_F23;
    case "f24"            ; return VK_F24;
    case "numlock"        ; return VK_NUMLOCK;
    case "scroll"         ; return VK_SCROLL;
    case "scrolllock"     ; return VK_SCROLL;
    case "oem_nec_equal"  ; return VK_OEM_NEC_EQUAL;
    case "oem_fj_jisho"   ; return VK_OEM_FJ_JISHO;
    case "oem_fj_masshou" ; return VK_OEM_FJ_MASSHOU;
    case "oem_fj_touroku" ; return VK_OEM_FJ_TOUROKU;
    case "oem_fj_loya"    ; return VK_OEM_FJ_LOYA;
    case "oem_fj_roya"    ; return VK_OEM_FJ_ROYA;
    case "lshift"         ; return VK_LSHIFT;
    case "rshift"         ; return VK_RSHIFT;
    case "lcontrol"       ; return VK_LCONTROL;
    case "rcontrol"       ; return VK_RCONTROL;
    case "lmenu"          ; return VK_LMENU;
    case "rmenu"          ; return VK_RMENU;
    case "browser_back"        ; return VK_BROWSER_BACK;
    case "browser_forward"     ; return VK_BROWSER_FORWARD;
    case "browser_refresh"     ; return VK_BROWSER_REFRESH;
    case "browser_stop"        ; return VK_BROWSER_STOP;
    case "browser_search"      ; return VK_BROWSER_SEARCH;
    case "browser_favorites"   ; return VK_BROWSER_FAVORITES;
    case "browser_home"        ; return VK_BROWSER_HOME;
    case "volume_mute"         ; return VK_VOLUME_MUTE;
    case "volume_down"         ; return VK_VOLUME_DOWN;
    case "volume_up"           ; return VK_VOLUME_UP;
    case "media_next_track"    ; return VK_MEDIA_NEXT_TRACK;
    case "media_prev_track"    ; return VK_MEDIA_PREV_TRACK;
    case "media_stop"          ; return VK_MEDIA_STOP;
    case "media_play_pause"    ; return VK_MEDIA_PLAY_PAUSE;
    case "launch_mail"         ; return VK_LAUNCH_MAIL;
    case "launch_media_select" ; return VK_LAUNCH_MEDIA_SELECT;
    case "launch_app1"         ; return VK_LAUNCH_APP1;
    case "launch_app2"         ; return VK_LAUNCH_APP2;
    case "oem_1"          ; return VK_OEM_1;
    case "oem_plus"       ; return VK_OEM_PLUS;
    case "oem_comma"      ; return VK_OEM_COMMA;
    case "oem_minus"      ; return VK_OEM_MINUS;
    case "oem_period"     ; return VK_OEM_PERIOD;
    case "oem_2"          ; return VK_OEM_2;
    case "oem_3"          ; return VK_OEM_3;
    case "oem_4"          ; return VK_OEM_4;
    case "oem_5"          ; return VK_OEM_5;
    case "oem_6"          ; return VK_OEM_6;
    case "oem_7"          ; return VK_OEM_7;
    case "oem_8"          ; return VK_OEM_8;
    case "oem_ax"         ; return VK_OEM_AX;
    case "oem_102"        ; return VK_OEM_102;
    case "ico_help"       ; return VK_ICO_HELP;
    case "ico_00"         ; return VK_ICO_00;
    case "processkey"     ; return VK_PROCESSKEY;
    case "ico_clear"      ; return VK_ICO_CLEAR;
    case "packet"         ; return VK_PACKET;
  }

  return VkKeyScanA(str[0]);
}


save_bitmap_to_file :: (bitmapinfobytes: string, filepath: string) -> bool {

  stbi   :: #import "stb_image_write";
  String :: #import "String";
  Simp   :: #import "Simp";

  bitmap: Simp.Bitmap;
  bitmap_header: *BITMAPINFOHEADER = xx bitmapinfobytes.data;
  bitmap.width = bitmap_header.biWidth;
  bitmap.height = bitmap_header.biHeight;
  if bitmap_header.biBitCount == 24 then bitmap.format = .RGB8; else bitmap.format = .BGRA8;
  _size, _stride := Simp.get_image_size(bitmap.format, bitmap.width, bitmap.height);
  bitmap.stride = xx _stride;
  bitmap.data.count = _size;
  bitmap.data.data = bitmapinfobytes.data + size_of(BITMAPINFOHEADER);
  if bitmap_header.biCompression == BI_BITFIELDS then bitmap.data.data += 3 * 4/*bytes*/;

  stride := bitmap.stride;
  data   := bitmap.data.data;

  components: s32 = xx ifx bitmap.format == .RGB8 then 3 else 4;

  // stb_image_write expects RGBA, while CF_DIB stores BGRA.
  // change format from .BGRA8 to .RGBA8
  row_ptr := bitmap.data.data;
  for y: 0..bitmap.height-1 {
    pixel_ptr := row_ptr;
    for x: 0..bitmap.width-1 {
      // swap red and blue
      swap(*pixel_ptr[0], *pixel_ptr[2]);
      pixel_ptr += components;
    }
    row_ptr += bitmap.stride; // jump by stride, skipping padding
  }


  name      := temp_c_string(filepath);
  extension := String.path_extension(filepath);

  stbi.stbi_flip_vertically_on_write(1); // CF_DIB rows are bottom-up.
  if extension == {
    case "png";
      return stbi.stbi_write_png(name, bitmap.width, bitmap.height, components, data, stride) != 0;
    case "tga";
      return stbi.stbi_write_tga(name, bitmap.width, bitmap.height, components, data) != 0;
    case "bmp";
      return stbi.stbi_write_bmp(name, bitmap.width, bitmap.height, components, data) != 0;
    case "jpg";
      return stbi.stbi_write_jpg(name, bitmap.width, bitmap.height, components, data, quality=80) != 0;
    case;
      mylog("Bitmap extension", extension, "is not understood by this code.");
      return false;
  }
}

// set a file's created + modified time to a UTC unix timestamp (seconds)
// used to stamp saved-out images with their original copy time
set_file_time_to_utc :: (filepath: string, utc_seconds: int) {
  WINDOWS_TICK      :: 10_000_000;
  SEC_TO_UNIX_EPOCH :: 11644473600;
  ticks : u64 = (cast(u64)utc_seconds + SEC_TO_UNIX_EPOCH) * WINDOWS_TICK;

  ft: FILETIME;
  ft.dwLowDateTime  = cast(u32)(ticks & 0xFFFF_FFFF);
  ft.dwHighDateTime = cast(u32)(ticks >> 32);

  handle := CreateFileA(temp_c_string(filepath), GENERIC_WRITE, FILE_SHARE_READ | FILE_SHARE_WRITE, null, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, null);
  if handle == INVALID_HANDLE_VALUE then return;
  SetFileTime(handle, *ft, null, *ft); // creation, (access left alone), last-write
  CloseHandle(handle);
}

// Ask Windows to evict this process's unused resident pages. Allocations stay
// valid and are paged back in on demand when the window is opened again.
trim_process_working_set :: () {
  SetProcessWorkingSetSize(GetCurrentProcess(), 0xffff_ffff_ffff_ffff, 0xffff_ffff_ffff_ffff);
}
SetProcessWorkingSetSize :: (process: HANDLE, minimum: SIZE_T, maximum: SIZE_T) -> BOOL #foreign kernel32;

open_startup_key :: (access: REGSAM) -> HKEY {
  RUN_KEY :: "SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Run";
  key: HKEY;
  if RegOpenKeyExA(HKEY_CURRENT_USER, RUN_KEY, 0, access, *key) != ERROR_SUCCESS {
    log_error("Error opening registry key\n");
    return null;
  }
  return key;
}

add_to_startup :: ($app_name: string, app_path: string) -> bool {
  key := open_startup_key(KEY_ALL_ACCESS);
  if !key return false;
  defer RegCloseKey(key);

  app_path_with_backslash := replace(app_path, "/", "\\");
  app_path_with_backslash = tprint("\"%\"", app_path_with_backslash);
  if RegSetValueExA(key, app_name, 0, REG_SZ, cast(*u8) to_c_string(app_path_with_backslash,, allocator=temp), cast(DWORD)(app_path_with_backslash.count)) != ERROR_SUCCESS {
    log_error("Error setting registry value\n");
    return false;
  }

  log("Added to startup successfully\n");
  return true;
}


remove_from_startup :: ($app_name: string) -> bool {
  key := open_startup_key(KEY_ALL_ACCESS);
  if !key return false;
  defer RegCloseKey(key);

  if RegDeleteValueA(key, app_name) != ERROR_SUCCESS {
    log_error("Error deleting registry value\n");
    return false;
  }

  log("Removed from startup successfully\n");
  return true;
}

is_set_to_run_on_startup :: ($app_name: string) -> bool {
  key := open_startup_key(KEY_READ);
  if !key return false;
  defer RegCloseKey(key);

  buffer: [MAX_PATH]u8;
  buffer_size: DWORD = MAX_PATH;
  value_type: DWORD;
  result := RegQueryValueExA(key, app_name, null, *value_type, cast(*u8)buffer.data, *buffer_size);
  if result == ERROR_SUCCESS && value_type == REG_SZ {
    print("Application is set to run on startup\n");
    print("Startup command: %\n", to_string(buffer.data, buffer_size));
    return true;
  } else if result == ERROR_FILE_NOT_FOUND {
    print("Application is not set to run on startup\n");
    return false;
  } else {
    print("Error querying registry value\n");
    return false;
  }
}


// Simp's text shader uses only the atlas alpha. Draw color glyphs as inline
// images instead, keeping the usual text path for all other characters.
Emoji: struct {
  #import,file "modules/my_lru_cache.jai";
  #import "Windows_Utf8";
  Simp :: #import "Simp";
  FT :: #import "freetype";
  Unicode :: #import "Unicode";
  Win :: #import "Windows";

  FONT :: "seguiemj.ttf";
  available: bool;
  textures: LRU(int, Simp.Texture, 128, FREE_PROC=Simp.texture_destroy);

  // Reuse Uniscribe's font tables while the window is visible.
  dc: Win.HDC;
  selected_font, previous_font: Win.HGDIOBJ;
  script_cache: *void;

  clear :: () {
    lru_free(*Emoji.textures);
    if Emoji.script_cache ScriptFreeCache(*Emoji.script_cache);
    if Emoji.dc {
      Win.SelectObject(Emoji.dc, Emoji.previous_font);
      Win.DeleteObject(Emoji.selected_font);
      Win.DeleteDC(Emoji.dc);
      Emoji.dc = null;
    }
  }

  // Only ask Windows to shape composite emoji. Uniscribe gives us the
  // glyph index in the same Segoe UI Emoji face that FreeType rasterizes.
  usp10 :: #system_library "usp10";
  Script_Item :: struct { position: s32; analysis: u32; }
  ScriptItemize :: (text: *u16, count: s32, capacity: s32, control: *void, state: *void, items: *Script_Item, n: *s32) -> s32 #foreign usp10;
  ScriptShape :: (dc: Win.HDC, cache: **void, text: *u16, count: s32, capacity: s32, analysis: *u32, glyphs: *u16, clusters: *u16, attrs: *u16, n: *s32) -> s32 #foreign usp10;
  ScriptFreeCache :: (cache: **void) -> s32 #foreign usp10;

  shape :: (sequence: string) -> u32 {
    wide, ok, bytes := utf8_to_wide(sequence,, allocator=temp);
    if !ok || bytes > 64 return 0;
    items: [34] Script_Item;
    n: s32;
    if ScriptItemize(wide, bytes/2, items.count, null, null, items.data, *n) < 0 || n != 1 return 0;

    if !Emoji.dc {
      Emoji.dc = Win.CreateCompatibleDC(null);
      if !Emoji.dc return 0;
      Emoji.selected_font = xx CreateFontW(-18, 0, 0, 0, 400, 0, 0, 0, 1, 0, 0, 0, 0, utf8_to_wide("Segoe UI Emoji",, allocator=temp));
      Emoji.previous_font = Win.SelectObject(Emoji.dc, Emoji.selected_font);
      if !Emoji.previous_font {
        clear();
        return 0;
      }
    }
    glyphs, clusters, attrs: [64] u16;
    if ScriptShape(Emoji.dc, *Emoji.script_cache, wide, bytes/2, glyphs.count, *items[0].analysis, glyphs.data, clusters.data, attrs.data, *n) < 0 || n != 1 return 0;
    return glyphs[0];
  }

  lookup :: (s: string, code: u32, size: int, height: int) -> *Simp.Texture, int {
    if !Emoji.available return null, 0;
    // VS15 forces text; VS16 requests emoji. Include modifiers and joined
    // characters, but fall back to the first glyph if shaping fails.
    simple_end, end := size, size;
    joined, keycap: bool;
    while end < s.count && end < 64 {
      next, length, status := Unicode.character_utf8_to_utf32(s.data + end, s.count-end);
      if status != .CONVERSION_OK break;
      if end == size && next == 0xfe0e return null, 0;
      if end == size && next == 0xfe0f simple_end += length;
      if next == 0x20e3 keycap = true;
      skin_tone := next >= 0x1f3fb && next <= 0x1f3ff;
      if !joined && !skin_tone && next != 0x200d && next != 0xfe0f && next != 0x20e3 break;
      joined = next == 0x200d;
      end += length;
    }
    pictograph := (code >= 0x1f000 && code <= 0x1faff) || (code >= 0x2300 && code <= 0x2bff);
    if !pictograph && !keycap && (code < 128 || simple_end == size) return null, 0;

    font := Simp.get_font_at_size("C:/Windows/Fonts", FONT, height);
    if !font return null, 0;
    face := font.private1;
    index: u32;
    if end > simple_end && !joined index = shape(slice(s, 0, end));
    if !index {
      end = simple_end;
      index = FT.FT_Get_Char_Index(face, code);
    }
    if !index || index >= cast(u32)face.num_glyphs return null, 0;
    key := (height << 32) | index;
    cached := find_pointer(Emoji.textures, key);
    if cached return cached, end;

    bitmap := rasterize(face, index, height-2); // leave room between lines
    if !bitmap.width return null, 0;
    Simp.immediate_flush(); // upload/eviction can change the bound GL texture
    texture: Simp.Texture;
    if !Simp.texture_load_from_bitmap(*texture, *bitmap) return null, 0;
    return add(*Emoji.textures, key, texture), end;
  }

  rasterize :: (face: FT.FT_Face, index: u32, height: int) -> Simp.Bitmap {
    bitmap: Simp.Bitmap;
    // Simp shares the FreeType face across font sizes.
    if FT.FT_Set_Pixel_Sizes(face, 0, xx height) return bitmap;
    if FT.FT_Load_Glyph(face, index, FT.FT_LOAD_COLOR | FT.FT_LOAD_RENDER) return bitmap;
    src := face.glyph.bitmap;
    if src.pixel_mode != cast(u8)FT.FT_Pixel_Mode.BGRA || !src.width || !src.rows return bitmap;
    bitmap.width = xx src.width;
    bitmap.height = xx src.rows;
    bitmap.stride = bitmap.width * 4;
    bitmap.format = .RGBA8;
    bitmap.data = NewArray(bitmap.stride * bitmap.height, u8,, temp);
    // FreeType supplies premultiplied BGRA; Simp blends straight RGBA.
    for y: 0..bitmap.height-1 {
      for x: 0..bitmap.width-1 {
        p := src.buffer + y*src.pitch + x*4;
        a := cast(int)p[3];
        if !a continue;
        dest := bitmap.data.data + y*bitmap.stride + x*4;
        for c: 0..2 dest[c] = xx min(255, (cast(int)p[2-c]*255 + a/2)/a);
        dest[3] = p[3];
      }
    }
    return bitmap;
  }
}
