module Clock = Masc_tui_core.Clock
module Raw = Cell_grid.Raw
module Ba1 = Bigarray.Array1

type capabilities = {
  synchronized_output : bool;
  color_depth : Color.depth;
  braille_safe : bool;
  unicode_blocks : bool;
  osc8_hyperlinks : bool;
  osc52_clipboard : bool;
  kitty_keyboard : bool;
  graphics : Probe.graphics_reply option;
  cell_pixels : (int * int) option;
}

type cursor_shape =
  | Block
  | Bar
  | Underline

type cursor = {
  x : int;
  y : int;
  visible : bool;
  shape : cursor_shape;
}

type diff_stats = {
  dirty_cells : int;
  dirty_runs : int;
  bytes_emitted : int;
  diff_us : int;
  full_repaint : bool;
}

let default_capabilities =
  {
    synchronized_output = true;
    color_depth = Color.Truecolor;
    braille_safe = true;
    unicode_blocks = true;
    osc8_hyperlinks = true;
    osc52_clipboard = true;
    kitty_keyboard = true;
    graphics = None;
    cell_pixels = None;
  }

let apply_probe_observation (obs : Probe.observation) (caps : capabilities) =
  let graphics =
    match obs.graphics with
    | Some _ as g -> g
    | None -> caps.graphics
  in
  let cell_pixels =
    match obs.cell_pixels with
    | Some _ as px -> px
    | None -> caps.cell_pixels
  in
  { caps with graphics; cell_pixels }

let hidden_cursor = { x = 0; y = 0; visible = false; shape = Block }

let cursor_shape_equal a b =
  match a, b with
  | Block, Block | Bar, Bar | Underline, Underline -> true
  | Block, (Bar | Underline)
  | Bar, (Block | Underline)
  | Underline, (Block | Bar) ->
      false

let cursor_equal a b =
  Int.equal a.x b.x
  && Int.equal a.y b.y
  && Bool.equal a.visible b.visible
  && cursor_shape_equal a.shape b.shape

type t = {
  mutable front : Cell_grid.t;
  mutable back : Cell_grid.t;
  mutable caps : capabilities;
  mutable force_full : bool;
  mutable last_cursor : cursor option;
  mutable marks : bool array;
      (* The columns of one row that have to be printed. *)
  buf : Buffer.t;
}

let initial_buffer_bytes = 65_536

(* Up to this many unchanged cells between two changed ones are printed again:
   it takes no more bytes than moving the cursor over them. *)
let run_bridge_max_clean = 3

let create ~cols ~rows ~capabilities =
  let cols = Int.max 0 cols in
  let rows = Int.max 0 rows in
  {
    front = Cell_grid.create ~cols ~rows;
    back = Cell_grid.create ~cols ~rows;
    caps = capabilities;
    force_full = true;
    last_cursor = None;
    marks = Array.make cols false;
    buf = Buffer.create initial_buffer_bytes;
  }

let color_depth_equal a b =
  match a, b with
  | Color.Truecolor, Color.Truecolor
  | Color.Ansi256, Color.Ansi256
  | Color.Ansi16, Color.Ansi16 ->
      true
  | Color.Truecolor, (Color.Ansi256 | Color.Ansi16)
  | Color.Ansi256, (Color.Truecolor | Color.Ansi16)
  | Color.Ansi16, (Color.Truecolor | Color.Ansi256) ->
      false

let cell_caps_equal a b =
  color_depth_equal a.color_depth b.color_depth
  && Bool.equal a.braille_safe b.braille_safe
  && Bool.equal a.unicode_blocks b.unicode_blocks
  && Bool.equal a.osc8_hyperlinks b.osc8_hyperlinks

let capabilities t = t.caps

let set_capabilities t caps =
  let prev = t.caps in
  t.caps <- caps;
  if not (cell_caps_equal prev caps) then t.force_full <- true

let back_grid t = t.back
let front_grid t = t.front

let resize t ~cols ~rows =
  let cols = Int.max 0 cols in
  let rows = Int.max 0 rows in
  t.front <- Cell_grid.create ~cols ~rows;
  t.back <- Cell_grid.create ~cols ~rows;
  t.marks <- Array.make cols false;
  t.force_full <- true;
  t.last_cursor <- None

let invalidate t = t.force_full <- true

let invalidate_rect t (rect : Masc_tui_core.Rect.t) =
  if not t.force_full then begin
    let cols = Cell_grid.cols t.front in
    let rows = Cell_grid.rows t.front in
    let x0 = Int.max 0 rect.x in
    let y0 = Int.max 0 rect.y in
    let x1 = Int.min cols (rect.x + Int.max 0 rect.w) in
    let y1 = Int.min rows (rect.y + Int.max 0 rect.h) in
    if x0 < x1 && y0 < y1 then begin
      let styles = Raw.styles t.front in
      let sentinel = Raw.style_dirty_sentinel in
      for y = y0 to y1 - 1 do
        let base = y * cols in
        for x = x0 to x1 - 1 do
          Ba1.unsafe_set styles (base + x) sentinel
        done
      done
    end
  end

(* {1 Rows} *)

let print_whole_row writer ~row ~cols =
  let blank = Cell_writer.blank_from writer ~row in
  if blank > 0 then Cell_writer.print_run writer ~row ~first:0 ~last:(blank - 1);
  if blank < cols then Cell_writer.clear_from writer ~row blank

let rec any_marked (marks : bool array) col =
  col < Array.length marks && (marks.(col) || any_marked marks (col + 1))

(* The last marked column of the run that [last] is in. *)
let rec run_end (marks : bool array) ~limit ~last col =
  if col >= limit || col - last > run_bridge_max_clean + 1 then last
  else run_end marks ~limit ~last:(if marks.(col) then col else last) (col + 1)

let rec print_marked writer (marks : bool array) ~row ~limit col =
  if col < limit then
    if marks.(col) then begin
      let last = run_end marks ~limit ~last:col (col + 1) in
      Cell_writer.print_run writer ~row ~first:col ~last;
      print_marked writer marks ~row ~limit (last + 1)
    end
    else print_marked writer marks ~row ~limit (col + 1)

let print_marked_row writer marks ~row =
  let blank = Cell_writer.blank_from writer ~row in
  if any_marked marks blank then begin
    print_marked writer marks ~row ~limit:blank 0;
    Cell_writer.clear_from writer ~row blank
  end
  else print_marked writer marks ~row ~limit:(Array.length marks) 0

(* Prints every row that has a change, from the first changed cell on, and
   returns how many cells changed. *)
let print_changes writer diff marks first_change =
  let cols = Array.length marks in
  let rec from cell changed =
    if cell < 0 then changed
    else begin
      let row = cell / cols in
      let row_start = row * cols in
      let in_row =
        Grid_diff.mark_row diff ~marks ~row ~first:(cell - row_start)
      in
      print_marked_row writer marks ~row;
      from (Grid_diff.next_change diff (row_start + cols)) (changed + in_row)
    end
  in
  from first_change 0

(* {1 A frame} *)

let shows_shape shape = function
  | Some shown -> shown.visible && cursor_shape_equal shown.shape shape
  | None -> false

let show_cursor buf grid ~set_shape cursor =
  if set_shape then
    Buffer.add_string buf
      (match cursor.shape with
       | Block -> "\x1b[2 q"
       | Underline -> "\x1b[4 q"
       | Bar -> "\x1b[6 q");
  let within size at = Int.max 0 (Int.min (size - 1) at) in
  Cell_writer.add_cursor_position buf
    ~row:(within (Cell_grid.rows grid) cursor.y)
    ~col:(within (Cell_grid.cols grid) cursor.x);
  Buffer.add_string buf "\x1b[?25h"

(* The bytes of one frame, in [t.buf]. Auto-wrap is off while cells are
   printed, so the last column does not scroll the screen. *)
let write_frame (t : t) diff ~first_change ~pre_bytes ~post_bytes ~cursor =
  let { buf; back = grid; caps; force_full = full_repaint; last_cursor; _ } = t in
  let cols = Cell_grid.cols grid in
  let rows = Cell_grid.rows grid in
  let cursor_is_hidden =
    match last_cursor with Some shown -> not shown.visible | None -> false
  in
  Buffer.clear buf;
  if caps.synchronized_output then Buffer.add_string buf "\x1b[?2026h";
  if full_repaint || not cursor_is_hidden then Buffer.add_string buf "\x1b[?25l";
  Buffer.add_string buf "\x1b[?7l";
  Buffer.add_string buf pre_bytes;
  if full_repaint then Buffer.add_string buf "\x1b[0m";
  let writer =
    Cell_writer.create ~color_depth:caps.color_depth
      ~braille_safe:caps.braille_safe ~hyperlinks:caps.osc8_hyperlinks buf grid
  in
  let dirty_cells =
    if full_repaint then begin
      for row = 0 to rows - 1 do
        print_whole_row writer ~row ~cols
      done;
      cols * rows
    end
    else print_changes writer diff t.marks first_change
  in
  Cell_writer.finish writer;
  Buffer.add_string buf "\x1b[?7h";
  Buffer.add_string buf post_bytes;
  if cursor.visible then
    show_cursor buf grid cursor
      ~set_shape:(full_repaint || not (shows_shape cursor.shape last_cursor));
  if caps.synchronized_output then Buffer.add_string buf "\x1b[?2026l";
  {
    dirty_cells;
    dirty_runs = Cell_writer.runs writer;
    bytes_emitted = Buffer.length buf;
    diff_us = 0;
    full_repaint;
  }

let nothing_sent =
  {
    dirty_cells = 0;
    dirty_runs = 0;
    bytes_emitted = 0;
    diff_us = 0;
    full_repaint = false;
  }

let present_back ?(pre_bytes = "") ?post_bytes (t : t) ~cursor ~write =
  let started = Clock.Mono.now () in
  let full_repaint = t.force_full in
  let post_bytes =
    match post_bytes with None -> "" | Some bytes -> bytes ~full_repaint
  in
  let diff = Grid_diff.between ~shown:t.front ~next:t.back in
  let first_change =
    if full_repaint then 0 else Grid_diff.next_change diff 0
  in
  let same_cursor = Option.equal cursor_equal t.last_cursor (Some cursor) in
  let stats =
    if
      first_change < 0 && same_cursor
      && String.equal pre_bytes "" && String.equal post_bytes ""
    then nothing_sent
    else begin
      let stats =
        write_frame t diff ~first_change ~pre_bytes ~post_bytes ~cursor
      in
      write (Buffer.contents t.buf);
      t.force_full <- false;
      t.last_cursor <- Some cursor;
      stats
    end
  in
  let shown = t.front in
  t.front <- t.back;
  t.back <- shown;
  { stats with
    diff_us =
      Int.max 0 (Clock.Mono.us_since (Clock.Mono.now ()) ~since:started)
  }
