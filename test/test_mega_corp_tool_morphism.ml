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
  let mem_desc =
    unwrap_ok
      "memory_as_tool descriptor"
      (Tool_morphism.synthesize_descriptor
         ~tool_name:"keeper_graph_recall"
         ~summary_one_line:"Query bi-temporal knowledge graph neighborhood on demand"
         ~lazy_schema:true
         (Tool_morphism.Memory_as_tool
            { default_max_hops = 2; include_contradictions = true }))
  in
  Alcotest.(check bool) "lazy schema enabled" true mem_desc.lazy_schema;
  let recall_json =
    Tool_morphism.execute_memory_recall
      ~graph:g
      ~root_id:"corp:atlas"
      ~max_hops:1
      ~valid_at:250L
      ~observed_at:250L
      ~include_contradictions:true
  in
  (match recall_json with
   | `Assoc fields ->
       Alcotest.(check bool)
         "slice present"
         true
         (List.mem_assoc "slice" fields)
   | _ -> Alcotest.fail "expected recall JSON object");
  let batch_plan =
    unwrap_ok
      "batch plan"
      (Tool_morphism.plan_batch ~chunk_size:3 ~max_concurrency:2 [ 1; 2; 3; 4; 5 ])
  in
  Alcotest.(check int) "2 chunks for 5 items" 2 (List.length batch_plan.chunks);
  let batch_digest =
    unwrap_ok
      "execute_batch_pure"
      (Tool_morphism.execute_batch_pure
         ~reducer:Tool_morphism.Summarize_digest
         ~worker:(fun x -> Ok (`Int (x * 10)))
         batch_plan)
  in
  match batch_digest with
  | `Assoc fields ->
      Alcotest.(check (option int))
        "5 succeeded in batch"
        (Some 5)
        (match List.assoc_opt "succeeded" fields with
         | Some (`Int n) -> Some n
         | Some _ | None -> None)
  | _ -> Alcotest.fail "expected batch digest object"

let test_lazy_schemas () =
  let open Tool_morphism in
  let specs =
    [ Anything_as_tool { adapter_id = "fixture"; endpoint_uri = "fixture://data"; read_only = true }
    ; Keeper_as_tool
        { target_keeper_id = "fixture"; corporation_id = "corp"
        ; max_turn_budget = 1; max_token_budget = 100 }
    ; Async_as_tool { queue_lane = "fixture"; poll_interval_ms = 10; ttl_sec = 1 }
    ; Batch_as_tool { max_concurrency = 1; chunk_size = 1; reducer = Collect_all }
    ; Memory_as_tool { default_max_hops = 1; include_contradictions = false }
    ]
  in
  List.iter
    (fun spec ->
       let descriptor lazy_schema =
         synthesize_descriptor ~tool_name:"fixture" ~summary_one_line:"Fixture" ~lazy_schema spec
         |> unwrap_ok "descriptor"
       in
       let deferred = descriptor true in
       let eager = descriptor false in
       Alcotest.(check bool) "construction defers schema" false
         (Lazy.is_val deferred.json_schema);
       Alcotest.(check bool) "eager mode builds schema" true
         (Lazy.is_val eager.json_schema);
       let _ = tool_descriptor_to_yojson deferred in
       Alcotest.(check bool) "serialization loads schema" true
         (Lazy.is_val deferred.json_schema);
       Alcotest.(check string) "same schema"
         (Yojson.Safe.to_string (Lazy.force eager.json_schema))
         (Yojson.Safe.to_string (Lazy.force deferred.json_schema)))
    specs

let () =
  Alcotest.run "tool_morphism"
    [ "behavior",
      [ Alcotest.test_case "lazy memory and batch descriptors" `Quick test
      ; Alcotest.test_case "five schemas defer construction" `Quick test_lazy_schemas
      ] ]
