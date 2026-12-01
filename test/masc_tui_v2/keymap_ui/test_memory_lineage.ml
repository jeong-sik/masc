module Lineage = Masc_tui_ui.Memory_lineage
module Mermaid = Masc_tui_ui.Mermaid
module Tree = Masc_tui_ui.Memory_tree
module Palette = Masc_tui_term.Palette
module Grapheme = Masc_tui_term.Grapheme
module Cell_grid = Masc_tui_term.Cell_grid
module Rect = Masc_tui_core.Rect
module Theme = Masc_tui_core.Theme

let contains ~needle haystack =
  let n = String.length needle and h = String.length haystack in
  let rec loop i =
    if i + n > h then false
    else if String.sub haystack i n = needle then true
    else loop (i + 1)
  in
  n = 0 || loop 0

let fact ?claim memory_id : Lineage.fact =
  { memory_id; claim = Some (Option.value claim ~default:memory_id) }

let event ?(kind = Lineage.Absorbed) ?reason identity before after : Lineage.event =
  {
    identity;
    recorded_at = 1_794_700_000.;
    revision = 3698;
    kind;
    before;
    after;
    reason;
  }

let activity ?(notes = [ "partial history" ]) events : Lineage.activity =
  { events; limit = 50; journal_lines = 50; notes }

let ids (chart : Lineage.chart) =
  List.map (fun (ev : Lineage.event) -> ev.identity) chart.events

let test_connected_cycle_and_missing () =
  let source =
    activity
      [
        event "a" [] [ fact "A" ];
        event "other" [] [ fact "unrelated" ];
        event "merge" [ fact "A"; fact "B" ] [ fact "C" ];
        event "revise" [ fact "C" ] [ fact "D" ];
      ]
  in
  let chart = Option.get (Lineage.select ~event_id:"merge" source) in
  Alcotest.(check (list string)) "connected component in persisted order"
    [ "a"; "merge"; "revise" ] (ids chart);
  Alcotest.(check (list string)) "notes retained" source.notes chart.notes;
  Alcotest.(check int) "journal_lines retained" 50 chart.journal_lines;

  let cyc =
    Lineage.select ~event_id:"b"
      (activity
         [
           event "a" [ fact "A" ] [ fact "B" ];
           event "b" [ fact "B" ] [ fact "A" ];
         ])
    |> Option.get
  in
  Alcotest.(check (list string)) "finite closure on cycle" [ "a"; "b" ] (ids cyc);

  Alcotest.(check bool) "missing event returns None" true
    (Option.is_none
       (Lineage.select ~event_id:"missing" (activity [ event "a" [] [ fact "A" ] ])))

let test_observed_body_does_not_upgrade_relation_unavailable () =
  let unknown : Lineage.event =
    {
      (event ~kind:Lineage.Relation_unavailable "unknown" [ fact "A" ] []) with
      after = [ { memory_id = "C"; claim = None } ];
    }
  in
  let chart =
    Lineage.select ~event_id:"unknown"
      (activity [ unknown; event "known" [ fact "C" ] [ fact "D" ] ])
    |> Option.get
  in
  let resolved =
    List.find (fun (f : Lineage.fact) -> String.equal f.memory_id "C") chart.facts
  in
  Alcotest.(check (option string)) "retains observed claim body" (Some "C")
    resolved.claim;
  Alcotest.(check bool) "Relation_unavailable stays unconfirmed" true
    (Lineage.equal_event_kind chart.selected.kind Lineage.Relation_unavailable)

let test_transition_svg_and_mermaid_fallback () =
  let palette =
    Palette.of_responses
      ~foreground:(Some (Palette.make_rgb ~red:226 ~green:232 ~blue:240))
      ~background:(Some (Palette.make_rgb ~red:15 ~green:23 ~blue:42))
      ~ansi:(Array.make Palette.ansi_slot_count None)
    |> Option.get
  in
  let long_claim =
    "첫 번째 매우 긴 한국어 메모리 주장 텍스트로서 동적 카드 높이 계산으로 끝문장까지 완전히 표시되어야 하며 \
     누락되는 단어가 없어야 합니다. 마지막 꼬리 문구 TAIL_VERIFICATION_TOKEN 까지 출력합니다."
  in
  let e_prior = event ~kind:Lineage.Created "e0" [] [ fact ~claim:long_claim "mem-long-001" ] in
  let e_sel =
    event ~kind:Lineage.Revised ~reason:"상세 근거 역시 누락 없이 표시" "e1"
      [ fact ~claim:long_claim "mem-long-001" ]
      [ fact ~claim:"갱신된 최종 결론 텍스트 END_TOKEN" "mem-long-002" ]
  in
  let chart =
    Lineage.select ~event_id:"e1"
      (activity ~notes:[ "note-a"; "note-a" ] [ e_prior; e_sel ])
    |> Option.get
  in
  let svg = Lineage.transition_svg ~ko:true ~now:1_794_700_000. ~palette chart in
  Alcotest.(check bool) "SVG root element" true (contains ~needle:"<svg " svg);
  Alcotest.(check bool) "uses observed background hex" true
    (contains ~needle:"#0f172a" svg);
  Alcotest.(check bool) "uses observed foreground hex" true
    (contains ~needle:"#e2e8f0" svg);
  Alcotest.(check bool) "full claim tail preserved" true
    (contains ~needle:"TAIL_VERIFICATION_TOKEN" svg);
  Alcotest.(check bool) "after claim preserved" true
    (contains ~needle:"END_TOKEN" svg);
  Alcotest.(check bool) "memory id preserved" true
    (contains ~needle:"mem-long-001" svg);
  Alcotest.(check bool) "reason callout preserved" true
    (contains ~needle:"상세 근거" svg);
  Alcotest.(check bool) "no truncation ellipsis injected" false
    (contains ~needle:" …</text>" svg);

  (* transition_mermaid covers ONLY the selected event, never expands to e0 *)
  let tm = Lineage.transition_mermaid ~ko:true chart in
  Alcotest.(check bool) "transition_mermaid starts with flowchart TD" true
    (String.starts_with ~prefix:"flowchart TD" tm);
  Alcotest.(check bool) "transition_mermaid keeps selected event E0" true
    (contains ~needle:"E0[" tm);
  Alcotest.(check bool) "transition_mermaid does not expand to second event E1" false
    (contains ~needle:"E1[" tm);
  Alcotest.(check bool) "transition_mermaid preserves full tail token" true
    (contains ~needle:"TAIL_VERIFICATION_TOKEN" tm)

let test_formation_graph_json_and_memory_tree () =
  let long_before =
    "MASC 저장소 Git 이력과 PR 리뷰만으로는 외부 운영자의 실제 배포 의도를 단정할 수 없으며, \
     명시적 감사 로그가 함께 확인되어야 한다."
  in
  let long_after =
    "계정 공유 여부는 감사 로그와 Keeper 핸드오프 영수증이 교차 검증된 뒤에만 확정한다."
  in
  let dup_note = "retained successors are missing beyond this historical transition" in
  let e1 =
    event ~kind:Lineage.Absorbed ~reason:"중복 운영 규칙을 단일 정책으로 통합 흡수함" "e1"
      [ fact ~claim:long_before "mem-prior-001" ]
      [ fact ~claim:long_after "mem-final-002" ]
  in
  let e2 =
    event ~kind:Lineage.Relation_unavailable "e2"
      [ fact ~claim:long_after "mem-final-002" ]
      []
  in
  let chart =
    Lineage.select ~event_id:"e1"
      (activity ~notes:[ dup_note; dup_note ] [ e1; e2 ])
    |> Option.get
  in
  let json_str =
    Lineage.formation_graph_json ~ko:true ~keeper_name:"e-masc-the-leader" chart
  in
  let open Yojson.Safe.Util in
  let json = Yojson.Safe.from_string json_str in
  let notes = json |> member "notes" |> to_list |> List.map to_string in
  Alcotest.(check int) "duplicate observation note collapsed" 1 (List.length notes);
  let nodes = json |> member "nodes" |> to_list in
  let event_nodes =
    List.filter (fun n -> n |> member "kind" |> to_string = "event") nodes
  in
  Alcotest.(check int) "two connected events in graph" 2 (List.length event_nodes);
  let selected_events =
    List.filter (fun n -> n |> member "selected" |> to_bool) event_nodes
  in
  Alcotest.(check int) "exactly one selected event" 1 (List.length selected_events);
  Alcotest.(check bool) "selected label carries star" true
    (contains ~needle:"★"
       (List.hd selected_events |> member "selectedLabel" |> to_string));
  let edges = json |> member "edges" |> to_list in
  Alcotest.(check bool) "confirmed solid edge present" true
    (List.exists (fun e -> not (e |> member "dashed" |> to_bool)) edges);
  Alcotest.(check bool) "Relation_unavailable dashed edge present" true
    (List.exists (fun e -> e |> member "dashed" |> to_bool) edges);

  (* Full Mermaid includes both events, star, and dotted -.-> edge *)
  let full_mm = Lineage.mermaid ~ko:true chart in
  Alcotest.(check bool) "mermaid marks selected with ★" true
    (contains ~needle:"★ " full_mm);
  Alcotest.(check bool) "mermaid uses solid --> for confirmed" true
    (contains ~needle:"-->" full_mm);
  Alcotest.(check bool) "mermaid uses dotted -.-> for Relation_unavailable" true
    (contains ~needle:"-.->" full_mm);

  (* Memory_tree.render terminal box/tree view *)
  let max_width = 64 in
  let tree_lines =
    Tree.render ~ko:true ~keeper_name:"e-masc-the-leader" ~max_width chart
  in
  let joined = String.concat "\n" tree_lines in
  Alcotest.(check bool) "tree marks selected change with ★" true
    (contains ~needle:"★" joined);
  Alcotest.(check bool) "tree renders solid edge for confirmed transition" true
    (contains ~needle:"└─▶" joined || contains ~needle:"├─▶" joined);
  Alcotest.(check bool) "tree renders dotted edge for Relation_unavailable" true
    (contains ~needle:"└┄▶" joined || contains ~needle:"┆" joined);
  Alcotest.(check bool) "tree includes scope window" true
    (contains ~needle:"50" joined);
  Alcotest.(check bool) "tree includes deduplicated note" true
    (contains ~needle:"retained successors" joined);
  List.iter
    (fun line ->
      let w = Grapheme.display_width line in
      if w > max_width then
        Alcotest.failf "tree line exceeded max_width %d (got %d): %S" max_width w line)
    tree_lines;

  (* Memory_tree.draw paints cleanly onto Cell_grid without raising *)
  let grid = Cell_grid.create ~cols:64 ~rows:20 in
  let total =
    Tree.draw grid
      ~rect:(Rect.make ~x:0 ~y:0 ~w:64 ~h:20)
      ~theme:Theme.default ~ko:true ~keeper_name:"e-masc-the-leader" chart
  in
  Alcotest.(check int) "draw returns rendered line count"
    (List.length tree_lines) total

let test_sanitization_and_fact_status_consistency () =
  (* P1: ANSI/OSC/control injection in memory_id and keeper_name must be stripped
     from both formation_graph_json and Memory_tree.render *)
  let dirty_id = "mem-\x1b]52;c;ZGF0YQ==\x07\x1b[31m01\n\r\x00" in
  let dirty_keeper = "keeper-\x1b[31mred\nline" in
  let ev_known =
    event ~kind:Lineage.Created "e1" []
      [ { memory_id = dirty_id; claim = Some "observed body" } ]
  in
  let ev_ref =
    event ~kind:Lineage.Reobserved "e2"
      [ { memory_id = dirty_id; claim = None } ]
      [ { memory_id = dirty_id; claim = None } ]
  in
  let ev_blank =
    event ~kind:Lineage.Created "e3" []
      [ { memory_id = "mem-blank"; claim = Some "   \t  " } ]
  in
  let chart =
    Lineage.select ~event_id:"e2" (activity [ ev_known; ev_ref ]) |> Option.get
  in
  let json_str =
    Lineage.formation_graph_json ~ko:false ~keeper_name:dirty_keeper chart
  in
  let open Yojson.Safe.Util in
  let json = Yojson.Safe.from_string json_str in
  let title = json |> member "title" |> to_string in
  Alcotest.(check bool) "graph title has no ESC" false (contains ~needle:"\x1b" title);
  Alcotest.(check bool) "graph title has no newline" false
    (contains ~needle:"\n" title);
  let fact_node =
    json |> member "nodes" |> to_list
    |> List.find (fun n -> n |> member "kind" |> to_string = "fact")
  in
  let mid = fact_node |> member "memoryId" |> to_string in
  Alcotest.(check bool) "graph memoryId strips ESC/OSC" false
    (contains ~needle:"\x1b" mid);
  Alcotest.(check bool) "graph memoryId strips NUL/newline" false
    (contains ~needle:"\x00" mid || contains ~needle:"\n" mid);

  let tree_lines =
    Tree.render ~ko:false ~keeper_name:dirty_keeper ~max_width:80 chart
  in
  List.iter
    (fun line ->
      Alcotest.(check bool) "tree line has no ESC" false
        (contains ~needle:"\x1b" line);
      Alcotest.(check bool) "tree line has no embedded newline/CR" false
        (contains ~needle:"\n" line || contains ~needle:"\r" line))
    tree_lines;

  (* P2: fact_status agrees with fact_claim_text on resolved chart.facts claims
     and on whitespace-only claims *)
  let st_resolved, _ =
    Lineage.fact_status ~ko:false chart { memory_id = dirty_id; claim = None }
  in
  Alcotest.(check string) "claim=None resolved via chart.facts is retained"
    "retained" st_resolved;

  let blank_chart =
    Lineage.select ~event_id:"e3" (activity [ ev_blank ]) |> Option.get
  in
  let st_blank, _ =
    Lineage.fact_status ~ko:false blank_chart
      { memory_id = "mem-blank"; claim = Some "   \t  " }
  in
  Alcotest.(check string) "whitespace-only claim is unconfirmed" "unconfirmed"
    st_blank;
  Alcotest.(check bool) "whitespace-only fact_claim_text is unreported" true
    (contains ~needle:"Claim not reported"
       (Lineage.fact_claim_text ~ko:false blank_chart
          { memory_id = "mem-blank"; claim = Some "   \t  " }))

let test_lineage_mermaid_roundtrip_into_mermaid_render () =
  let e1 =
    event ~kind:Lineage.Revised ~reason:"규칙 \"A; B\" #1 & 검증" "e1"
      [ fact ~claim:"이전 주장: \"키; 값\" #35 & 한국어" "m1" ]
      [ fact ~claim:"이후 주장: \"결과; 확정\" & 완료" "m2" ]
  in
  let e2 =
    event ~kind:Lineage.Relation_unavailable "e2"
      [ fact ~claim:"이후 주장: \"결과; 확정\" & 완료" "m2" ]
      []
  in
  let chart =
    Lineage.select ~event_id:"e1"
      (activity ~notes:[ "부분 관측; #1 & \"주의\"" ] [ e1; e2 ])
    |> Option.get
  in
  let check_render label src =
    match Mermaid.render ~cols:400 src with
    | Ok rows ->
        Alcotest.(check bool) (label ^ " renders non-empty rows") true
          (rows <> [])
    | Error (Mermaid.Unsupported what) ->
        Alcotest.failf "%s failed Unsupported: %s\nsrc:\n%s" label what src
    | Error (Mermaid.Parse_error { line; what }) ->
        Alcotest.failf "%s failed Parse_error line %d: %s\nsrc:\n%s" label line
          what src
    | Error (Mermaid.Too_wide { cells; cols; _ }) ->
        Alcotest.failf "%s failed Too_wide (%d > %d)" label cells cols
  in
  check_render "transition_mermaid" (Lineage.transition_mermaid ~ko:true chart);
  check_render "full lineage mermaid" (Lineage.mermaid ~ko:true chart)

let test_multi_node_category_merge_world_and_charts () =
  let f1 : Lineage.category_fact =
    {
      memory_id = "sha256:0001";
      claim = "Stacked PRs use gh stack rebase";
      category = "validated_approach";
      origin = "injected";
      first_seen = 1_794_600_000.;
      last_seen = 1_794_700_000.;
      retrieved_count = 7;
      basis = Lineage.Basis_observed;
      revised_from = [ "sha256:0000" ];
      merged_from = [ "sha256:000a"; "sha256:000b" ];
    }
  in
  let f2 : Lineage.category_fact =
    {
      memory_id = "sha256:0002";
      claim = "Wire contracts stay strictly additive";
      category = "constraint";
      origin = "authored";
      first_seen = 1_794_650_000.;
      last_seen = 1_794_700_000.;
      retrieved_count = 3;
      basis =
        Lineage.Basis_derived
          [ { rule_id = "compat_rule"; premise_ids = [ "sha256:0001" ] } ];
      revised_from = [];
      merged_from = [];
    }
  in
  let inv : Lineage.support_invalidation =
    {
      memory_id = "sha256:0009";
      claim = "Deprecated single-box assumption";
      missing_premise_ids = [ "sha256:dead" ];
    }
  in
  let cat_graph =
    Lineage.build_category_graph ~keeper:"atlas" ~revision:48 ~focus_id:f2.memory_id
      ~pending_molt_categories:[ "constraint" ] ~invalidations:[ inv ] [ f1; f2 ]
  in
  Alcotest.(check int) "2 category clusters" 2 (List.length cat_graph.clusters);
  Alcotest.(check int) "5 typed provenance/derivation/invalidation edges" 5
    (List.length cat_graph.edges);
  let cat_json = Yojson.Safe.from_string (Lineage.category_graph_json ~ko:false cat_graph) in
  let open Yojson.Safe.Util in
  let cat_clusters = cat_json |> member "clusters" |> to_list in
  let cat_nodes = cat_json |> member "nodes" |> to_list in
  let cat_edges = cat_json |> member "edges" |> to_list in
  Alcotest.(check bool) "category_graph_json includes clusters, nodes, edges" true
    (cat_clusters <> [] && cat_nodes <> [] && cat_edges <> []);
  let find_cat_node mem_tag =
    List.find_opt
      (fun n -> String.equal (n |> member "memoryId" |> to_string) mem_tag)
      cat_nodes
  in
  (* Merged/revised precursors belong to C_prior (status=consumed, badge=Prior) *)
  (match find_cat_node "000a" with
  | None -> Alcotest.fail "expected merged precursor node 000a in category_graph_json"
  | Some n ->
      Alcotest.(check string) "merged precursor cluster is C_prior" "C_prior"
        (n |> member "cluster" |> to_string);
      Alcotest.(check string) "merged precursor status is consumed" "consumed"
        (n |> member "status" |> to_string);
      Alcotest.(check string) "merged precursor badge is Prior" "Prior"
        (n |> member "badge" |> to_string));
  (* Missing premise sha256:dead must NOT be misclassified as C_prior / consumed *)
  (match find_cat_node "dead" with
  | None -> Alcotest.fail "expected missing premise node dead in category_graph_json"
  | Some n ->
      Alcotest.(check string) "missing premise cluster is C_missing_premises"
        "C_missing_premises" (n |> member "cluster" |> to_string);
      Alcotest.(check string) "missing premise status is unconfirmed" "unconfirmed"
        (n |> member "status" |> to_string);
      Alcotest.(check string) "missing premise badge is Missing premise"
        "Missing premise" (n |> member "badge" |> to_string);
      let joined_lines =
        n |> member "lines" |> to_list |> List.map to_string |> String.concat " "
      in
      Alcotest.(check bool) "missing premise lines do not claim merged/superseded" false
        (contains ~needle:"Merged or superseded" joined_lines);
      Alcotest.(check bool) "missing premise lines mention Missing premise" true
        (contains ~needle:"Missing premise" joined_lines));

  let check_adaptive label src =
    match Mermaid.render_adaptive ~cols:200 src with
    | Ok rows -> Alcotest.(check bool) (label ^ " non-empty") true (rows <> [])
    | Error (Mermaid.Unsupported what) ->
        Alcotest.failf "%s Unsupported: %s\n%s" label what src
    | Error (Mermaid.Parse_error { line; what }) ->
        Alcotest.failf "%s Parse_error line %d: %s\n%s" label line what src
    | Error (Mermaid.Too_wide { cells; cols; _ }) ->
        Alcotest.failf "%s Too_wide (%d > %d)" label cells cols
  in
  (* Cross-category derivation edges must NOT fail Mermaid subgraph boundary checks,
     parallel edges between the same subgraphs collapse into a single labeled edge,
     and missing premises must render in CatMissing (not CatPrior) *)
  let cat_mm = Lineage.category_mermaid ~ko:false cat_graph in
  check_adaptive "category_mermaid" cat_mm;
  Alcotest.(check bool) "category_mermaid emits CatMissing subgraph for missing premise" true
    (contains ~needle:"subgraph CatMissing" cat_mm
    && contains ~needle:"Missing premise" cat_mm);
  Alcotest.(check bool) "category_mermaid collapses parallel CatPrior->Cat1 edges" true
    (contains ~needle:"merges (2) · revises" cat_mm);

  (* Unseen Edge_derives premise (not in facts list) must also classify as unconfirmed, not consumed *)
  let f_unseen_drv : Lineage.category_fact =
    {
      f2 with
      memory_id = "sha256:0004";
      claim = "Derived from external unseen premise";
      basis =
        Lineage.Basis_derived
          [ { rule_id = "ext_rule"; premise_ids = [ "sha256:unseen99" ] } ];
    }
  in
  let unseen_graph =
    Lineage.build_category_graph ~keeper:"atlas" ~revision:50 [ f_unseen_drv ]
  in
  let unseen_nodes =
    Yojson.Safe.from_string (Lineage.category_graph_json ~ko:true unseen_graph)
    |> member "nodes" |> to_list
  in
  (match
     List.find_opt
       (fun n -> String.equal (n |> member "memoryId" |> to_string) "unseen99")
       unseen_nodes
   with
  | None -> Alcotest.fail "expected unseen derives premise node unseen99"
  | Some n ->
      Alcotest.(check string) "unseen derives premise status is unconfirmed" "unconfirmed"
        (n |> member "status" |> to_string);
      Alcotest.(check string) "unseen derives premise ko badge is 누락 전제" "누락 전제"
        (n |> member "badge" |> to_string));

  (* Overlapping invalidation (memory_id already present in clusters) + duplicate invalidation
     must NOT duplicate a node across two subgraphs or emit an empty C_invalidated cluster *)
  let overlap_inv : Lineage.support_invalidation =
    {
      memory_id = f2.memory_id;
      claim = f2.claim;
      missing_premise_ids = [ f1.memory_id ];
    }
  in
  let f2_same_cat_child : Lineage.category_fact =
    {
      f2 with
      memory_id = "sha256:0003";
      claim = "Child in same constraint cluster";
      basis =
        Lineage.Basis_derived
          [ { rule_id = "same_cat"; premise_ids = [ f2.memory_id ] } ];
    }
  in
  let overlap_graph =
    Lineage.build_category_graph ~keeper:"atlas" ~revision:49
      ~invalidations:[ overlap_inv; overlap_inv ] [ f1; f2; f2_same_cat_child ]
  in
  let overlap_mm = Lineage.category_mermaid ~ko:false overlap_graph in
  check_adaptive "category_mermaid_overlapping_invalidation" overlap_mm;
  Alcotest.(check bool)
    "mixed derives + invalidation parallel edge stays dashed with both labels" true
    (contains ~needle:"-.->|\"derives: compat_rule · missing premise\"|" overlap_mm);
  (* Fan-out from one CatPrior subgraph into two distinct categories must preserve
     every relationship label in both Mermaid source and rendered output *)
  let fanout_graph =
    Lineage.build_category_graph ~keeper:"atlas" ~revision:51
      [
        { f1 with memory_id = "sha256:fa1"; category = "constraint"; merged_from = [ "sha256:shared" ]; revised_from = [] };
        { f1 with memory_id = "sha256:fa2"; category = "lesson"; merged_from = []; revised_from = [ "sha256:shared" ] };
      ]
  in
  let fanout_mm = Lineage.category_mermaid ~ko:false fanout_graph in
  Alcotest.(check bool) "fan-out Mermaid source keeps both relationship labels" true
    (contains ~needle:"-->|\"merges\"|" fanout_mm
    && contains ~needle:"-->|\"revises\"|" fanout_mm);
  (match Mermaid.render_adaptive ~cols:200 fanout_mm with
  | Ok rows ->
      let drawn = String.concat "\n" rows in
      Alcotest.(check bool) "rendered fan-out diagram keeps both relationship labels" true
        (contains ~needle:"merges" drawn && contains ~needle:"revises" drawn)
  | Error (Mermaid.Unsupported what) ->
      Alcotest.failf "category_mermaid_fan_out Unsupported: %s\n%s" what fanout_mm
  | Error (Mermaid.Parse_error { line; what }) ->
      Alcotest.failf "category_mermaid_fan_out Parse_error line %d: %s\n%s" line what fanout_mm
  | Error (Mermaid.Too_wide { cells; cols; _ }) ->
      Alcotest.failf "category_mermaid_fan_out Too_wide (%d > %d)" cells cols);
  (match Yojson.Safe.from_string (Lineage.category_graph_json ~ko:false overlap_graph) with
  | `Assoc fields ->
      let clusters =
        match List.assoc_opt "clusters" fields with
        | Some (`List xs) -> xs
        | Some _ | None -> []
      in
      let has_empty_inv =
        List.exists
          (function
            | `Assoc cf ->
                (match List.assoc_opt "id" cf with
                | Some (`String "C_invalidated") -> true
                | Some _ | None -> false)
            | _ -> false)
          clusters
      in
      Alcotest.(check bool) "overlapping invalidations omit empty C_invalidated cluster"
        false has_empty_inv
  | _ -> Alcotest.fail "expected JSON object for overlap category_graph_json");

  let ev1 =
    event ~kind:Lineage.Absorbed ~reason:"Consolidated 2 raw notes" "ev-merge"
      [ fact ~claim:"Raw A" "sha256:000a"; fact ~claim:"Raw B" "sha256:000b" ]
      [ fact ~claim:f1.claim f1.memory_id ]
  in
  let ev2 =
    event ~kind:Lineage.Retracted ~reason:"Outdated" "ev-retract"
      [ fact ~claim:"Old assumption" "sha256:dead" ] []
  in
  let act = activity [ ev1; ev2 ] in
  let mg =
    Lineage.build_merge_pipeline ~keeper:"atlas" ~selected_event_id:"ev-merge"
      ~fact_categories:[ (f1.memory_id, "validated_approach") ] act
  in
  Alcotest.(check int) "merge pipeline spans all events" 2 (List.length mg.events);
  check_adaptive "merge_pipeline_mermaid" (Lineage.merge_pipeline_mermaid ~ko:false mg);
  let _ = Yojson.Safe.from_string (Lineage.merge_pipeline_json ~ko:false mg) in

  let mc_cat =
    Lineage.build_merge_metrics_chart ~keeper:"atlas" ~kind:Lineage.Chart_categories
      ~facts:[ f1; f2 ] ~activity:(Some act)
  in
  let mc_vel =
    Lineage.build_merge_metrics_chart ~keeper:"atlas"
      ~kind:Lineage.Chart_merge_velocity ~facts:[ f1; f2 ] ~activity:(Some act)
  in
  let _ = Yojson.Safe.from_string (Lineage.merge_metrics_chart_json ~ko:false mc_cat) in
  let _ = Yojson.Safe.from_string (Lineage.merge_metrics_chart_json ~ko:false mc_vel) in
  check_adaptive "metrics_mermaid"
    (Lineage.multi_mermaid ~ko:false (Lineage.Merge_metrics_chart mc_vel));

  Alcotest.(check bool) "strict world_edge_kind_of_string rejects unknown" true
    (Option.is_none (Lineage.world_edge_kind_of_string "guessed_link"));
  Alcotest.(check bool) "strict world_claim_stage_of_string rejects unknown" true
    (Option.is_none (Lineage.world_claim_stage_of_string "draft_stage"));
  Alcotest.(check bool) "world_claim_stage_of_string parses canonical" true
    (match Lineage.world_claim_stage_of_string "canonical" with
    | Some s -> Lineage.equal_world_claim_stage s Lineage.World_canonical
    | None -> false);
  let wg =
    Lineage.build_world_graph
      ~claims:
        [
          {
            claim_id = "wf-1";
            claim = "Policy A";
            category = "constraint";
            scope = "workspace";
            stage = Lineage.World_canonical;
            supporting_keepers = [ "atlas" ];
            support_count = 1;
            has_source_bound = true;
          };
          {
            claim_id = "wf-2";
            claim = "Policy B";
            category = "validated_approach";
            scope = "tui";
            stage = Lineage.World_working;
            supporting_keepers = [ "ocaml-dev" ];
            support_count = 1;
            has_source_bound = false;
          };
        ]
      ~edges:
        [
          { from_id = "wf-1"; to_id = "wf-2"; kind = Lineage.World_contradicts; reason = "conflict" };
          { from_id = "wf-1"; to_id = "wf-dangling"; kind = Lineage.World_refines; reason = "drop" };
        ]
  in
  Alcotest.(check int) "dangling world edge filtered out" 1 (List.length wg.edges);
  Alcotest.(check int) "conflict count tracks contradicts" 1 wg.conflict_count;
  let _ = Yojson.Safe.from_string (Lineage.world_graph_json ~ko:false wg) in
  check_adaptive "world_graph_mermaid" (Lineage.world_graph_mermaid ~ko:false wg);
  let wg_parallel =
    Lineage.build_world_graph ~claims:wg.claims
      ~edges:
        [
          { from_id = "wf-1"; to_id = "wf-2"; kind = Lineage.World_contradicts; reason = "conflict" };
          { from_id = "wf-1"; to_id = "wf-2"; kind = Lineage.World_refines; reason = "refine" };
        ]
  in
  let wg_parallel_mm = Lineage.world_graph_mermaid ~ko:false wg_parallel in
  check_adaptive "world_graph_mermaid_parallel" wg_parallel_mm;
  Alcotest.(check bool) "world_graph_mermaid keeps dashed warning arrow with combined labels" true
    (contains ~needle:"-.->|\"contradicts · refines\"|" wg_parallel_mm);

  (* Exercise multi-mode Formation Tree, Category/Merge Charts, and Merge Velocity Flow *)
  let cat_tree = Tree.render_multi_lines ~ko:false ~max_width:80 (Lineage.Category_graph cat_graph) in
  let merge_tree = Tree.render_multi_lines ~ko:false ~max_width:80 (Lineage.Merge_pipeline mg) in
  let world_tree = Tree.render_multi_lines ~ko:false ~max_width:80 (Lineage.World_graph wg) in
  Alcotest.(check bool) "all multi-node trees emit non-empty lines" true
    (cat_tree <> [] && merge_tree <> [] && world_tree <> []);
  let grid = Cell_grid.create ~cols:80 ~rows:12 in
  let theme = Theme.of_preset Theme.Midnight in
  let caps = Masc_tui_term.Presenter.default_capabilities in
  let lang = Masc_tui_core.Say.Lang_en in
  let module Charts = Masc_tui_ui.Memory_charts in
  let module Flow = Masc_tui_ui.Memory_flow in
  let rows_cat =
    Charts.draw_category_distribution grid
      ~rect:(Rect.make ~x:0 ~y:0 ~w:80 ~h:6) ~theme ~caps ~lang
      [
        {
          Charts.category = "constraint";
          observed = 1;
          derived = 1;
          pending_molt = true;
        };
      ]
  in
  let rows_mix =
    Charts.draw_merge_breakdown grid
      ~rect:(Rect.make ~x:0 ~y:6 ~w:80 ~h:4) ~theme ~caps ~lang
      {
        Charts.created = 2;
        reobserved = 1;
        revised = 1;
        absorbed = 3;
        retracted = 1;
        removed = 0;
        invalidated = 1;
        unconfirmed = 0;
      }
  in
  Alcotest.(check bool) "category & merge charts consume rows" true (rows_cat > 0 && rows_mix > 0);
  let vel =
    Flow.build_merge_velocity ~now_unix:1_794_700_000.
      {
        Flow.ticks =
          [
            {
              Flow.rev = 1;
              at_unix = 1_794_680_000.;
              consolidated = 2;
              removed_or_invalidated = 1;
            };
            {
              Flow.rev = 2;
              at_unix = 1_794_695_000.;
              consolidated = 3;
              removed_or_invalidated = 0;
            };
          ];
        from_unix = None;
        to_unix = None;
        window = Flow.Window_24h;
      }
  in
  Alcotest.(check int) "merge velocity observed count" 2 vel.observed_count

let () =
  Alcotest.run "masc_tui_v2_memory_lineage"
    [
      ( "lineage_and_tree",
        [
          Alcotest.test_case "connected component, cycle, and absent selection"
            `Quick test_connected_cycle_and_missing;
          Alcotest.test_case "observed body does not upgrade Relation_unavailable"
            `Quick test_observed_body_does_not_upgrade_relation_unavailable;
          Alcotest.test_case "3-stage transition SVG & Mermaid fallback" `Quick
            test_transition_svg_and_mermaid_fallback;
          Alcotest.test_case "formation_graph_json & Memory_tree.render/draw"
            `Quick test_formation_graph_json_and_memory_tree;
          Alcotest.test_case "ANSI/control sanitization & fact_status consistency"
            `Quick test_sanitization_and_fact_status_consistency;
          Alcotest.test_case "transition_mermaid & mermaid round-trip into Mermaid.render"
            `Quick test_lineage_mermaid_roundtrip_into_mermaid_render;
          Alcotest.test_case "multi-node category, merge, world graphs & charts"
            `Quick test_multi_node_category_merge_world_and_charts;
        ] );
    ]
