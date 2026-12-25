module Raw = Cell_grid.Raw
module Ba1 = Bigarray.Array1

(* The [pen_] fields are what the terminal is set to. Colors, attributes and
   links are packed as {!Cell_grid} packs them, colors after the terminal's
   depth is applied. *)
type t = {
  buf : Buffer.t;
  grid : Cell_grid.t;
  glyphs : Raw.int_buf;
  styles : Raw.int_buf;
  cols : int;
  color_depth : Color.depth;
  braille_safe : bool;
  hyperlinks : bool;
  mutable pen_x : int;
  mutable pen_y : int;
  mutable pen_fg : int;
  mutable pen_bg : int;
  mutable pen_attrs : int;
  mutable pen_link : int;
  mutable pen_style : int;
      (* The style of the cell printed last: a cell with the same one needs no
         comparison. [unknown] when the parts have to be compared. *)
  mutable runs : int;
}

let unknown = -1

(* Read once: through [Cell_grid.Raw] they would be loaded again for every
   cell. *)
let glyph_empty = Raw.glyph_empty
let glyph_continuation = Raw.glyph_continuation
let glyph_extra_flag = Raw.glyph_extra_flag

let create ~color_depth ~braille_safe ~hyperlinks buf grid =
  {
    buf;
    grid;
    glyphs = Raw.glyphs grid;
    styles = Raw.styles grid;
    cols = Cell_grid.cols grid;
    color_depth;
    braille_safe;
    hyperlinks;
    pen_x = unknown;
    pen_y = unknown;
    pen_fg = 0;
    pen_bg = 0;
    pen_attrs = 0;
    pen_link = 0;
    pen_style = unknown;
    runs = 0;
  }

let runs t = t.runs

(* {1 Escape sequences} *)

let int_str_lut = Array.init 256 Int.to_string

let[@inline] add_int buf n =
  if n >= 0 && n < 256 then
    Buffer.add_string buf (Array.unsafe_get int_str_lut n)
  else Buffer.add_string buf (Int.to_string n)

let add_cursor_position buf ~row ~col =
  Buffer.add_string buf "\x1b[";
  add_int buf (row + 1);
  Buffer.add_char buf ';';
  add_int buf (col + 1);
  Buffer.add_char buf 'H'

let[@inline] at_depth depth packed =
  match depth with
  | Color.Truecolor -> packed
  | Color.Ansi256 ->
      if packed lsr 24 = 3 then
        (2 lsl 24) lor Color.rgb_to_ansi256 (packed land 0xFFFFFF)
      else packed
  | Color.Ansi16 ->
      let tag = packed lsr 24 in
      if tag = 3 then
        (1 lsl 24) lor Color.rgb_to_ansi16 (packed land 0xFFFFFF)
      else if tag = 2 then
        let idx = packed land 0xFFFFFF in
        if idx < 16 then (1 lsl 24) lor idx
        else (1 lsl 24) lor Color.rgb_to_ansi16 (Color.ansi256_to_rgb idx)
      else packed

(* How the color of the text, or of the background, is set. [ansi] and [bright]
   are the codes of the first of eight colors. *)
type ground = {
  default : string;
  ansi : int;
  bright : int;
  indexed : string;
  rgb : string;
}

let text =
  {
    default = "\x1b[39m";
    ansi = 30;
    bright = 90;
    indexed = "\x1b[38;5;";
    rgb = "\x1b[38;2;";
  }

let background =
  {
    default = "\x1b[49m";
    ansi = 40;
    bright = 100;
    indexed = "\x1b[48;5;";
    rgb = "\x1b[48;2;";
  }

let add_color buf ground packed =
  let value = packed land 0xFFFFFF in
  match packed lsr 24 with
  | 0 -> Buffer.add_string buf ground.default
  | 1 ->
      Buffer.add_string buf "\x1b[";
      add_int buf
        (if value < 8 then ground.ansi + value else ground.bright + value - 8);
      Buffer.add_char buf 'm'
  | 2 ->
      Buffer.add_string buf ground.indexed;
      add_int buf value;
      Buffer.add_char buf 'm'
  | _ ->
      Buffer.add_string buf ground.rgb;
      add_int buf (value lsr 16);
      Buffer.add_char buf ';';
      add_int buf ((value lsr 8) land 0xFF);
      Buffer.add_char buf ';';
      add_int buf (value land 0xFF);
      Buffer.add_char buf 'm'

(* Bits 0 to 4 are bold, italic, underline, reverse and strike. There is no bit
   for SGR dim, so it is never sent. *)
let add_attrs buf bits =
  if bits land 1 <> 0 then Buffer.add_string buf "\x1b[1m";
  if bits land 2 <> 0 then Buffer.add_string buf "\x1b[3m";
  if bits land 4 <> 0 then Buffer.add_string buf "\x1b[4m";
  if bits land 8 <> 0 then Buffer.add_string buf "\x1b[7m";
  if bits land 16 <> 0 then Buffer.add_string buf "\x1b[9m"

(* {1 The pen} *)

let move_to t ~row ~col =
  if t.pen_y <> row || t.pen_x <> col then begin
    add_cursor_position t.buf ~row ~col;
    t.pen_y <- row;
    t.pen_x <- col
  end

let default_style t =
  Buffer.add_string t.buf "\x1b[0m";
  t.pen_fg <- 0;
  t.pen_bg <- 0;
  t.pen_attrs <- 0;
  t.pen_style <- unknown

(* An attribute is taken away by going back to the default style. *)
let set_attrs t attrs =
  if t.pen_attrs land lnot attrs <> 0 then default_style t;
  add_attrs t.buf (attrs land lnot t.pen_attrs);
  t.pen_attrs <- attrs

let set_link t link =
  if t.pen_link <> link then begin
    Buffer.add_string t.buf "\x1b]8;;";
    Option.iter (Buffer.add_string t.buf) (Cell_grid.hyperlink_uri t.grid link);
    Buffer.add_string t.buf "\x1b\\";
    t.pen_link <- link
  end

let set_style t style idx =
  let has_link = style land Raw.style_has_link_bit <> 0 in
  let fg = at_depth t.color_depth (style land 0x3FF_FFFF) in
  let bg = at_depth t.color_depth ((style lsr 26) land 0x3FF_FFFF) in
  set_attrs t ((style lsr 52) land 0x1F);
  if t.pen_fg <> fg then begin
    add_color t.buf text fg;
    t.pen_fg <- fg
  end;
  if t.pen_bg <> bg then begin
    add_color t.buf background bg;
    t.pen_bg <- bg
  end;
  set_link t (if t.hyperlinks && has_link then Raw.link_id_at t.grid idx else 0);
  (* The style says that a cell has a link, not which one. *)
  t.pen_style <- (if has_link then unknown else style)

let ascii_of_braille mask =
  let rec dots mask = if mask = 0 then 0 else (mask land 1) + dots (mask lsr 1) in
  match dots mask with
  | 0 -> ' '
  | 1 | 2 -> '.'
  | 3 | 4 -> ':'
  | 5 | 6 -> '='
  | _ -> '#'

(* Prints one glyph and returns how many columns it took. *)
let[@inline] print_glyph t glyph idx =
  if glyph = glyph_empty then begin
    Buffer.add_char t.buf ' ';
    1
  end
  else if glyph < 0x100 then begin
    Buffer.add_char t.buf (Char.unsafe_chr glyph);
    1
  end
  else if glyph < 0x200 then begin
    let mask = glyph land 0xFF in
    if t.braille_safe then
      Buffer.add_string t.buf (Array.unsafe_get Cell_grid.braille_lut mask)
    else Buffer.add_char t.buf (ascii_of_braille mask);
    1
  end
  else begin
    if glyph land glyph_extra_flag = 0 then
      Buffer.add_utf_8_uchar t.buf (Uchar.unsafe_of_int (glyph land 0x1FFFFF))
    else Buffer.add_string t.buf (Raw.extra_utf8_at t.grid idx);
    glyph lsr 24
  end

(* {1 Rows} *)

let print_run t ~row ~first ~last =
  move_to t ~row ~col:first;
  t.runs <- t.runs + 1;
  let { glyphs; styles; _ } = t in
  let row_start = row * t.cols in
  let x = ref first in
  for idx = row_start + first to row_start + last do
    let glyph = Ba1.unsafe_get glyphs idx in
    (* The second cell of a wide glyph was printed with the first. *)
    if glyph <> glyph_continuation then begin
      let style = Ba1.unsafe_get styles idx in
      if style <> t.pen_style then set_style t style idx;
      x := !x + print_glyph t glyph idx
    end
  done;
  t.pen_x <- !x

let rec blank_until t row_start col =
  let idx = row_start + col - 1 in
  if
    col > 0
    && Ba1.unsafe_get t.glyphs idx = glyph_empty
    && Ba1.unsafe_get t.styles idx land Raw.style_el0_forbidden_mask = 0
  then blank_until t row_start (col - 1)
  else col

let blank_from t ~row = blank_until t (row * t.cols) t.cols

(* An erased cell takes the background the terminal is set to. *)
let clear_from t ~row col =
  move_to t ~row ~col;
  set_link t 0;
  if t.pen_bg <> 0 || t.pen_attrs <> 0 then default_style t;
  Buffer.add_string t.buf "\x1b[K";
  t.runs <- t.runs + 1;
  t.pen_x <- t.cols

let finish t =
  set_link t 0;
  default_style t
