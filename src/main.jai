// load stuff
#load "stuff.jai";

// import functions
using,only(
  Mouse, compress, decompress, utc_to_time_ago, set_window_pos_to_mouse, send_paste,
  save_bitmap_to_file, set_file_time_to_utc, myregisterhotkey, add_to_startup, remove_from_startup, is_set_to_run_on_startup,
  trim_process_working_set
) Functions :: #import,file "functions.jai";

//
APP_NAME      :: "ClipMan";
VERSION       :: "v1.0.4";
CONFIG_PATH   :: "clipman.ini";

// default config
// used to create the default clipman.ini file
// once quickly overwitten by config_load, you can use this config variable to access user's settings
config: struct {
  window_width      := 1200;
  window_height     := 840;
  record_height     := 70;
  record_lines      := 3;
  transparency      := 90;
  streamer_mode     := 0; // for privacy. won't render clips unless you take an extra action. 0 to disable
  on_startup_open   := 1;
  large_text_clips  := 10000; // Delete Large Text Clips will only delete clips at least this large
  hotkey            := "alt+`";
  db_name           := "clipman.db";
  remember_password := "";
}

// these values are calculated based on the config data
// (this actual window_height may not be exactly the same as config.window_height)
window_width  : int; // defined by config_load
window_height : int; // defined by config_load
max_records   : int; // defined by config_load


render_dirty_info: struct {
  new_event: bool;
  hover_index: int; // Mouse movement is current state, not an event.
}


hwnd    : HWND;
visible := false;

main :: () {
  set_cwd_to_exe_location(); // ensures we read and write files next to the exe, whereever it is

  config_load(); // load the config first

  // create_window can't be hidden on creation. so, create a tiny dark window off-screen
    context.input_handler.window_proc = clipman_window_proc;
    hwnd = create_window(
      window_name          = #run interp("%{APP_NAME} %{VERSION}"),
      width                = 1,
      height               = 1,
      window_x             = -32000,
      window_y             = -32000,
      background_color_rgb = COLORS.to_3f(COLORS.DARK)
    );
    // Window_Creation shows windows unconditionally. Keep it hidden until
    // show_window has prepared a complete, privacy-safe first frame.
    ShowWindow(hwnd, SW_HIDE);
    SetWindowLongW(hwnd, GWL_STYLE, xx WS_POPUP);
    SetWindowLongW(hwnd, GWL_EXSTYLE, WS_EX_LAYERED | WS_EX_TOOLWINDOW);
    SetWindowPos(hwnd, null, 0, 0, xx window_width, xx window_height, SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE | SWP_FRAMECHANGED);
    set_window_pos_to_mouse(hwnd);

  // register our global show hide hotkey
  // todo it would probably be smarter to let them register the hotkey
  // by pressing it instead of typing its string name into config file
  myregisterhotkey(hwnd, 0, config.hotkey);

  // need this to receive clipboard copy events
  AddClipboardFormatListener(hwnd);

  // Leave OpenGL unloaded until the window opens; its driver owns nearly all idle memory.
  init_data();

  // create tray icon
  trayicon_create(tooltip=#run interp("%{APP_NAME} %{VERSION}"));
  // notify windows to remove our tray icon because it's too stupid to do this on its own
  defer trayicon_free();

  // Keep this after background initialization so hiding also trims startup pages.
  show_window(xx config.on_startup_open);

  // main game loop
  while true {

    update();

    if visible {
      render(); // called often, but only actually renders when state changes
      tfree();
    } else {
      clear_records(); // hidden windows do not need DB previews/image blobs
      tfree();
      trim_process_working_set();
      MsgWaitForMultipleObjectsEx(0, null, INFINITE, QS_ALLINPUT, MWMO_INPUTAVAILABLE); // blocks until copy or open event
    }

  }

}

// todo: ability to resize the window


search_input          : GetRect.Text_Input_State;

selected_index        : int;
selected_index_end    : int = -1;
scroll_offset         : int;

records               : [] DbRecord;
total_copy_count      : int;
total_wheel_delta     : int;

is_streamer_mode      : bool;
is_db_locked          : bool;
is_config_parse_error : bool;

order_by := "last_seen_at";

init_data :: () {
  init_db();

  records = NewArray(max_records, DbRecord);
  records.count = 0;

  GetRect.activate(*search_input);
}

ui_inited := false;
init_ui :: () {
  if ui_inited return;
  ui_inited = true;

  Simp.set_render_target(hwnd);
  init_font();
}


init_db :: (key: string = "") {
  is_db_locked = !db.open_and_unlock(config.db_name, key, config.remember_password);
  if is_db_locked then return;

  db.query(#string SQL
    CREATE TABLE IF NOT EXISTS copy (
       id INTEGER PRIMARY KEY,
       preview VARCHAR(255) NOT NULL,
       preview_hash INTEGER,
       full_text TEXT,
       first_seen_at UNSIGNED BIG INT NOT NULL,
       last_seen_at UNSIGNED BIG INT NOT NULL,
       type INTEGER NOT NULL DEFAULT 0,
       count INTEGER NOT NULL DEFAULT 0,
       bytecount INTEGER NOT NULL DEFAULT 0
    )
  SQL);

  db.query("CREATE INDEX IF NOT EXISTS index_last_seen_at ON copy (last_seen_at)");
  db.query("CREATE INDEX IF NOT EXISTS index_first_seen_at ON copy (first_seen_at)");
  db.query("CREATE INDEX IF NOT EXISTS index_type ON copy (type)");
  db.query("CREATE INDEX IF NOT EXISTS index_type_last_seen_at ON copy (type, last_seen_at DESC)");
  db.query("CREATE INDEX IF NOT EXISTS index_preview_hash ON copy (preview_hash)");
  db.query("CREATE INDEX IF NOT EXISTS index_bytecount ON copy (bytecount)");

  total_copy_count = db.select_int("select count(1) from copy");

  if total_copy_count == 0 {
    insert_into_db(#run interp(#string STR
      %{APP_NAME} %{VERSION} by farzher
      Alt + ` (backtick/tilde ~) to toggle
      Hover over the right half of this clip to expand it

      This is a clipboard manager that keeps a history of everything you copy
      Report any bugs to papa@papajohns.com
    STR));
  }
}

ignore_next_blur := false;
update :: () {
  update_window_events();
  if !events_this_frame.count return;
  render_dirty_info.new_event = true;

  previous_select_index := selected_index;
  previous_scroll_offset := scroll_offset;
  previous_search_string := copy_temporary_string(search_input.text); // GetRect edits its buffer in place

  prevent_update := false;

  for * event : events_this_frame {
    if event.type == .QUIT || event.key_code == .F5 then exit(0); // exit when you close the window or hit F5
    if event.type == .KEYBOARD && event.key_code == .F4 && event.alt_pressed then exit(0); // have to manually handle Alt+F4 because jai ignores it

    // handle search input
    GetRect.current_time = getms();
    if visible && event.key_code != .ARROW_UP && event.key_code != .ARROW_DOWN { // don't handle up/down arrow with getrect. it does some history navigation nonsense...
      GetRect.handle_event(*search_input, event.*);
    }

    event_type := cast,no_check(Clipman_Event_Type) event.type;
    if event_type == {


      case .KEYBOARD; if !event.key_pressed continue; // KEYDOWN

        if event.key_code == {

          // can use F1 keys to paste from that index
          // useful when copy pasting multiple things
          case .F1;                 do_submit_selected(0);
          case .F2;                 do_submit_selected(1);
          case .F3;                 do_submit_selected(2);
          case .F4;                 do_submit_selected(3);
          case .F5;                 do_submit_selected(4);
          case .F6;                 do_submit_selected(5);


          case .MOUSE_BUTTON_LEFT;  do_click();
          case .MOUSE_BUTTON_RIGHT; do_rightclick(*prevent_update);
          case .DELETE;             do_delete();
          case .TAB;                is_streamer_mode = false;

          // in keydown so it doesn't trigger after delete confirmation
          case .ENTER;              if is_db_locked then decryptdb(); else do_submit_selected();
          case .ESCAPE;             show_window(false);

          case .ARROW_UP;   selected_index -= 1;
          case .ARROW_DOWN; selected_index += 1;

          case .HOME;
            selected_index = 0;
            scroll_offset = 0;

          case .END;
            scroll_offset = total_copy_count-1;
            selected_index = 0;

          case .PAGE_UP;
            if selected_index > 0 {
              selected_index = 0;
            } else {
              scroll_offset -= max_records-1;
            }

          case .PAGE_DOWN;
            if selected_index < max_records-1 {
              selected_index = max_records-1;
            } else {
              scroll_offset += max_records-1;
            }

        }


      case .CLIP_COPY; on_copy();


      case .FOCUS_LOST;
        if ignore_next_blur {ignore_next_blur = false; continue;}
        show_window(false);
        GetRect.clear_text(*search_input);


      case .HOTKEY; // When the global hotkey is pressed, toggle the window.
        if !visible set_window_pos_to_mouse(hwnd);
        show_window(!visible);


      case .MOUSE_WHEEL; // mouse wheel scrolling
        SCROLL_SPEED :: 120; // my mouse scrolls at 120 per click. logitech g600
        total_wheel_delta += event.wheel_delta;
        while abs(total_wheel_delta) >= SCROLL_SPEED {
          scroll_offset     -= ifx total_wheel_delta > 0 then 1 else -1;
          total_wheel_delta += ifx total_wheel_delta > 0 then -SCROLL_SPEED else SCROLL_SPEED;
        }


      case .MY_TRAY;
        if event.utf32 == {

          case WM_LBUTTONUP; show_window(true);

          case WM_RBUTTONUP;
            run_on_startup := is_set_to_run_on_startup(APP_NAME);
            startup_label := ifx run_on_startup then "[✓] Run on Startup" else "Run on Startup";
            selection := popup_menu(.["Exit", startup_label, "Encrypt", "Save All Images", "Delete Images", "Delete Large Text Clips", "VACUUM DB", "Config / Settings", "Import from Ditto", "Open"]);

            if selection == {

              case "Run on Startup";
                add_to_startup(APP_NAME, get_application_launch_path());

              case "[✓] Run on Startup";
                remove_from_startup(APP_NAME);

              case "Exit"; exit(0);

              case "Open"; show_window(true);

              case "Config / Settings";
                ShellExecuteA(null, "open", CONFIG_PATH, null, null, SW_SHOW);

              case "Import from Ditto";
                if is_db_locked break;
                filepath := showinputbox("ditto.db filepath", ispassword=false);
                if filepath then import_from_ditto_db(copy_temporary_string(to_string(filepath)));

              case "Save All Images";
                if MessageBoxW(null, utf8_to_wide("Save all images to Downloads?"), utf8_to_wide("Save All Images"), MB_OKCANCEL | MB_TOPMOST) != IDOK break;
                System :: #import "System";
                username := System.get_username();
                folder := tprint("C:/Users/%/Downloads/clipman_%", username, getutcms());
                make_directory_if_it_does_not_exist(folder);
                rows := db.select(to_c_string(interp("select id, preview, type, first_seen_at from copy where type=? or type=?"),, temp), cast(int)COPY_TYPE.BITMAP, cast(int)COPY_TYPE.WEBP);
                saved := 0;
                for row: rows {
                  auto_release_temp(); // release this image's temp allocations before the next one
                  record: DbRecord;
                  record.id            = db.get_int(row, 0);
                  record.preview       = db.get_str(row, 1); // heap-allocated blob
                  defer free(record.preview);
                  record.type          = xx db.get_int(row, 2);
                  record.first_seen_at = db.get_int(row, 3);
                  bitmap := record_to_windows_bitmap(record); // temp-allocated; freed by the mark reset
                  filepath := tprint("%/clipman_%.png", folder, record.id);
                  if save_bitmap_to_file(bitmap, filepath) {
                    set_file_time_to_utc(filepath, record.first_seen_at); // stamp with original copy time
                    saved += 1;
                  }
                }
                MessageBoxW(null, utf8_to_wide(tprint("Saved % images to %", saved, folder)), utf8_to_wide("Save All Images"), MB_OK | MB_TOPMOST);

              case "Delete Images";
                if MessageBoxW(null, utf8_to_wide("Delete all images?"), utf8_to_wide("Delete Images"), MB_OKCANCEL | MB_TOPMOST) != IDOK break;
                db.query("DELETE FROM copy WHERE type=? or type=?", cast(int)COPY_TYPE.BITMAP, cast(int)COPY_TYPE.WEBP);
                db.query("VACUUM"); // this is slow

              case "Delete Large Text Clips";
                if MessageBoxW(null, utf8_to_wide("Delete all large text clips?"), utf8_to_wide("Delete Large Text Clips"), MB_OKCANCEL | MB_TOPMOST) != IDOK break;
                if config.large_text_clips {
                  db.query(#string SQL
                    DELETE FROM copy WHERE (type=? or type=?) AND bytecount > ?
                  SQL, cast(int)COPY_TYPE.TEXT, cast(int)COPY_TYPE.FILE, config.large_text_clips);
                  if visible update_records();
                }
                db.query("VACUUM"); // this is slow

              case "VACUUM DB"; db.query("VACUUM");

              case "Encrypt";
                if is_db_locked break; // db cannot be encrypted because it's currently locked

                cpassword := showinputbox("Enter a password");
                if cpassword == null then break;
                password := copy_temporary_string(to_string(cpassword));

                cconfirmpassword := showinputbox("Confirm password");
                if cconfirmpassword == null then break;
                confirmpassword := copy_temporary_string(to_string(cconfirmpassword));

                if confirmpassword != password then break;

                success := db.encrypt_with_password(config.db_name, password);
                is_db_locked = !success;

            }
        }
    }
  }


  if prevent_update then return;

  if previous_search_string != search_input.text {
    selected_index = 0;
    scroll_offset = 0;
  }

  // ensure indexes are in range, and if scroll_offset changes, need to re-query
  if previous_select_index != selected_index || previous_scroll_offset != scroll_offset {
    multiselecting(xx input_button_states[Key_Code.SHIFT]&.DOWN, index=previous_select_index);
    ensure_selection_in_range();
  }

  if visible && (previous_scroll_offset != scroll_offset || previous_search_string != search_input.text)
    update_records(keep_history = true);
}


render :: () {

  // if you're hovering over the right side of a record
  // hover_index will be the index of the record you're hovereing
  // this allows for a different view of the record based on your mouse pos
  hover_index: int = -1;
  {
    mouse := Mouse.pos(hwnd);
    is_mouse_in_window := !(mouse.x < 0 || mouse.x > window_width || mouse.y < 0 || mouse.y > window_height);
    is_mouse_in_right_half := is_mouse_in_window && mouse.x >= window_width/4;
    hover_index = ifx is_mouse_in_right_half then mouse.y/config.record_height else -1;
  }

  requests_finished := TextureCache.upload_completed_requests();

  // Keep rendering while the search text fades, plus one final frame to clear it.
  search_fade_active := getms() - search_input.last_keypress_time < 1000;

  // if nothing changed, just sleep, don't render anything. the pervious frame will still be shown.
  nothing_changed := render_dirty_info.hover_index == hover_index && !render_dirty_info.new_event && !requests_finished && !search_fade_active;
  if nothing_changed { sleep_milliseconds(1); return; }

  // Leave one frame dirty while fading so the first frame after it expires clears the text.
  render_dirty_info.new_event = search_fade_active;
  render_dirty_info.hover_index = hover_index;

  // Never rely on the previous back buffer being clear. In particular, swapping
  // while hidden can move an old, sensitive front buffer back here.
  Simp.clear_render_target(COLORS.DARK.x, COLORS.DARK.y, COLORS.DARK.z, 0);
  update_window_transparency(can_be_transparent=hover_index == -1);

  // Render records from bottom to top so expanded previews can cover later rows.
  i := records.count-1; while i >= 0 { defer i -= 1;
    record := records[i];

    render_record_background :: () #expand {

      background_color := COLORS.DARK;
      if is_selected(i) {
        background_color = COLORS.BLACK;
      } else if i%2==0 {
        background_color = COLORS.DARKER;
      }

      record_height := config.record_height;
      if !is_image(record) && hover_index == i {
        line_count := Strings.count(record.preview, "\n") + 1;
        if line_count > config.record_lines {
          record_height += (line_count - config.record_lines) * (config.record_height/config.record_lines);
        }
      }

      Simp.set_shader_for_color();
      Simp.immediate_quad(cast(float)0, window_height - cast(float)i*config.record_height, cast(float)window_width, window_height - cast(float)i*config.record_height-record_height, background_color);
    }
    render_record_background();

    render_metadata :: () #expand {
      if hover_index == i {
        metatext := utc_to_time_ago(record.first_seen_at);
        if order_by == "bytecount" {
          metatext = interp("bytecount = ${record.bytecount}; ${metatext}");
        }
        text_width := Simp.prepare_text(my_tiny_font, metatext);
        Simp.draw_prepared_text(my_tiny_font, window_width-text_width-10, window_height - i*config.record_height - config.record_height+12, COLORS.TEXT);
      }
    }
    render_metadata();


    render_lines_of_text_or_img :: () #expand {

      // if it's an img, or at least sometimes an img (ex imgur)
      if is_image(record) || (hover_index == i && can_fetch_img_from_text(record.preview)) {
        if is_streamer_mode return;

        x := cast(float)0;
        y := cast(float)window_height - i*config.record_height;

        // if hovering then fullscreen
        height := ifx hover_index == i then window_height - i*config.record_height else config.record_height;

        render_record_image(record, x, y, xx window_width, xx height);

        return;
      }

      color := COLORS.TEXT;
      if record.type == .FILE {
        color = COLORS.MUTED;
      }

      for line, line_count: Strings.line_split(record.preview) {
        if hover_index != i {
          if line_count >= config.record_lines then break;
        } else {
          if line_count >= MAX_LINE_COUNT then break;
        }

        if line.count > MAX_LINE_LEN then line.count = MAX_LINE_LEN;

        if search_input.text.count {
          text_x := 12;
          text_y := -12/2 + window_height - i*config.record_height - my_font.character_height*(line_count+1);
          for Strings.split(line, search_input.text, keep_separator=.AS_PREFIX, character_compare=Strings.ignore_case) {
            text := it;
            if it_index > 0 {
              matchingtext := it;
              matchingtext.count = search_input.text.count;
              text.data += search_input.text.count;
              text.count -= search_input.text.count;

              text_width := Simp.prepare_text(my_font, maybe_censor(matchingtext));
              Simp.draw_prepared_text(my_font, xx text_x, xx text_y, COLORS.RED);
              text_x += text_width;
            }

            text_width := Simp.prepare_text(my_font, maybe_censor(text));
            Simp.draw_prepared_text(my_font, xx text_x, xx text_y, color);
            text_x += text_width;
          }
        } else {
          Simp.prepare_text(my_font, maybe_censor(line));
          text_x := 12;
          text_y := -12/2 + window_height - i*config.record_height - my_font.character_height*(line_count+1);
          line_color := ifx selected_index == i then COLORS.RED else color;
          Simp.draw_prepared_text(my_font, xx text_x, xx text_y, line_color);
        }

      }
    }
    render_lines_of_text_or_img();
  }

  render_errors :: () #expand {
    if is_config_parse_error {
      for line, line_i: string.["CONFIG IS CORRUPT", #run interp("Fix or delete your %{CONFIG_PATH} file")] {
        text_width := Simp.prepare_text(my_font, line);
        Simp.draw_prepared_text(my_font, (window_width-text_width)/2, window_height - (my_font.character_height*(2+line_i)), COLORS.TEXT);
      }
    } else if is_db_locked {
      for line, line_i: string.["DATABASE IS ENCRYPTED", "Type your password and hit enter to decrypt"] {
        text_width := Simp.prepare_text(my_font, line);
        Simp.draw_prepared_text(my_font, (window_width-text_width)/2, window_height - (my_font.character_height*(2+line_i)), COLORS.TEXT);
      }
    } else if is_streamer_mode {
      for line, line_i: string.["STREAMER MODE ENABLED", "To view clips: Click anywhere or hit tab"] {
        text_width := Simp.prepare_text(my_font, line);
        Simp.draw_prepared_text(my_font, (window_width-text_width)/2, window_height - (my_font.character_height*(2+line_i)), COLORS.TEXT);
      }
    }
  }
  render_errors();


  render_search_string :: () #expand {
    ms := getms();
    if ms - search_input.last_keypress_time >= 1000 then return;

    text_width := Simp.prepare_text(my_big_font, maybe_censor(search_input.text));
    text_x := window_width/2 - text_width/2;
    text_y := window_height - 100;
    color := COLORS.RED;
    color.w = mapnumber(xx (ms - search_input.last_keypress_time), 1000, 0, 0, 1);
    Simp.draw_prepared_text(my_big_font, xx text_x, xx text_y, color);
  }
  render_search_string();


  render_scroll_bar :: () #expand {
    if scroll_offset > 0 && total_copy_count > 0 {
      max_scroll_offset := total_copy_count-max_records;
      scrollbar_width :: 10;
      min_scrollbar_height :: 32;
      scrollbar_height := mapnumber(xx max_scroll_offset, 0, 100, xx window_height, min_scrollbar_height);
      scrollbar_y := mapnumber(xx scroll_offset, 0, xx max_scroll_offset, xx window_height, min_scrollbar_height);

      Simp.set_shader_for_color();
      Simp.immediate_quad(cast(float) window_width-12, scrollbar_y, cast(float) window_width-12+scrollbar_width, scrollbar_y-scrollbar_height, COLORS.RED);
    }
  }
  render_scroll_bar();

  Simp.swap_buffers(hwnd);
  DwmFlush(); // simp opengl vsync burns 100% cpu without this
  Simp.update_window(hwnd);

  // Keep the back buffer safe too. show_window(false) will present this blank
  // buffer and then clear the other buffer before the window can be reopened.
  Simp.clear_render_target(COLORS.DARK.x, COLORS.DARK.y, COLORS.DARK.z, 0);
}

// First-page snapshots share one preview per clip until the window hides or the DB changes.
Search_Page :: struct { text: string; matches: []DbRecord; }
search_pages: [..]Search_Page;
Hash_Table :: #import "Hash_Table";
search_previews: Hash_Table.Table(int, string);
using_search_cache := false;

clear_records :: (keep_history := false) {
  if !using_search_cache for records free(it.preview);
  records.count = 0;
  using_search_cache = false;

  if keep_history || (!search_pages.count && !search_previews.count) return;
  for search_pages {
    free(it.text);
    array_free(it.matches);
  }
  array_reset(*search_pages);
  for_expansion :: Hash_Table.for_expansion;
  for search_previews free(it);
  Hash_Table.table_reset(*search_previews);
}

record_select :: "select id, preview, first_seen_at, type, bytecount, last_seen_at from copy";
search_order :: "ORDER BY last_seen_at DESC, id ASC";

append_records :: (rows: *sqlite.sqlite3_stmt) -> bool {
  if !rows return false;
  defer db.free(rows);
  status := sqlite.sqlite3_step(rows);
  while status == sqlite.SQLITE_ROW {
    records.count += 1;
    record := *records[records.count-1];
    record.id            = db.get_int(rows, 0);
    if using_search_cache {
      found, preview := Hash_Table.table_find(*search_previews, record.id);
      if !found {
        preview = db.get_str(rows, 1);
        Hash_Table.table_add(*search_previews, record.id, preview);
      }
      record.preview = preview;
    } else record.preview = db.get_str(rows, 1);
    record.first_seen_at = db.get_int(rows, 2);
    record.type          = xx db.get_int(rows, 3);
    record.bytecount     = db.get_int(rows, 4);
    record.last_seen_at  = db.get_int(rows, 5);
    status = sqlite.sqlite3_step(rows);
  }
  return status == sqlite.SQLITE_DONE;
}

filter_records :: (pattern: *u8) {
  kept := 0;
  for record: records {
    if sqlite.sqlite3_strlike(pattern, record.preview.data, 0) == 0 {
      records[kept] = record;
      kept += 1;
    }
  }
  records.count = kept;
}

search_records :: (text: string, prefix: string) -> bool {
  words := String.split(text, " ",, temp);
  cursor := "";
  if prefix.count {
    // Appending can only narrow the results. Resume after the old page,
    // breaking timestamp ties by ID, even if its last row is filtered out.
    if records.count == max_records {
      last := records[records.count-1];
      cursor = interp(" AND last_seen_at <= ${last.last_seen_at} AND (last_seen_at < ${last.last_seen_at} OR id > ${last.id})");
    }

    start := 0;
    for word: words {
      if word.count && start + word.count > prefix.count
        filter_records(temp_c_string(interp("%${word}%")));
      start += word.count + 1;
    }
    if !cursor.count || records.count == max_records return true;
  }

  conditions: [..]string;
  conditions.allocator = temp;
  for words if it.count array_add(*conditions, " AND preview LIKE ?");
  where := String.join(..conditions, "",, temp);
  sql := interp("${record_select} where type=?${cursor}${where} ${search_order} LIMIT ? OFFSET ?");
  rows := db.select(temp_c_string(sql), cast(int)COPY_TYPE.TEXT);
  if !rows return false;
  index := 2;
  for word: words if word.count {
    db.set_str(rows, index, interp("%${word}%"));
    index += 1;
  }
  db.set_int(rows, index, max_records - records.count);
  db.set_int(rows, index+1, scroll_offset);
  return append_records(rows);
}

update_records :: (keep_history := false) {
  defer ensure_selection_in_range();
  text := search_input.text;
  if text.count || (scroll_offset == 0 && order_by != "bytecount")
    order_by = "last_seen_at";

  clear_records(keep_history);
  if !text.count {
    sql := interp("${record_select} ORDER BY ${order_by} DESC LIMIT ? OFFSET ?");
    append_records(db.select(temp_c_string(sql), max_records, scroll_offset));
    return;
  }
  if String.starts_with(text, "id:") {
    id_str := String.slice(text, 3, text.count - 3);
    id := String.parse_int(*id_str);
    if id append_records(db.select(temp_c_string(interp("${record_select} where id=?")), id));
    return;
  }

  if scroll_offset {
    search_records(text, "");
    return;
  }

  // Keystrokes can arrive in batches. Reuse the longest known prefix, not just the last edit.
  using_search_cache = true;
  prefix: Search_Page;
  for page: search_pages {
    if page.text.count > prefix.text.count && String.starts_with(text, page.text) {
      prefix = page;
      if page.text.count == text.count break;
    }
  }
  for prefix.matches {
    records.count += 1;
    records[it_index] = it;
  }
  if prefix.text.count == text.count return;
  if search_records(text, prefix.text)
    array_add(*search_pages, Search_Page.{copy_string(text), array_copy(records)});
}

do_click :: () {
  if is_streamer_mode {is_streamer_mode = false; return; }

  mouse := Mouse.pos(hwnd);
  new_selected_index := mouse.y/config.record_height;
  if new_selected_index != selected_index {
    selected_index = new_selected_index;
    return;
  }

  do_submit_selected();
}
do_rightclick :: (prevent_update: *bool) {
  if is_streamer_mode {is_streamer_mode = false; return; }

  mouse := Mouse.pos(hwnd);

  // before the right click menu pops up, select the item they clicked on! and render that change!
    selected_index = mouse.y/config.record_height;
    if selected_index < 0 then return;
    if selected_index >= records.count then return;
    render();

  selection := popup_menu(.["Delete", "Context", "Save To Downloads", "Sort By Size"]);
  if selection == {

    case "Delete"; do_delete();

    case "Context";
      record := records[selected_index];

      order_by = "first_seen_at";

      scroll_offset = db.select_int("select count(1) from copy where first_seen_at > ?", record.first_seen_at);
      scroll_offset -= max_records/2;
      selected_index = max_records/2;
      GetRect.clear_text(*search_input);
      update_records();
      prevent_update.* = true;
      return;

    case "Sort By Size";
      order_by = "bytecount";
      update_records();

    case "Save To Downloads";
      record := records[selected_index];
      if record.type == {
        case .BITMAP; #through;
        case .WEBP;
          System :: #import "System";
          filepath := tprint("C:/Users/%/Downloads/clipman_%.png", System.get_username(), getutcms());
          success := save_bitmap_to_file(record_to_windows_bitmap(record), filepath);
          if success then set_file_time_to_utc(filepath, record.first_seen_at); // stamp with original copy time
          if !success  mylog("failed to save image");

        case; mylog("can only save bitmaps"); return;
      }

  }
}

do_delete :: () {
  first, last := selected_range();
  if first < 0 || last >= records.count return;

  ignore_next_blur = true;

  message := ifx multiselecting() interp("Are you sure you want to delete these #{selected_count()} clips?") else "Are you sure you want to delete this clip?";
  response := MessageBoxW(null, utf8_to_wide(message), utf8_to_wide("Delete Record"), MB_OKCANCEL | MB_TOPMOST);
  if response != IDOK then return;

  for selected_expansion {
    db.query("delete from copy where id = ?", records[it].id);
    total_copy_count -= 1;
  }

  update_records();

}

do_submit_selected :: (force_selection := -1) {
  if force_selection != -1 then selected_index = force_selection;

  if selected_index < 0 then return;
  if selected_index >= records.count then return;

  show_window(false);

  record := records[selected_index];

  if multiselecting() {
    push_tallocator();
    builder: String_Builder;
    initial_type := record.type;
    for selected_expansion {

      if records[it].type != initial_type {
        mylog("can't multipaste multiple types"); return;
      }

      if it_index != 0  append(*builder, "\n");

      if records[it].type == {
        case .BITMAP; mylog("can't multipaste bitmaps"); return;
        case .TEXT; append(*builder, records[it].preview);
        case .FILE; append(*builder, records[it].preview);
      }
    }
    record.preview = builder_to_string(*builder);
  }


  // Copy the selection to the clipboard, then paste it.
  if record.type == {

    case .TEXT;   if record.preview.count then os_clipboard_set_text(record.preview);

    case .BITMAP; if record.preview.count then os_clipboard_set_bitmap(hwnd, decompress(record.preview));
    case .WEBP  ; if record.preview.count then os_clipboard_set_bitmap(hwnd, record_to_windows_bitmap(record));

    case .FILE;
      push_tallocator();
      filesstr: string;
      for line: Strings.line_split(record.preview) {
        filesstr = String.join(filesstr, Strings.substring(line, Strings.first_index(line, " - ")+" - ".count), "\0");
      }
      if record.preview.count then os_clipboard_set_file(hwnd, filesstr);

  }
  send_paste();
}

decryptdb :: () {
  init_db(search_input.text);
  GetRect.clear_text(*search_input);
}

on_copy :: () {
  bmpinfobytes := os_clipboard_get_bitmap(hwnd);
  if bmpinfobytes.count {
    insert_into_db(bmpinfobytes, .BITMAP);
  } else {
    files := os_clipboard_get_file(hwnd);
    if files.count {
      for f, i: files {
        filename_start := String.find_index_from_right(f, #char "\\") + 1;
        files[i] = tprint("% - %", Strings.substring(f, xx filename_start), f);
      }

      insert_into_db(String.join(..files, separator="\n",, tallocator), .FILE);
    } else {
      clip_text := os_clipboard_get_text(); defer free(clip_text);
      if !clip_text.count return;
      insert_into_db(clip_text, .TEXT);
    }
  }

  if visible update_records();
}

ensure_selection_in_range :: () {
  if selected_index + scroll_offset >= total_copy_count {
    selected_index -= (selected_index + scroll_offset) - (total_copy_count-1);
  }

  if selected_index < 0 {
    scroll_offset += selected_index;
  } else if selected_index >= max_records {
    scroll_offset += selected_index - (max_records-1);
  }

       if selected_index < 0                 then selected_index = 0;
  else if selected_index >= records.count    then selected_index = records.count-1;

       if scroll_offset < 0                  then scroll_offset = 0;
  else if scroll_offset >= total_copy_count  then {scroll_offset = total_copy_count-1; selected_index = 0;}
}

// sharex screenshot sends 2 copy events, so this is called twice...
// also every time we paste a clip we copy it first, which would cause duplicates
// so we need to deduplicate clips
insert_into_db :: (_str: string, _copy_type: COPY_TYPE = .TEXT) {
  utc: int = xx getutc();

  str := _str; // to make it not immutable
  copy_type := _copy_type; // to make it not immutable
  if _copy_type == .BITMAP then str = compress(str);

  if _copy_type == .BITMAP {
    webpbytes := windows_bitmap_to_webp(_str, quality=90);
    if webpbytes.count < str.count {
      str = webpbytes;
      copy_type = .WEBP;
    }
  }

  // if this record has already been inserted, just update it instead of inserting a copy
  existing_record_id: int;
  hash: int;
  if _copy_type == .BITMAP {
    #import "Hash";
    hash = sdbm_hash(str.data, str.count);
    existing_record_id = db.select_int("select id from copy where type=? and preview_hash=? and preview=? limit 1", cast(int)copy_type, hash, str);
  } else {
    existing_record_id = db.select_int("select id from copy where type=? and preview=? limit 1", cast(int)copy_type, str);
  }

  if existing_record_id {
    db.query("UPDATE copy SET last_seen_at=?, count=count+1 where id=?", utc, existing_record_id);
  } else {
    if !db.query("INSERT INTO copy (preview, preview_hash, last_seen_at, first_seen_at, type, bytecount) VALUES (?, ?, ?, ?, ?, ?)", str, hash, utc, utc, cast(int)copy_type, str.count) then return;
    total_copy_count += 1;
  }

  // Cache the full-quality bitmap when WebP is stored in the database.
  if _copy_type == .BITMAP && copy_type == .WEBP {
    record_id := existing_record_id;
    if !record_id then record_id = db.select_int("select last_insert_rowid()");
    if record_id then write_entire_file_to_clipman_cache_temp_folder(interp("${record_id}"), compress(_str));
  }

  selected_index = 0;
  scroll_offset = 0;
}

import_from_ditto_db :: (ditto_filepath: string) {

  tmp_insert_into_db :: (str: string, first_seen_at: int, last_seen_at: int, copy_type: COPY_TYPE = .TEXT) -> success: bool {
    exists_id: int = db.select_int("select id from copy where preview = ? and type=? limit 1", str, cast(int)copy_type);

    if exists_id return false;

    if !db.query("INSERT INTO copy (preview, last_seen_at, first_seen_at, type) VALUES (?, ?, ?, ?)", str, last_seen_at, first_seen_at, cast(int)copy_type) {
      mylog("!success", first_seen_at);
      return false;
    }

    total_copy_count += 1;
    selected_index = 0;
    scroll_offset = 0;
    return true;
  }

  MAXIMUM_CLIP_LENGTH :: 10_000;

  defer if visible update_records();
  mylog("starting ditto import");

  ditto :: #import,file "modules/mysqlite3.jai"(id="ditto");
  for_expansion :: ditto.for_expansion; // gross

  #import "File_Utilities";
  if !file_exists(ditto_filepath) {
    mylog("ditto_filepath doesn't exist:", ditto_filepath);
    return;
  }

  err := ditto.open(temp_c_string(ditto_filepath));
  if err {
    mylog("failed to open ditto_filepath:", ditto_filepath);
    return;
  }
  defer ditto.close();

  for ditto.select("select ooData, lDate, lastPasteDate from Main join Data ON Data.lParentID=Main.lID where strClipBoardFormat=?", "CF_UNICODETEXT") {
    push_tallocator();
    auto_release_temp();

    ooData        := ditto.get_txt(it, 0);
    if ooData.count > MAXIMUM_CLIP_LENGTH  continue;

    first_seen_at := ditto.get_int(it, 1);
    last_seen_at  := ditto.get_int(it, 2);

    inserted := tmp_insert_into_db(ooData, first_seen_at, last_seen_at);
    if inserted mylog(ooData);
  }

  mylog("ditto import finished");
}


config_load :: () {
  using,only(read_entire_file) #import "File";

  // define these globals computed by the newly loaded config data
  defer {
    window_width  = config.window_width;
    window_height = config.record_height * (config.window_height/config.record_height);
    max_records   = cast(int) ceil(cast(float)window_height / config.record_height);
  }

  // config file doesn't exist. create it using the default config
  if !file_exists(CONFIG_PATH) {
    if !ini_write_file(CONFIG_PATH, config) is_config_parse_error = true;
    return;
  }

  // read/parse the config file into config
  file_data, read_success := read_entire_file(CONFIG_PATH);
  if !read_success {is_config_parse_error = true; return; }
  defer free(file_data);

  if !ini_parse_string(file_data, *config) is_config_parse_error = true;
}

COPY_TYPE      :: enum u8 {TEXT :: 0; FILE :: 1; BITMAP :: 2; WEBP :: 3;}

DbRecord       :: struct {id: int; preview: string; first_seen_at: int; last_seen_at: int; type: COPY_TYPE; bytecount: int; }

MAX_LINE_LEN   :: 200; // only for rendering performance
MAX_LINE_COUNT :: 60;  // only for rendering performance


// all the junk we depend on
// all the junk we depend on

#import "Basic";
#import,file "modules/mybasic.jai";
#import,file "modules/mywindows.jai";
#import,file "modules/myclipboard.jai";

sqlite :: #import,dir "modules/sqlcipher";
db :: #import,file "modules/mysqlite3.jai";
for_expansion :: db.for_expansion; // this is gross

COLORS :: #import,dir "modules/colors";

Simp :: #import "Simp";

using,only(ceil,abs) Math :: #import "Math";

GetRect :: #import "GetRect";

#import "Input";
#import "Window_Creation";
#import "Windows_Utf8";

String        :: #import "String";
Strings       :: #import,dir "modules/jai-string/Strings";
for_expansion :: Strings.for_expansion; // this is gross
