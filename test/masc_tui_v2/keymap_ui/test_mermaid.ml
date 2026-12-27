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
  Alcotest.(check bool) "a combining mark on its letter is drawn" true
    (render ~cols:120 "flowchart LR\nA[한글] -->|café| B[e\xcc\x81]" <> []);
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
  (match
     failure ~cols:120
       "flowchart TD\nA[repeat] -->|repeat| B[repeat]\nB -->|back| A"
   with
   | Mermaid.Unsupported _ -> ()
   | Mermaid.Parse_error _ | Mermaid.Too_wide _ ->
       Alcotest.fail "expected Unsupported for overlapping parallel edge labels");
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
  Alcotest.(check bool) "a box label with breaks is drawn" true (render ~cols:40 src <> [])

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
  (* Diamond fan-out + fan-in: top fan-out targets have exclusive in_degree=1,
     bottom fan-in sources have single outgoing labels -> all 4 unambiguous *)
  let diamond =
    "flowchart TD\n\
     A[Start] -->|left_leg| B[MidL]\n\
     A -->|right_leg| C[MidR]\n\
     B -->|merge_l| D[End]\n\
     C -->|merge_r| D"
  in
  Alcotest.(check bool) "diamond fan-out and fan-in fits 100 cols" true
    (rows_fit 100 (render ~cols:100 diamond));
  (* Ambiguous fan-out targeting a shared in_degree > 1 destination MUST be
     refused so callers show raw Mermaid *)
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
      match failure ~cols:120 src with
      | Mermaid.Unsupported _ -> ()
      | Mermaid.Parse_error _ | Mermaid.Too_wide _ ->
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
    (rows_fit 40 leaf_rows)

let row_with needle rows =
  match List.filter (contains needle) rows with
  | [ row ] -> row
  | found -> Alcotest.failf "%d rows say %s" (List.length found) needle

(* A shape is drawn whole: its label stands one space inside both sides. *)
let test_every_shape_keeps_its_sides () =
  List.iter
    (fun (source, left, right) ->
      let row = row_with "x y" (render ("flowchart TD\n" ^ source)) in
      Alcotest.(check bool) (source ^ " keeps its left side") true
        (String.starts_with ~prefix:(left ^ " ") row);
      Alcotest.(check bool) (source ^ " keeps its right side") true
        (String.ends_with ~suffix:(" " ^ right) row))
    [
      ("A[x y]", "│", "│");
      ("A(x y)", "│", "│");
      ("A{x y}", "│", "│");
      ("A{{x y}}", "‹", "›");
      ("A([x y])", "(", ")");
      ("A((x y))", "(", ")");
      ("A>x y]", "›", "│");
      ("A[(x y)]", "║", "║");
      ("A[[x y]]", "║", "║");
    ];
  Alcotest.(check bool) "a diamond marks its label once" true
    (contains "│ ⟨x y⟩ │" (row_with "x y" (render "flowchart TD\nA{x y}")))

let test_a_long_edge_keeps_its_stroke () =
  let rows = render "flowchart TD\nA --> Middle\nMiddle --> C\nA -.-> C" in
  Alcotest.(check bool) "a dotted edge is dotted beside the box it passes" true
    (contains "┆" (row_with "Middle" rows))

let test_a_subgraph_id_is_not_a_node () =
  let g =
    parsed
      "flowchart TD\n\
       subgraph outer\n\
       subgraph inner\n\
       A[first]\n\
       end\n\
       inner --> B[second]\n\
       end\n\
       outer --> C[third]"
  in
  Alcotest.(check (list string)) "only the nodes the source declares" [ "first"; "second"; "third" ]
    (List.map (fun (n : Mermaid.node) -> n.label) g.nodes);
  Alcotest.(check (list (list node_id))) "and none among the members" [ [ Mermaid.Named "B" ] ]
    (List.map (fun (group : Mermaid.group) -> group.group_nodes) g.groups)

(* Whatever the links, each run joins two adjacent layers, each directed link
   has one arrowhead, and every item stands in one layer. *)
let test_layers_join_neighbours () =
  let module Layers = Masc_tui_ui.Mermaid_layers in
  let link (from_box, to_box, directed) =
    let id box = Mermaid.Named (string_of_int box) in
    {
      Layers.from_box;
      to_box;
      edge =
        {
          Mermaid.from_id = id from_box;
          to_id = id to_box;
          directed;
          style = Mermaid.Solid;
          label = None;
        };
    }
  in
  List.iter
    (fun (name, boxes, links) ->
      let arranged = Layers.arrange ~boxes (List.map link links) in
      let items = boxes + List.length arranged.passes in
      let layer_of item =
        match
          Array.to_list arranged.layers
          |> List.mapi (fun layer items -> if List.mem item items then [ layer ] else [])
          |> List.concat
        with
        | [ layer ] -> layer
        | layers -> Alcotest.failf "%s: item %d is in %d layers" name item (List.length layers)
      in
      let layers = Array.init items layer_of in
      List.iter
        (fun (segment : Layers.segment) ->
          Alcotest.(check int) (name ^ ": a run joins adjacent layers")
            (layers.(segment.upper) + 1)
            layers.(segment.lower))
        arranged.segments;
      let arrows =
        List.filter
          (fun (segment : Layers.segment) ->
            match segment.arrow with
            | Layers.At_upper | Layers.At_lower -> true
            | Layers.No_arrow -> false)
          arranged.segments
      in
      Alcotest.(check int) (name ^ ": one arrowhead for each directed link")
        (List.length (List.filter (fun (_, _, directed) -> directed) links))
        (List.length arrows))
    [
      ("nothing", 0, []);
      ("apart", 3, []);
      ("a chain and a way past it", 4, [ (0, 1, true); (1, 2, true); (2, 3, true); (0, 3, true) ]);
      ("a cycle", 3, [ (0, 1, true); (1, 2, true); (2, 0, true) ]);
      ("two cycles that share a box", 4,
       [ (0, 1, true); (1, 0, true); (1, 2, true); (2, 3, false); (3, 1, true) ]);
      ("written from the bottom up", 4, [ (3, 2, true); (2, 1, true); (1, 0, false); (3, 0, true) ]);
    ]

let test_sequence_blocks_are_closed () =
  let refused_on source =
    match failure ("sequenceDiagram\n" ^ source) with
    | Mermaid.Parse_error { line; _ } -> line
    | Mermaid.Unsupported _ | Mermaid.Too_wide _ -> Alcotest.fail "expected Parse_error"
  in
  Alcotest.(check int) "a block without an end is named by its first line" 2
    (refused_on "loop every day\nA->>B: hi");
  Alcotest.(check int) "an end with no block to end" 5
    (refused_on "loop every day\nA->>B: hi\nend\nend");
  Alcotest.(check int) "an else with no block to divide" 3 (refused_on "A->>B: hi\nelse later");
  let rows =
    render "sequenceDiagram\npar first\nA->>B: one\nand second\nB->>A: two\nend"
  in
  Alcotest.(check bool) "a section says the word it was written with" true
    (contains "and second" (row_with "second" rows))

let test_a_box_of_participants_draws_nothing () =
  Alcotest.(check (list string)) "with and without the box"
    (render "sequenceDiagram\nparticipant A\nparticipant B\nA->>B: hi")
    (render "sequenceDiagram\nbox Aqua\nparticipant A\nparticipant B\nend\nA->>B: hi")

let test_a_second_note_takes_no_more_room () =
  let widest rows =
    List.fold_left (fun widest row -> max widest (Grapheme.display_width row)) 0 rows
  in
  let note = "Note over A: a note wider than its participant\n" in
  let once = "sequenceDiagram\nparticipant A\nparticipant B\n" ^ note in
  Alcotest.(check int) "as wide as with one" (widest (render once)) (widest (render (once ^ note)))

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
          Alcotest.test_case "quoted semicolons & :::className suffixes" `Quick
            test_quoted_semicolons_and_class_attachment;
          Alcotest.test_case "render_adaptive auto-retries LR/RL as TD on Too_wide"
            `Quick test_render_adaptive_lr_to_td_fallback;
          Alcotest.test_case "a box label keeps its line breaks and other shapes read them as a space" `Quick
            test_box_labels_keep_line_breaks;
          Alcotest.test_case "every shape keeps both of its sides" `Quick
            test_every_shape_keeps_its_sides;
          Alcotest.test_case "a long edge keeps its stroke past a box" `Quick
            test_a_long_edge_keeps_its_stroke;
          Alcotest.test_case "a subgraph's id names its box and no node" `Quick
            test_a_subgraph_id_is_not_a_node;
          Alcotest.test_case "layers join neighbours whatever the links" `Quick
            test_layers_join_neighbours;
          Alcotest.test_case "sequence blocks are read whole" `Quick test_sequence_blocks_are_closed;
          Alcotest.test_case "a box of participants draws nothing" `Quick
            test_a_box_of_participants_draws_nothing;
          Alcotest.test_case "a second note takes no more room" `Quick
            test_a_second_note_takes_no_more_room;
          Alcotest.test_case "fan-out edge labels route to destination branches without overlap"
            `Quick test_fan_out_edge_labels;
        ] );
    ]
