let unwrap_ok label = function
  | Ok value -> value
  | Error message -> Alcotest.failf "%s failed: %s" label message

let base_graph () =
  let g = Temporal_graph.empty in
  let g =
    unwrap_ok
      "node corp"
      (Temporal_graph.upsert_node
         g
         {
           node_id = "corp:atlas";
           kind = Temporal_graph.Node_corporation;
           label = "Atlas Quant Corp";
           corporation_id = Some "corp:atlas";
           attrs = [ ("sector", "quant") ];
         })
  in
  unwrap_ok
    "node claim v1"
    (Temporal_graph.upsert_node
       g
       {
         node_id = "claim:margin-policy";
         kind = Temporal_graph.Node_wiki_claim;
         label = "Margin Policy Claim";
         corporation_id = Some "corp:atlas";
         attrs = [];
       })

let make_edge ~edge_id ~claim_value ~valid_from ~valid_to ~recorded_at ~evidence_uri :
    Temporal_graph.edge =
  {
    edge_id;
    src_id = "corp:atlas";
    dst_id = "claim:margin-policy";
    rel = Temporal_graph.Asserts_claim;
    claim_key = "maintenance_margin_bps";
    claim_value;
    weight_bps = 9500;
    valid_from;
    valid_to;
    recorded_at;
    superseded_at = None;
    evidence_uri;
  }

let check_single_value g ~label ~valid_at ~observed_at expected_value =
  let edges = Temporal_graph.query_active_as_of g ~valid_at ~observed_at in
  Alcotest.(check int) (label ^ " count") 1 (List.length edges);
  Alcotest.(check string) label expected_value (List.hd edges).claim_value

let find_edge_json g edge_id =
  match Temporal_graph.to_yojson g with
  | `Assoc fields -> (
      match List.assoc_opt "edges" fields with
      | Some (`List items) ->
          List.find_opt
            (function
              | `Assoc efields ->
                  List.assoc_opt "edge_id" efields = Some (`String edge_id)
              | _ -> false)
            items
      | _ -> Alcotest.fail "expected edges list in graph JSON")
  | _ -> Alcotest.fail "expected object in graph JSON"

let test_four_quadrants_and_json_preservation () =
  let g = base_graph () in
  let e_v1 =
    make_edge
      ~edge_id:"edge-margin-v1"
      ~claim_value:"1500"
      ~valid_from:100L
      ~valid_to:None
      ~recorded_at:100L
      ~evidence_uri:"wiki://margin-policy#r1"
  in
  let g = unwrap_ok "add e_v1" (Temporal_graph.add_edge g e_v1) in
  let e_v2 =
    make_edge
      ~edge_id:"edge-margin-v2"
      ~claim_value:"2500"
      ~valid_from:200L
      ~valid_to:None
      ~recorded_at:210L
      ~evidence_uri:"wiki://margin-policy#r2"
  in
  let g =
    unwrap_ok
      "supersede v1 -> v2"
      (Temporal_graph.supersede_edge
         g
         ~old_edge_id:"edge-margin-v1"
         ~replacement:e_v2
         ~superseded_at:210L)
  in
  (* Quadrant 1: valid=150, observed=150 -> v1 *)
  check_single_value g ~label:"Q1 (150, 150)" ~valid_at:150L ~observed_at:150L "1500";
  (* Quadrant 2 (P2 regression): valid=250, observed=150 -> v1 *)
  check_single_value g ~label:"Q2 (250, 150)" ~valid_at:250L ~observed_at:150L "1500";
  (* Quadrant 3: valid=250, observed=250 -> v2 *)
  check_single_value g ~label:"Q3 (250, 250)" ~valid_at:250L ~observed_at:250L "2500";
  (* Quadrant 4: valid=150, observed=250 -> v1 (since v2.valid_from=200 > 150) *)
  check_single_value g ~label:"Q4 (150, 250)" ~valid_at:150L ~observed_at:250L "1500";
  (* Exact supersession and validity boundaries *)
  check_single_value g ~label:"boundary (200, 209)" ~valid_at:200L ~observed_at:209L "1500";
  check_single_value g ~label:"boundary (200, 210)" ~valid_at:200L ~observed_at:210L "2500";
  (* Downstream callers bfs_neighborhood and detect_contradictions follow query_active_as_of *)
  let slice =
    Temporal_graph.bfs_neighborhood
      g
      ~root_id:"corp:atlas"
      ~max_hops:1
      ~valid_at:250L
      ~observed_at:150L
  in
  Alcotest.(check int) "bfs Q2 edge count" 1 (List.length slice.edges);
  Alcotest.(check string) "bfs Q2 value" "1500" (List.hd slice.edges).claim_value;
  Alcotest.(check int)
    "no contradictions at Q2"
    0
    (List.length
       (Temporal_graph.detect_contradictions g ~valid_at:250L ~observed_at:150L));
  (* JSON serialization preserves original e_v1.valid_to = None *)
  (match find_edge_json g "edge-margin-v1" with
   | Some (`Assoc efields) ->
       Alcotest.(check bool)
         "e_v1.valid_to preserved as null in JSON"
         true
         (List.assoc_opt "valid_to" efields = Some `Null);
       Alcotest.(check bool)
         "e_v1.superseded_at recorded as 210 in JSON"
         true
         (List.assoc_opt "superseded_at" efields = Some (`Intlit "210"))
   | _ -> Alcotest.fail "edge-margin-v1 missing from graph JSON");
  (* Original finite valid_to is also preserved and respected *)
  let g_bounded = base_graph () in
  let b_v1 =
    make_edge
      ~edge_id:"edge-bounded-v1"
      ~claim_value:"1200"
      ~valid_from:100L
      ~valid_to:(Some 180L)
      ~recorded_at:100L
      ~evidence_uri:"wiki://margin-policy#b1"
  in
  let g_bounded = unwrap_ok "add b_v1" (Temporal_graph.add_edge g_bounded b_v1) in
  let b_v2 =
    make_edge
      ~edge_id:"edge-bounded-v2"
      ~claim_value:"2200"
      ~valid_from:200L
      ~valid_to:None
      ~recorded_at:210L
      ~evidence_uri:"wiki://margin-policy#b2"
  in
  let g_bounded =
    unwrap_ok
      "supersede b_v1 -> b_v2"
      (Temporal_graph.supersede_edge
         g_bounded
         ~old_edge_id:"edge-bounded-v1"
         ~replacement:b_v2
         ~superseded_at:210L)
  in
  check_single_value g_bounded ~label:"bounded (179, 150)" ~valid_at:179L ~observed_at:150L "1200";
  Alcotest.(check int)
    "bounded (180, 150) inactive"
    0
    (List.length (Temporal_graph.query_active_as_of g_bounded ~valid_at:180L ~observed_at:150L));
  Alcotest.(check int)
    "bounded (180, 250) inactive"
    0
    (List.length (Temporal_graph.query_active_as_of g_bounded ~valid_at:180L ~observed_at:250L));
  match find_edge_json g_bounded "edge-bounded-v1" with
  | Some (`Assoc efields) ->
      Alcotest.(check bool)
        "b_v1.valid_to preserved as 180 in JSON"
        true
        (List.assoc_opt "valid_to" efields = Some (`Intlit "180"))
  | _ -> Alcotest.fail "edge-bounded-v1 missing from bounded graph JSON"

let test_retroactive_same_valid_from () =
  let g = base_graph () in
  let e_v1 =
    make_edge
      ~edge_id:"edge-retro-v1"
      ~claim_value:"1500"
      ~valid_from:100L
      ~valid_to:None
      ~recorded_at:100L
      ~evidence_uri:"wiki://margin-policy#retro1"
  in
  let g = unwrap_ok "add retro v1" (Temporal_graph.add_edge g e_v1) in
  let e_v2 =
    make_edge
      ~edge_id:"edge-retro-v2"
      ~claim_value:"1750"
      ~valid_from:100L
      ~valid_to:None
      ~recorded_at:210L
      ~evidence_uri:"wiki://margin-policy#retro2"
  in
  let g =
    unwrap_ok
      "supersede retro v1 -> v2"
      (Temporal_graph.supersede_edge
         g
         ~old_edge_id:"edge-retro-v1"
         ~replacement:e_v2
         ~superseded_at:210L)
  in
  check_single_value g ~label:"retro (150, 150)" ~valid_at:150L ~observed_at:150L "1500";
  check_single_value g ~label:"retro (250, 150)" ~valid_at:250L ~observed_at:150L "1500";
  check_single_value g ~label:"retro (150, 250)" ~valid_at:150L ~observed_at:250L "1750";
  check_single_value g ~label:"retro (100, 250)" ~valid_at:100L ~observed_at:250L "1750";
  check_single_value g ~label:"retro (100, 209)" ~valid_at:100L ~observed_at:209L "1500";
  Alcotest.(check int)
    "no contradiction after retroactive correction"
    0
    (List.length
       (Temporal_graph.detect_contradictions g ~valid_at:150L ~observed_at:250L))

let test_three_version_chain_and_deferred_record () =
  let g = base_graph () in
  let v1 =
    make_edge
      ~edge_id:"edge-chain-v1"
      ~claim_value:"1500"
      ~valid_from:100L
      ~valid_to:None
      ~recorded_at:100L
      ~evidence_uri:"wiki://margin-policy#c1"
  in
  let v2 =
    make_edge
      ~edge_id:"edge-chain-v2"
      ~claim_value:"2500"
      ~valid_from:200L
      ~valid_to:None
      ~recorded_at:210L
      ~evidence_uri:"wiki://margin-policy#c2"
  in
  let v3 =
    make_edge
      ~edge_id:"edge-chain-v3"
      ~claim_value:"3500"
      ~valid_from:300L
      ~valid_to:None
      ~recorded_at:310L
      ~evidence_uri:"wiki://margin-policy#c3"
  in
  let g = unwrap_ok "add chain v1" (Temporal_graph.add_edge g v1) in
  let g =
    unwrap_ok
      "supersede chain v1 -> v2"
      (Temporal_graph.supersede_edge
         g
         ~old_edge_id:"edge-chain-v1"
         ~replacement:v2
         ~superseded_at:210L)
  in
  let g_mono =
    unwrap_ok
      "supersede chain v2 -> v3"
      (Temporal_graph.supersede_edge
         g
         ~old_edge_id:"edge-chain-v2"
         ~replacement:v3
         ~superseded_at:310L)
  in
  check_single_value g_mono ~label:"mono (150, 150)" ~valid_at:150L ~observed_at:150L "1500";
  check_single_value g_mono ~label:"mono (350, 150)" ~valid_at:350L ~observed_at:150L "1500";
  check_single_value g_mono ~label:"mono (150, 250)" ~valid_at:150L ~observed_at:250L "1500";
  check_single_value g_mono ~label:"mono (250, 250)" ~valid_at:250L ~observed_at:250L "2500";
  check_single_value g_mono ~label:"mono (350, 250)" ~valid_at:350L ~observed_at:250L "2500";
  check_single_value g_mono ~label:"mono (150, 350)" ~valid_at:150L ~observed_at:350L "1500";
  check_single_value g_mono ~label:"mono (250, 350)" ~valid_at:250L ~observed_at:350L "2500";
  check_single_value g_mono ~label:"mono (350, 350)" ~valid_at:350L ~observed_at:350L "3500";
  (* Retroactive v3 reaching back into v1's original [100, 200) span *)
  let v3_retro =
    make_edge
      ~edge_id:"edge-chain-v3-retro"
      ~claim_value:"3000"
      ~valid_from:150L
      ~valid_to:None
      ~recorded_at:310L
      ~evidence_uri:"wiki://margin-policy#c3r"
  in
  let g_retro =
    unwrap_ok
      "supersede chain v2 -> v3_retro"
      (Temporal_graph.supersede_edge
         g
         ~old_edge_id:"edge-chain-v2"
         ~replacement:v3_retro
         ~superseded_at:310L)
  in
  check_single_value g_retro ~label:"chain-retro (175, 250)" ~valid_at:175L ~observed_at:250L "1500";
  check_single_value g_retro ~label:"chain-retro (125, 350)" ~valid_at:125L ~observed_at:350L "1500";
  check_single_value g_retro ~label:"chain-retro (175, 350)" ~valid_at:175L ~observed_at:350L "3000";
  check_single_value g_retro ~label:"chain-retro (250, 350)" ~valid_at:250L ~observed_at:350L "3000";
  Alcotest.(check int)
    "chain-retro has no contradiction at (175, 350)"
    0
    (List.length
       (Temporal_graph.detect_contradictions g_retro ~valid_at:175L ~observed_at:350L));
  (* superseded_at governs retirement even if replacement.recorded_at is later *)
  let g_gap = base_graph () in
  let gap_v1 =
    make_edge
      ~edge_id:"edge-gap-v1"
      ~claim_value:"1500"
      ~valid_from:100L
      ~valid_to:None
      ~recorded_at:100L
      ~evidence_uri:"wiki://margin-policy#g1"
  in
  let gap_v2 =
    make_edge
      ~edge_id:"edge-gap-v2"
      ~claim_value:"2500"
      ~valid_from:200L
      ~valid_to:None
      ~recorded_at:250L
      ~evidence_uri:"wiki://margin-policy#g2"
  in
  let g_gap = unwrap_ok "add gap v1" (Temporal_graph.add_edge g_gap gap_v1) in
  let g_gap =
    unwrap_ok
      "supersede gap v1 -> v2"
      (Temporal_graph.supersede_edge
         g_gap
         ~old_edge_id:"edge-gap-v1"
         ~replacement:gap_v2
         ~superseded_at:210L)
  in
  check_single_value g_gap ~label:"gap (150, 220)" ~valid_at:150L ~observed_at:220L "1500";
  Alcotest.(check int)
    "gap (250, 220) has v1 retired and v2 unrecorded"
    0
    (List.length (Temporal_graph.query_active_as_of g_gap ~valid_at:250L ~observed_at:220L));
  check_single_value g_gap ~label:"gap (250, 250)" ~valid_at:250L ~observed_at:250L "2500"

let () =
  Alcotest.run "temporal_graph"
    [
      ( "behavior",
        [
          Alcotest.test_case
            "four bitemporal quadrants and valid_to preservation"
            `Quick
            test_four_quadrants_and_json_preservation;
          Alcotest.test_case
            "retroactive same-valid_from correction"
            `Quick
            test_retroactive_same_valid_from;
          Alcotest.test_case
            "three-version chain and deferred replacement record"
            `Quick
            test_three_version_chain_and_deferred_record;
        ] );
    ]
