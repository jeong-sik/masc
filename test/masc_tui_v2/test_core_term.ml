open Masc_tui_core
open Masc_tui_term

let string_contains ~needle haystack =
  let nlen = String.length needle in
  let hlen = String.length haystack in
  if nlen = 0 then true
  else if nlen > hlen then false
  else
    let rec scan i =
      if i + nlen > hlen then false
      else if String.sub haystack i nlen = needle then true
      else scan (i + 1)
    in
    scan 0

(* ---- (a) Wide CJK overwrite safety, control stripping, and Glyph widths ---- *)
let test_wide_cjk_overwrite () =
  let grid = Cell_grid.create ~cols:8 ~rows:2 in
  let st = Style.default in
  (* Draw right border at col 7 *)
  Cell_grid.put_glyph grid ~x:7 ~y:0 ~style:st Glyph.Box_v;
  (* Draw 3 Korean wide chars across cols 0..5 ("가나다") *)
  let advanced = Cell_grid.put_text grid ~x:0 ~y:0 ~style:st "가나다" in
  Alcotest.(check int) "korean advanced 6 cols" 6 advanced;
  Alcotest.(check bool) "col 0 is 가" true
    (Cell_grid.glyph_equal (Cell_grid.get grid ~x:0 ~y:0).glyph (Cell_grid.Utf8 "가"));
  Alcotest.(check bool) "col 1 is Continuation" true
    (Cell_grid.glyph_equal (Cell_grid.get grid ~x:1 ~y:0).glyph Cell_grid.Continuation);
  Alcotest.(check int) "col 0 width 2" 2 (Cell_grid.get grid ~x:0 ~y:0).width;
  Alcotest.(check int) "col 1 width 0" 0 (Cell_grid.get grid ~x:1 ~y:0).width;

  (* Overwrite lead half at col 2 ('나') with ASCII 'X': col 3 must blank! *)
  Cell_grid.put_ascii grid ~x:2 ~y:0 ~style:st 'X';
  Alcotest.(check bool) "col 2 is X" true
    (Cell_grid.glyph_equal (Cell_grid.get grid ~x:2 ~y:0).glyph (Cell_grid.Ascii 'X'));
  Alcotest.(check bool) "col 3 cleaned to Empty" true
    (Cell_grid.glyph_equal (Cell_grid.get grid ~x:3 ~y:0).glyph Cell_grid.Empty);
  Alcotest.(check int) "col 3 width restored to 1" 1 (Cell_grid.get grid ~x:3 ~y:0).width;

  (* Overwrite continuation half at col 1 (second half of '가') with ASCII 'Y': col 0 must blank! *)
  Cell_grid.put_ascii grid ~x:1 ~y:0 ~style:st 'Y';
  Alcotest.(check bool) "col 0 cleaned to Empty" true
    (Cell_grid.glyph_equal (Cell_grid.get grid ~x:0 ~y:0).glyph Cell_grid.Empty);
  Alcotest.(check bool) "col 1 is Y" true
    (Cell_grid.glyph_equal (Cell_grid.get grid ~x:1 ~y:0).glyph (Cell_grid.Ascii 'Y'));

  (* Overwrite spanning boundary: place '가나' at cols 0..3, then place '다' at col 1..2 -> cols 0 and 3 both blank *)
  Cell_grid.clear grid;
  Cell_grid.put_glyph grid ~x:7 ~y:0 ~style:st Glyph.Box_v;
  ignore (Cell_grid.put_text grid ~x:0 ~y:0 ~style:st "가나" : int);
  ignore (Cell_grid.put_text grid ~x:1 ~y:0 ~style:st "다" : int);
  Alcotest.(check bool) "left orphan col 0 blanked" true
    (Cell_grid.glyph_equal (Cell_grid.get grid ~x:0 ~y:0).glyph Cell_grid.Empty);
  Alcotest.(check bool) "col 1 is 다" true
    (Cell_grid.glyph_equal (Cell_grid.get grid ~x:1 ~y:0).glyph (Cell_grid.Utf8 "다"));
  Alcotest.(check bool) "col 2 is Continuation" true
    (Cell_grid.glyph_equal (Cell_grid.get grid ~x:2 ~y:0).glyph Cell_grid.Continuation);
  Alcotest.(check bool) "right orphan col 3 blanked" true
    (Cell_grid.glyph_equal (Cell_grid.get grid ~x:3 ~y:0).glyph Cell_grid.Empty);

  (* Wide glyph at rightmost clip column must clip to 1-cell ellipsis without breaking border at col 7
     AND report exact 1-column advance (never overshooting clip_right). *)
  let clip = Rect.make ~x:0 ~y:0 ~w:7 ~h:1 in
  let adv_right = Cell_grid.put_text ~clip grid ~x:6 ~y:0 ~style:st "한" in
  Alcotest.(check int) "right-clipped wide advance = 1" 1 adv_right;
  Alcotest.(check bool) "col 6 clipped to ellipsis" true
    (Cell_grid.glyph_equal (Cell_grid.get grid ~x:6 ~y:0).glyph (Cell_grid.Utf8 "…"));
  Alcotest.(check bool) "right border at col 7 intact" true
    (Cell_grid.glyph_equal (Cell_grid.get grid ~x:7 ~y:0).glyph (Cell_grid.Utf8 "│"));

  (* Wide glyph straddling left clip boundary (cx = clip.x - 1) must blank clip.x
     and clean any pre-existing Continuation at clip.x, leaving zero stale cells. *)
  Cell_grid.clear grid;
  ignore (Cell_grid.put_text grid ~x:0 ~y:0 ~style:st "가나" : int);
  let left_clip = Rect.make ~x:1 ~y:0 ~w:5 ~h:1 in
  let adv_left = Cell_grid.put_text ~clip:left_clip grid ~x:0 ~y:0 ~style:st "한A" in
  Alcotest.(check int) "left-straddle advance" 3 adv_left;
  Alcotest.(check bool) "col 0 (left of clip) cleaned from orphaned wide lead" true
    (Cell_grid.glyph_equal (Cell_grid.get grid ~x:0 ~y:0).glyph Cell_grid.Empty);
  Alcotest.(check bool) "col 1 (clip.x) blanked cleanly" true
    (Cell_grid.glyph_equal (Cell_grid.get grid ~x:1 ~y:0).glyph Cell_grid.Empty);
  Alcotest.(check bool) "col 2 receives A" true
    (Cell_grid.glyph_equal (Cell_grid.get grid ~x:2 ~y:0).glyph (Cell_grid.Ascii 'A'));
  Alcotest.(check bool) "col 3 orphaned Continuation of 나 cleaned" true
    (Cell_grid.glyph_equal (Cell_grid.get grid ~x:3 ~y:0).glyph Cell_grid.Empty)

let test_grapheme_sanitize_and_glyphs () =
  (* Terminal escape & bidi override stripping *)
  Alcotest.(check string) "strip ANSI CSI" "hello"
    (Grapheme.sanitize_controls "\x1b[31mhel\x1b[0mlo\x07");
  Alcotest.(check string) "strip RLO bidi control" "safe"
    (Grapheme.sanitize_controls "sa\xe2\x80\xaefe");
  (* iter_clusters & segment offsets always index the sanitized string *)
  let collected = ref [] in
  Grapheme.iter_clusters "\x1b[31m한\x1b[0mA"
    (fun ~text ~start_offset ~end_offset ~cell_width ->
      collected :=
        (String.sub text start_offset (end_offset - start_offset), cell_width)
        :: !collected);
  Alcotest.(check (list (pair string int))) "iter_clusters slices sanitized text"
    [ ("한", 2); ("A", 1) ] (List.rev !collected);
  let seg_text, seg_spans = Grapheme.segment "\x1b[31m한\x1b[0mA" in
  Alcotest.(check string) "segment sanitized text" "한A" seg_text;
  Alcotest.(check (list (pair string int))) "segment spans match sanitized text"
    [ ("한", 2); ("A", 1) ]
    (List.map
       (fun (c : Grapheme.cluster) ->
         (String.sub seg_text c.start_offset (c.end_offset - c.start_offset), c.cell_width))
       seg_spans);
  Alcotest.(check int) "korean display width" 6 (Grapheme.display_width "한국어");
  Alcotest.(check string) "truncate korean" "한…"
    (Grapheme.truncate_to_width ~max_width:3 "한국어");
  (* Single-pass UAX #29 emoji truncation *)
  Alcotest.(check string) "truncate emoji exact fit" "A🚀B"
    (Grapheme.truncate_to_width ~max_width:4 "A🚀B");
  Alcotest.(check string) "truncate emoji with ellipsis" "A🚀…"
    (Grapheme.truncate_to_width ~max_width:4 "A🚀BC");
  Alcotest.(check string) "truncate emoji budget too narrow for lead cluster" "…"
    (Grapheme.truncate_to_width ~max_width:2 "🚀BC");
  Alcotest.(check string) "truncate emoji ellipsis wider than max_width" ""
    (Grapheme.truncate_to_width ~max_width:2 ~ellipsis:"..." "🚀BC");
  (* The tail a width budget keeps, cut on a cluster boundary *)
  Alcotest.(check string) "suffix keeps the ascii tail" "def"
    (Grapheme.suffix_within_width ~limit:3 "abcdef");
  Alcotest.(check string) "suffix does not split a wide cluster" "어"
    (Grapheme.suffix_within_width ~limit:3 "한국어");
  Alcotest.(check string) "suffix stops before a cluster wider than what is left" "B"
    (Grapheme.suffix_within_width ~limit:2 "A🚀B");
  Alcotest.(check string) "suffix returns a string that fits whole" "A🚀B"
    (Grapheme.suffix_within_width ~limit:4 "A🚀B");
  Alcotest.(check string) "suffix reads the sanitized text" "한A"
    (Grapheme.suffix_within_width ~limit:3 "\x1b[31m한\x1b[0mA");
  Alcotest.(check string) "suffix is empty at limit zero" ""
    (Grapheme.suffix_within_width ~limit:0 "abcdef");
  (* Cell_grid.put_glyph packs every glyph into one cell, so every closed
     Glyph.t and its ASCII fallback must be display width 1 *)
  List.iter
    (fun g ->
      let u = Glyph.to_utf8 g in
      let a = Glyph.to_ascii_fallback g in
      Alcotest.(check int) ("utf8 glyph width 1: " ^ u) 1 (Grapheme.display_width u);
      Alcotest.(check int) ("ascii glyph width 1: " ^ a) 1 (Grapheme.display_width a))
    Glyph.all

(* #55761: an approval card must show every character it asks to approve.
   [sanitize_controls] drops most inputs below without a trace, and draws a
   space other than U+0020 as a blank a reader takes for U+0020;
   [reveal_hidden] draws a mark in their place. *)
let test_reveal_hidden_marks_what_sanitize_drops () =
  let cases =
    [
      ("line feed", "echo ok\nrm -rf build", "echo ok\u{21B5}rm -rf build");
      ( "ESC before an unclosed OSC keeps the rest",
        "echo ok \x1b]; rm -rf build",
        "echo ok \u{241B}]; rm -rf build" );
      ("NUL", "a\x00b", "a\u{2400}b");
      ("tab", "a\tb", "a\u{2409}b");
      ("DEL", "a\x7fb", "a\u{2421}b");
      ("zero width space", "rm file\u{200B}.txt", "rm file<U+200B>.txt");
      ("right-to-left override", "cat a\u{202E}txt.sh", "cat a<U+202E>txt.sh");
      ("C1 control", "a\u{0085}b", "a<U+0085>b");
      ("line separator", "a\u{2028}b", "a<U+2028>b");
      ("selector after a letter", "a\u{FE0F}b", "a<U+FE0F>b");
      ("tag character", "a\u{E0041}b", "a<U+E0041>b");
      ("byte that is not UTF-8", "a\x85b", "a<0x85>b");
      ("no-break space", "rm\u{00A0}-rf build", "rm<U+00A0>-rf build");
      ("em space", "a\u{2003}b", "a<U+2003>b");
      ("ideographic space", "한\u{3000}글", "한<U+3000>글");
      ("plain space", "rm -rf build", "rm -rf build");
      ("plain text", "한글 ok", "한글 ok");
      ("ZWJ inside an emoji", "\u{1F468}\u{200D}\u{1F469}", "\u{1F468}\u{200D}\u{1F469}");
      ("selector after a text-default emoji", "\u{2764}\u{FE0F}", "\u{2764}\u{FE0F}");
    ]
  in
  List.iter
    (fun (label, input, expected) ->
      Alcotest.(check string) label expected (Grapheme.reveal_hidden input))
    cases;
  (* Nothing is left for the renderer to drop: the revealed text comes out of
     [sanitize_controls] byte for byte. *)
  let survives label input =
    let shown = Grapheme.reveal_hidden input in
    Alcotest.(check string) label shown (Grapheme.sanitize_controls shown)
  in
  List.iter (fun (label, input, _) -> survives label input) cases;
  let pieces =
    [| "a"; " "; "#"; "]"; "\n"; "\x1b"; "\x00"; "\x7f"; "\x85"; "\xc3";
       "\u{200B}"; "\u{200D}"; "\u{202E}"; "\u{2028}"; "\u{FE0F}";
       "\u{00A0}"; "\u{3000}";
       "\u{E0041}"; "\u{2764}"; "\u{1F468}"; "한" |]
  in
  let rng = Random.State.make [| 55761 |] in
  for _ = 1 to 2000 do
    let input =
      String.concat ""
        (List.init (Random.State.int rng 12) (fun _ ->
             pieces.(Random.State.int rng (Array.length pieces))))
    in
    survives (Printf.sprintf "mixed %S" input) input
  done

let test_put_text_fast_general_parity () =
  let st =
    Style.make ~fg:(Color.of_rgb Theme.default.text_primary)
      ~bg:(Color.of_rgb Theme.default.surface_0) ~attrs:Attr.bold ()
  in
  let cases =
    [
      ("mixed ascii latin1 e2 hangul fit", 20, 0, Rect.make ~x:0 ~y:0 ~w:20 ~h:1, "ab©·─가나漢字z");
      ("wide glyph crossing the right clip", 10, 0, Rect.make ~x:0 ~y:0 ~w:6 ~h:1, "ab·가나");
      ("mixed-width exact fit", 10, 0, Rect.make ~x:0 ~y:0 ~w:7 ~h:1, "ab·가나");
      ("ascii prefix clip before non-ascii", 10, 0, Rect.make ~x:0 ~y:0 ~w:3 ~h:1, "abcdef한");
      ("offset x inside clip", 14, 2, Rect.make ~x:1 ~y:0 ~w:8 ~h:1, "é─가나A");
      ("space and wide only", 10, 1, Rect.make ~x:0 ~y:0 ~w:6 ~h:1, " 가나 ");
    ]
  in
  List.iter
    (fun (label, cols, x, clip, text) ->
      let g_fast = Cell_grid.create ~cols ~rows:1 in
      let g_gen = Cell_grid.create ~cols ~rows:1 in
      ignore (Cell_grid.put_text g_gen ~x:0 ~y:0 ~style:Style.default "한" : int);
      Cell_grid.put_ascii g_gen ~x:0 ~y:0 ~style:Style.default ' ';
      Alcotest.(check bool) (label ^ ": fast grid starts without wide") false
        (Cell_grid.Raw.row_has_wide g_fast).(0);
      Alcotest.(check bool) (label ^ ": general grid starts with wide flag") true
        (Cell_grid.Raw.row_has_wide g_gen).(0);
      let adv_fast = Cell_grid.put_text ~clip g_fast ~x ~y:0 ~style:st text in
      let adv_gen = Cell_grid.put_text ~clip g_gen ~x ~y:0 ~style:st text in
      Alcotest.(check int) (label ^ ": advance matches") adv_gen adv_fast;
      for col = 0 to cols - 1 do
        Alcotest.(check bool)
          (Printf.sprintf "%s: col %d cell matches" label col)
          true
          (Cell_grid.cell_equal
             (Cell_grid.get g_fast ~x:col ~y:0)
             (Cell_grid.get g_gen ~x:col ~y:0))
      done)
    cases

(* ---- (b) 256-entry Braille LUT UTF-8 validity ---- *)
let test_braille_lut () =
  Alcotest.(check int) "256 entries" 256 (Array.length Cell_grid.braille_lut);
  for mask = 0 to 255 do
    let s = Cell_grid.braille_lut.(mask) in
    Alcotest.(check bool) "valid utf8" true (String.is_valid_utf_8 s);
    Alcotest.(check int) "3 bytes" 3 (String.length s);
    let dec = String.get_utf_8_uchar s 0 in
    Alcotest.(check bool) "scalar valid" true (Uchar.utf_decode_is_valid dec);
    Alcotest.(check int) "exact codepoint U+2800+mask" (0x2800 + mask)
      (Uchar.to_int (Uchar.utf_decode_uchar dec));
    Alcotest.(check int) "display width 1" 1 (Grapheme.display_width s);
    Alcotest.(check bool) "braille_utf8 masks zero-alloc" true
      (Cell_grid.braille_utf8 (mask + 256) == s)
  done

(* ---- (c) Presenter differential CSI 2026 emission & zero-dirty 2nd frame ---- *)
let test_presenter_diff_and_csi2026 () =
  let presenter =
    Presenter.create ~cols:20 ~rows:4 ~capabilities:Presenter.default_capabilities
  in
  let style_hi =
    Style.make ~fg:(Color.of_rgb Theme.default.text_primary)
      ~bg:(Color.of_rgb Theme.default.surface_0) ~attrs:Attr.bold ()
  in
  let draw_frame1 g =
    Cell_grid.clear g;
    ignore (Cell_grid.put_text g ~x:0 ~y:0 ~style:style_hi "MASC 한글" : int);
    Cell_grid.put_braille g ~x:0 ~y:1 ~style:Style.default 0xFF
  in
  (* Frame 1: full repaint wrapped in CSI 2026 *)
  draw_frame1 (Presenter.back_grid presenter);
  let chunks1 = ref [] in
  let stats1 =
    Presenter.present_back presenter ~cursor:Presenter.hidden_cursor
      ~write:(fun s -> chunks1 := s :: !chunks1)
  in
  let out1 = String.concat "" (List.rev !chunks1) in
  Alcotest.(check bool) "frame1 full_repaint" true stats1.full_repaint;
  Alcotest.(check bool) "frame1 dirty_cells > 0" true (stats1.dirty_cells > 0);
  Alcotest.(check bool) "frame1 bytes > 0" true (stats1.bytes_emitted > 0);
  Alcotest.(check bool) "starts with CSI 2026 begin" true
    (String.starts_with ~prefix:"\x1b[?2026h" out1);
  Alcotest.(check bool) "ends with CSI 2026 end" true
    (String.ends_with ~suffix:"\x1b[?2026l" out1);
  Alcotest.(check bool) "contains text" true (string_contains ~needle:"MASC 한글" out1);
  Alcotest.(check bool) "contains full braille" true
    (string_contains ~needle:Cell_grid.braille_lut.(0xFF) out1);
  Alcotest.(check bool) "never emits SGR dim" false
    (string_contains ~needle:"\x1b[2m" out1);

  (* Frame 2: identical content -> 0 dirty cells, 0 bytes emitted *)
  draw_frame1 (Presenter.back_grid presenter);
  let called2 = ref false in
  let stats2 =
    Presenter.present_back presenter ~cursor:Presenter.hidden_cursor
      ~write:(fun _ -> called2 := true)
  in
  Alcotest.(check bool) "frame2 write skipped" false !called2;
  Alcotest.(check int) "frame2 0 dirty cells" 0 stats2.dirty_cells;
  Alcotest.(check int) "frame2 0 dirty runs" 0 stats2.dirty_runs;
  Alcotest.(check int) "frame2 0 bytes" 0 stats2.bytes_emitted;

  (* Frame 3: two dirty cells bridged across 2 clean cells coalesce into 1 run *)
  draw_frame1 (Presenter.back_grid presenter);
  Cell_grid.put_ascii (Presenter.back_grid presenter) ~x:2 ~y:2 ~style:Style.default 'A';
  Cell_grid.put_ascii (Presenter.back_grid presenter) ~x:5 ~y:2 ~style:Style.default 'B';
  let chunks3 = ref [] in
  let stats3 =
    Presenter.present_back presenter ~cursor:Presenter.hidden_cursor
      ~write:(fun s -> chunks3 := s :: !chunks3)
  in
  let out3 = String.concat "" (List.rev !chunks3) in
  Alcotest.(check bool) "frame3 differential" false stats3.full_repaint;
  Alcotest.(check int) "frame3 2 dirty cells" 2 stats3.dirty_cells;
  Alcotest.(check int) "frame3 bridged into 1 run" 1 stats3.dirty_runs;
  Alcotest.(check bool) "frame3 contains A  B" true (string_contains ~needle:"A  B" out3);

  (* Frame 4: clearing row 2 emits trailing EL0 \x1b[K *)
  draw_frame1 (Presenter.back_grid presenter);
  let chunks4 = ref [] in
  let _stats4 =
    Presenter.present_back presenter ~cursor:Presenter.hidden_cursor
      ~write:(fun s -> chunks4 := s :: !chunks4)
  in
  let out4 = String.concat "" (List.rev !chunks4) in
  Alcotest.(check bool) "frame4 uses EL0 trailing clear" true
    (string_contains ~needle:"\x1b[K" out4)

let index_of_substring ~needle haystack =
  let nlen = String.length needle in
  let hlen = String.length haystack in
  let rec scan i =
    if i + nlen > hlen then None
    else if String.sub haystack i nlen = needle then Some i
    else scan (i + 1)
  in
  if nlen = 0 then Some 0 else scan 0

let test_presenter_atomic_overlay_invalidation_and_cursor () =
  let presenter =
    Presenter.create ~cols:12 ~rows:4 ~capabilities:Presenter.default_capabilities
  in
  let draw_base g =
    Cell_grid.clear g;
    ignore (Cell_grid.put_text g ~x:0 ~y:0 ~style:Style.default "HELLO" : int)
  in
  (* Initial frame establishes front buffer *)
  draw_base (Presenter.back_grid presenter);
  ignore
    (Presenter.present_back presenter ~cursor:Presenter.hidden_cursor
       ~write:(fun _ -> ())
      : Presenter.diff_stats);

  (* 1. Atomic overlay-only frame: unchanged cells still wrap pre+post in ONE CSI 2026 write *)
  draw_base (Presenter.back_grid presenter);
  let calls = ref [] in
  let stats_ov =
    Presenter.present_back ~pre_bytes:"<PRE>"
      ~post_bytes:(fun ~full_repaint ->
        if full_repaint then "<POST-FULL>" else "<POST-DIFF>")
      presenter ~cursor:Presenter.hidden_cursor
      ~write:(fun s -> calls := s :: !calls)
  in
  let out_ov =
    match !calls with
    | [ s ] -> s
    | _ ->
        Alcotest.failf "expected single overlay write, got %d"
          (List.length !calls)
  in
  Alcotest.(check bool) "overlay frame differential" false stats_ov.full_repaint;
  Alcotest.(check int) "overlay frame 0 dirty cells" 0 stats_ov.dirty_cells;
  Alcotest.(check bool) "overlay frame starts CSI 2026" true
    (String.starts_with ~prefix:"\x1b[?2026h" out_ov);
  Alcotest.(check bool) "overlay frame ends CSI 2026" true
    (String.ends_with ~suffix:"\x1b[?2026l" out_ov);
  (match
     index_of_substring ~needle:"<PRE>" out_ov,
     index_of_substring ~needle:"<POST-DIFF>" out_ov
   with
  | Some i_pre, Some i_post ->
      Alcotest.(check bool) "pre_bytes emitted before post_bytes" true
        (i_pre < i_post)
  | (Some _ | None), (Some _ | None) ->
      Alcotest.fail "expected both <PRE> and <POST-DIFF> inside atomic frame");

  (* 2. Overlay + dirty cell preserves pre -> cell diff -> post inside one frame *)
  draw_base (Presenter.back_grid presenter);
  Cell_grid.put_ascii (Presenter.back_grid presenter) ~x:1 ~y:1
    ~style:Style.default 'Z';
  let calls_mix = ref [] in
  ignore
    (Presenter.present_back ~pre_bytes:"<PRE>"
       ~post_bytes:(fun ~full_repaint:_ -> "<POST>")
       presenter ~cursor:Presenter.hidden_cursor
       ~write:(fun s -> calls_mix := s :: !calls_mix)
      : Presenter.diff_stats);
  let out_mix =
    match !calls_mix with
    | [ s ] -> s
    | _ ->
        Alcotest.failf "expected single mixed write, got %d"
          (List.length !calls_mix)
  in
  (match
     index_of_substring ~needle:"<PRE>" out_mix,
     index_of_substring ~needle:"Z" out_mix,
     index_of_substring ~needle:"<POST>" out_mix
   with
  | Some i_pre, Some i_cell, Some i_post ->
      Alcotest.(check bool) "order is pre < cell < post" true
        (i_pre < i_cell && i_cell < i_post)
  | (Some _ | None), (Some _ | None), (Some _ | None) ->
      Alcotest.fail "expected <PRE>, Z, and <POST> in single frame");
  (* While cursor remained hidden, frame skips redundant ?25l and ?25h *)
  Alcotest.(check bool) "hidden->hidden skips ?25l" false
    (string_contains ~needle:"\x1b[?25l" out_mix);
  Alcotest.(check bool) "hidden->hidden skips ?25h" false
    (string_contains ~needle:"\x1b[?25h" out_mix);

  (* 3. Localized invalidate_rect dirties only target cells without full_repaint *)
  draw_base (Presenter.back_grid presenter);
  Cell_grid.put_ascii (Presenter.back_grid presenter) ~x:1 ~y:1
    ~style:Style.default 'Z';
  Presenter.invalidate_rect presenter (Rect.make ~x:2 ~y:1 ~w:3 ~h:2);
  let stats_rect =
    Presenter.present_back presenter ~cursor:Presenter.hidden_cursor
      ~write:(fun _ -> ())
  in
  Alcotest.(check bool) "invalidate_rect stays differential" false
    stats_rect.full_repaint;
  Alcotest.(check int) "invalidate_rect dirties exact 3x2=6 cells" 6
    stats_rect.dirty_cells;
  (* Following identical frame returns to 0 dirty cells *)
  draw_base (Presenter.back_grid presenter);
  Cell_grid.put_ascii (Presenter.back_grid presenter) ~x:1 ~y:1
    ~style:Style.default 'Z';
  let stats_clean =
    Presenter.present_back presenter ~cursor:Presenter.hidden_cursor
      ~write:(fun _ -> ())
  in
  Alcotest.(check int) "post-invalidate_rect identical frame is 0 bytes" 0
    stats_clean.bytes_emitted;

  (* 4. set_capabilities ignores metadata-only probe updates, repaints on color_depth *)
  let caps0 = Presenter.capabilities presenter in
  Presenter.set_capabilities presenter
    {
      caps0 with
      cell_pixels = Some (10, 20);
      graphics = Some Probe.Graphics_supported;
    };
  draw_base (Presenter.back_grid presenter);
  Cell_grid.put_ascii (Presenter.back_grid presenter) ~x:1 ~y:1
    ~style:Style.default 'Z';
  let stats_meta =
    Presenter.present_back presenter ~cursor:Presenter.hidden_cursor
      ~write:(fun _ -> ())
  in
  Alcotest.(check bool) "metadata-only set_capabilities skips full repaint" false
    stats_meta.full_repaint;
  Alcotest.(check int) "metadata-only set_capabilities emits 0 bytes" 0
    stats_meta.bytes_emitted;
  Presenter.set_capabilities presenter
    { (Presenter.capabilities presenter) with color_depth = Color.Ansi256 };
  draw_base (Presenter.back_grid presenter);
  let stats_depth =
    Presenter.present_back presenter ~cursor:Presenter.hidden_cursor
      ~write:(fun _ -> ())
  in
  Alcotest.(check bool) "color_depth change forces full repaint" true
    stats_depth.full_repaint;

  (* 5. DECSCUSR emitted on show/shape change, omitted on steady-shape move *)
  let bar_c1 = { Presenter.x = 1; y = 0; visible = true; shape = Presenter.Bar } in
  let bar_c2 = { Presenter.x = 2; y = 0; visible = true; shape = Presenter.Bar } in
  let ul_c2 = { Presenter.x = 2; y = 0; visible = true; shape = Presenter.Underline } in
  let out_show = ref "" in
  draw_base (Presenter.back_grid presenter);
  ignore
    (Presenter.present_back presenter ~cursor:bar_c1
       ~write:(fun s -> out_show := s)
      : Presenter.diff_stats);
  Alcotest.(check bool) "showing Bar emits DECSCUSR 6" true
    (string_contains ~needle:"\x1b[6 q" !out_show);
  let out_move = ref "" in
  draw_base (Presenter.back_grid presenter);
  ignore
    (Presenter.present_back presenter ~cursor:bar_c2
       ~write:(fun s -> out_move := s)
      : Presenter.diff_stats);
  Alcotest.(check bool) "steady Bar move omits redundant DECSCUSR" false
    (string_contains ~needle:"\x1b[6 q" !out_move);
  Alcotest.(check bool) "visible->visible still hides during frame" true
    (string_contains ~needle:"\x1b[?25l" !out_move);
  Alcotest.(check bool) "visible->visible restores cursor" true
    (string_contains ~needle:"\x1b[?25h" !out_move);
  let out_shape = ref "" in
  draw_base (Presenter.back_grid presenter);
  ignore
    (Presenter.present_back presenter ~cursor:ul_c2
       ~write:(fun s -> out_shape := s)
      : Presenter.diff_stats);
  Alcotest.(check bool) "shape change Bar->Underline emits DECSCUSR 4" true
    (string_contains ~needle:"\x1b[4 q" !out_shape)

(* A terminal that knows only what the presenter sends. *)
module Screen = struct
  type cell = { text : string; fg : Color.t; bg : Color.t; attrs : int; link : string }

  type t = {
    cols : int;
    cells : cell array;
    mutable x : int;
    mutable y : int;
    mutable pen : cell;  (* its [text] is not used *)
  }

  let plain =
    { text = " "; fg = Color.Default; bg = Color.Default; attrs = 0; link = "" }

  let same a b =
    String.equal a.text b.text
    && Color.equal a.fg b.fg && Color.equal a.bg b.bg
    && Int.equal a.attrs b.attrs && String.equal a.link b.link

  (* Text no frame draws, so a cell the presenter leaves out is seen. *)
  let unwritten = { plain with text = "?" }

  let create ~cols ~rows =
    { cols; cells = Array.make (cols * rows) unwritten; x = 0; y = 0; pen = plain }

  let set t x cell = t.cells.((t.y * t.cols) + x) <- cell
  let text_at t x = t.cells.((t.y * t.cols) + x).text

  (* A wide glyph is its text and an empty cell after it. A terminal blanks the
     half that is left when the other is written over. *)
  let blank_other_half t x =
    if x > 0 && String.equal (text_at t x) "" then set t (x - 1) plain;
    if x + 1 < t.cols && String.equal (text_at t (x + 1)) "" then
      set t (x + 1) plain

  let print t text =
    match Grapheme.display_width text with
    | 0 ->
        let x = t.x - 1 in
        let cell = t.cells.((t.y * t.cols) + x) in
        set t x { cell with text = cell.text ^ text }
    | width ->
        for x = t.x to t.x + width - 1 do
          blank_other_half t x
        done;
        set t t.x { t.pen with text };
        if width = 2 then set t (t.x + 1) { t.pen with text = "" };
        t.x <- t.x + width

  let rec set_graphics t = function
    | [] -> ()
    | 38 :: 2 :: r :: g :: b :: rest ->
        t.pen <- { t.pen with fg = Color.rgb ~r ~g ~b };
        set_graphics t rest
    | 48 :: 2 :: r :: g :: b :: rest ->
        t.pen <- { t.pen with bg = Color.rgb ~r ~g ~b };
        set_graphics t rest
    | 38 :: 5 :: n :: rest ->
        t.pen <- { t.pen with fg = Color.Ansi256 n };
        set_graphics t rest
    | 48 :: 5 :: n :: rest ->
        t.pen <- { t.pen with bg = Color.Ansi256 n };
        set_graphics t rest
    | code :: rest ->
        let add bit = { t.pen with attrs = t.pen.attrs lor bit } in
        t.pen <-
          (match code with
           | 0 -> { plain with link = t.pen.link }
           | 1 -> add 1
           | 3 -> add 2
           | 4 -> add 4
           | 7 -> add 8
           | 9 -> add 16
           | 39 -> { t.pen with fg = Color.Default }
           | 49 -> { t.pen with bg = Color.Default }
           | n when n >= 30 && n < 38 -> { t.pen with fg = Color.Ansi16 (n - 30) }
           | n when n >= 40 && n < 48 -> { t.pen with bg = Color.Ansi16 (n - 40) }
           | n when n >= 90 && n < 98 -> { t.pen with fg = Color.Ansi16 (n - 82) }
           | n when n >= 100 && n < 108 -> { t.pen with bg = Color.Ansi16 (n - 92) }
           | n -> Alcotest.failf "unknown SGR %d" n);
        set_graphics t rest

  let numbers params =
    String.split_on_char ';' params
    |> List.map (fun n -> Option.value (int_of_string_opt n) ~default:0)

  let control t params final =
    match final, numbers params with
    | 'H', [ row; col ] ->
        t.y <- row - 1;
        t.x <- col - 1
    | 'm', codes -> set_graphics t codes
    | 'K', _ ->
        for x = t.x to t.cols - 1 do
          blank_other_half t x;
          set t x { plain with bg = t.pen.bg; link = t.pen.link }
        done
    | ('h' | 'l'), _ when String.starts_with ~prefix:"?" params -> ()
    | _ -> Alcotest.failf "unknown control %s%c" params final

  let receive t bytes =
    let length = String.length bytes in
    let rec from i =
      if i < length then
        if bytes.[i] <> '\x1b' then begin
          let span = Uchar.utf_decode_length (String.get_utf_8_uchar bytes i) in
          print t (String.sub bytes i span);
          from (i + span)
        end
        else if bytes.[i + 1] = ']' then begin
          let until = String.index_from bytes (i + 1) '\x1b' in
          let link_from = i + String.length "\x1b]8;;" in
          t.pen <-
            { t.pen with link = String.sub bytes link_from (until - link_from) };
          from (until + 2)
        end
        else begin
          let rec final i = if bytes.[i] >= '@' then i else final (i + 1) in
          let until = final (i + 2) in
          control t (String.sub bytes (i + 2) (until - i - 2)) bytes.[until];
          from (until + 1)
        end
    in
    from 0
end

let check_screen_shows label (screen : Screen.t) grid =
  Array.iteri
    (fun idx (shown : Screen.cell) ->
      let x = idx mod screen.cols and y = idx / screen.cols in
      let { Cell_grid.glyph; style; width = _ } = Cell_grid.get grid ~x ~y in
      let text =
        match glyph with
        | Empty -> " "
        | Ascii c -> String.make 1 c
        | Braille mask -> Cell_grid.braille_utf8 mask
        | Utf8 text -> text
        | Continuation -> ""
      in
      let drawn : Screen.cell =
        {
          text;
          fg = style.fg;
          bg = style.bg;
          attrs = Attr.to_bits style.attrs;
          link =
            Option.value ~default:""
              (Cell_grid.hyperlink_uri grid style.hyperlink_id);
        }
      in
      (* A blank shows no text color, bold or italic. The second cell of a wide
         glyph has the look of the first. *)
      let visible (cell : Screen.cell) =
        match text with
        | "" -> { Screen.plain with text = cell.text }
        | " " -> { cell with fg = Color.Default; attrs = cell.attrs land lnot 3 }
        | _ -> cell
      in
      if not (Screen.same (visible shown) (visible drawn)) then
        Alcotest.failf "%s: column %d of row %d shows %S, not %S (or its style)"
          label x y shown.text text)
    screen.cells

(* Each round changes a little of what is drawn. What the terminal shows after
   the bytes of a frame has to be the grid that was drawn. *)
let test_the_terminal_shows_the_grid () =
  let cols = 24 and rows = 5 in
  let random = Random.State.make [| 20261225 |] in
  let pick choices = choices.(Random.State.int random (Array.length choices)) in
  let presenter =
    Presenter.create ~cols ~rows ~capabilities:Presenter.default_capabilities
  in
  let screen = Screen.create ~cols ~rows in
  let any_text () =
    let text =
      pick [| "MASC"; "한글"; "a 가 b"; "e\u{301}t"; "⣿"; "      " |]
    in
    let style =
      pick
        [|
          Style.default;
          Style.make ~fg:(Color.rgb ~r:10 ~g:200 ~b:30) ~attrs:Attr.bold ();
          Style.make ~bg:(Color.Ansi256 97) ();
          Style.make ~fg:(Color.Ansi16 12) ~attrs:Attr.(underline lor italic) ();
        |]
    in
    let link = pick [| ""; ""; "https://a.example"; "https://b.example" |] in
    let x = Random.State.int random cols and y = Random.State.int random rows in
    fun grid ->
      let style =
        if String.equal link "" then style
        else Style.with_hyperlink (Cell_grid.intern_hyperlink grid link) style
      in
      ignore (Cell_grid.put_text grid ~x ~y ~style text : int)
  in
  let drawn = Array.init 8 (fun _ -> any_text ()) in
  for round = 1 to 2000 do
    drawn.(Random.State.int random (Array.length drawn)) <- any_text ();
    (match Random.State.int random 20 with
     | 0 -> Presenter.invalidate presenter
     | 1 ->
         let x = Random.State.int random cols and y = Random.State.int random rows in
         Presenter.invalidate_rect presenter (Rect.make ~x ~y ~w:3 ~h:2)
     | _ -> ());
    let grid = Presenter.back_grid presenter in
    Cell_grid.clear grid;
    Array.iter (fun draw -> draw grid) drawn;
    ignore
      (Presenter.present_back presenter ~cursor:Presenter.hidden_cursor
         ~write:(Screen.receive screen)
        : Presenter.diff_stats);
    check_screen_shows (Printf.sprintf "frame %d" round) screen
      (Presenter.front_grid presenter)
  done

(* ---- (d) Kitty CSI u + legacy escape + SGR mouse + paste + Korean input ---- *)
let check_single_key label expected seq =
  let dec = Input_decoder.create () in
  let events = Input_decoder.feed_string dec seq in
  match events with
  | [ Input_decoder.Key ev ] ->
      Alcotest.(check bool) label true (Input_decoder.equal_key_event expected ev)
  | _ -> Alcotest.failf "%s: unexpected event count %d" label (List.length events)

let test_input_decoder () =
  let open Input_decoder in
  let mk ?(ctrl = false) ?(alt = false) ?(shift = false) key =
    { key; mods = { ctrl; alt; shift } }
  in
  (* Kitty CSI u chords *)
  check_single_key "Shift+Enter CSI u" (mk ~shift:true Enter) "\x1b[13;2u";
  check_single_key "Alt+Enter CSI u" (mk ~alt:true Enter) "\x1b[13;3u";
  check_single_key "Ctrl+1 CSI u" (mk ~ctrl:true (Char "1")) "\x1b[49;5u";
  check_single_key "Ctrl+6 CSI u" (mk ~ctrl:true (Char "6")) "\x1b[54;5u";
  check_single_key "Ctrl+, CSI u" (mk ~ctrl:true (Char ",")) "\x1b[44;5u";
  check_single_key "Alt+1 CSI u" (mk ~alt:true (Char "1")) "\x1b[49;3u";
  check_single_key "Alt+6 CSI u" (mk ~alt:true (Char "6")) "\x1b[54;3u";
  check_single_key "Alt+j CSI u" (mk ~alt:true (Char "j")) "\x1b[106;3u";
  check_single_key "Alt+Y CSI u" (mk ~alt:true (Char "y")) "\x1b[89;3u";
  check_single_key "Alt+n CSI u" (mk ~alt:true (Char "n")) "\x1b[110;3u";
  check_single_key "Alt+v CSI u" (mk ~alt:true (Char "v")) "\x1b[118;3u";
  check_single_key "Alt+i CSI u" (mk ~alt:true (Char "i")) "\x1b[105;3u";

  (* Kitty CSI u shifted punctuation & modifier preservation *)
  check_single_key "Kitty ? shifted subparam" (mk (Char "?")) "\x1b[47:63;2u";
  check_single_key "Kitty : shifted subparam" (mk (Char ":")) "\x1b[59:58;2u";
  check_single_key "Kitty Ctrl+Shift+Q preserves shift"
    (mk ~ctrl:true ~shift:true (Char "q")) "\x1b[113;6u";

  (* Modified SS3 & rxvt SS3 *)
  check_single_key "SS3 Shift+F1 (ESC O 2 P)" (mk ~shift:true (Function 1)) "\x1bO2P";
  check_single_key "rxvt SS3 Ctrl+Up (ESC O a)" (mk ~ctrl:true Up) "\x1bOa";

  (* Kitty release event must be ignored cleanly *)
  let dec_rel = create () in
  Alcotest.(check int) "kitty release ignored" 0
    (List.length (feed_string dec_rel "\x1b[13;2:3u"));

  (* Kitty PUA functional/modifier keys must NOT leak into Char text *)
  List.iter
    (fun (label, seq) ->
      let dec_pua = create () in
      match feed_string dec_pua seq with
      | [ Unknown_escape ] -> ()
      | _ -> Alcotest.failf "%s: expected Unknown_escape" label)
    [
      ("CapsLock PUA 57358", "\x1b[57358u");
      ("F13 PUA 57376", "\x1b[57376u");
      ("Left Shift PUA 57441", "\x1b[57441u");
    ];
  check_single_key "KP_Enter PUA 57414" (mk Enter) "\x1b[57414u";

  (* CPR responses (ESC [ row ; col R) must NOT trigger phantom F3 *)
  List.iter
    (fun seq ->
      let dec_cpr = create () in
      match feed_string dec_cpr seq with
      | [ Unknown_escape ] -> ()
      | _ -> Alcotest.failf "CPR %S must decode as Unknown_escape, not F3" seq)
    [ "\x1b[24;1R"; "\x1b[12;5R" ];
  check_single_key "Ctrl+F3 still decodes" (mk ~ctrl:true (Function 3)) "\x1b[1;5R";

  (* Mid-CSI ESC must abort cleanly and start the new escape sequence without leaking 'A' *)
  let dec_mid = create () in
  (match feed_string dec_mid "\x1b[1\x1b[A" with
   | [ Unknown_escape; Key ev ] ->
       Alcotest.(check bool) "mid-CSI ESC recovers Up arrow" true
         (equal_key_event (mk Up) ev)
   | _ -> Alcotest.fail "expected [Unknown_escape; Key Up] on mid-CSI ESC");

  (* xterm modifyOtherKeys *)
  check_single_key "Shift+Enter modifyOtherKeys" (mk ~shift:true Enter) "\x1b[27;2;13~";
  check_single_key "Ctrl+, modifyOtherKeys" (mk ~ctrl:true (Char ",")) "\x1b[27;5;44~";

  (* F1..F10 across SS3, tilde, and Kitty PUA *)
  check_single_key "F1 SS3" (mk (Function 1)) "\x1bOP";
  check_single_key "F4 SS3" (mk (Function 4)) "\x1bOS";
  check_single_key "F5 tilde" (mk (Function 5)) "\x1b[15~";
  check_single_key "F8 tilde" (mk (Function 8)) "\x1b[19~";
  check_single_key "F10 tilde" (mk (Function 10)) "\x1b[21~";
  check_single_key "F1 Kitty PUA" (mk (Function 1)) "\x1b[57364u";
  check_single_key "F10 Kitty PUA" (mk (Function 10)) "\x1b[57373u";

  (* Legacy CSI, Ctrl, Meta/Alt, standalone Esc *)
  check_single_key "Up arrow" (mk Up) "\x1b[A";
  check_single_key "Shift+Tab" (mk ~shift:true Tab) "\x1b[Z";
  check_single_key "Ctrl+k raw" (mk ~ctrl:true (Char "k")) "\x0b";
  check_single_key "Alt+Enter legacy" (mk ~alt:true Enter) "\x1b\r";
  check_single_key "Alt+j legacy" (mk ~alt:true (Char "j")) "\x1bj";

  let dec_esc = create () in
  Alcotest.(check int) "esc pending" 0 (List.length (feed dec_esc '\x1b'));
  (match idle dec_esc with
   | [ Key ev ] -> Alcotest.(check bool) "idle flushes Escape" true (equal_key_event (mk Escape) ev)
   | _ -> Alcotest.fail "expected Escape on idle");

  (* SGR Mouse *)
  let dec_m = create () in
  (match feed_string dec_m "\x1b[<64;12;5M\x1b[<0;3;4M\x1b[<0;3;4m" with
   | [ Mouse m1; Mouse m2; Mouse m3 ] ->
       Alcotest.(check bool) "wheel up" true
         (equal_mouse_event (Wheel { dir = Wheel_up; col = 12; row = 5 }) m1);
       Alcotest.(check bool) "left press" true
         (equal_mouse_event (Left_press { col = 3; row = 4 }) m2);
       Alcotest.(check bool) "left release" true
         (equal_mouse_event (Left_release { col = 3; row = 4 }) m3)
   | _ -> Alcotest.fail "expected 3 SGR mouse events");

  (* Bracketed paste CRLF normalization *)
  let dec_p = create () in
  (match feed_string dec_p "\x1b[200~line1\r\nline2\x1b[201~" with
   | [ Paste p ] ->
       Alcotest.(check bool) "paste normalized" true
         (equal_paste_event { text = "line1\nline2"; dropped_bytes = 0 } p)
   | _ -> Alcotest.fail "expected bracketed paste");

  (* Incremental UTF-8 Korean + IME mapping *)
  let dec_ko = create () in
  let han = "한" in
  Alcotest.(check int) "byte 0 pending" 0 (List.length (feed dec_ko han.[0]));
  Alcotest.(check int) "byte 1 pending" 0 (List.length (feed dec_ko han.[1]));
  (match feed dec_ko han.[2] with
   | [ Key ev ] ->
       Alcotest.(check bool) "korean scalar decoded" true
         (equal_key_event (mk (Char "한")) ev)
   | _ -> Alcotest.fail "expected Korean scalar");
  Alcotest.(check (option (list string))) "IME 한 -> gks"
    (Some [ "g"; "k"; "s" ]) (Ime.latin_keys "한");
  Alcotest.(check (option string)) "IME ㄱ -> r" (Some "r")
    (Ime.single_latin_key "ㄱ")

let test_terminfo_truecolor () =
  let input : Palette.classifier_input =
    {
      is_tty = true;
      term = Some "xterm-ghostty";
      colorterm = None;
      terminfo_rgb = Some false;
      terminfo_tc = true;
      terminfo_colors = Some 256;
    }
  in
  Alcotest.(check bool) "Tc selects direct color" true
    (Palette.classify_stdout_color_level input = Palette.True_color);
  Alcotest.(check bool) "256 indexed colors without direct color" true
    (Palette.classify_stdout_color_level { input with terminfo_tc = false }
    = Palette.Ansi256)

(* ---- (e) Every preset keeps its own text floors (Theme.text_floors) and >= 4.5:1 for status, accent and gradients across ALL 4 surfaces ---- *)
let test_theme_contrast () =
  (* Midnight calm selection and palette anchors *)
  let mid = Theme.of_preset Theme.Midnight in
  Alcotest.(check int) "Midnight calm selection_bg (#1D2C42, not #1D4ED8)"
    0x1D2C42 mid.selection_bg;
  Alcotest.(check int) "Midnight slate border" 0x2E3843 mid.border_subtle;
  Alcotest.(check int) "Midnight text_bright (#F3F6FA)" 0xF3F6FA mid.text_bright;
  Alcotest.(check int) "Midnight status_ai Violet (#C084FC)" 0xC084FC mid.status_ai;
  (* Floors became per-preset data; the original four keep the values they had,
     and the down-tone presets still hold WCAG 2.1 AAA (7:1) for body text. *)
  List.iter
    (fun preset ->
      let f = Theme.text_floors preset in
      Alcotest.(check (list (float 0.0)))
        (Theme.preset_name preset ^ " text floors")
        [ 12.0; 9.0; 6.5; Theme.min_text_contrast; 12.0 ]
        [ f.Theme.bright; f.Theme.primary; f.Theme.secondary; f.Theme.muted;
          f.Theme.selection ])
    Theme.[ Midnight; Arcade_hi; Paper_light; Mono ];
  List.iter
    (fun preset ->
      Alcotest.(check bool)
        (Theme.preset_name preset ^ " body text floor is WCAG AAA") true
        ((Theme.text_floors preset).Theme.primary >= 7.0))
    Theme.[ Muted; Muted_warm; Muted_green; Muted_dusk; Muted_graphite ];
  (* The named palettes only have to clear AA, so a published color that clears
     it is shown as published. The background and the brightest text are the
     anchors: changing either makes the preset a different palette. *)
  List.iter
    (fun (preset, background, brightest) ->
      let name = Theme.preset_name preset in
      let f = Theme.text_floors preset in
      Alcotest.(check (list (float 0.0)))
        (name ^ " text floors are AA")
        (List.init 5 (fun _ -> Theme.min_text_contrast))
        [ f.Theme.bright; f.Theme.primary; f.Theme.secondary; f.Theme.muted;
          f.Theme.selection ];
      let th = Theme.of_preset preset in
      Alcotest.(check int) (name ^ " background is the published one")
        background th.surface_0;
      Alcotest.(check int) (name ^ " brightest text is the published one")
        brightest th.text_bright)
    Theme.
      [
        (Solarized_dark, 0x002B36, 0xEEE8D5) (* base03, base2 *);
        (Nord, 0x2E3440, 0xECEFF4) (* nord0, nord6 *);
        (Dracula, 0x282A36, 0xF8F8F2) (* Background, Foreground *);
        (Gruvbox_dark, 0x282828, 0xFBF1C7) (* dark0, light0 *);
        (Catppuccin_mocha, 0x1E1E2E, 0xCDD6F4) (* base, text *);
      ];
  (* preset_index is numbered by hand, and equal_preset compares it. *)
  List.iter
    (fun a ->
      List.iter
        (fun b ->
          Alcotest.(check bool)
            (Printf.sprintf "equal_preset %s %s follows the name"
               (Theme.preset_name a) (Theme.preset_name b))
            (String.equal (Theme.preset_name a) (Theme.preset_name b))
            (Theme.equal_preset a b))
        Theme.all_presets)
    Theme.all_presets;
  List.iter
    (fun preset ->
      let th = Theme.of_preset preset in
      let pname = Theme.preset_name preset in
      let floors = Theme.text_floors preset in
      Alcotest.(check bool) (pname ^ ": saved name reloads to the same preset") true
        (match Theme.preset_of_name pname with
         | Some back -> Theme.equal_preset back preset
         | None -> false);
      let surfaces =
        [
          ("surface_0", th.surface_0);
          ("surface_1", th.surface_1);
          ("surface_2", th.surface_2);
          ("selection_bg", th.selection_bg);
        ]
      in
      let fgs =
        [
          ("text_bright", th.text_bright, floors.Theme.bright);
          ("text_primary", th.text_primary, floors.Theme.primary);
          ("text_secondary", th.text_secondary, floors.Theme.secondary);
          ("text_muted", th.text_muted, floors.Theme.muted);
          ("selection_fg", th.selection_fg, floors.Theme.selection);
          ("status_ok", th.status_ok, Theme.min_text_contrast);
          ("status_active", th.status_active, Theme.min_text_contrast);
          ("status_attention", th.status_attention, Theme.min_text_contrast);
          ("status_critical", th.status_critical, Theme.min_text_contrast);
          ("status_ai", th.status_ai, Theme.min_text_contrast);
          ("status_historical", th.status_historical, Theme.min_text_contrast);
          ("accent", th.accent, Theme.min_text_contrast);
        ]
      in
      List.iter
        (fun (sname, bg) ->
          List.iter
            (fun (fname, fg, floor) ->
              let cr = Theme.contrast_ratio fg bg in
              if cr < floor then
                Alcotest.failf "%s: %s on %s contrast %.2f < %.2f"
                  pname fname sname cr floor)
            fgs)
        surfaces;
      List.iter
        (fun gkind ->
          let lut = Theme.gradient_lut th gkind in
          Alcotest.(check int) "64-entry gradient LUT" 64 (Array.length lut);
          Array.iteri
            (fun idx stop ->
              let cr_card = Theme.contrast_ratio stop th.surface_1 in
              if cr_card < Theme.min_text_contrast then
                Alcotest.failf "%s: gradient stop %d on surface_1 contrast %.2f < 4.5"
                  pname idx cr_card;
              let cr_sel = Theme.contrast_ratio stop th.selection_bg in
              if cr_sel < Theme.min_text_contrast then
                Alcotest.failf "%s: gradient stop %d on selection_bg contrast %.2f < 4.5"
                  pname idx cr_sel)
            lut)
        Theme.all_gradients)
    Theme.all_presets;
  (* Downscale range checks *)
  let idx256 = Color.rgb_to_ansi256 0x38BDF8 in
  let idx16 = Color.rgb_to_ansi16 0x38BDF8 in
  Alcotest.(check bool) "ansi256 in 16..255" true (idx256 >= 16 && idx256 <= 255);
  Alcotest.(check bool) "ansi16 in 0..15" true (idx16 >= 0 && idx16 <= 15)

(* An answer lands fresh on a slot in any of the five states when no notice
   came during its read, and a known value is the same fresh value. *)
let test_observed_settle () =
  let t0 = Clock.Mono.of_ns 1_000_000_000L in
  let t1 = Clock.Mono.of_ns 2_000_000_000L in
  let read = Observed.read ~epoch:Epoch.initial ~since_ns:t0 ~deadline_ns:t1 in
  let slots : (string * int Observed.t) list =
    [
      ("unreported", Observed.unreported);
      ("loading", Observed.reserve read Observed.unreported);
      ("old answer", Observed.invalidate (Observed.known ~observed_at:t0 1));
      ("absent", Observed.absent);
      ("failed", Observed.failed ~reason:"HTTP 503" ~retryable:true ~at:t0);
    ]
  in
  let answered = Observed.known ~observed_at:t1 7 in
  List.iter
    (fun (name, slot) ->
      Alcotest.(check bool)
        (name ^ " holds the answer, fresh")
        true
        (Observed.equal Int.equal answered
           (Observed.settle (Observed.answer ~observed_at:t1 7) slot)))
    slots;
  Alcotest.(check bool) "a known value is fresh and no read is out" true
    (match answered with
     | Observed.Value
         { data = 7; observed_at; freshness = Observed.Fresh; reading = Observed.Idle } ->
         Clock.Mono.equal observed_at t1
     | Observed.Value _ | Observed.Loading _ | Observed.Absent
     | Observed.Unreported | Observed.Failed _ ->
         false)

(* RFC #55665 3.2: every transition on every slot state. A slot is written
   out as text so each expectation reads like a cell of the table. A read is
   [r<since>-<deadline>] in seconds, with ['] when it went out in another epoch
   and [!] when a notice invalidated it. *)
let test_observed_transitions () =
  let s n = Clock.Mono.of_ns (Int64.mul (Int64.of_int n) 1_000_000_000L) in
  let secs t = Int64.to_int (Int64.div (Clock.Mono.to_ns t) 1_000_000_000L) in
  let e0 = Epoch.initial in
  let read_text (r : Observed.read) =
    Printf.sprintf "r%d-%d%s%s" (secs r.since_ns) (secs r.deadline_ns)
      (if Epoch.equal r.epoch e0 then "" else "'")
      (if r.invalidated then "!" else "")
  in
  let failure_text (f : Observed.failure) = if f.retryable then "retryable" else "final" in
  let text : int Observed.t -> string = function
    | Observed.Unreported -> "unreported"
    | Observed.Absent -> "absent"
    | Observed.Failed f -> "failed " ^ failure_text f
    | Observed.Loading r -> "loading " ^ read_text r
    | Observed.Value { data; observed_at = _; freshness; reading } ->
        Printf.sprintf "%d %s %s" data
          (match freshness with Observed.Fresh -> "fresh" | Observed.Stale -> "stale")
          (match reading with
           | Observed.Idle -> "idle"
           | Observed.Reading r -> "reading " ^ read_text r
           | Observed.Read_failed f -> "read_failed " ^ failure_text f)
  in
  let read ?(epoch = e0) since deadline =
    Observed.read ~epoch ~since_ns:(s since) ~deadline_ns:(s deadline)
  in
  (* [out] is still out when [next] goes out at 1 s; [timed_out] is not. *)
  let out = read 0 9 and timed_out = read 0 0 and other_epoch = read ~epoch:(Epoch.next e0) 0 9 in
  let next = read 1 8 and page = read 0 7 in
  let value = Observed.known ~observed_at:(s 0) 1 in
  let fail =
    Observed.settle (Observed.answer_failed (Observed.failure ~reason:"HTTP 404" ~retryable:false ~at:(s 1)))
  in
  let waiting r = Observed.reserve r Observed.unreported in
  let rereading r = Observed.reserve r value in
  let slots =
    [
      ("unreported", Observed.unreported);
      ("absent", Observed.absent);
      ("failed", Observed.failed ~reason:"HTTP 404" ~retryable:false ~at:(s 0));
      ("waiting", waiting out);
      ("waiting, timed out", waiting timed_out);
      ("waiting, other epoch", waiting other_epoch);
      ("waiting, invalidated", Observed.invalidate (waiting out));
      ("fresh", value);
      ("stale", Observed.invalidate value);
      ("read failed", fail value);
      ("rereading", rereading out);
      ("rereading, timed out", rereading timed_out);
      ("rereading, invalidated", Observed.invalidate (rereading out));
    ]
  in
  let check op_name op rows =
    List.iter
      (fun (slot, expected) ->
        Alcotest.(check string)
          (Printf.sprintf "%s on %s" op_name slot)
          expected
          (text (op (List.assoc slot slots))))
      rows
  in
  check "reserve r1-8" (Observed.reserve next)
    [
      ("unreported", "loading r1-8");
      ("absent", "loading r1-8");
      ("failed", "loading r1-8");
      ("waiting", "loading r0-9");
      ("waiting, timed out", "loading r1-8");
      ("waiting, other epoch", "loading r1-8");
      ("waiting, invalidated", "loading r0-9!");
      ("fresh", "1 fresh reading r1-8");
      ("stale", "1 stale reading r1-8");
      ("read failed", "1 stale reading r1-8");
      ("rereading", "1 fresh reading r0-9");
      ("rereading, timed out", "1 fresh reading r1-8");
      ("rereading, invalidated", "1 stale reading r0-9!");
    ];
  check "extend r0-7" (Observed.extend page)
    [
      ("unreported", "loading r0-7");
      ("absent", "loading r0-7");
      ("failed", "loading r0-7");
      ("waiting", "loading r0-7");
      ("waiting, timed out", "loading r0-7");
      ("waiting, other epoch", "loading r0-7");
      ("waiting, invalidated", "loading r0-7!");
      ("fresh", "1 fresh reading r0-7");
      ("stale", "1 stale reading r0-7");
      ("read failed", "1 stale reading r0-7");
      ("rereading", "1 fresh reading r0-7");
      ("rereading, timed out", "1 fresh reading r0-7");
      ("rereading, invalidated", "1 stale reading r0-7!");
    ];
  (* A read that began at another time is a newer read past the store's guard:
     it takes the slot and keeps the notice the slot recorded. *)
  check "extend r1-8" (Observed.extend next)
    [
      ("waiting", "loading r1-8");
      ("waiting, timed out", "loading r1-8");
      ("waiting, invalidated", "loading r1-8!");
      ("rereading", "1 fresh reading r1-8");
      ("rereading, invalidated", "1 stale reading r1-8!");
    ];
  (* A read sent at the held read's deadline finds that call timed out. *)
  check "reserve r9-15" (Observed.reserve (read 9 15))
    [
      ("waiting", "loading r9-15");
      ("rereading", "1 fresh reading r9-15");
    ];
  check "reserve r8-15" (Observed.reserve (read 8 15))
    [
      ("waiting", "loading r0-9");
      ("rereading", "1 fresh reading r0-9");
    ];
  check "supersede r1-8" (Observed.supersede next)
    [
      ("unreported", "loading r1-8");
      ("absent", "loading r1-8");
      ("failed", "loading r1-8");
      ("waiting", "loading r1-8");
      ("waiting, timed out", "loading r1-8");
      ("waiting, other epoch", "loading r1-8");
      ("waiting, invalidated", "loading r1-8");
      ("fresh", "1 fresh reading r1-8");
      ("stale", "1 stale reading r1-8");
      ("read failed", "1 stale reading r1-8");
      ("rereading", "1 fresh reading r1-8");
      ("rereading, timed out", "1 fresh reading r1-8");
      ("rereading, invalidated", "1 stale reading r1-8");
    ];
  check "settle (answer 7)" (Observed.settle (Observed.answer ~observed_at:(s 2) 7))
    [
      ("unreported", "7 fresh idle");
      ("absent", "7 fresh idle");
      ("failed", "7 fresh idle");
      ("waiting", "7 fresh idle");
      ("waiting, timed out", "7 fresh idle");
      ("waiting, other epoch", "7 fresh idle");
      ("waiting, invalidated", "7 stale idle");
      ("fresh", "7 fresh idle");
      ("stale", "7 fresh idle");
      ("read failed", "7 fresh idle");
      ("rereading", "7 fresh idle");
      ("rereading, timed out", "7 fresh idle");
      ("rereading, invalidated", "7 stale idle");
    ];
  check "invalidate" Observed.invalidate
    [
      ("unreported", "unreported");
      ("absent", "absent");
      ("failed", "failed retryable");
      ("waiting", "loading r0-9!");
      ("waiting, timed out", "loading r0-0!");
      ("waiting, other epoch", "loading r0-9'!");
      ("waiting, invalidated", "loading r0-9!");
      ("fresh", "1 stale idle");
      ("stale", "1 stale idle");
      ("read failed", "1 stale read_failed retryable");
      ("rereading", "1 stale reading r0-9!");
      ("rereading, timed out", "1 stale reading r0-0!");
      ("rereading, invalidated", "1 stale reading r0-9!");
    ];
  check "settle (answer_failed final)" fail
    [
      ("unreported", "failed final");
      ("absent", "failed final");
      ("failed", "failed final");
      ("waiting", "failed final");
      ("waiting, timed out", "failed final");
      ("waiting, other epoch", "failed final");
      ("waiting, invalidated", "failed retryable");
      ("fresh", "1 stale read_failed final");
      ("stale", "1 stale read_failed final");
      ("read failed", "1 stale read_failed final");
      ("rereading", "1 stale read_failed final");
      ("rereading, timed out", "1 stale read_failed final");
      ("rereading, invalidated", "1 stale read_failed retryable");
    ];
  check "settle answer_absent" (Observed.settle Observed.answer_absent)
    [
      ("unreported", "absent");
      ("absent", "absent");
      ("failed", "absent");
      ("waiting", "absent");
      ("waiting, timed out", "absent");
      ("waiting, other epoch", "absent");
      ("waiting, invalidated", "unreported");
      ("fresh", "absent");
      ("stale", "absent");
      ("read failed", "absent");
      ("rereading", "absent");
      ("rereading, timed out", "absent");
      ("rereading, invalidated", "unreported");
    ];
  check "without_value" Observed.without_value
    [
      ("unreported", "unreported");
      ("absent", "absent");
      ("failed", "failed final");
      ("waiting", "loading r0-9");
      ("waiting, timed out", "loading r0-0");
      ("waiting, other epoch", "loading r0-9'");
      ("waiting, invalidated", "loading r0-9!");
      ("fresh", "unreported");
      ("stale", "unreported");
      ("read failed", "unreported");
      ("rereading", "loading r0-9");
      ("rereading, timed out", "loading r0-0");
      ("rereading, invalidated", "loading r0-9!");
    ];
  check "settle answer_not_ready" (Observed.settle Observed.answer_not_ready)
    [
      ("unreported", "unreported");
      ("absent", "absent");
      ("failed", "failed retryable");
      ("waiting", "unreported");
      ("waiting, timed out", "unreported");
      ("waiting, other epoch", "unreported");
      ("waiting, invalidated", "unreported");
      ("fresh", "1 stale idle");
      ("stale", "1 stale idle");
      ("read failed", "1 stale idle");
      ("rereading", "1 stale idle");
      ("rereading, timed out", "1 stale idle");
      ("rereading, invalidated", "1 stale idle");
    ];
  check "map succ" (Observed.map succ)
    [
      ("waiting, invalidated", "loading r0-9!");
      ("read failed", "2 stale read_failed final");
      ("rereading, invalidated", "2 stale reading r0-9!");
    ];
  Alcotest.(check bool) "equal tells a value being re-read from one that is not" false
    (Observed.equal Int.equal value (rereading out));
  Alcotest.(check bool) "equal tells an invalidated read from one that is not" false
    (Observed.equal Int.equal (waiting out) (Observed.invalidate (waiting out)))

(* ---- (f) Observed / Format_val never collapse Unreported/Absent to 0, plus core contracts ---- *)
let test_observed_and_format_val () =
  let t0 = Clock.Mono.of_ns 1_000_000_000L in
  let unrep : float Observed.t = Observed.unreported in
  let abs_v : float Observed.t = Observed.absent in
  let load_v : float Observed.t = Observed.reserve (Observed.read ~epoch:Epoch.initial ~since_ns:t0 ~deadline_ns:t0) Observed.unreported in
  let fail_v : float Observed.t =
    Observed.failed ~reason:"timeout" ~retryable:true ~at:t0
  in
  let present_v = Observed.known ~observed_at:t0 95.7 in
  Alcotest.(check (option (float 0.001))) "Unreported to_option is None" None
    (Observed.to_option unrep);
  Alcotest.(check (option (float 0.001))) "Absent to_option is None" None
    (Observed.to_option abs_v);
  let en_unrep = Format_val.format_observed Format_val.Usd unrep ~lang:Say.Lang_en in
  let ko_unrep = Format_val.format_observed Format_val.Usd unrep ~lang:Say.Lang_ko in
  let en_abs = Format_val.format_observed Format_val.Count abs_v ~lang:Say.Lang_en in
  let en_load = Format_val.format_observed Format_val.Count load_v ~lang:Say.Lang_en in
  let en_fail = Format_val.format_observed Format_val.Count fail_v ~lang:Say.Lang_en in
  Alcotest.(check string) "Unreported EN" "? Unreported" en_unrep;
  Alcotest.(check string) "Unreported KO" "? 미보고" ko_unrep;
  Alcotest.(check string) "Absent never 0" "—" en_abs;
  Alcotest.(check bool) "Unreported never $0.00" false (String.equal en_unrep "$0.00");
  Alcotest.(check bool) "Absent never 0" false (String.equal en_abs "0");
  Alcotest.(check bool) "Loading never 0" false (String.equal en_load "0");
  Alcotest.(check bool) "Failed never 0" false (String.equal en_fail "0");
  Alcotest.(check string) "Present Percent" "95.7%"
    (Format_val.format_observed Format_val.Percent present_v ~lang:Say.Lang_en);
  Alcotest.(check string) "Stale tagged with △" "△ 95.7%"
    (Format_val.format_observed Format_val.Percent (Observed.invalidate present_v) ~lang:Say.Lang_en);

  (* Explicit $0 Sub / $0 Exhausted / ? Unreported *)
  Alcotest.(check string) "$0 Sub EN" "$0 Sub"
    (Format_val.format_cost Format_val.Subscription_zero ~lang:Say.Lang_en);
  Alcotest.(check string) "$0 Exhausted EN" "$0 Exhausted"
    (Format_val.format_cost Format_val.Exhausted_zero ~lang:Say.Lang_en);
  Alcotest.(check string) "? Unreported EN" "? Unreported"
    (Format_val.format_cost Format_val.Unreported ~lang:Say.Lang_en);
  Alcotest.(check string) "Amount USD" "$40.95"
    (Format_val.format_cost (Format_val.Amount 40.95) ~lang:Say.Lang_en);
  Alcotest.(check string) "Amount below a cent keeps its digits" "$0.00004"
    (Format_val.format_cost (Format_val.Amount 0.00004) ~lang:Say.Lang_en);
  Alcotest.(check string) "Usd below a cent" "$0.009"
    (Format_val.format_value Format_val.Usd 0.009);
  Alcotest.(check string) "Usd rounding up to a cent" "$0.01"
    (Format_val.format_value Format_val.Usd 0.0099996);
  Alcotest.(check string) "Usd zero stays two decimals" "$0.00"
    (Format_val.format_value Format_val.Usd 0.0);
  Alcotest.(check string) "Usd negative below a cent" "-$0.004"
    (Format_val.format_value Format_val.Usd (-0.004));
  Alcotest.(check string) "Credit USD" "$25.50"
    (Format_val.format_credit_amount ~currency:"USD" 25.5);
  Alcotest.(check string) "Credit small positive USD" "$<0.01"
    (Format_val.format_credit_amount ~currency:"USD" 0.004);
  Alcotest.(check string) "Credit CNY" "CNY 50.00"
    (Format_val.format_credit_amount ~currency:"CNY" 50.0);
  Alcotest.(check string) "Credit RMB alias" "CNY 12.34"
    (Format_val.format_credit_amount ~currency:"RMB" 12.34);
  Alcotest.(check string) "Credit unit" "2500.75 cr"
    (Format_val.format_credit_amount ~currency:"credits" 2500.75);
  Alcotest.(check string) "Credit NaN formats as ?" "?"
    (Format_val.format_credit_amount ~currency:"USD" Float.nan);
  Alcotest.(check string) "Credit_amount cost_state CNY" "CNY 50.00"
    (Format_val.format_cost
       (Format_val.Credit_amount
          { remaining = 50.0; total = None; currency = "CNY" })
       ~lang:Say.Lang_en);
  let overage_active_en =
    Format_val.format_cost (Format_val.Overage { in_use = true }) ~lang:Say.Lang_en
  in
  let overage_ready_en =
    Format_val.format_cost (Format_val.Overage { in_use = false }) ~lang:Say.Lang_en
  in
  let overage_active_ko =
    Format_val.format_cost (Format_val.Overage { in_use = true }) ~lang:Say.Lang_ko
  in
  let overage_ready_ko =
    Format_val.format_cost (Format_val.Overage { in_use = false }) ~lang:Say.Lang_ko
  in
  Alcotest.(check bool) "Overage active vs ready distinct EN" false
    (String.equal overage_active_en overage_ready_en);
  Alcotest.(check bool) "Overage active vs ready distinct KO" false
    (String.equal overage_active_ko overage_ready_ko);
  Alcotest.(check bool) "Overage ready KO non-empty" true
    (String.length overage_ready_ko > 0);
  Alcotest.(check string) "Compact count" "38.7k"
    (Format_val.format_value Format_val.Count 38_700.);
  Alcotest.(check string) "Candles" "12.400 C"
    (Format_val.format_value Format_val.Candles 12.4);

  (* Exit_reason wire contract *)
  Alcotest.(check string) "SIGTERM wire line"
    "[masc-tui] exit: normal (signal SIGTERM)"
    (Exit_reason.wire_line (Exit_reason.Terminate "SIGTERM"));
  Alcotest.(check string) "Exception wire line"
    "[masc-tui] exit: abnormal (exception boom)"
    (Exit_reason.wire_line (Exit_reason.Exception "boom"));

  (* Nav converged counts *)
  Alcotest.(check int) "6 workspaces" 6 (List.length Nav.all_workspaces);
  Alcotest.(check int) "6 work tabs" 6 (List.length Nav.all_work_tabs);
  Alcotest.(check int) "5 knowledge tabs" 5 (List.length Nav.all_knowledge_tabs);
  Alcotest.(check int) "34 unified menu items" 34 (List.length Nav.all_menu_items);
  List.iteri
    (fun idx (it : Nav.menu_item) ->
      Alcotest.(check int)
        (Printf.sprintf "menu_item_index round-trip #%d" idx)
        idx (Nav.menu_item_index it.target))
    Nav.all_menu_items;
  Alcotest.(check int) "6 runtime tabs" 6 (List.length Nav.all_runtime_tabs);
  Alcotest.(check int) "4 infra tabs" 4 (List.length Nav.all_infra_tabs);
  Alcotest.(check int) "6 keeper tabs" 6 (List.length Nav.all_keeper_tabs);
  Alcotest.(check int) "5 settings tabs" 5 (List.length Nav.all_settings_tabs);
  Alcotest.(check bool) "strict workspace_of_index 0 = None" true
    (Option.is_none (Nav.workspace_of_index 0));
  Alcotest.(check bool) "strict workspace_of_index 7 = None" true
    (Option.is_none (Nav.workspace_of_index 7))

let test_hit_map_probe_clipboard () =
  (* Hit_map painter's order *)
  let hm =
    Cell_grid.Hit_map.empty
    |> Cell_grid.Hit_map.add ~rect:(Rect.make ~x:0 ~y:0 ~w:20 ~h:10) ~target:`Panel
    |> Cell_grid.Hit_map.add ~rect:(Rect.make ~x:5 ~y:2 ~w:6 ~h:4) ~target:`Modal
  in
  Alcotest.(check bool) "modal wins overlap" true
    (Cell_grid.Hit_map.hit_test hm ~x:6 ~y:3 = Some `Modal);
  Alcotest.(check bool) "panel outside modal" true
    (Cell_grid.Hit_map.hit_test hm ~x:1 ~y:1 = Some `Panel);
  Alcotest.(check bool) "outside all is None" true
    (Cell_grid.Hit_map.hit_test hm ~x:25 ~y:1 = None);

  (* Probe filters OSC 10/11 + CSI 16t + Kitty graphics while preserving user replay *)
  let stream =
    "a\x1b[6;18;9t\x1b]10;rgb:eeee/f0f0/ffff\x1b\\\x1b]11;rgb:0000/0000/0808\x1b\\\x1b_Gi=31;OK\x1b\\b"
  in
  let res = Probe.decode ~palette_requested:true stream in
  Alcotest.(check string) "user bytes replayed in order" "ab" res.replay;
  Alcotest.(check bool) "palette observed" true (Option.is_some res.palette);
  Alcotest.(check bool) "cell_pixels observed" true (res.cell_pixels = Some (9, 18));
  Alcotest.(check bool) "graphics supported" true
    (Option.equal Probe.equal_graphics_reply res.graphics (Some Probe.Graphics_supported));

  (* Clipboard OSC 52 *)
  Alcotest.(check string) "OSC 52 direct" "\x1b]52;c;aGk=\x1b\\"
    (Clipboard.osc52_sequence "hi");
  Alcotest.(check bool) "OSC 52 tmux wrapped" true
    (String.starts_with ~prefix:"\x1bPtmux;" (Clipboard.osc52_sequence ~in_tmux:true "hi"));

  (* Terminal_out enter/leave sequences toggle DECSET 1004 focus reporting and
     reset DECSCUSR cursor shape before showing cursor *)
  let enter_kitty =
    Terminal_out.enter_screen_seq ~keyboard:Terminal_out.Kitty ~mouse:false
      ~bracketed_paste:true
  in
  Alcotest.(check bool) "enter enables CSI ?1004h focus reporting" true
    (string_contains ~needle:"\x1b[?1004h" enter_kitty);
  let leave = Terminal_out.leave_screen_seq ~keyboard:Terminal_out.Kitty in
  Alcotest.(check bool) "leave pops Kitty keyboard" true
    (String.starts_with ~prefix:"\x1b[<u" leave);
  Alcotest.(check bool) "leave disables CSI ?1004l focus reporting" true
    (string_contains ~needle:"\x1b[?1004l" leave);
  Alcotest.(check bool) "leave resets DECSCUSR before show-cursor" true
    (string_contains ~needle:"\x1b[0 q\x1b[?25h" leave);
  let keyboard = Terminal_out.Xterm in
  Alcotest.(check bool) "tmux uses modifyOtherKeys mode 2" true
    (string_contains ~needle:"\x1b[>4;2m"
       (Terminal_out.enter_screen_seq ~keyboard ~mouse:false ~bracketed_paste:true));
  Alcotest.(check bool) "tmux clears modifyOtherKeys on release" true
    (String.starts_with ~prefix:"\x1b[>4;0m"
       (Terminal_out.leave_screen_seq ~keyboard));

  (* Health 3-channel predicates *)
  let attn = Health.Pending_ask { ask_id = "a1"; keeper = "k1" } in
  Alcotest.(check bool) "Needs_attention requires human action" true
    (Health.requires_human_action (Health.Needs_attention attn));
  Alcotest.(check bool) "Healthy does not require human action" false
    (Health.requires_human_action Health.Healthy);
  Alcotest.(check bool) "Reconnecting is not live transport" false
    (Health.is_transport_live
       (Health.Reconnecting
          { last_live_ns = None; attempt = 1; reason = Health.Timeout }))

(* ---- (f) Terminal_out non-blocking >64 KB EAGAIN write integrity ---- *)
let test_terminal_out_nonblock_pipe_large_frame () =
  let safe_close fd =
    match Unix.close fd with () -> () | exception Unix.Unix_error _ -> ()
  in
  let rd, wr = Unix.pipe () in
  Fun.protect
    ~finally:(fun () ->
      safe_close rd;
      safe_close wr)
    (fun () ->
      Unix.set_nonblock wr;
      (* Build an ~80 KB CSI 2026 frame containing multi-byte Korean UTF-8 *)
      let unit_row =
        "\x1b[38;2;96;165;250m작업·파이프라인·키퍼·샌드박스 0123456789ABCDEF\x1b[0m\r\n"
      in
      let buf = Buffer.create 84_000 in
      Buffer.add_string buf "\x1b[?2026h";
      while Buffer.length buf < 80 * 1024 do
        Buffer.add_string buf unit_row
      done;
      Buffer.add_string buf "\x1b[?2026l";
      let payload = Buffer.contents buf in
      let received = Buffer.create (String.length payload) in
      let reader_err = ref None in
      let reader =
        Thread.create
          (fun () ->
            let scratch = Bytes.create 2048 in
            let rec drain () =
              match Unix.read rd scratch 0 (Bytes.length scratch) with
              | 0 -> ()
              | n ->
                  Buffer.add_subbytes received scratch 0 n;
                  Thread.delay 0.0005;
                  drain ()
              | exception Unix.Unix_error (Unix.EINTR, _, _) -> drain ()
              | exception Unix.Unix_error (err, _, _) ->
                  reader_err := Some (Unix.error_message err)
            in
            drain ())
          ()
      in
      let progress_calls = ref 0 in
      let res =
        Terminal_out.write_all_fd ~stall_limit_s:5.0
          ~on_progress:(fun () -> incr progress_calls)
          wr payload
      in
      safe_close wr;
      Thread.join reader;
      (match !reader_err with
      | None -> ()
      | Some msg -> Alcotest.fail ("reader error: " ^ msg));
      (match res with
      | Ok () -> ()
      | Error err ->
          Alcotest.failf "write_all_fd failed on non-blocking pipe: %s"
            (Unix.error_message err));
      let got = Buffer.contents received in
      Alcotest.(check int) "100% of >64KB payload bytes received"
        (String.length payload) (String.length got);
      Alcotest.(check bool) "payload byte-for-byte identical" true
        (String.equal payload got);
      Alcotest.(check bool) "chunked writes occurred across EAGAIN" true
        (!progress_calls >= 2));

  (* Verify stalled non-blocking pipe aborts cleanly within stall_limit_s *)
  let rd2, wr2 = Unix.pipe () in
  Fun.protect
    ~finally:(fun () ->
      safe_close rd2;
      safe_close wr2)
    (fun () ->
      Unix.set_nonblock wr2;
      let huge = String.make (256 * 1024) 'x' in
      match Terminal_out.write_all_fd ~stall_limit_s:0.08 wr2 huge with
      | Error Unix.EAGAIN -> ()
      | Error err ->
          Alcotest.failf "expected EAGAIN stall error, got %s"
            (Unix.error_message err)
      | Ok () -> Alcotest.fail "expected stall error on unread pipe");

  (* Non-finite or <=0 stall_limit_s clamps cleanly across partial writes *)
  List.iter
    (fun bad_limit ->
      let rd3, wr3 = Unix.pipe () in
      Fun.protect
        ~finally:(fun () ->
          safe_close rd3;
          safe_close wr3)
        (fun () ->
          Unix.set_nonblock wr3;
          let msg = "clamped-limit-ok" in
          (match Terminal_out.write_all_fd ~stall_limit_s:bad_limit wr3 msg with
          | Ok () -> ()
          | Error err ->
              Alcotest.failf "expected clamped limit Ok, got %s"
                (Unix.error_message err));
          safe_close wr3;
          let buf = Bytes.create 64 in
          let n = Unix.read rd3 buf 0 (Bytes.length buf) in
          Alcotest.(check string) "clamped write payload intact" msg
            (Bytes.sub_string buf 0 n)))
    [ Float.nan; Float.neg_infinity; -1.0; 0.0 ]

let test_text_util () =
  Alcotest.(check int) "clamp_index empty" 0 (Text_util.clamp_index 0 3);
  Alcotest.(check int) "clamp_index neg" 0 (Text_util.clamp_index 5 (-2));
  Alcotest.(check int) "clamp_index hi" 4 (Text_util.clamp_index 5 99);
  Alcotest.(check int) "clamp_index mid" 2 (Text_util.clamp_index 5 2);
  Alcotest.(check bool) "contains_ci empty needle" true
    (Text_util.contains_ci ~needle:"" "anything");
  Alcotest.(check bool) "contains_ci mixed case" true
    (Text_util.contains_ci ~needle:"KeEpEr" "masc_keeper_status");
  Alcotest.(check bool) "contains_ci miss" false
    (Text_util.contains_ci ~needle:"missing" "short");
  Alcotest.(check string) "sanitize_single_line collapses controls and spaces"
    "hello world"
    (Text_util.sanitize_single_line "  hello\n\t\r  \x07world  ");
  Alcotest.(check string) "sanitize_single_line strips ANSI CSI/OSC and DEL"
    "red link ok"
    (Text_util.sanitize_single_line
       "\x1b[31mred\x1b[0m \x1b]8;;https://example.com\x07link\x1b]8;;\x1b\\ ok\x7f");
  Alcotest.(check int) "Grapheme.pad_right aligns wide CJK to exact cell width"
    10
    (Grapheme.display_width (Grapheme.pad_right ~width:10 "가나다"));
  Alcotest.(check int) "Grapheme.pad_right truncates wide CJK cleanly"
    5
    (Grapheme.display_width (Grapheme.pad_right ~width:5 "가나다라마"));
  Alcotest.(check string) "short_hash trims and truncates" "abcdef12"
    (Text_util.short_hash "  abcdef1234567890  ");
  Alcotest.(check string) "short_hash custom len" "abc"
    (Text_util.short_hash ~len:3 "abcdef");
  Alcotest.(check string) "short_hash negative len clamps to 0" ""
    (Text_util.short_hash ~len:(-4) "abcdef");
  (* UTF-8 cursor helpers: "a가b" has bytes [0:'a'; 1..3:'가'; 4:'b'] *)
  let u = "a가b" in
  Alcotest.(check int) "clamp_utf8_cursor aligns mid-UTF-8 back to char start" 1
    (Text_util.clamp_utf8_cursor u 2);
  Alcotest.(check int) "clamp_utf8_cursor aligns 2nd cont byte back to char start" 1
    (Text_util.clamp_utf8_cursor u 3);
  Alcotest.(check int) "clamp_utf8_cursor clamps negative to 0" 0
    (Text_util.clamp_utf8_cursor u (-5));
  Alcotest.(check int) "clamp_utf8_cursor clamps overflow to len" 5
    (Text_util.clamp_utf8_cursor u 99);
  (* Format_val shared age / hhmm helpers *)
  Alcotest.(check string) "format_age_short <5s is now" "now"
    (Format_val.format_age_short ~now_unix:1000.0 997.0);
  Alcotest.(check string) "format_age_short 125s" "2m5s"
    (Format_val.format_age_short ~now_unix:1000.0 875.0);
  Alcotest.(check (option string)) "format_hhmm_opt UTC midnight + 90m"
    (Some "01:30") (Format_val.format_hhmm_opt 5400.0);
  Alcotest.(check (option string)) "format_hhmm_opt KST offset"
    (Some "10:30") (Format_val.format_hhmm_opt ~tz_offset_sec:32400 5400.0);
  Alcotest.(check (option string)) "format_hhmm_opt invalid <=0"
    None (Format_val.format_hhmm_opt 0.0)

(* ---- Text_cursor: one line editor for every place that takes text ---- *)

(* A text with [|] where the cursor stands. *)
let with_cursor marked =
  let at = String.index marked '|' in
  ( String.sub marked 0 at
    ^ String.sub marked (at + 1) (String.length marked - at - 1)
  , at )

let test_text_cursor_edits () =
  List.iter
    (fun (what, edit, before, after) ->
      let text, cursor = with_cursor before in
      Alcotest.(check (pair string int)) what (with_cursor after)
        (Text_cursor.apply edit ~text ~cursor))
    [
      ("Backspace takes a joined emoji whole", Text_cursor.Backspace, "a👨‍👩‍👧|b", "a|b");
      ("Backspace takes a flag whole", Backspace, "a🇰🇷|", "a|");
      ("Backspace at the start changes nothing", Backspace, "|ab", "|ab");
      ("Delete takes a joined emoji whole", Delete, "a|👨‍👩‍👧b", "a|b");
      ("the cursor stands after a typed tab", Insert "\t", "a|b", "a\t|b");
      ("a word ends at a slash", Kill_word, "read lib/가나/b.ml|", "read lib/가나/|");
      ("a word ends at a space", Kill_word, "hello 한글| world", "hello | world");
      ("a word to the left", Move Word_left, "read lib/가나/|", "read lib/|가나/");
      ("a word to the right", Move Word_right, "read |lib/가나/", "read lib/|가나/");
      ("the lines above stay", Kill_line_start, "one\ntwo|", "one\n|");
      ("at the start of a line it joins the line above", Kill_line_start, "one\n|two", "one|two");
      ("the line above, under the same column", Move Line_up, "가나다\nabcd|e", "가나|다\nabcde");
      ("a wide character is not entered", Move Line_up, "가나다\nabc|de", "가|나다\nabcde");
      ("the line below, under the same column", Move Line_down, "가나|다\nabcde", "가나다\nabcd|e");
      ("the line below is shorter", Move Line_down, "abcd|\nab", "abcd\nab|");
      ("the ends of a line", Move Line_start, "one\ntw|o", "one\n|two");
      ("the ends of the text", Move Text_start, "one\ntw|o", "|one\ntwo");
    ];
  Alcotest.(check (pair string int)) "a cursor inside a character steps back"
    ("한!글", 4)
    (Text_cursor.apply (Insert "!") ~text:"한글" ~cursor:4)

let test_text_cursor_keys () =
  let typed ?(ctrl = false) ?(alt = false) key before =
    let event : Input_decoder.key_event =
      { key; mods = { Input_decoder.no_mods with ctrl; alt } }
    in
    let text, cursor = with_cursor before in
    Text_cursor.edit_of_key event
    |> Option.map (fun edit -> Text_cursor.apply edit ~text ~cursor)
  in
  let edited = Alcotest.(option (pair string int)) in
  Alcotest.check edited "Alt+Backspace takes a word" (Some (with_cursor "one |"))
    (typed ~alt:true Input_decoder.Backspace "one two|");
  Alcotest.check edited "Ctrl+Left goes a word back" (Some (with_cursor "one |two"))
    (typed ~ctrl:true Input_decoder.Left "one two|");
  Alcotest.check edited "Home stays in the line" (Some (with_cursor "one\n|two"))
    (typed Input_decoder.Home "one\ntwo|");
  Alcotest.check edited "Ctrl+Home goes to the start" (Some (with_cursor "|one\ntwo"))
    (typed ~ctrl:true Input_decoder.Home "one\ntwo|");
  Alcotest.check edited "Ctrl+K is not an edit" None
    (typed ~ctrl:true (Input_decoder.Char "k") "one|")

let () =
  Alcotest.run "masc_tui_v2_core_term"
    [
      ( "cell_grid_and_grapheme",
        [
          Alcotest.test_case "wide CJK overwrite partner cleanup" `Quick test_wide_cjk_overwrite;
          Alcotest.test_case "control stripping & glyph width-1" `Quick test_grapheme_sanitize_and_glyphs;
          Alcotest.test_case "reveal_hidden marks every character sanitize drops" `Quick
            test_reveal_hidden_marks_what_sanitize_drops;
          Alcotest.test_case "put_text fast vs general loop parity" `Quick test_put_text_fast_general_parity;
          Alcotest.test_case "256-entry Braille LUT UTF-8 validity" `Quick test_braille_lut;
        ] );
      ( "presenter",
        [
          Alcotest.test_case "CSI 2026 diff & 0-dirty 2nd frame" `Quick test_presenter_diff_and_csi2026;
          Alcotest.test_case "atomic CSI 2026 overlays, invalidate_rect, caps guard & DECSCUSR" `Quick
            test_presenter_atomic_overlay_invalidation_and_cursor;
          Alcotest.test_case "the terminal shows the grid that was drawn" `Quick
            test_the_terminal_shows_the_grid;
        ] );
      ( "terminal_out",
        [
          Alcotest.test_case "non-blocking >64KB pipe EAGAIN integrity & stall bound"
            `Quick test_terminal_out_nonblock_pipe_large_frame;
        ] );
      ( "input_decoder",
        [
          Alcotest.test_case "Kitty CSI u + legacy + mouse + paste + Korean" `Quick test_input_decoder;
        ] );
      ( "text_cursor",
        [
          Alcotest.test_case "every edit" `Quick test_text_cursor_edits;
          Alcotest.test_case "keys" `Quick test_text_cursor_keys;
        ] );
      ( "theme",
        [
          Alcotest.test_case "terminfo Tc enables Truecolor" `Quick
            test_terminfo_truecolor;
          Alcotest.test_case "WCAG/Oklab >= 4.5:1 across all presets" `Quick test_theme_contrast;
        ] );
      ( "core_contracts",
        [
          Alcotest.test_case "Observed / Format_val / Exit_reason / Nav" `Quick test_observed_and_format_val;
          Alcotest.test_case "An answer settles fresh on any slot no notice touched" `Quick test_observed_settle;
          Alcotest.test_case "Every read transition on every slot state" `Quick test_observed_transitions;
          Alcotest.test_case "Hit_map / Probe / Clipboard / Health" `Quick test_hit_map_probe_clipboard;
          Alcotest.test_case "Text_util shared SSOT helpers" `Quick test_text_util;
        ] );
    ]
