module Mermaid = Masc_tui_ui.Mermaid
module Grapheme = Masc_tui_term.Grapheme

let node_id =
  let scope_text = function
    | Mermaid.Top_level -> ""
    | Mermaid.Inside id -> " of " ^ id
  in
  let scope_equal a b =
    match a, b with
    | Mermaid.Top_level, Mermaid.Top_level -> true
    | Mermaid.Inside a, Mermaid.Inside b -> String.equal a b
    | Mermaid.Top_level, Mermaid.Inside _ | Mermaid.Inside _, Mermaid.Top_level ->
        false
  in
  Alcotest.testable
    (fun fmt id ->
      Format.pp_print_string fmt
        (match id with
         | Mermaid.Named name -> name
         | Mermaid.Initial scope -> "[*] start" ^ scope_text scope
         | Mermaid.Final scope -> "[*] end" ^ scope_text scope))
    (fun a b ->
      match a, b with
      | Mermaid.Named a, Mermaid.Named b -> String.equal a b
      | Mermaid.Initial a, Mermaid.Initial b | Mermaid.Final a, Mermaid.Final b ->
          scope_equal a b
      | Mermaid.Named _, (Mermaid.Initial _ | Mermaid.Final _)
      | Mermaid.Initial _, (Mermaid.Named _ | Mermaid.Final _)
      | Mermaid.Final _, (Mermaid.Named _ | Mermaid.Initial _) ->
          false)

let render ?(cols = 80) source =
  match Mermaid.render ~cols source with
  | Ok drawn -> drawn
  | Error (Mermaid.Unsupported what) -> Alcotest.failf "unsupported: %s" what
  | Error (Mermaid.Parse_error { line; what }) ->
      Alcotest.failf "line %d: %s" line what
  | Error (Mermaid.Too_wide { cells; cols; _ }) ->
      Alcotest.failf "%d cells in %d cols" cells cols

let failure ?(cols = 80) source =
  match Mermaid.render ~cols source with
  | Ok drawn -> Alcotest.failf "drew %d rows instead of failing" (List.length drawn)
  | Error err -> err

let contains needle haystack =
  let n = String.length needle and h = String.length haystack in
  let rec go i =
    i + n <= h && (String.sub haystack i n = needle || go (i + 1))
  in
  n = 0 || go 0

let parsed source =
  match Mermaid.parse source with
  | Ok (Mermaid.Graph g) -> g
  | Ok (Mermaid.Sequence _) -> Alcotest.fail "read as sequence"
  | Error (Mermaid.Unsupported what) -> Alcotest.failf "unsupported: %s" what
  | Error (Mermaid.Parse_error { line; what }) ->
      Alcotest.failf "line %d: %s" line what
  | Error (Mermaid.Too_wide _) -> Alcotest.fail "parse does not measure"

let test_flowchart_parsing_and_shapes () =
  let g =
    parsed
      "flowchart TD\n\
       DB[(Postgres)]\n\
       SUB[[Worker]]\n\
       ST([Pill])\n\
       CIR((Ring))\n\
       REC[Box]\n\
       HEX{{Six}}\n\
       ODD>Flag]\n\
       DB & SUB -->|sync| REC; REC -.-> ODD"
  in
  let shapes = List.map (fun (n : Mermaid.node) -> n.shape) g.nodes in
  Alcotest.(check bool) "all shapes recognized" true
    (shapes
    = [
        Mermaid.Database;
        Mermaid.Subroutine;
        Mermaid.Stadium;
        Mermaid.Circle;
        Mermaid.Rect;
        Mermaid.Hexagon;
        Mermaid.Asymmetric;
      ]);
  Alcotest.(check int) "three edges" 3 (List.length g.edges);
  let rows = render ~cols:100 "flowchart TD\nA[시작] -->|검증| B[완료]" in
  Alcotest.(check bool) "non-empty rows" true (rows <> []);
  List.iter
    (fun row ->
      Alcotest.(check bool) "row fits within 100 cells" true
        (Grapheme.display_width row <= 100))
    rows

let test_korean_and_unicode_display_width () =
  let source = "flowchart LR\nA[한국어 노드] -->|상태| B[결과]" in
  let wide_rows = render ~cols:80 source in
  Alcotest.(check bool) "renders Korean flowchart" true (wide_rows <> []);
  List.iter
    (fun row ->
      Alcotest.(check bool) "row cell width <= 80" true
        (Grapheme.display_width row <= 80))
    wide_rows;
  (* Box around "한국어 노드" needs 11 cells + 4 pad = 15 cells, plus arrow + B[결과] (8 cells)
     -> requires well over 20 cells horizontally, so cols:20 must fail Too_wide and suggest TD! *)
  match failure ~cols:20 source with
  | Mermaid.Too_wide { cells; cols; turning_it_fits = Some Mermaid.Top_down } ->
      Alcotest.(check int) "reported cols" 20 cols;
      Alcotest.(check bool) "measured Korean width > 20" true (cells > 20);
      let turned = render ~cols:20 "flowchart TD\nA[한국어 노드] -->|상태| B[결과]" in
      Alcotest.(check bool) "suggested TD fits" true (turned <> [])
  | Mermaid.Too_wide { turning_it_fits; _ } ->
      Alcotest.failf "expected TD suggestion, got %s"
        (match turning_it_fits with
         | None -> "None"
         | Some d -> Mermaid.direction_word d)
  | Mermaid.Unsupported _ | Mermaid.Parse_error _ ->
      Alcotest.fail "expected Too_wide for narrow Korean LR diagram"

let test_state_diagram_and_composites () =
  let src =
    {|stateDiagram-v2
      [*] --> First
      state First {
          [*] --> second
          second --> [*]
      }
      [*] --> NamedComposite
      NamedComposite: Another Composite
      state NamedComposite {
          [*] --> namedSimple
          namedSimple --> [*]
      }|}
  in
  let g = parsed src in
  Alcotest.(check int) "two top-level composite states" 2 (List.length g.groups);
  Alcotest.(check (list node_id)) "composite state nodes preserve scoped [*]"
    Mermaid.
      [
        Initial Top_level;
        Initial (Inside "First");
        Named "second";
        Final (Inside "First");
        Initial (Inside "NamedComposite");
        Named "namedSimple";
        Final (Inside "NamedComposite");
      ]
    (List.map (fun (n : Mermaid.node) -> n.id) g.nodes);
  let rows = render ~cols:80 src in
  Alcotest.(check bool) "composite state renders" true (rows <> []);
  match
    failure
      "stateDiagram-v2\nstate A {\n[*] --> B\n}\nstate B {\n[*] --> A\n}"
  with
  | Mermaid.Unsupported _ -> ()
  | Mermaid.Parse_error _ | Mermaid.Too_wide _ ->
      Alcotest.fail "expected Unsupported for cyclic composite state"

let test_sequence_diagram () =
  let src =
    "sequenceDiagram\n\
     participant A as Alice\n\
     participant B as 밥\n\
     alt ok\n\
     A->>B: 안녕\n\
     else retry\n\
     B-->>A: 다시\n\
     end"
  in
  (match Mermaid.parse src with
   | Ok (Mermaid.Sequence seq) ->
       Alcotest.(check (list string)) "participants" [ "A"; "B" ]
         (List.map (fun (p : Mermaid.participant) -> p.pid) seq.participants);
       Alcotest.(check (list string)) "aliases" [ "Alice"; "밥" ]
         (List.map (fun (p : Mermaid.participant) -> p.alias) seq.participants)
   | Ok (Mermaid.Graph _) -> Alcotest.fail "expected Sequence"
   | Error _ -> Alcotest.fail "sequence must parse");
  let rows = render ~cols:80 src in
  Alcotest.(check bool) "sequence renders" true (rows <> []);
  List.iter
    (fun row ->
      Alcotest.(check bool) "sequence row <= 80 cells" true
        (Grapheme.display_width row <= 80))
    rows

let test_refusals_and_failures () =
  (match failure "classDiagram\n  Animal <|-- Duck" with
   | Mermaid.Unsupported what ->
       Alcotest.(check string) "unsupported diagram kind" "classDiagram" what
   | Mermaid.Parse_error _ | Mermaid.Too_wide _ ->
       Alcotest.fail "expected Unsupported");
  (match failure "graph TD\nA --> B\nB --> " with
   | Mermaid.Parse_error { line; _ } -> Alcotest.(check int) "line 3" 3 line
   | Mermaid.Unsupported _ | Mermaid.Too_wide _ ->
       Alcotest.fail "expected Parse_error");
  (match failure "graph TD\nA --> A" with
   | Mermaid.Unsupported _ -> ()
   | Mermaid.Parse_error _ | Mermaid.Too_wide _ ->
       Alcotest.fail "expected Unsupported for self edge");
  (match failure "graph TD\nsubgraph One\nA --> B\nend\nB --> C" with
   | Mermaid.Unsupported _ -> ()
   | Mermaid.Parse_error _ | Mermaid.Too_wide _ ->
       Alcotest.fail "expected Unsupported for subgraph crossing");
  (* Standalone combining mark (zero-width) is rejected cleanly *)
  (match failure "graph TD\nA[\xcc\x81]" with
   | Mermaid.Unsupported _ -> ()
   | Mermaid.Parse_error _ | Mermaid.Too_wide _ ->
       Alcotest.fail "expected Unsupported for standalone zero-width mark");
  (* Default-ignorable tag scalar that display_width strips must also be refused *)
  let tag_spoof = "\xe2\x98\xba\xf3\xa0\x80\xa0\xe2\x98\xba\xf3\xa0\x80\xa0" in
  match failure ("graph TD\nA[" ^ tag_spoof ^ "]") with
  | Mermaid.Unsupported _ -> ()
  | Mermaid.Parse_error _ | Mermaid.Too_wide _ ->
      Alcotest.fail "expected Unsupported for stripped default-ignorable tag scalar"

let test_canvas_source_positions_and_undrawn () =
  let ok_fixtures =
    [
      "flowchart TD\nA[repeat] -->|repeat| B[repeat]";
      "flowchart LR\nA[한글] -->|café| B[e\xcc\x81]";
      "sequenceDiagram\nparticipant A as Alice\nparticipant B as Bob\nA->>B: hello";
      "stateDiagram-v2\n[*] --> Active\nActive: label";
    ]
  in
  List.iter
    (fun source ->
      match
        ( Mermaid.render_with_source_labels ~cols:120 source,
          Mermaid.render ~cols:120 source )
      with
      | Ok traced, Ok plain ->
          Alcotest.(check (list string)) "identical rows" plain traced.rendered_rows;
          let labels =
            match traced.labels with
            | Mermaid.Complete ls -> ls
            | Mermaid.Incomplete _ -> Alcotest.fail "expected Complete labels"
          in
          List.iteri
            (fun row text ->
              let positions = traced.rendered_positions.(row) in
              Alcotest.(check int) "one position per byte" (String.length text)
                (Array.length positions);
              Array.iteri
                (fun byte -> function
                  | None -> ()
                  | Some (pos : Mermaid.semantic_position) ->
                      let lbl =
                        List.find
                          (fun (l : Mermaid.sourced_label) -> l.identity = pos.identity)
                          labels
                      in
                      Alcotest.(check char) "glyph matches semantic byte"
                        text.[byte] lbl.text.[pos.byte])
                positions)
            plain
      | _ -> Alcotest.fail ("expected traced render to succeed for: " ^ source))
    ok_fixtures;
  (* Traced and plain rendering agree identically on overlapping-edge refusal *)
  let overlap_src =
    "flowchart TD\nA[repeat] -->|repeat| B[repeat]\nB -->|back| A"
  in
  (match
     ( Mermaid.render_with_source_labels ~cols:120 overlap_src,
       Mermaid.render ~cols:120 overlap_src )
   with
   | Error traced, Error plain ->
       Alcotest.(check bool) "traced and plain agree on refusal" true
         (traced = plain)
   | _ -> Alcotest.fail "expected overlapping parallel edge labels to be refused");
  (* Styling statements interleaved between declarations trigger source fallback *)
  (match
     Mermaid.render_with_status ~cols:120
       "graph TD\nA[first]\nclassDef hot fill:red\nB[second]"
   with
   | Error (Mermaid.Unsupported _) -> ()
   | Ok _ | Error (Mermaid.Parse_error _ | Mermaid.Too_wide _) ->
       Alcotest.fail "interleaved classDef should require source fallback");
  (* Trailing styling is preserved as undrawn_sources *)
  match
    Mermaid.render_with_status ~cols:120
      "graph TD\nA[ok]\n  style A fill:#f00"
  with
  | Ok { undrawn_sources = [ { placement = Mermaid.After_diagram; _ } ]; _ } -> ()
  | _ -> Alcotest.fail "trailing style should report After_diagram undrawn span"

let test_quoted_semicolons_and_class_attachment () =
  let semi_src =
    "flowchart TD\nA[\"a; b\"] --> B[\"#quot;x#quot;\"]\nA --> C[\"c; d\"]; C --> B"
  in
  let g = parsed semi_src in
  Alcotest.(check (list string)) "quoted labels keep semicolons and entities"
    [ "a; b"; "#quot;x#quot;"; "c; d" ]
    (List.map (fun (n : Mermaid.node) -> n.label) g.nodes);
  let semi_rows = render ~cols:100 semi_src in
  Alcotest.(check bool) "quoted semicolon flowchart renders" true
    (semi_rows <> []);
  let cls_src =
    "flowchart TD\n\
     classDef ok fill:#052e16\n\
     classDef warn fill:#451a03\n\
     A[\"hello\"]:::ok --> B[\"world\"]:::warn\n\
     B -.-> C:::ok"
  in
  let gc = parsed cls_src in
  Alcotest.(check (list string)) ":::className attaches cleanly without polluting labels"
    [ "hello"; "world"; "C" ]
    (List.map (fun (n : Mermaid.node) -> n.label) gc.nodes);
  let cls_rows = render ~cols:100 cls_src in
  Alcotest.(check bool) ":::className flowchart renders" true (cls_rows <> []);
  (match Mermaid.render_with_source_labels ~cols:100 "flowchart TD\nA[\"a; b\"]:::ok --> B[\"#quot;x#quot;\"]:::warn" with
   | Ok { labels = Mermaid.Complete _; rendered_rows; _ } ->
       Alcotest.(check bool) "traced render succeeds with quoted ; and :::class"
         true (rendered_rows <> [])
   | Ok { labels = Mermaid.Incomplete _; _ } | Error _ ->
       Alcotest.fail "traced render must map quoted ; and :::class completely");
  match failure "flowchart TD\nA[\"bad\"]::: --> B" with
  | Mermaid.Parse_error { line; _ } -> Alcotest.(check int) "empty ::: fails line 2" 2 line
  | Mermaid.Unsupported _ | Mermaid.Too_wide _ ->
      Alcotest.fail "expected Parse_error for empty ::: class name"

let test_render_adaptive_lr_to_td_fallback () =
  let lr_src =
    "flowchart LR\n\
     A[\"Problem and issue\"] --> B[\"Branch change\"]\n\
     B --> C[\"Independent review\"]\n\
     C --> D[\"Land on main\"]"
  in
  (* Strict Mermaid.render at cols=48 refuses horizontal LR as Too_wide *)
  (match Mermaid.render ~cols:48 lr_src with
  | Error (Mermaid.Too_wide { turning_it_fits = Some Mermaid.Top_down; _ }) -> ()
  | Ok _ | Error (Mermaid.Too_wide _ | Mermaid.Unsupported _ | Mermaid.Parse_error _) ->
      Alcotest.fail "expected Too_wide suggesting Top_down at cols=48 for LR");
  (* render_adaptive automatically retries as TD and fits strictly within 48 cells *)
  (match Mermaid.render_adaptive ~cols:48 lr_src with
  | Ok rows ->
      Alcotest.(check bool) "adaptive TD renders multiple rows" true
        (List.length rows >= 8);
      List.iter
        (fun row ->
          Alcotest.(check bool) "each adaptive row fits <= 48 cells" true
            (Grapheme.display_width row <= 48))
        rows;
      let joined = String.concat "\n" rows in
      Alcotest.(check bool) "rendered diagram draws box borders" true
        (contains "\xe2\x94\x8c" joined || contains "\xe2\x95\xad" joined)
  | Error _ -> Alcotest.fail "expected render_adaptive to fit LR as TD at cols=48");
  (* graph RL also adapts to TD cleanly *)
  (match
     Mermaid.render_adaptive ~cols:48
       "graph RL\nX[Collector] --> Y[Normalizer]\nY --> Z[Renderer]"
   with
  | Ok rows ->
      Alcotest.(check bool) "RL adapts to TD at cols=48" true (rows <> []);
      List.iter
        (fun row ->
          Alcotest.(check bool) "RL adaptive row <= 48 cells" true
            (Grapheme.display_width row <= 48))
        rows
  | Error _ -> Alcotest.fail "expected graph RL to adapt to TD at cols=48");
  (* When even TD cannot fit (cols=8), render_adaptive still fails honestly with Too_wide *)
  match Mermaid.render_adaptive ~cols:8 lr_src with
  | Error (Mermaid.Too_wide { turning_it_fits = None; _ }) -> ()
  | Ok _ | Error (Mermaid.Too_wide _ | Mermaid.Unsupported _ | Mermaid.Parse_error _) ->
      Alcotest.fail "expected honest Too_wide when even TD exceeds cols=8"

let rows_fit cols rows =
  List.for_all (fun row -> Grapheme.display_width row <= cols) rows

(* Every glyph of every row is the byte of its label that its position names. *)
let check_traced_rows source cols =
  match
    ( Mermaid.render_with_source_labels ~cols source,
      Mermaid.render ~cols source )
  with
  | Ok traced, Ok plain ->
      Alcotest.(check (list string)) "traced rows equal plain rows" plain traced.rendered_rows;
      Alcotest.(check int) "a drawn break leaves no undrawn source" 0
        (List.length traced.undrawn_sources);
      (match traced.labels with
       | Mermaid.Incomplete _ -> Alcotest.fail "expected Complete labels"
       | Mermaid.Complete labels ->
           List.iteri
             (fun row text ->
               Array.iteri
                 (fun byte -> function
                   | None -> ()
                   | Some (pos : Mermaid.semantic_position) ->
                       let lbl =
                         List.find
                           (fun (l : Mermaid.sourced_label) -> l.identity = pos.identity)
                           labels
                       in
                       Alcotest.(check char) "glyph matches semantic byte" text.[byte]
                         lbl.text.[pos.byte])
                 traced.rendered_positions.(row))
             plain)
  | _ -> Alcotest.fail ("expected traced render to succeed for: " ^ source)

let test_box_labels_keep_line_breaks () =
  let src = "flowchart TD\nE[\"one<br/>two words<br/>three\"] --> F(\"a<br/>bb\")" in
  let labels (g : Mermaid.graph) =
    List.map (fun (n : Mermaid.node) -> n.label) g.nodes
  in
  Alcotest.(check (list string)) "a box label keeps its line breaks"
    [ "one\ntwo words\nthree"; "a\nbb" ]
    (labels (parsed src));
  (* Nothing changes for a label without a break or for another shape. *)
  let single = render ~cols:40 "flowchart TD\nA[one two]" in
  Alcotest.(check int) "a label without a break keeps a three-row box" 3 (List.length single);
  Alcotest.(check int) "and the width it had" 11 (Grapheme.display_width (List.hd single));
  Alcotest.(check (list string)) "another shape takes the break as a space" [ "alpha beta" ]
    (labels (parsed "flowchart TD\nC((alpha<br/>beta))"));
  Alcotest.(check bool) "and draws it on one row" true
    (List.exists (contains "alpha beta") (render ~cols:40 "flowchart TD\nC((alpha<br/>beta))"));
  check_traced_rows src 40;
  (match Mermaid.render_with_status ~cols:40 src with
   | Ok { Mermaid.undrawn_sources = []; _ } -> ()
   | Ok _ -> Alcotest.fail "a drawn break is not undrawn source"
   | Error (Mermaid.Unsupported what) -> Alcotest.failf "a drawn break needs no source: %s" what
   | Error (Mermaid.Parse_error { line; what }) -> Alcotest.failf "line %d: %s" line what
   | Error (Mermaid.Too_wide { cells; cols; _ }) -> Alcotest.failf "%d cells in %d cols" cells cols)

let find_col needle row =
  let n = String.length needle and h = String.length row in
  let rec go i =
    if i + n > h then None
    else if String.sub row i n = needle then
      Some (Grapheme.display_width (String.sub row 0 i))
    else go (i + 1)
  in
  go 0

let find_pos needle rows =
  let rec go r = function
    | [] -> None
    | row :: rest -> (
        match find_col needle row with
        | Some c -> Some (r, c)
        | None -> go (r + 1) rest)
  in
  go 0 rows

let test_fan_out_edge_labels () =
  (* Top-down fan-out with narrow target boxes and long branch labels:
     each label pairs unambiguously with its own exclusive destination branch *)
  let td_fanout =
    "flowchart TD\n\
     A[Root] -->|first_branch| B[Left]\n\
     A -->|second_branch| C[Right]"
  in
  let td_rows = render ~cols:80 td_fanout in
  Alcotest.(check bool) "TD fan-out fits 80 cols" true (rows_fit 80 td_rows);
  (match
     ( find_pos "first_branch" td_rows,
       find_pos "second_branch" td_rows,
       find_pos "Left" td_rows,
       find_pos "Right" td_rows )
   with
   | Some (r1, c1), Some (r2, c2), Some (rl, cl), Some (rr, cr) ->
       Alcotest.(check int) "TD fan-out labels sit on the same dest label row" r1 r2;
       Alcotest.(check bool) "TD labels sit directly above their target boxes" true
         (r1 < rl && rl = rr);
       Alcotest.(check bool) "first_branch pairs with Left and second_branch with Right" true
         (cl < c1 && c1 < cr && cr < c2)
   | _ -> Alcotest.fail "expected both fan-out labels and target boxes in TD rows");
  check_traced_rows td_fanout 80;
  (* Left-right fan-out preserves branch-to-label pairing *)
  let lr_fanout =
    "flowchart LR\n\
     A[Root] -->|alpha| B[Top]\n\
     A -->|beta| C[Bottom]"
  in
  let lr_rows = render ~cols:80 lr_fanout in
  Alcotest.(check bool) "LR fan-out fits 80 cols" true (rows_fit 80 lr_rows);
  (match
     ( find_pos "alpha" lr_rows,
       find_pos "Top" lr_rows,
       find_pos "beta" lr_rows,
       find_pos "Bottom" lr_rows )
   with
   | Some (ra, _), Some (rt, _), Some (rb, _), Some (rbot, _) ->
       Alcotest.(check bool) "alpha pairs with Top and beta with Bottom" true
         (ra < rt && rt < rb && rb < rbot)
   | _ -> Alcotest.fail "expected both LR fan-out labels and target boxes");
  check_traced_rows lr_fanout 80;
  (* Diamond fan-out + fan-in: top fan-out targets have exclusive in_degree=1,
     bottom fan-in sources have single outgoing labels -> all 4 unambiguous *)
  let diamond =
    "flowchart TD\n\
     A[Start] -->|left_leg| B[MidL]\n\
     A -->|right_leg| C[MidR]\n\
     B -->|merge_l| D[End]\n\
     C -->|merge_r| D"
  in
  check_traced_rows diamond 100;
  (* Ambiguous fan-out targeting a shared in_degree > 1 destination MUST be
     refused identically in traced and plain modes so callers show raw Mermaid *)
  let shared_target_cases =
    [
      "flowchart TD\n\
       A[Src1] -->|from_a1| T[Shared]\n\
       A -->|from_a2| U[OnlyA]\n\
       B[Src2] -->|from_b1| T\n\
       B -->|from_b2| V[OnlyB]";
      "flowchart TD\n\
       A[Src1] -->|yes| T[Shared]\n\
       A -->|no| U[OnlyA]\n\
       B[Src2] --> T";
    ]
  in
  List.iter
    (fun src ->
      match
        ( Mermaid.render_with_source_labels ~cols:120 src,
          Mermaid.render ~cols:120 src )
      with
      | Error (Mermaid.Unsupported _ as traced), Error (Mermaid.Unsupported _ as plain) ->
          Alcotest.(check bool) "shared-target fan-out refusal agrees in traced and plain"
            true (traced = plain)
      | _ ->
          Alcotest.failf
            "expected Unsupported refusal for ambiguous shared-target fan-out:\n%s" src)
    shared_target_cases;
  (* Regression guard: non-overlapping single-labeled-edge TD graph with an
     uninvolved leaf sibling MUST NOT widen beyond its original 37-col width *)
  let leaf_sibling_src =
    "flowchart TD\n\
     R[Start] --> A[Check]\n\
     R --> B[Done]\n\
     A -->|retry with a longer explanation| C[Next]"
  in
  let leaf_rows = render ~cols:40 leaf_sibling_src in
  Alcotest.(check bool) "leaf-sibling TD graph fits cols=40 without needless widening" true
    (rows_fit 40 leaf_rows);
  check_traced_rows leaf_sibling_src 40

let () =
  Alcotest.run "masc_tui_v2_mermaid"
    [
      ( "mermaid",
        [
          Alcotest.test_case "flowchart parsing & shapes" `Quick
            test_flowchart_parsing_and_shapes;
          Alcotest.test_case "Korean & Unicode cell widths + Too_wide turning" `Quick
            test_korean_and_unicode_display_width;
          Alcotest.test_case "state diagram & composite states" `Quick
            test_state_diagram_and_composites;
          Alcotest.test_case "sequence diagram with Korean aliases" `Quick
            test_sequence_diagram;
          Alcotest.test_case "unsupported / parse error / zero-width refusals" `Quick
            test_refusals_and_failures;
          Alcotest.test_case "source byte positions & undrawn source decisions" `Quick
            test_canvas_source_positions_and_undrawn;
          Alcotest.test_case "quoted semicolons & :::className suffixes" `Quick
            test_quoted_semicolons_and_class_attachment;
          Alcotest.test_case "render_adaptive auto-retries LR/RL as TD on Too_wide"
            `Quick test_render_adaptive_lr_to_td_fallback;
          Alcotest.test_case "a box label keeps its line breaks and other shapes read them as a space" `Quick
            test_box_labels_keep_line_breaks;
          Alcotest.test_case "fan-out edge labels route to destination branches without overlap"
            `Quick test_fan_out_edge_labels;
        ] );
    ]
