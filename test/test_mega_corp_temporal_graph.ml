let unwrap_ok label = function
  | Ok value -> value
  | Error message -> Alcotest.failf "%s failed: %s" label message

let test () =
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
  let g =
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
  in
  let e_v1 : Temporal_graph.edge =
    {
      edge_id = "edge-margin-v1";
      src_id = "corp:atlas";
      dst_id = "claim:margin-policy";
      rel = Temporal_graph.Asserts_claim;
      claim_key = "maintenance_margin_bps";
      claim_value = "1500";
      weight_bps = 9500;
      valid_from = 100L;
      valid_to = None;
      recorded_at = 100L;
      superseded_at = None;
      evidence_uri = "wiki://margin-policy#r1";
    }
  in
  let g = unwrap_ok "add e_v1" (Temporal_graph.add_edge g e_v1) in
  let e_v2 : Temporal_graph.edge =
    {
      e_v1 with
      edge_id = "edge-margin-v2";
      claim_value = "2500";
      valid_from = 200L;
      recorded_at = 210L;
      evidence_uri = "wiki://margin-policy#r2";
    }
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
  let past_edges =
    Temporal_graph.query_active_as_of g ~valid_at:150L ~observed_at:150L
  in
  Alcotest.(check int) "1 active edge at t=150" 1 (List.length past_edges);
  Alcotest.(check string)
    "historical margin was 1500 bps"
    "1500"
    (List.hd past_edges).claim_value;
  let current_edges =
    Temporal_graph.query_active_as_of g ~valid_at:250L ~observed_at:250L
  in
  Alcotest.(check int) "1 active edge at t=250" 1 (List.length current_edges);
  Alcotest.(check string)
    "current margin is 2500 bps"
    "2500"
    (List.hd current_edges).claim_value;
  ()

let () =
  Alcotest.run "temporal_graph"
    [ "behavior", [ Alcotest.test_case "historical and current graph queries" `Quick test ] ]
