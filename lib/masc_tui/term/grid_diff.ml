module Raw = Cell_grid.Raw
module Ba1 = Bigarray.Array1

type t = {
  shown : Cell_grid.t;
  next : Cell_grid.t;
  shown_glyphs : Raw.int_buf;
  next_glyphs : Raw.int_buf;
  shown_styles : Raw.int_buf;
  next_styles : Raw.int_buf;
  cols : int;
  cells : int;
  plain : bool;
      (* No cell of either grid keeps text or a link outside its two numbers. *)
}

let between ~shown ~next =
  {
    shown;
    next;
    shown_glyphs = Raw.glyphs shown;
    next_glyphs = Raw.glyphs next;
    shown_styles = Raw.styles shown;
    next_styles = Raw.styles next;
    cols = Cell_grid.cols next;
    cells = Cell_grid.cols next * Cell_grid.rows next;
    plain =
      not
        (Raw.has_extra_utf8 shown || Raw.has_extra_utf8 next
         || Raw.has_links shown || Raw.has_links next);
  }

(* Read once: through [Cell_grid.Raw] they would be loaded again for every
   cell. *)
let glyph_extra_flag = Raw.glyph_extra_flag
let style_has_link_bit = Raw.style_has_link_bit

let extra_text_differs t idx =
  not (String.equal (Raw.extra_utf8_at t.shown idx) (Raw.extra_utf8_at t.next idx))

let link_differs t idx =
  let shown = Raw.link_id_at t.shown idx in
  let next = Raw.link_id_at t.next idx in
  shown <> next
  || not
       (Option.equal String.equal
          (Cell_grid.hyperlink_uri t.shown shown)
          (Cell_grid.hyperlink_uri t.next next))

let[@inline] differs t idx =
  let glyph = Ba1.unsafe_get t.shown_glyphs idx in
  let style = Ba1.unsafe_get t.shown_styles idx in
  glyph <> Ba1.unsafe_get t.next_glyphs idx
  || style <> Ba1.unsafe_get t.next_styles idx
  || (not t.plain)
     && ((glyph land glyph_extra_flag <> 0 && extra_text_differs t idx)
         || (style land style_has_link_bit <> 0 && link_differs t idx))

(* Four cells a step. On 10,000 equal cells this took 7 to 10 us, and one cell
   a step 11 to 13 us (Apple M3 Max). *)
let rec next_plain (f_glyphs : Raw.int_buf) (b_glyphs : Raw.int_buf)
    (f_styles : Raw.int_buf) (b_styles : Raw.int_buf) idx n =
  if idx + 4 <= n then
    if
      Ba1.unsafe_get f_glyphs idx <> Ba1.unsafe_get b_glyphs idx
      || Ba1.unsafe_get f_styles idx <> Ba1.unsafe_get b_styles idx
    then idx
    else if
      Ba1.unsafe_get f_glyphs (idx + 1) <> Ba1.unsafe_get b_glyphs (idx + 1)
      || Ba1.unsafe_get f_styles (idx + 1) <> Ba1.unsafe_get b_styles (idx + 1)
    then idx + 1
    else if
      Ba1.unsafe_get f_glyphs (idx + 2) <> Ba1.unsafe_get b_glyphs (idx + 2)
      || Ba1.unsafe_get f_styles (idx + 2) <> Ba1.unsafe_get b_styles (idx + 2)
    then idx + 2
    else if
      Ba1.unsafe_get f_glyphs (idx + 3) <> Ba1.unsafe_get b_glyphs (idx + 3)
      || Ba1.unsafe_get f_styles (idx + 3) <> Ba1.unsafe_get b_styles (idx + 3)
    then idx + 3
    else next_plain f_glyphs b_glyphs f_styles b_styles (idx + 4) n
  else if idx >= n then -1
  else if
    Ba1.unsafe_get f_glyphs idx = Ba1.unsafe_get b_glyphs idx
    && Ba1.unsafe_get f_styles idx = Ba1.unsafe_get b_styles idx
  then next_plain f_glyphs b_glyphs f_styles b_styles (idx + 1) n
  else idx

let rec next_with_text t idx =
  if idx >= t.cells then -1
  else if differs t idx then idx
  else next_with_text t (idx + 1)

let next_change t idx =
  if t.plain then
    next_plain t.shown_glyphs t.next_glyphs t.shown_styles t.next_styles idx
      t.cells
  else next_with_text t idx

let mark_wide_glyphs t ~(marks : bool array) ~row_start ~first =
  for col = first to t.cols - 1 do
    if marks.(col) then begin
      let glyph = Ba1.unsafe_get t.next_glyphs (row_start + col) in
      if glyph = Raw.glyph_continuation && col > 0 then marks.(col - 1) <- true
      else if glyph >= Raw.glyph_wide_min && col + 1 < t.cols then
        marks.(col + 1) <- true
    end
  done

let mark_row t ~marks ~row ~first =
  let row_start = row * t.cols in
  Array.fill marks 0 first false;
  let changed = ref 0 in
  for col = first to t.cols - 1 do
    let mark = differs t (row_start + col) in
    marks.(col) <- mark;
    if mark then incr changed
  done;
  if (Raw.row_has_wide t.next).(row) then
    mark_wide_glyphs t ~marks ~row_start ~first;
  !changed
