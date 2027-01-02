open Masc

module FC = Patchbay_first_class
module Json = Yojson.Safe.Util
module Ref = Ids.Turn_ref
module Rbac = Masc_test_rbac_fixture

let workspace f =
  Eio_main.run @@ fun env ->
  Masc_test_deps.with_scratch_workspace ~fs:(Eio.Stdenv.fs env) (fun config ->
    f (Eio.Stdenv.process_mgr env) config)
;;

let ok = function Ok x -> x | Error message -> Alcotest.fail message
let string key json = Json.member key json |> Json.to_string
let rows key json = Json.member key json |> Json.to_list
let number key json = Json.member key json |> Json.to_int

let execute ?(caller = Masc_test_deps.gate_caller "waterfall-reader")
    ?(reads_keeper = fun _ -> true) ?authz_state ?variables_json config query =
  let response =
    Masc_test_graphql.handle_query ~config ~caller ~reads_keeper ?authz_state
      ~allow_mutations:false ?variables_json ~query ()
  in
  match response.status with
  | `Bad_request -> Alcotest.fail response.body
  | `OK -> Yojson.Safe.from_string response.body
;;

let data field json =
  match Json.member "errors" json with
  | `Null | `List [] -> Json.member "data" json |> Json.member field
  | errors -> Alcotest.fail (Yojson.Safe.to_string errors)
;;

let query =
  {|query History($name: String!, $ref: String!, $depth: Int, $nodes: Int) {
      causalWaterfall(keeper: $name, turnRef: $ref, maxDepth: $depth, maxNodes: $nodes) {
        rootId scopeNotice truncated
        nodes { id depth kind keeper turnRef recordedAt requestLatencyMs patchId cableId verificationId gap }
        edges { parentId childId kind }
      }
    }|}
;;

let history ?caller ?reads_keeper ?authz_state ?depth ?nodes config keeper turn_ref =
  let bound key = function Some n -> [key, `Int n] | None -> [] in
  let variables_json =
    `Assoc ([ "name", `String keeper; "ref", `String (Ref.to_string turn_ref) ]
            @ bound "depth" depth @ bound "nodes" nodes)
  in
  execute ?caller ?reads_keeper ?authz_state ~variables_json config query
  |> data "causalWaterfall"
;;

let turn_ref name = Ref.make ~trace_id:("trace-" ^ name) ~absolute_turn:1

let append config keeper json =
  let store = Keeper_types_support.keeper_turn_record_store config keeper in
  Fun.protect ~finally:(fun () -> Dated_jsonl.close store)
    (fun () -> Dated_jsonl.append store json)
;;

let turn config keeper ?causal_origin ?request_latency_ms ~at turn_ref =
  let record : Turn_record.t =
    { execution_ids = []; keeper; agent_name = keeper; turn_kind = Direct
    ; trace_id = Ref.trace_id turn_ref; absolute_turn = Ref.absolute_turn turn_ref; turn_ref
    ; prompt_link = Prompt_capture_link.Legacy_prompt_link
    ; blocks = []; input_components = None; runtime_profile = "fixture"
    ; selected_model = None; finish_reason = None; tool_surface_ref = None
    ; context_window = None; provider_context_window = None
    ; price_input_per_million = None; price_output_per_million = None
    ; request_latency_ms; ttfrc_ms = None; request_wire_observation = None
    ; model_input_window = None; response_observed_model_input = None
    ; refused_model_input = None; raw_trace_run_ref = None; request_observations = []
    ; sampling = { temperature = None; top_p = None; max_tokens = None; enable_thinking = None }
    ; usage = Turn_record.usage_unavailable; turn_output_tokens = None
    ; causal_origin; ts = at
    }
  in
  append config keeper (Turn_record.to_json record)
;;

let deliver config ~at ~sender ~receiver ~event_id ?(cable_id = "handoff")
    ?(outcome = Patchbay_passage.Delivered { row_id = Some "queue-row" }) origin =
  let ends : Patchbay_signal.cable_ends =
    { from_end = { FC.owner = FC.Mod_keeper sender; port = FC.Out_turn_closed }
    ; to_end = { FC.target = FC.Mod_keeper receiver; port = FC.In_keeper_inbox }
    }
  in
  let envelope =
    Patchbay_producer.envelope (Keeper_turn_closed { event_id; keeper_name = sender })
  in
  let line : Patchbay_passage.t =
    { at; patch_id = "work"; patch_revision = None; cable_id; ends; envelope
    ; receiver = Keeper { name = receiver; wake = FC.Wake_now }
    ; outcome; origin_turn_ref = Some origin
    }
  in
  ok (Patchbay_passage_store.append ~masc_root:(Workspace.masc_dir config) line)
;;

let submit (config : Workspace.config) ~worker ~id ~causal_origin origin =
  Verification.create_request ~base_path:config.base_path ~worker ~request_id:id
    ~task_id:"task-42" ~output:(`Assoc [ "summary", `String "evidence" ])
    ~criteria:["inspect evidence"] ~origin_turn_ref:origin ~causal_origin ()
  |> ok |> ignore
;;

let delegated ?operation_id parent_keeper origin =
  Causal_origin.Delegated_turn { parent_keeper; origin_turn_ref = Some origin; operation_id }
;;

let passage event_id =
  Causal_origin.Patchbay_passage
    { event_id; patch_id = None; cable_id = None; origin_turn_ref = None }
;;

let edge_pairs graph =
  rows "edges" graph |> List.map (fun e -> string "parentId" e, string "childId" e)
  |> List.sort Stdlib.compare
;;

let check_path graph path =
  let ids = List.map (string "id") path in
  let rec adjacent = function
    | first :: (second :: _ as rest) -> (first, second) :: adjacent rest
    | [] | [_] -> []
  in
  Alcotest.(check (list (pair string string))) "directed edges between these events"
    (List.sort Stdlib.compare (adjacent ids)) (edge_pairs graph)
;;

let check_chain config =
  let graph = history config "alpha" (turn_ref "a") in
  let events = rows "nodes" graph in
  Alcotest.(check (list string)) "turn, delivery, child and submission on the timeline"
    ["TURN"; "PATCHBAY_PASSAGE"; "TURN"; "VERIFICATION"]
    (List.map (string "kind") events);
  check_path graph events;
  Alcotest.(check (list int)) "distance from the selected turn" [0; 1; 2; 3]
    (List.map (number "depth") events);
  Alcotest.(check (list string)) "handoff boundaries"
    ["PATCHBAY_DELIVERY"; "PATCHBAY_WAKE"; "VERIFICATION_SUBMISSION"]
    (List.map (string "kind") (rows "edges" graph));
  match events with
  | [root; delivery; child; verification] ->
    Alcotest.(check string) "root ID" (string "id" root) (string "rootId" graph);
    Alcotest.(check int) "measured latency" 240 (number "requestLatencyMs" root);
    Alcotest.(check string) "delivering cable" "handoff" (string "cableId" delivery);
    Alcotest.(check string) "receiving keeper" "beta" (string "keeper" delivery);
    Alcotest.(check string) "child turn" "trace-b#1" (string "turnRef" child);
    Alcotest.(check bool) "no invented latency" true (Json.member "requestLatencyMs" child = `Null);
    Alcotest.(check string) "stored request" "vrf-waterfall" (string "verificationId" verification)
  | _ -> Alcotest.fail "wrong causal path"
;;

let read_in_new_process base_path =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Fun.protect ~finally:Fs_compat.clear_fs @@ fun () ->
  Masc_test_deps.with_workspace base_path @@ fun () ->
  check_chain (Workspace_utils.default_config_uncached base_path)
;;

let test_chain () =
  workspace @@ fun process_mgr config ->
  let at = Unix.time () -. 10. in
  let root = turn_ref "a" and child = turn_ref "b" in
  let causal_origin = passage "delivered-event" in
  turn config "alpha" ~at ~request_latency_ms:240 root;
  deliver config ~at:(at +. 1.) ~sender:"alpha" ~receiver:"beta" ~event_id:"delivered-event" root;
  deliver config ~at:(at +. 1.5) ~sender:"alpha" ~receiver:"beta" ~event_id:"delivered-event"
    ~outcome:(Patchbay_passage.Already_held { row_id = "queue-row" }) root;
  deliver config ~at:(at +. 1.5) ~sender:"alpha" ~receiver:"gamma" ~event_id:"delivered-event"
    ~outcome:(Patchbay_passage.Not_delivered Owner_mismatch) root;
  turn config "beta" ~at:(at +. 2.) ~causal_origin child;
  submit config ~worker:"beta" ~id:"vrf-waterfall" ~causal_origin child;
  (* Same event but a different queue, same turn reference but a different
     Keeper: neither is evidence of another handoff. *)
  turn config "gamma" ~at ~causal_origin (turn_ref "unrelated");
  turn config "gamma" ~at root;
  (* A matching event in the right queue is still a different handoff
     when any of the more specific recorded identifiers disagrees. *)
  List.iter (fun (patch_id, cable_id, origin_turn_ref, label) ->
    let causal_origin = Causal_origin.Patchbay_passage
        { event_id = "delivered-event"; patch_id; cable_id; origin_turn_ref }
    in
    turn config "beta" ~at ~causal_origin (turn_ref label))
    [ Some "other", None, None, "wrong-patch"
    ; None, Some "other", None, "wrong-cable"
    ; None, None, Some (turn_ref "other"), "wrong-source" ];
  check_chain config;
  Eio.Process.run process_mgr [Sys.executable_name; "--read-waterfall"; config.base_path];
  let from_child = history config "beta" child in
  check_path from_child (rows "nodes" from_child);
  Alcotest.(check int) "ancestors and descendants" 4 (List.length (rows "nodes" from_child));
  List.iter (fun (depth, nodes, expected) ->
    let graph = history ~depth ~nodes config "alpha" root in
    let visible = rows "nodes" graph in
    Alcotest.(check int) "depth and node budgets" expected (List.length visible);
    Alcotest.(check bool) "only visible overflow truncates" (expected < 4)
      (Json.member "truncated" graph |> Json.to_bool);
    check_path graph visible)
    [0, 64, 1; 2, 64, 3; 6, 2, 2; 3, 4, 4; -1, 64, 1; 6, 0, 1]
;;

let test_hard_limits () =
  workspace @@ fun _ config ->
  let keeper i = if i mod 2 = 0 then "alpha" else "beta" in
  let step i = turn_ref ("step-" ^ string_of_int i) in
  turn config (keeper 0) ~at:0. (step 0);
  for i = 1 to 17 do
    turn config (keeper i) ~at:(float_of_int i)
      ~causal_origin:(delegated (keeper (i - 1)) (step (i - 1))) (step i)
  done;
  let read = history ~depth:1000 ~nodes:1000 config "alpha" in
  let deep = read (step 0) in
  let path = rows "nodes" deep in
  Alcotest.(check (list int)) "root plus at most sixteen hops"
    (List.init 17 Fun.id) (List.map (number "depth") path);
  check_path deep path;
  Alcotest.(check bool) "another hop exists" true (Json.member "truncated" deep |> Json.to_bool);
  let hub = turn_ref "hub" and at = Unix.time () in
  turn config "alpha" ~at hub;
  for i = 1 to 256 do
    deliver config ~at ~sender:"alpha" ~receiver:"beta" ~event_id:(Ref.to_string hub)
      ~cable_id:("c-" ^ string_of_int i) hub
  done;
  let wide = read hub in
  Alcotest.(check int) "the root occupies a slot" 256 (List.length (rows "nodes" wide));
  Alcotest.(check int) "one edge per admitted delivery" 255 (List.length (edge_pairs wide));
  Alcotest.(check bool) "one more delivery exists" true
    (Json.member "truncated" wide |> Json.to_bool)
;;

let test_cycle () =
  workspace @@ fun _ config ->
  let a = turn_ref "a" and b = turn_ref "b" in
  turn config "alpha" ~at:1. ~causal_origin:(delegated "beta" b) a;
  turn config "beta" ~at:2. ~causal_origin:(delegated "alpha" a) b;
  let graph = history ~nodes:2 ~depth:1 config "alpha" a in
  let ids = List.map (string "id") (rows "nodes" graph) in
  match ids with
  | [first; second] ->
    Alcotest.(check (list (pair string string))) "cycle closes exactly once"
      (List.sort Stdlib.compare [first, second; second, first]) (edge_pairs graph);
    Alcotest.(check bool) "revisiting a turn does not truncate" false
      (Json.member "truncated" graph |> Json.to_bool)
  | _ -> Alcotest.fail "cycle repeated or lost a turn"
;;

let test_delegation_completion () =
  workspace @@ fun _ config ->
  let root = turn_ref "ask" and answer = turn_ref "answer" in
  let operation_id = "op-42" in
  turn config "alpha" ~at:1. root;
  turn config "beta" ~at:2. ~causal_origin:(delegated ~operation_id "alpha" root) (turn_ref "work");
  let returned child_keeper =
    Causal_origin.Delegate_completion { child_keeper; operation_id }
  in
  turn config "alpha" ~at:3. ~causal_origin:(returned "beta") answer;
  turn config "gamma" ~at:4. ~causal_origin:(returned "beta") (turn_ref "other-asker");
  turn config "alpha" ~at:5. ~causal_origin:(returned "gamma") (turn_ref "other-worker");
  let graph = history ~nodes:3 config "alpha" answer in
  let turns = rows "nodes" graph in
  check_path graph turns;
  Alcotest.(check (list string)) "operation is scoped by both Keepers"
    ["trace-ask#1"; "trace-work#1"; "trace-answer#1"] (List.map (string "turnRef") turns);
  Alcotest.(check (list int)) "upstream distances" [2; 1; 0] (List.map (number "depth") turns);
  Alcotest.(check (list string)) "delegation and return are distinct"
    ["DELEGATE_COMPLETION"; "DELEGATION"]
    (List.sort String.compare (List.map (string "kind") (rows "edges" graph)));
  Alcotest.(check bool) "unrelated operation IDs do not consume a slot" false
    (Json.member "truncated" graph |> Json.to_bool)
;;

let test_retained_origins () =
  workspace @@ fun _ config ->
  let root = turn_ref "a" and lost = turn_ref "b" in
  turn config "alpha" ~at:1. root;
  let causal_origin = delegated "alpha" root in
  submit config ~worker:"beta" ~id:"vrf-retained" ~causal_origin lost;
  let followup task_id : Causal_origin.t =
    Verification_followup { task_id; verification_id = "vrf-retained"; origin_turn_ref = Some lost }
  in
  turn config "beta" ~at:(Unix.time () +. 1.) ~causal_origin:(followup "task-42") (turn_ref "c");
  turn config "beta" ~at:2. ~causal_origin:(followup "another-task") (turn_ref "wrong");
  let other = turn_ref "other-worker" in
  turn config "gamma" ~at:3. ~causal_origin:(followup "task-42") other;
  let unrelated = history config "gamma" other in
  Alcotest.(check (list string)) "a different readable Keeper cannot trace back to the submission"
    ["gamma"] (List.map (string "keeper") (rows "nodes" unrelated));
  check_path unrelated (rows "nodes" unrelated);
  let graph = history config "alpha" root in
  let find kind = List.find (fun n -> string "kind" n = kind) (rows "nodes" graph) in
  let gap = find "GAP" in
  Alcotest.(check string) "known producer has expired" "MISSING" (string "gap" gap);
  Alcotest.(check bool) "unknown time stays absent" true (Json.member "recordedAt" gap = `Null);
  let turns = List.filter (fun n -> string "kind" n = "TURN") (rows "nodes" graph) in
  Alcotest.(check (list string)) "only a matching worker, verification and Task connect"
    ["trace-a#1"; "trace-c#1"] (List.map (string "turnRef") turns);
  check_path graph [List.hd turns; gap; find "VERIFICATION"; List.nth turns 1];
  append config "beta" (`Assoc ["keeper", `String "beta"; "turn_ref", Ref.to_yojson lost]);
  let broken = history config "beta" lost in
  let damaged = List.find (fun n -> string "id" n = string "rootId" broken) (rows "nodes" broken) in
  Alcotest.(check string) "damaged exact target" "UNREADABLE" (string "gap" damaged);
  let denied = history ~reads_keeper:(String.equal "alpha") config "alpha" root in
  Alcotest.(check (list string)) "denied producer causes no gap" ["TURN"]
    (List.map (string "kind") (rows "nodes" denied));
  Alcotest.(check int) "no dangling edges" 0 (List.length (edge_pairs denied));
  match Verification.For_testing.with_scan_hook
          (fun ~base_path:_ -> raise (Eio.Cancel.Cancelled Exit))
          (fun () -> history config "alpha" root)
  with
  | exception Eio.Cancel.Cancelled Exit -> ()
  | _ -> Alcotest.fail "ledger cancellation became an ordinary answer"
;;

(* Leave the turn ledger intact. It is the entry directly under keepers/
   that inventory discovery must reject without following the link. *)
let with_linked_inventory_entry config keeper check =
  let entry = Filename.concat (Workspace.keepers_runtime_dir config) keeper in
  let saved = Filename.concat config.base_path (keeper ^ ".saved") in
  Unix.rename entry saved;
  Fun.protect ~finally:(fun () -> Unix.rename saved entry) @@ fun () ->
  Unix.symlink saved entry;
  Fun.protect ~finally:(fun () -> Unix.unlink entry) check
;;

let test_discovery_failures () =
  workspace @@ fun _ config ->
  let root = turn_ref "root" in
  turn config "alpha" ~at:1. root;
  turn config "beta" ~at:2. ~causal_origin:(delegated "alpha" root) (turn_ref "child");
  let variables_json = `Assoc ["name", `String "alpha"; "ref", Ref.to_yojson root] in
  let read reads_keeper = execute ~reads_keeper ~variables_json config query in
  let only_alpha = String.equal "alpha" in
  let before = read only_alpha |> data "causalWaterfall" in
  let unavailable label =
    let response = read (fun _ -> true) in
    Alcotest.(check bool) (label ^ " discards the partial graph") true
      (Json.member "data" response = `Null);
    match rows "errors" response with
    | [error] ->
      Alcotest.(check string) (label ^ " discloses no paths or Keeper details")
        "Causal history unavailable" (string "message" error);
      Alcotest.(check string) (label ^ " emits typed UNAVAILABLE code")
        "UNAVAILABLE" (Json.member "extensions" error |> string "code")
    | [] | _ :: _ :: _ -> Alcotest.fail "expected a single discovery error"
  in
  (* A file in place of a store fails even with elevated filesystem permissions. *)
  let obstruct path check =
    Fs_compat.mkdir_p path;
    let saved = path ^ ".saved" in
    Unix.rename path saved;
    Fun.protect ~finally:(fun () -> Unix.rename saved path) @@ fun () ->
    Out_channel.with_open_bin path (fun _ -> ());
    Fun.protect ~finally:(fun () -> Unix.unlink path) check
  in
  let peer_failure label () =
    let restricted = read only_alpha |> data "causalWaterfall" in
    Alcotest.(check bool) ("hidden " ^ label ^ " damage cannot change the answer") true
      (Yojson.Safe.equal before restricted);
    unavailable ("authorized " ^ label)
  in
  let peer = Keeper_types_support.keeper_turn_record_store config "beta" in
  obstruct (Dated_jsonl.base_dir peer) (peer_failure "turn ledger");
  with_linked_inventory_entry config "beta" (peer_failure "Keeper inventory entry");
  let passages =
    Dated_jsonl.Store.at (Workspace.dated_store_root config) Dated_jsonl.Store.Root.Patchbay_passages
  in
  obstruct (Dated_jsonl.Store.dir passages) (fun () -> unavailable "Patchbay store");
  obstruct (Workspace_verification_store.verifications_dir config.base_path)
    (fun () -> unavailable "verification store");
  obstruct (Workspace.keepers_runtime_dir config) (fun () -> unavailable "Keeper inventory");
  let restored = history config "alpha" root in
  let events = rows "nodes" restored in
  Alcotest.(check (list string)) "the repaired ledgers are read on the next request"
    ["alpha"; "beta"] (List.map (string "keeper") events);
  check_path restored events
;;

let test_privacy () =
  workspace @@ fun _ config ->
  Rbac.with_fixture ~base_path:config.base_path ~operator_keepers:["alpha"; "beta"] @@ fun fx ->
  let private_name = "private-peer" and shared_name = "shared-peer" in
  List.iter (fun name ->
    Rbac.create_person_keeper fx ~owner:fx.worker_user_id ~keeper_id:name ~engine_name:name)
    [private_name; shared_name];
  let shared_id =
    Authz_types.Keeper_id.of_string shared_name |> Result.map_error Authz_id.error_to_string |> ok
  in
  Authz_keeper.set_readers fx.zone ~user_id:fx.worker_user_id ~keeper_id:shared_id
    Authz_keeper_event.Shared_pool |> Result.map_error Authz_keeper.error_detail |> ok;
  let authz_state = (Authz_zone.snapshot fx.zone).state in
  let caller =
    Masc_test_deps.gate_caller ~role:Masc_domain.Admin (Authz_types.User_id.to_string fx.admin_user_id)
  in
  let reads_keeper keeper =
    Keeper_access.check ~state:authz_state ~caller:(Keeper_access.Caller caller)
      ~scope:Keeper_access_scope.Private_read ~keeper
  in
  Alcotest.(check bool) "ordinary shared read is granted" true (reads_keeper shared_name);
  let root = turn_ref "a" in
  turn config "alpha" ~at:1. root;
  turn config "beta" ~at:4. ~causal_origin:(delegated "alpha" root) (turn_ref "public");
  let read () = history ~authz_state ~caller ~reads_keeper ~nodes:2 config "alpha" root in
  let default_page = history ~authz_state ~caller ~reads_keeper config "alpha" in
  let before = read () in
  Alcotest.(check (list string)) "two authorized Keepers fill the page"
    ["alpha"; "beta"] (List.map (string "keeper") (rows "nodes" before));
  Alcotest.(check string) "fixed scope" "현재 권한 범위 내 이벤트만 표시"
    (string "scopeNotice" before);
  Alcotest.(check bool) "visible path fits" false (Json.member "truncated" before |> Json.to_bool);
  check_path before (rows "nodes" before);
  List.iter (fun peer ->
    let event_id = "event-" ^ peer in
    let causal_origin = passage event_id in
    let child = turn_ref peer in
    let incoming = "incoming-" ^ peer in
    let wake = turn_ref incoming and delegated_turn = turn_ref ("from-" ^ peer) in
    turn config "alpha" ~at:6. ~causal_origin:(passage incoming) wake;
    turn config "alpha" ~at:7. ~causal_origin:(delegated peer child) delegated_turn;
    let no_parent = default_page wake in
    let no_delegate = default_page delegated_turn in
    List.iter (fun graph ->
      Alcotest.(check (list string)) "no placeholder or gap for a hidden parent"
        ["TURN"] (List.map (string "kind") (rows "nodes" graph));
      Alcotest.(check int) "no edge from a hidden parent" 0 (List.length (edge_pairs graph)))
      [no_parent; no_delegate];
    deliver config ~at:2. ~sender:"alpha" ~receiver:peer ~event_id root;
    turn config peer ~at:3. ~causal_origin child;
    turn config peer ~at:5. ~causal_origin:(delegated "alpha" root) (turn_ref "delegate");
    deliver config ~at:5. ~sender:peer ~receiver:"alpha" ~event_id:incoming child;
    submit config ~worker:peer ~id:("vrf-" ^ peer) ~causal_origin child;
    (* The entire answer must be unchanged, including ordering, IDs,
       overflow, scope, timing and every gap. *)
    List.iter (fun (label, expected, actual) ->
      Alcotest.(check bool) label true (Yojson.Safe.equal expected actual))
      [ "page at capacity", before, read ()
      ; "page with space", before, default_page root
      ; "damaged inventory entry for " ^ peer, before, with_linked_inventory_entry config peer read
      ; "wake from a hidden sender", no_parent, default_page wake
      ; "delegation from a hidden sender", no_delegate, default_page delegated_turn ])
    [private_name; shared_name];
  let hits = Graphql_response_cache.For_testing.response_cache_hit_count () in
  let only_root =
    history ~authz_state ~caller ~reads_keeper:(String.equal "alpha") ~nodes:2 config "alpha" root
  in
  Alcotest.(check (list string)) "only the root remains" ["alpha"]
    (List.map (string "keeper") (rows "nodes" only_root));
  Alcotest.(check int) "no edges to hidden peers" 0 (List.length (edge_pairs only_root));
  Alcotest.(check bool) "no count side channel" false (Json.member "truncated" only_root |> Json.to_bool);
  Alcotest.(check int) "no cross-caller cache hit" hits
    (Graphql_response_cache.For_testing.response_cache_hit_count ());
  let refused =
    execute ~caller ~authz_state ~reads_keeper config
      {|{ causalWaterfall(keeper:"shared-peer", turnRef:"invalid") { nodes { id } } }|}
  in
  let error = List.hd (rows "errors" refused) in
  Alcotest.(check string) "ownership precedes parsing" "FORBIDDEN"
    (Json.member "extensions" error |> string "code");
  let owner = Masc_test_deps.gate_caller (Authz_types.User_id.to_string fx.worker_user_id) in
  let owned =
    history ~authz_state ~caller:owner ~reads_keeper:(String.equal private_name) config
      private_name (turn_ref private_name)
  in
  Alcotest.(check (list string)) "owner sees own turn and submission, no hidden parent"
    ["TURN"; "VERIFICATION"] (List.map (string "kind") (rows "nodes" owned))
;;

(* The selected fields of scorecard.py's v1 report. A smoke run has
   scored successes, the official run was an infrastructure error. *)
let scorecard ?(episodes = 2) ?(passed = 2) ?(smoke_rate = 1.) ?(k = 3)
    ?(pass_at_1 = 1.) ?pass_at_k ?pass_hat_k ?revisions ~official_tag () =
  let metric = function Some p -> `Float p | None -> `Null in
  let evidence ?first ?any ?all tag suite episodes passed rate =
    let scored = if rate = `Null then 0 else episodes in
    let counts =
      [ "episodes", `Int episodes; "scored_episodes", `Int scored
      ; "unscored_episodes", `Int (episodes - scored); "passed", `Int passed
      ; "run_pass_rate", rate
      ]
    in
    let summary =
      `Assoc (counts @ ["suites_count", `Int 1; "cohorts_count", `Int 1;
                        "safety_measured", `Int 0; "safety_violations", `Int 0])
    in
    let cohort =
      `Assoc (counts @
        [ "evidence_tier", `String tag; "suite_id", `String suite
        ; "harness", `String "masc"; "arm", `String "service:model"
        ; "profile_kind", `String "default"; "settings_id", `String "unspecified"
        ; "k", `Int k; "pass_at_1", metric first
        ; "pass_at_k", metric any; "pass_hat_k", metric all ])
    in
    summary, cohort
  in
  let external_summary, official = evidence official_tag "terminal-bench-2" 1 0 `Null in
  let internal_summary, smoke =
    evidence ~first:pass_at_1 ?any:pass_at_k ?all:pass_hat_k
      "internal_smoke" "local-smoke" episodes passed (`Float smoke_rate)
  in
  let internal_summary, rows =
    match revisions with
    | None -> internal_summary, [smoke]
    | Some (first, second) ->
      let row revisions passed =
        let rate = Float.of_int passed in
        let _, cohort = evidence ~first:rate "internal_smoke" "local-smoke" 1 passed (`Float rate) in
        `Assoc (("dataset_revisions", revisions) :: Json.to_assoc cohort)
      in
      let fields = Json.to_assoc internal_summary |> List.remove_assoc "cohorts_count" in
      `Assoc (("cohorts_count", `Int 2) :: fields), [row first 1; row second 0]
  in
  `Assoc
    [ "schema", `String "masc.benchmark_scorecard.v1"; "campaign_id", `String "campaign-a"
    ; "generated_at", `Float 1781200000.
    ; "tier_summaries", `Assoc ["official_external", external_summary; "internal_smoke", internal_summary]
    ; "official_external_cohorts", `List [official]; "internal_smoke_cohorts", `List rows
    ; "cohorts", `List (rows @ [official]) ]
  |> Yojson.Safe.to_string
;;

let test_scorecard () =
  workspace @@ fun _ config ->
  let read () =
    execute config
      {|{ reliabilityScorecard {
           status campaignId generatedAt
           officialExternal { episodes scoredEpisodes unscoredEpisodes passed runPassRate
                              cohorts { suiteId passAt1 passAtK passHatK } }
           internalSmoke { episodes passed runPassRate cohorts { suiteId datasetRevisions passed passAt1 passAtK passHatK } }
         } }|}
    |> data "reliabilityScorecard"
  in
  let unavailable () =
    let report = read () in
    Alcotest.(check string) "no measured result" "UNAVAILABLE" (string "status" report);
    List.iter (fun field ->
      Alcotest.(check bool) field true (Json.member field report = `Null))
      ["campaignId"; "generatedAt"; "officialExternal"; "internalSmoke"]
  in
  let dir = Filename.concat config.base_path "artifacts/benchmarks" in
  unavailable ();
  Alcotest.(check bool) "a read creates no artifact directory" false (Sys.file_exists dir);
  let path campaign = Filename.concat (Filename.concat dir campaign) "scorecard.json" in
  let save file content =
    Fs_compat.mkdir_p (Filename.dirname file);
    Out_channel.with_open_bin file (fun channel -> output_string channel content)
  in
  let first = path "campaign-a" and latest = path "campaign-b" in
  save first (scorecard ~official_tag:"official_external" ());
  let report = read () in
  Alcotest.(check string) "stored report" "AVAILABLE" (string "status" report);
  Alcotest.(check string) "campaign" "campaign-a" (string "campaignId" report);
  let official = Json.member "officialExternal" report and smoke = Json.member "internalSmoke" report in
  Alcotest.(check int) "official scored" 0 (number "scoredEpisodes" official);
  Alcotest.(check int) "unscored is not failure" 1 (number "unscoredEpisodes" official);
  Alcotest.(check bool) "unknown pass rate" true (Json.member "runPassRate" official = `Null);
  Alcotest.(check int) "only smoke passed" 2 (number "passed" smoke);
  Alcotest.(check (list string)) "only external cohorts" ["terminal-bench-2"]
    (List.map (string "suiteId") (rows "cohorts" official));
  let smoke_cohort = List.hd (rows "cohorts" smoke) in
  Alcotest.(check int) "absent revisions in an older report" 0
    (List.length (rows "datasetRevisions" smoke_cohort));
  Alcotest.(check string) "smoke suite" "local-smoke" (string "suiteId" smoke_cohort);
  Alcotest.(check (float 1e-9)) "measured pass@1" 1.
    (Json.member "passAt1" smoke_cohort |> Json.to_number);
  Alcotest.(check bool) "insufficient trials for pass^3" true (Json.member "passHatK" smoke_cohort = `Null);
  Unix.utimes first 1_781_200_000. 1_781_200_000.;
  Fs_compat.mkdir_p (Filename.dirname latest);
  Alcotest.(check string) "a campaign without a report is skipped"
    "AVAILABLE" (string "status" (read ()));
  (* A directory at the report path is rejected even when running as root.
     Its inspection failure must not resurrect campaign-a. *)
  Unix.mkdir latest 0o700;
  Fun.protect ~finally:(fun () -> Unix.rmdir latest) unavailable;
  save latest "{";
  unavailable ();
  save latest (scorecard ~official_tag:"internal_smoke" ());
  unavailable ();
  let smoke = scorecard ~official_tag:"official_external" in
  let paired revisions = smoke ~passed:1 ~smoke_rate:0.5 ~revisions () in
  save latest (paired (`List [`String "first"], `List [`String "second"]));
  let by_revision = read () |> Json.member "internalSmoke" |> rows "cohorts"
    |> List.map (fun row ->
        List.map Json.to_string (rows "datasetRevisions" row), number "passed" row) in
  Alcotest.(check (list (pair (list string) int))) "each revision carries its own pass count"
    [(["first"], 1); (["second"], 0)] by_revision;
  List.iter (fun malformed ->
      save latest (paired (malformed, `List [`String "second"]));
      unavailable ())
    [`Null; `List [`Int 1]; `List [`String " "]; `List [`String "first"; `String "first"]];
  (* For one Task, scorecard.py rounds 1 - 159/160 down and 1/160 up. *)
  let one_of_160 =
    smoke ~episodes:160 ~passed:1 ~smoke_rate:0.0063 ~k:1 ~pass_at_1:0.0062 ~pass_at_k:0.0062
  in
  save latest (one_of_160 ~pass_hat_k:0.0063 ());
  let rounded = read () in
  Alcotest.(check string) "independently rounded k=1 rates" "AVAILABLE" (string "status" rounded);
  let cohort = List.hd (rows "cohorts" (Json.member "internalSmoke" rounded)) in
  List.iter (fun (field, expected) ->
    Alcotest.(check (float 1e-9)) field expected (Json.member field cohort |> Json.to_number))
    ["passAt1", 0.0062; "passAtK", 0.0062; "passHatK", 0.0063];
  (* Drawing both runs with one pass and one failure always finds some
     success, and can never find two. Neither endpoint incurs rounding. *)
  let mixed_pair = smoke ~passed:1 ~smoke_rate:0.5 ~pass_at_1:0.5 ~k:2 in
  save latest (mixed_pair ~pass_at_k:1. ~pass_hat_k:0. ());
  let exact = read () in
  Alcotest.(check string) "all runs drawn" "AVAILABLE" (string "status" exact);
  let cohort = List.hd (rows "cohorts" (Json.member "internalSmoke" exact)) in
  Alcotest.(check (float 0.)) "at least one pass is certain" 1.
    (Json.member "passAtK" cohort |> Json.to_number);
  Alcotest.(check (float 0.)) "two passes are impossible" 0.
    (Json.member "passHatK" cohort |> Json.to_number);
  List.iter (fun invalid -> save latest invalid; unavailable ())
    [ smoke ~smoke_rate:0.5 ()
    ; one_of_160 ~pass_hat_k:0.0064 ()
    ; one_of_160 ~pass_hat_k:0.0060 ()
    ; mixed_pair ~pass_at_k:1. ~pass_hat_k:0.0001 ()
    ; mixed_pair ~pass_at_k:0.9999 ~pass_hat_k:0. ()
    ; smoke ~pass_at_1:0.9999 ()
    ; smoke ~passed:0 ~smoke_rate:0. ~pass_at_1:0.0001 ()
    ; smoke ~k:2 ~pass_at_k:1. ~pass_hat_k:0.9999 ()
    ; smoke ~passed:0 ~smoke_rate:0. ~pass_at_1:0. ~k:2 ~pass_at_k:0.0001 ~pass_hat_k:0. ()
    ; smoke ~smoke_rate:0.99999 ()
    ; smoke ~passed:0 ~smoke_rate:0.00001 ~pass_at_1:0. ()
    ; smoke ~passed:1 ~smoke_rate:0.5 ~pass_at_1:0.4999 ()
    ; smoke ~episodes:3 ~passed:1 ~smoke_rate:0.3333 ~pass_at_1:0.3334
        ~pass_at_k:1. ~pass_hat_k:0. ()
    ; smoke ~pass_at_1:0. ()
    ; smoke ~passed:0 ~smoke_rate:0. ~pass_at_1:1. ()
    ; smoke ~passed:1 ~smoke_rate:0.5 ~pass_at_1:0. ()
    ; smoke ~episodes:3 ~passed:1 ~smoke_rate:0.3333 ~pass_at_1:0.5
        ~pass_at_k:1. ~pass_hat_k:0. ()
    ; smoke ~k:2 ~pass_at_k:1. ~pass_hat_k:0. ()
    ; smoke ~episodes:6 ~passed:3 ~smoke_rate:0.5 ~pass_at_1:0.5
        ~pass_at_k:0.25 ~pass_hat_k:0.75 ()
    ; smoke ~passed:1 ~smoke_rate:0.5 ~pass_at_1:0.5 ~k:2 ~pass_at_k:1. ~pass_hat_k:0.5 ()
    ; smoke ~passed:1 ~smoke_rate:0.5 ~pass_at_1:0.5 ~k:2 ~pass_at_k:0.5 ~pass_hat_k:0. ()
    ; smoke ~passed:1 ~smoke_rate:0.5 ~pass_at_1:0.5 ~k:1 ~pass_at_k:1. ~pass_hat_k:1. ()
    ];
  (* A single success on one Task and three failures on another. Only
     the second Task contributes to either metric at k = 3. *)
  save latest (smoke ~episodes:4 ~passed:1 ~smoke_rate:0.25 ~pass_at_1:0.5
                 ~pass_at_k:0. ~pass_hat_k:0. ());
  let recovered = read () in
  Alcotest.(check string) "valid evidence restores availability" "AVAILABLE" (string "status" recovered);
  let tier = Json.member "internalSmoke" recovered in
  let cohort = List.hd (rows "cohorts" tier) in
  Alcotest.(check (float 1e-9)) "pooled rate" 0.25 (Json.member "runPassRate" tier |> Json.to_number);
  Alcotest.(check (float 1e-9)) "task average" 0.5 (Json.member "passAt1" cohort |> Json.to_number);
  Alcotest.(check (float 1e-9)) "eligible tasks only" 0. (Json.member "passAtK" cohort |> Json.to_number)
;;

let () =
  match Sys.argv with
  | [| _; "--read-waterfall"; base_path |] -> read_in_new_process base_path
  | _ ->
    let open Alcotest in
    run "durable observability"
      [ "causalWaterfall",
        [ test_case "cold process, joins and limits" `Quick test_chain
        ; test_case "large arguments stay bounded" `Quick test_hard_limits
        ; test_case "cycle at the exact limit" `Quick test_cycle
        ; test_case "delegation completion requires both Keepers" `Quick test_delegation_completion
        ; test_case "expired and corrupt producer, followup and cancellation" `Quick test_retained_origins
        ; test_case "discovery errors respect Keeper scope" `Quick test_discovery_failures
        ; test_case "Person Keeper non-disclosure and cache isolation" `Quick test_privacy
        ]
      ; "reliabilityScorecard",
        [ test_case "separate tiers and unavailable reports" `Quick test_scorecard ]
      ]
;;
