open Masc_tui_core
open Masc_tui_term
open Masc_tui_protocol
open Masc_tui_store

let now = Clock.Mono.of_ns 1_000_000_000L
let theme = Theme.of_preset Theme.Midnight

let knowledge ~mime content =
  let artifact : Wire_artifacts.artifact_entry =
    {
      id = "artifact-rows";
      revision = 1;
      title = "Rows";
      summary = "";
      author = "alpha";
      created_at_unix = 0.;
      body = { sha256 = "sha-rows"; bytes = String.length content; mime };
    }
  in
  let detail : Wire_artifacts.published_artifact_detail =
    { artifact; content; revisions = []; sharing = None }
  in
  ( artifact
  , Knowledge_state.empty
    |> Knowledge_documents_store.apply_artifacts ~observed_at:now [ artifact ]
    |> Knowledge_documents_store.apply_artifact_detail ~observed_at:now detail )

let source_rows ~width content =
  let artifact, knowledge = knowledge ~mime:"text/html" content in
  Artifact_body.rows ~theme ~lang:Say.Lang_en ~width
    (Knowledge_documents_store.toggle_artifact_view_mode knowledge)
    artifact

let gutter_and_text = function
  | Artifact_body.Plain { gutter; text; _ } -> (gutter, text)
  | Artifact_body.Html _ | Artifact_body.Markdown _ ->
      Alcotest.fail "the source is not drawn as a document"

let test_a_long_source_line_keeps_every_character () =
  let long = String.init 200 (fun i -> Char.chr (Char.code 'a' + (i mod 26))) in
  let width = 40 in
  let rows = List.map gutter_and_text (source_rows ~width (long ^ "\nlast")) in
  List.iter
    (fun (gutter, text) ->
      Alcotest.(check bool) "a row fits" true
        (Grapheme.display_width (gutter ^ text) <= width))
    rows;
  let first_line, last_line =
    List.partition (fun (gutter, _) -> not (String.equal (String.trim gutter) "2")) rows
  in
  Alcotest.(check string) "nothing of the long line is lost" long
    (String.concat "" (List.map snd first_line));
  Alcotest.(check (list string)) "the next line has its own number" [ "last" ]
    (List.map snd last_line)

let test_a_match_across_a_cut_is_in_the_row_it_starts_in () =
  let width = 40 in
  let first_row_text =
    match source_rows ~width (String.make 200 '.') with
    | row :: _ -> String.length (snd (gutter_and_text row))
    | [] -> Alcotest.fail "the source has rows"
  in
  let cut = String.make (first_row_text - 3) '.' ^ "needle" in
  let rows = source_rows ~width (cut ^ "\nplain\na Needle") in
  Alcotest.(check (list int)) "rows a match starts in" [ 0; 3 ]
    (Artifact_body.matches ~query:" NEEDLE " rows);
  Alcotest.(check (list int)) "a blank query matches nothing" []
    (Artifact_body.matches ~query:"  " rows)

let test_two_widths_are_both_kept () =
  let content = "one line\nand another" in
  let tab = source_rows ~width:60 content in
  let window = source_rows ~width:40 content in
  Alcotest.(check bool) "the tab's rows are not wrapped again" true
    (tab == source_rows ~width:60 content);
  Alcotest.(check bool) "nor the window's" true
    (window == source_rows ~width:40 content)

let test_found_rows_stand_out_in_every_format () =
  let html = "<p>needle</p>\n<p>plain</p>\n<p>needle</p>" in
  let width = 40 in
  let check format ~mime ~view content =
    let artifact, knowledge = knowledge ~mime content in
    let rows =
      Artifact_body.rows ~theme ~lang:Say.Lang_en ~width (view knowledge) artifact
    in
    let height = List.length rows in
    let grid = Cell_grid.create ~cols:width ~rows:height in
    Masc_tui_screens_core.Artifact_body_view.draw grid
      ~rect:(Rect.make ~x:0 ~y:0 ~w:width ~h:height)
      ~theme ~scroll:0
      ?search:(Artifact_body.search ~query:"needle" ~position:1 rows)
      rows;
    let background y = (Cell_grid.get grid ~x:0 ~y).style.bg in
    let differ what a b =
      Alcotest.(check bool) (format ^ ": " ^ what) false
        (Color.equal (background a) (background b))
    in
    match
      (Artifact_body.matches ~query:"needle" rows, Artifact_body.matches ~query:"plain" rows)
    with
    | [ found; current ], [ plain ] ->
        differ "a found row stands out" found plain;
        differ "the current row stands out more" current found
    | _, _ -> Alcotest.failf "%s: the rows to find are missing" format
  in
  check "page" ~mime:"text/html" ~view:Fun.id html;
  check "source" ~mime:"text/html"
    ~view:Knowledge_documents_store.toggle_artifact_view_mode html;
  check "prose" ~mime:"text/markdown" ~view:Fun.id "needle\n\nplain\n\nneedle"

let row_text grid y =
  List.init (Cell_grid.cols grid) (fun x ->
      match (Cell_grid.get grid ~x ~y).glyph with
      | Cell_grid.Ascii c -> String.make 1 c
      | Cell_grid.Utf8 text -> text
      | Cell_grid.Braille mask -> Cell_grid.braille_utf8 mask
      | Cell_grid.Empty | Cell_grid.Continuation -> "")
  |> String.concat ""

let draws grid text =
  List.init (Cell_grid.rows grid) (row_text grid)
  |> List.exists (Text_util.contains_ci ~needle:text)

let viewer ~cols ~rows knowledge =
  let model = Model.initial ~auth_session:Rbac.admin_session ~cols ~rows () in
  {
    model with
    knowledge;
    nav = { model.nav with overlay = Some (Nav.System_gate Nav.Media_viewer) };
  }

let draw ~cols ~rows model =
  let grid = Cell_grid.create ~cols ~rows in
  Masc_tui_screens_core.Overlays.render ~model ~cache:(Masc_tui_ui.Card.Cache.create ())
    ~rect:(Surface_frame.overlay_rect model) grid;
  grid

let press key model =
  fst
    (Update.step ~now model
       (Msg.Key_event { Input_decoder.key; mods = Input_decoder.no_mods }))

let test_the_viewer_reaches_the_end_of_wide_json () =
  let content =
    Yojson.Safe.to_string
      (`Assoc [ ("wide", `String (String.make 1500 'w')); ("bottom", `String "LAST") ])
  in
  let _, knowledge = knowledge ~mime:"application/json" content in
  List.iter
    (fun (cols, rows) ->
      let opened = viewer ~cols ~rows knowledge in
      Alcotest.(check bool) "the end is below the window" false
        (draws (draw ~cols ~rows opened) "LAST");
      let ended = press Input_decoder.End opened in
      Alcotest.(check bool) "End shows it" true (draws (draw ~cols ~rows ended) "LAST");
      Alcotest.(check int) "Down stays there" ended.knowledge.detail_scroll_offset
        (press Input_decoder.Down ended).knowledge.detail_scroll_offset)
    [ (80, 24); (140, 40) ]

let () =
  Alcotest.run "artifact viewer"
    [
      ( "rows",
        [
          Alcotest.test_case "a long source line keeps every character" `Quick
            test_a_long_source_line_keeps_every_character;
          Alcotest.test_case "a match across a cut is in the row it starts in" `Quick
            test_a_match_across_a_cut_is_in_the_row_it_starts_in;
          Alcotest.test_case "two widths are both kept" `Quick
            test_two_widths_are_both_kept;
          Alcotest.test_case "found rows stand out in every format" `Quick
            test_found_rows_stand_out_in_every_format;
        ] );
      ( "window",
        [
          Alcotest.test_case "the viewer reaches the end of wide JSON" `Quick
            test_the_viewer_reaches_the_end_of_wide_json;
        ] );
    ]
