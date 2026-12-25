open Test_keeper_turn_driver_failover_fixture

(* The tests read what the operator is told, so the typed failure is rendered
   here instead of at every call. *)
let load_list_text ~config_path =
  Runtime_config_load.load_list ~config_path
  |> Result.map_error (Runtime_config_error.to_diagnostic_text ~config_path)
;;

module Keeper_walk_owner = Masc.Keeper_walk_owner
module Keeper_walk_order = Masc.Keeper_walk_order
module Keeper_walk_rest = Masc.Keeper_walk_rest

module Keeper_turn_driver = Masc.Keeper_turn_driver

module Deferred_store = Masc.Keeper_deferred_runtime_lane_store

let runtime_toml_lane_shadows_runtime =
  {|
[runtime]
default = "main"

[runtime.orders.main]
steps = [{ service = "primary", model = "test_model" }]

[runtime.orders."primary.test_model"]
steps = [{ service = "fallback", model = "test_model" }]

[providers.primary]
display-name = "Primary Provider"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1"
max-concurrent = 1

[providers.fallback]
display-name = "Fallback Provider"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:2"
max-concurrent = 1

[runtime.services.primary.models.test_model]
max-context = 200000
tools-support = true
streaming = true

[runtime.services.fallback.models.test_model]
max-context = 200000
tools-support = true
streaming = true
|}

let test_lane_loads_ordered_candidates () =
  with_runtime_config runtime_toml_with_lane (fun () ->
    match
      List.find_opt
        (fun (lane : Runtime_lane.t) -> String.equal lane.id "resilient")
        (Runtime.lanes ())
    with
    | None -> Alcotest.fail "expected lane 'resilient' to be configured"
    | Some lane ->
      Alcotest.(check string) "lane id" "resilient" (Runtime_lane.id lane);
      Alcotest.(check (list string))
        "ordered candidates"
        [ "primary.test_model"; "fallback.test_model" ]
        (Runtime_lane.ordered_candidates lane))

let test_one_question_changes_the_first_request_basis () =
  let toml = runtime_toml_media_lane_with_global_outside ^
    "\n[runtime.assignments]\n\"failover-test\" = \"resilient\"\n" in
  with_runtime_config toml (fun () ->
    let choice =
      Masc.Keeper_model_choice.available ~keeper_name:"failover-test"
      |> List.find (fun c -> String.equal (Masc.Keeper_model_choice.label c) "vision_model")
    in
    let first model_choice =
      Keeper_walk_order.first_request_head ~now:(Unix.gettimeofday ()) ~walk:(Keeper_walk_owner.Fresh_walk_by test_recorder)
        ~spill:Runtime.Own_assignment_only ~model_choice "resilient"
    in
    Alcotest.(check (option string)) "preferred context basis"
      (Some "lanevision.vision_model") (first (Some choice));
    Alcotest.(check (option string)) "ordinary context basis"
      (Some "primary.text_model") (first None);
    reload_runtime_config runtime_toml_media_lane_with_global_outside;
    Alcotest.(check (option string)) "a stale selection supplies no basis"
      None (first (Some choice)))

let test_lanes_accessor_returns_declared_lanes () =
  with_runtime_config runtime_toml_with_lane (fun () ->
    Alcotest.(check (list string))
      "every order, as declared"
      [ "main"; "resilient" ]
      (List.map Runtime_lane.id (Runtime.lanes ())))

(* The order the forecast shows is the order the walk takes: the declared
   order, demoted only by quota and backpressure. Nothing is remembered from
   an earlier success, so a lane always starts from its head (#36858). *)
let test_assignment_walk_order_is_the_declared_order () =
  with_runtime_config runtime_toml_with_lane (fun () ->
    let now = Unix.gettimeofday () in
    match Keeper_walk_order.assignment_walk_order ~spill:Runtime.Own_assignment_only ~walk:(Keeper_walk_owner.Fresh_walk_by test_recorder) ~now "resilient" with
    | Error _ -> Alcotest.fail "the lane resolves"
    | Ok walk ->
      Alcotest.(check string) "the lane" "resilient" walk.Keeper_walk_order.lane_id;
      Alcotest.(check (list string)) "as declared"
        [ "primary.test_model"; "fallback.test_model" ] walk.Keeper_walk_order.declared;
      Alcotest.(check (list string)) "the walk is the declared order"
        [ "primary.test_model"; "fallback.test_model" ] walk.Keeper_walk_order.order)

(* A head under 429 backpressure walks behind its sibling. The declaration
   does not move; only the order does, and it says so. *)
let test_assignment_walk_order_demotes_a_resting_head () =
  with_runtime_config runtime_toml_with_lane (fun () ->
    let head = Option.get (Runtime.get_runtime_by_id "primary.test_model") in
    Runtime_candidate_backpressure.note_rate_limit
      ~candidate:head.Runtime_instance.candidate_backpressure ~retry_after:None;
    match Keeper_walk_order.assignment_walk_order ~spill:Runtime.Own_assignment_only ~walk:(Keeper_walk_owner.Fresh_walk_by test_recorder) ~now:(Unix.gettimeofday ()) "resilient" with
    | Error _ -> Alcotest.fail "the lane resolves"
    | Ok walk ->
      Alcotest.(check (list string)) "the declaration is untouched"
        [ "primary.test_model"; "fallback.test_model" ] walk.Keeper_walk_order.declared;
      Alcotest.(check (list string)) "the resting head walks last"
        [ "fallback.test_model"; "primary.test_model" ] walk.Keeper_walk_order.order)

let test_assignment_walk_order_refuses_a_missing_assignment () =
  with_runtime_config runtime_toml_with_lane (fun () ->
    match Keeper_walk_order.assignment_walk_order ~spill:Runtime.Own_assignment_only ~walk:(Keeper_walk_owner.Fresh_walk_by test_recorder) ~now:(Unix.gettimeofday ()) "not.configured" with
    | Error Keeper_walk_order.Assignment_missing -> ()
    | Ok _ -> Alcotest.fail "an id that names nothing is refused, not walked")

(* A route is a routing label; the binding a turn opens is the lane's entry
   candidate. Callers that need a materialized runtime resolve it here rather
   than handing the label to [get_runtime_by_id], which answers [None] for a
   lane name. *)
let test_entry_runtime_id_resolves_a_route_to_the_binding_it_opens () =
  with_runtime_config runtime_toml_with_lane (fun () ->
    Alcotest.(check (option string))
      "a lane name resolves to its first candidate"
      (Some "primary.test_model")
      (Runtime.entry_runtime_id_of_route "resilient");
    Alcotest.(check (option string))
      "a bare runtime id resolves to itself"
      (Some "primary.test_model")
      (Runtime.entry_runtime_id_of_route "primary.test_model");
    Alcotest.(check (option string))
      "a name that is neither resolves to nothing"
      None
      (Runtime.entry_runtime_id_of_route "no-such-route");
    Alcotest.(check bool)
      "the lane name itself names no binding, which is why this exists"
      true
      (Option.is_none (Runtime.get_runtime_by_id "resilient")))

(* The accounts of one service: [start] says which of them a Keeper's walk
   enters at. *)
let runtime_toml_with_spread_lane ~start =
  Printf.sprintf
    {|
[runtime]
default = "spread_pool"

[runtime.assignments]
alpha = "spread_pool"
gamma = "spread_pool"

[runtime.orders.spread_pool]
steps = [{ service = "openrouter", model = "test_model" }]

[runtime.services.openrouter]
accounts = ["primary", "fallback"]
start = %S

[runtime.services.openrouter.models.test_model]
max-context = 200000
tools-support = true
streaming = true

[providers.primary]
display-name = "Primary Provider"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1"
catalog-provider = "openrouter"
max-concurrent = 1

[providers.fallback]
display-name = "Fallback Provider"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:2"
catalog-provider = "openrouter"
max-concurrent = 1
|}
    start

let test_lane_spread_by_keeper_rotates_and_composes_with_backpressure () =
  let fixed_three =
    Runtime_lane.make ~order:Runtime_lane.Fixed ~id:"fixed3" [ "a"; "b"; "c" ]
  in
  Alcotest.(check (list string))
    "fixed lane ignores keeper_name"
    [ "a"; "b"; "c" ]
    (Runtime_lane.ordered_candidates_for ~keeper_name:"keeper-b" fixed_three);
  let spread_three =
    Runtime_lane.make ~order:Runtime_lane.Spread_by_keeper ~id:"spread3" [ "a"; "b"; "c" ]
  in
  Alcotest.(check (list string))
    "spread lane without keeper_name keeps declared order"
    [ "a"; "b"; "c" ]
    (Runtime_lane.ordered_candidates_for spread_three);
  Alcotest.(check (list string))
    "spread lane with blank keeper_name keeps declared order"
    [ "a"; "b"; "c" ]
    (Runtime_lane.ordered_candidates_for ~keeper_name:"   " spread_three);
  (* Deterministic cyclic rotations covering every slot for 3 candidates. *)
  Alcotest.(check (list string))
    "keeper-a enters at index 0"
    [ "a"; "b"; "c" ]
    (Runtime_lane.ordered_candidates_for ~keeper_name:"keeper-a" spread_three);
  Alcotest.(check (list string))
    "keeper-b rotates to index 1"
    [ "b"; "c"; "a" ]
    (Runtime_lane.ordered_candidates_for ~keeper_name:"keeper-b" spread_three);
  Alcotest.(check (list string))
    "keeper-d rotates to index 2"
    [ "c"; "a"; "b" ]
    (Runtime_lane.ordered_candidates_for ~keeper_name:"keeper-d" spread_three);
  with_runtime_config (runtime_toml_with_spread_lane ~start:"by_keeper") (fun () ->
    (match Runtime.resolve_assignment "spread_pool" with
     | `Lane lane ->
       Alcotest.(check (testable Runtime_lane.pp_order Runtime_lane.equal_order))
         "loaded lane preserves spread_by_keeper order"
         Runtime_lane.Spread_by_keeper
         (Runtime_lane.order lane)
     | `Missing -> Alcotest.fail "spread_pool must resolve");
    let now = Unix.gettimeofday () in
    let gamma_walk =
      Keeper_walk_owner.Fresh_walk_by
        (Runtime_candidate_backpressure.keeper_recorder ~keeper_name:"gamma")
    in
    let alpha_walk =
      Keeper_walk_owner.Fresh_walk_by
        (Runtime_candidate_backpressure.keeper_recorder ~keeper_name:"alpha")
    in
    (match Keeper_walk_order.assignment_walk_order ~spill:Runtime.Own_assignment_only ~now ~walk:gamma_walk "spread_pool" with
     | Error _ -> Alcotest.fail "gamma walk resolves"
     | Ok walk ->
       Alcotest.(check (list string)) "gamma declared stays declared order"
         [ "primary.test_model"; "fallback.test_model" ] walk.Keeper_walk_order.declared;
       Alcotest.(check (list string)) "gamma starts on primary"
         [ "primary.test_model"; "fallback.test_model" ] walk.Keeper_walk_order.order);
    (match Keeper_walk_order.assignment_walk_order ~spill:Runtime.Own_assignment_only ~now ~walk:alpha_walk "spread_pool" with
     | Error _ -> Alcotest.fail "alpha walk resolves"
     | Ok walk ->
       Alcotest.(check (list string)) "alpha declared stays declared order"
         [ "primary.test_model"; "fallback.test_model" ] walk.Keeper_walk_order.declared;
       Alcotest.(check (list string)) "alpha rotates to fallback first"
         [ "fallback.test_model"; "primary.test_model" ] walk.Keeper_walk_order.order);
    Alcotest.(check (option string))
      "entry_runtime_id_of_route without keeper keeps declared head"
      (Some "primary.test_model")
      (Runtime.entry_runtime_id_of_route "spread_pool");
    Alcotest.(check (option string))
      "entry_runtime_id_of_route rotates for alpha"
      (Some "fallback.test_model")
      (Runtime.entry_runtime_id_of_route ~keeper_name:"alpha" "spread_pool");
    (match Keeper_walk_rest.assignment_walk_rest ~spill:Runtime.Own_assignment_only ~keeper_name:"alpha" ~now "spread_pool" with
     | Keeper_walk_rest.Walk_head_serving { runtime_id } ->
       Alcotest.(check string) "walk rest reports alpha's rotated serving head"
         "fallback.test_model" runtime_id
     | Keeper_walk_rest.Walk_waits_until _ -> Alcotest.fail "healthy spread_pool must serve");
    (match
       Masc.Keeper_context_runtime.resolve_max_context_resolution_for_keeper_route
         ~keeper_name:"alpha" ~requested_override:None ~route:"spread_pool"
     with
     | Ok (resolved_id, _) ->
       Alcotest.(check string) "context resolution picks alpha's rotated entry"
         "fallback.test_model" resolved_id
     | Error err ->
       Alcotest.failf "context resolution failed: %s"
         (Masc.Keeper_context_runtime.max_context_resolution_error_to_string err));
    (* Backpressure composes on top of per-keeper rotation: a 429 on alpha's
       rotated head demotes fallback behind primary for alpha while gamma keeps
       walking healthy primary first. *)
    let fallback_rt = Option.get (Runtime.get_runtime_by_id "fallback.test_model") in
    Runtime_candidate_backpressure.note_rate_limit
      ~candidate:fallback_rt.Runtime_instance.candidate_backpressure ~retry_after:None;
    let after_429 = Unix.gettimeofday () in
    (match Keeper_walk_order.assignment_walk_order ~spill:Runtime.Own_assignment_only ~now:after_429 ~walk:alpha_walk "spread_pool" with
     | Error _ -> Alcotest.fail "alpha walk resolves after 429"
     | Ok walk ->
       Alcotest.(check (list string)) "alpha demotes resting fallback behind healthy primary"
         [ "primary.test_model"; "fallback.test_model" ] walk.Keeper_walk_order.order);
    (match Keeper_walk_order.assignment_walk_order ~spill:Runtime.Own_assignment_only ~now:after_429 ~walk:gamma_walk "spread_pool" with
     | Error _ -> Alcotest.fail "gamma walk resolves after 429"
     | Ok walk ->
       Alcotest.(check (list string)) "gamma stays on healthy primary"
         [ "primary.test_model"; "fallback.test_model" ] walk.Keeper_walk_order.order));
  (* Resumed walks also preserve per-keeper rotation for Retry_of_tried
     candidates rather than collapsing back onto declared candidates[0]. *)
  let spread_three_toml =
    {|
[runtime]
default = "spread_three"

[runtime.orders.spread_three]
steps = [{ service = "openrouter", model = "test_model" }]

[runtime.services.openrouter]
accounts = ["primary", "fallback", "third"]
start = "by_keeper"

[runtime.services.openrouter.models.test_model]
max-context = 200000
tools-support = true
streaming = true

[providers.primary]
display-name = "Primary Provider"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1"
catalog-provider = "openrouter"
max-concurrent = 1

[providers.fallback]
display-name = "Fallback Provider"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:2"
catalog-provider = "openrouter"
max-concurrent = 1

[providers.third]
display-name = "Third Provider"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:3"
catalog-provider = "openrouter"
max-concurrent = 1
|}
  in
  with_runtime_config spread_three_toml (fun () ->
    let hint =
      Keeper_walk_order.restore_deferred_runtime_lane
        ~assignment_id:"spread_three"
        ~failed_runtime_id:"fallback.test_model"
        ~next_runtime_id:"fallback.test_model"
        ~later_runtime_ids:[]
        ~failure:(Agent_core.Error.Internal "tool-effect retry on last candidate")
    in
    let now = Unix.gettimeofday () in
    (* keeper-d rotates [primary; fallback; third] -> [third; primary; fallback],
       so Retry_of_tried stays [third; primary] rather than [primary; third]. *)
    let resumed =
      Keeper_walk_order.resumed_runtime_lane ~spill:Runtime.Own_assignment_only ~keeper_name:"keeper-d" ~now hint
    in
    Alcotest.(check (list string))
      "resumed walk preserves keeper-d rotation for Retry_of_tried candidates"
      [ "fallback.test_model"; "third.test_model"; "primary.test_model" ]
      (Keeper_walk_order.resumed_walk_ids resumed);
    let fallback_rt = Option.get (Runtime.get_runtime_by_id "fallback.test_model") in
    Runtime_candidate_backpressure.note_rate_limit
      ~candidate:fallback_rt.Runtime_instance.candidate_backpressure ~retry_after:None;
    let resumed_resting =
      Keeper_walk_order.resumed_runtime_lane ~spill:Runtime.Own_assignment_only ~keeper_name:"keeper-d" ~now:(Unix.gettimeofday ()) hint
    in
    Alcotest.(check (list string))
      "resting deferred head promotes keeper-d's rotated Retry_of_tried head"
      [ "third.test_model"; "primary.test_model"; "fallback.test_model" ]
      (Keeper_walk_order.resumed_walk_ids resumed_resting))

let test_keeper_dispatch_snapshot_detects_lane_order_change () =
  with_runtime_config (runtime_toml_with_spread_lane ~start:"first") (fun () ->
    let alpha_before = Runtime.keeper_dispatch_snapshot ~keeper_name:"alpha" in
    let gamma_before = Runtime.keeper_dispatch_snapshot ~keeper_name:"gamma" in
    reload_runtime_config (runtime_toml_with_spread_lane ~start:"by_keeper");
    let alpha_after = Runtime.keeper_dispatch_snapshot ~keeper_name:"alpha" in
    let gamma_after = Runtime.keeper_dispatch_snapshot ~keeper_name:"gamma" in
    Alcotest.(check bool)
      "switching lane order invalidates snapshot for a keeper whose head rotates"
      false
      (Runtime.same_keeper_dispatch alpha_before alpha_after);
    Alcotest.(check bool)
      "switching lane order preserves snapshot for a keeper whose rotated order is unchanged"
      true
      (Runtime.same_keeper_dispatch gamma_before gamma_after))

let test_resolve_assignment_prefers_lane_over_runtime () =
  with_runtime_config runtime_toml_lane_shadows_runtime (fun () ->
    match Runtime.resolve_assignment "primary.test_model" with
    | `Missing -> Alcotest.fail "expected assignment to resolve"
    | `Lane lane ->
      Alcotest.(check string)
        "lane id shadows runtime id"
        "primary.test_model"
        (Runtime_lane.id lane);
      Alcotest.(check (list string))
        "the lane walks exactly its declared candidates"
        [ "fallback.test_model" ]
        (Runtime_lane.ordered_candidates lane))

(* A keeper assigned to a runtime that no lane names walks that runtime and
   nothing else. *)
let test_bare_runtime_assignment_walks_only_itself () =
  with_runtime_config runtime_toml_with_lane (fun () ->
    match Runtime.resolve_assignment "fallback.test_model" with
    | `Missing -> Alcotest.fail "expected runtime to resolve"
    | `Lane lane ->
      Alcotest.(check string)
        "lane is named after the runtime it was assigned"
        "fallback.test_model"
        (Runtime_lane.id lane);
      Alcotest.(check (list string))
        "the assigned runtime is the whole walk"
        [ "fallback.test_model" ]
        (Runtime_lane.ordered_candidates lane))

let test_resolve_assignment_missing () =
  with_runtime_config runtime_toml_with_lane (fun () ->
    match Runtime.resolve_assignment "not.configured" with
    | `Missing -> ()
    | `Lane _ -> Alcotest.fail "expected missing assignment")

let runtime_toml_assignment_to_lane =
  {|
[runtime]
default = "main"

[runtime.assignments]
canary = "resilient"

[providers.primary]
display-name = "Primary Provider"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1"
max-concurrent = 1

[providers.fallback]
display-name = "Fallback Provider"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:2"
max-concurrent = 1

[runtime.orders.main]
steps = [{ service = "primary", model = "test_model" }]

[runtime.orders.resilient]
steps = [
  { service = "primary", model = "test_model" },
  { service = "fallback", model = "test_model" },
]

[runtime.services.primary.models.test_model]
max-context = 200000
tools-support = true
streaming = true

[runtime.services.fallback.models.test_model]
max-context = 200000
tools-support = true
streaming = true
|}

(* [runtime.assignments] targets name an order.
   Such a target loads, and the pre-dispatch context budget resolves through
   the order's entry binding ([entry_runtime_id_of_route]) — the failure the
   old contract refused this config for rather than hit at every turn. *)
let test_assignment_to_lane_id_loads () =
  let path = Filename.temp_file "runtime_failover_lane_assign_" ".toml" in
  write_file path runtime_toml_assignment_to_lane;
  Fun.protect
    ~finally:(fun () -> try Sys.remove path with Sys_error _ -> ())
    (fun () ->
       match load_list_text ~config_path:path with
       | Error msg ->
         Alcotest.failf "a lane-targeted assignment must load: %s" msg
       | Ok (_runtimes, _default, assignments, _media, lanes) ->
         Alcotest.(check (option string))
           "the assignment keeps its lane target" (Some "resilient")
           (List.assoc_opt "canary" assignments);
         Alcotest.(check bool)
           "the named lane is materialized"
           true
           (List.exists
              (fun lane -> String.equal (Runtime_lane.id lane) "resilient")
              lanes))

let test_runtime_dedupe_preserves_first_occurrence () =
  with_runtime_config runtime_toml_media_lane_with_global_outside (fun () ->
    let runtime id =
      match Runtime.get_runtime_by_id id with
      | Some runtime -> runtime
      | None -> Alcotest.failf "missing runtime %s" id
    in
    let deduped =
      Keeper_turn_driver.For_testing.dedupe_runtimes_preserve_order
        [
          runtime "lanevision.vision_model";
          runtime "lanevision.vision_model";
          runtime "outsidevision.vision_model";
          runtime "primary.text_model";
          runtime "outsidevision.vision_model";
        ]
    in
    Alcotest.(check (list string))
      "dedupe preserves first occurrence order"
      [
        "lanevision.vision_model";
        "outsidevision.vision_model";
        "primary.text_model";
      ]
      (List.map (fun (runtime : Runtime_instance.t) -> runtime.Runtime_instance.id) deduped))

(* Two workspaces with the same keeper name and assignment: recording or
   clearing a suffix in one leaves the other's untouched. *)
let test_deferred_suffix_is_isolated_between_workspaces () =
  with_deferred_store (fun alpha_base ->
    with_deferred_store (fun beta_base ->
    let module Loop = Masc.Keeper_heartbeat_loop.For_testing in
    let hint next =
      Keeper_turn_driver.For_testing.make_deferred_runtime_lane
        ~assignment_id:"lane.shared"
        ~failed_runtime_id:"runtime.a"
        ~next_runtime_id:next
        ~later_runtime_ids:[]
        ~failure:(accept_empty_no_progress_error "runtime.a")
    in
    let slot base_path =
      Loop.restore_deferred_lane_slot
        ~lane_now:unchanged_lane
        ~base_path
        ~keepers_dir:(workspace_keepers_dir base_path)
        ~keeper_name:"backend"
    in
    let next_of base_path =
      Option.map
        (fun (h : Keeper_walk_order.deferred_runtime_lane) -> h.next_runtime_id)
        (Loop.deferred_lane_for_assignment ~assignment_id:"lane.shared" (slot base_path))
    in
    let alpha = slot alpha_base in
    Loop.record_deferred_lane alpha (hint "runtime.b");
    Alcotest.(check (option string))
      "recording in alpha leaves beta without a suffix"
      None
      (next_of beta_base);
    let beta = slot beta_base in
    Loop.record_deferred_lane beta (hint "runtime.c");
    Alcotest.(check (option string))
      "alpha keeps its own successor"
      (Some "runtime.b")
      (next_of alpha_base);
    Alcotest.(check bool)
      "beta drops its suffix for a changed assignment"
      true
      (Option.is_none (Loop.deferred_lane_for_assignment beta ~assignment_id:"lane.other"));
    Alcotest.(check (option string))
      "clearing beta leaves alpha's suffix"
      (Some "runtime.b")
      (next_of alpha_base)))
;;

(* An operator edits the lane to [A; D] and restarts. The frozen suffix names
   B and C, which the lane no longer has, so the restart walks the edited lane
   and the file is gone; a removed assignment is dropped the same way. *)
let test_restored_suffix_yields_to_edited_lane () =
  with_deferred_store (fun base_path ->
    let module Loop = Masc.Keeper_heartbeat_loop.For_testing in
    let keepers_dir = workspace_keepers_dir base_path in
    let restore lane_now =
      Loop.restore_deferred_lane_slot ~lane_now ~base_path ~keepers_dir ~keeper_name:"backend"
    in
    let hint =
      Keeper_turn_driver.For_testing.make_deferred_runtime_lane
        ~assignment_id:"lane.edited"
        ~failed_runtime_id:"runtime.a"
        ~next_runtime_id:"runtime.b"
        ~later_runtime_ids:[ "runtime.c" ]
        ~failure:(accept_empty_no_progress_error "runtime.a")
    in
    Loop.record_deferred_lane (restore unchanged_lane) hint;
    let edited _ = Loop.Lane_candidates [ "runtime.a"; "runtime.d" ] in
    Alcotest.(check bool)
      "edited lane drops the frozen suffix"
      true
      (Option.is_none (Loop.deferred_lane_for_assignment ~assignment_id:"lane.edited" (restore edited)));
    Alcotest.(check bool)
      "dropped suffix does not come back under the old lane"
      true
      (Option.is_none (Loop.deferred_lane_for_assignment ~assignment_id:"lane.edited" (restore unchanged_lane)));
    Loop.record_deferred_lane (restore unchanged_lane) hint;
    Alcotest.(check bool)
      "removed assignment drops the suffix"
      true
      (Option.is_none (Loop.deferred_lane_for_assignment ~assignment_id:"lane.edited" (restore (fun _ -> Loop.Lane_missing))));
    Alcotest.(check bool)
      "removed assignment's suffix is not restored again"
      true
      (Option.is_none (Loop.deferred_lane_for_assignment ~assignment_id:"lane.edited" (restore unchanged_lane))))
;;

let test_deferred_store_rejects_unknown_schema_without_fallback () =
  with_deferred_store (fun base_path ->
    let path = Deferred_store.path_for ~keepers_dir:(workspace_keepers_dir base_path) ~keeper_name:"backend" in
    let dir = Filename.dirname path in
    Fs_compat.mkdir_p dir;
    write_file path {|{"schema":"keeper.deferred_runtime_lane.v0"}|};
    match Deferred_store.load ~keepers_dir:(workspace_keepers_dir base_path) ~keeper_name:"backend" with
    | Error (Deferred_store.Malformed _) -> ()
    | Error error ->
      Alcotest.failf
        "expected malformed current-only schema, got %s"
        (Deferred_store.error_to_string error)
    | Ok _ -> Alcotest.fail "unknown schema must not fall back to a fresh lane")
;;

let test_missing_deferred_successor_is_typed_error () =
  match
    Keeper_turn_driver.For_testing.resolve_runtime_candidates
      [ "runtime.definitely-missing-deferred-successor" ]
  with
  | Error (Agent_core.Error.Provider (Llm_provider.Error.NotFound { detail; _ })) ->
    Alcotest.(check bool)
      "missing successor is loud"
      true
      (String.length (String.trim detail) > 0)
  | Error error ->
    Alcotest.failf
      "expected typed not-found missing-successor error, got %s"
      (Agent_core.Error.to_string error)
  | Ok _ -> Alcotest.fail "missing successor unexpectedly resolved"

let runtime_toml_lane_head_removed =
  {|
[runtime]
default = "main"

[providers.fallback]
display-name = "Fallback Provider"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:2"
max-concurrent = 1

[runtime.orders.main]
steps = [{ service = "fallback", model = "test_model" }]

[runtime.orders.resilient]
steps = [{ service = "fallback", model = "test_model" }]

[runtime.services.fallback.models.test_model]
max-context = 200000
tools-support = true
streaming = true
|}

(* A reload between cycles can remove the id a deferred suffix still names
   first. The turn rotates to the next suffix id instead of failing on the
   missing head with live candidates still untried. *)
let test_deferred_head_removed_by_reload_rotates () =
  with_runtime_config runtime_toml_with_lane (fun () ->
    Eio_main.run
    @@ fun env ->
    Eio.Switch.run
    @@ fun sw ->
    Masc_test_deps.init_eio_clock ~sw env;
    reload_runtime_config runtime_toml_lane_head_removed;
    let deferred_runtime_lane =
      Keeper_turn_driver.For_testing.make_deferred_runtime_lane
        ~assignment_id:"resilient"
        ~failed_runtime_id:"previous.test_model"
        ~next_runtime_id:"primary.test_model"
        ~later_runtime_ids:[ "fallback.test_model" ]
        ~failure:(retryable_network_error "previous cycle failed")
    in
    let attempts = ref [] in
    let result =
      Keeper_turn_driver.run_named ~input_source:(Masc.Keeper_request_source.Keeper_history { trace_id = "deferred-head-removed" }) ~raw_trace:None ~walk_owner:Masc.Keeper_walk_owner.One_shot_walk
        ~system_prompt:"You are the runtime failover test Keeper."
        ~runtime_id:"resilient"
        ~keeper_name:"deferred-head-removed"
        ~base_path:(Filename.get_temp_dir_name ()) ~media_store:(Tool_blob_media_store.of_base_path ~base_path:(Filename.get_temp_dir_name ()))
        ~agent_core_tools:[]
        ~goal:"reach the live candidate"
        ~goal_blocks:[ Agent_core.Types.Text "reach the live candidate" ]
        ~on_runtime_attempt:(fun attempt ->
          attempts := !attempts @ [ attempt.Keeper_turn_driver.runtime_id ])
        ~deferred_runtime_lane
        ~sw
        ~net:env#net
        ()
    in
    Alcotest.(check (list string))
      "the turn starts from the live suffix id, not the removed head"
      [ "fallback.test_model" ]
      !attempts;
    (match result with
     | Ok _ -> Alcotest.fail "the refused endpoint must fail the turn"
     | Error _ -> ()))

let test_missing_deferred_head_is_consumed_once () =
  let consumed = ref 0 in
  let result =
    Keeper_turn_driver.For_testing.resolve_runtime_candidate_for_attempt
      ~on_missing:(fun () -> incr consumed)
      "runtime.definitely-missing-deferred-head"
  in
  (match result with
   | Error (Agent_core.Error.Provider (Llm_provider.Error.NotFound _)) -> ()
   | Error error ->
     Alcotest.failf
       "expected typed missing-head error, got %s"
       (Agent_core.Error.to_string error)
   | Ok _ -> Alcotest.fail "missing deferred head unexpectedly resolved");
  Alcotest.(check int) "missing head consumed once" 1 !consumed

let test_initial_lane_exhaustion_cannot_escape_declared_candidates () =
  match
    Masc.Keeper_unified_turn_execution.For_testing
      .declared_lane_failure_of_error
      (retryable_network_error "declared lane exhausted")
  with
  | Masc.Keeper_unified_turn_execution.For_testing
      .Declared_runtime_lane_exhausted ->
    ()
  | Masc.Keeper_unified_turn_execution.For_testing
      .Provider_context_overflow ->
    Alcotest.fail "network exhaustion must not enter an outer catalog fallback"

let suites =
  [ ( "lane resolution"
    , [ Alcotest.test_case
            "lane loads ordered candidate ids"
            `Quick
            test_lane_loads_ordered_candidates
      ; Alcotest.test_case
            "an explicit first model is the context basis of one request"
            `Quick
            test_one_question_changes_the_first_request_basis
      ; Alcotest.test_case
            "lanes accessor returns declared lanes"
            `Quick
            test_lanes_accessor_returns_declared_lanes
      ; Alcotest.test_case
            "resolve_assignment prefers lane over runtime"
            `Quick
            test_resolve_assignment_prefers_lane_over_runtime
      ; Alcotest.test_case
            "assignment_walk_order is the declared order"
            `Quick
            test_assignment_walk_order_is_the_declared_order
      ; Alcotest.test_case
            "assignment_walk_order demotes a resting head"
            `Quick
            test_assignment_walk_order_demotes_a_resting_head
      ; Alcotest.test_case
            "assignment_walk_order refuses a missing assignment"
            `Quick
            test_assignment_walk_order_refuses_a_missing_assignment
      ; Alcotest.test_case
            "entry_runtime_id_of_route resolves a route to the binding it opens"
            `Quick
            test_entry_runtime_id_resolves_a_route_to_the_binding_it_opens
      ; Alcotest.test_case
            "spread_by_keeper lane rotates per keeper and composes with backpressure"
            `Quick
            test_lane_spread_by_keeper_rotates_and_composes_with_backpressure
      ; Alcotest.test_case
            "keeper_dispatch_snapshot detects lane order changes"
            `Quick
            test_keeper_dispatch_snapshot_detects_lane_order_change
      ; Alcotest.test_case
            "a bare runtime assignment walks only itself"
            `Quick
            test_bare_runtime_assignment_walks_only_itself
      ; Alcotest.test_case
            "resolve_assignment reports missing id"
            `Quick
            test_resolve_assignment_missing
      ; Alcotest.test_case
            "assignment to lane id loads"
            `Quick
            test_assignment_to_lane_id_loads
      ; Alcotest.test_case
            "runtime dedupe preserves first occurrence"
            `Quick
            test_runtime_dedupe_preserves_first_occurrence
      ; Alcotest.test_case
            "deferred suffix is isolated between workspaces"
            `Quick
            test_deferred_suffix_is_isolated_between_workspaces
      ; Alcotest.test_case
            "restored suffix yields to an edited lane"
            `Quick
            test_restored_suffix_yields_to_edited_lane
      ; Alcotest.test_case
            "deferred store rejects unknown schema"
            `Quick
            test_deferred_store_rejects_unknown_schema_without_fallback
      ; Alcotest.test_case
            "missing deferred successor is typed error"
            `Quick
            test_missing_deferred_successor_is_typed_error
      ; Alcotest.test_case
            "missing deferred head is consumed once"
            `Quick
            test_missing_deferred_head_is_consumed_once
      ; Alcotest.test_case
            "deferred head removed by reload rotates"
            `Quick
            test_deferred_head_removed_by_reload_rotates
      ; Alcotest.test_case
            "initial lane exhaustion cannot escape declared candidates"
            `Quick
            test_initial_lane_exhaustion_cannot_escape_declared_candidates
      ] )
  ]
