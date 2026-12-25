module Keeper_walk_owner = Masc.Keeper_walk_owner
module Keeper_walk_order = Masc.Keeper_walk_order
module Keeper_walk_rest = Masc.Keeper_walk_rest
module Keeper_lane_walk = Masc.Keeper_lane_walk
module Keeper_turn_driver = Masc.Keeper_turn_driver

module Progress = Masc.Keeper_checkpoint_progress

(* History in these fixtures holds media by reference; every projector,
   runtime config and agent here reads the bytes back from this store. *)
let test_media_store = Agent_core.History.Memory_store.create ()

let stored_source ~media_type raw =
  match test_media_store.put ~media_type ~raw with
  | Ok stored -> Agent_core.Types.Stored stored
  | Error error -> Alcotest.fail (Agent_core.Error.to_string (Agent_core.Error.Media error))
;;

let contains ~needle haystack =
  let needle_len = String.length needle in
  let haystack_len = String.length haystack in
  let rec loop i =
    i + needle_len <= haystack_len
    && (String.sub haystack i needle_len = needle || loop (i + 1))
  in
  needle_len = 0 || loop 0

let write_file path content =
  let oc = open_out path in
  Fun.protect
    ~finally:(fun () -> close_out_noerr oc)
    (fun () -> output_string oc content)

let with_model_catalog_content content f =
  let original = Llm_provider.Catalog_snapshot.current () in
  let path = Filename.temp_file "runtime-failover-agent_core-models" ".toml" in
  Fun.protect
    ~finally:(fun () ->
      (Llm_provider.Catalog_snapshot.publish original);
      try Sys.remove path with
      | _ -> ())
    (fun () ->
      write_file path content;
      match Llm_provider.Model_catalog.load_file path with
      | Error msg -> Alcotest.failf "test AGENT_CORE model catalog should load: %s" msg
      | Ok catalog ->
        (Llm_provider.Catalog_snapshot.publish (Masc_test_deps.admit_catalogs ~models:(Some (catalog)) ~providers:(None)));
        f ())

let checkpoint_with_session_id session_id : Agent_core.Checkpoint.t =
  { provider_binding = None; version = Agent_core.Checkpoint.checkpoint_version
  ; session_id
  ; agent_name = "agent-test"
  ; model = "model-test"
  ; system_prompt = None
  ; messages = []
  ; usage = Agent_core.Types.empty_usage
  ; turn_count = 1
  ; created_at = 0.0
  ; tools = []
  ; tool_choice = None
  ; disable_parallel_tool_use = false
  ; temperature = None
  ; top_p = None
  ; top_k = None
  ; min_p = None
  ; reasoning_effort = None
  ; enable_thinking = None
  ; preserve_thinking = None
  ; response_format = Agent_core.Types.Off
  ; cache_system_prompt = false
  ; context = Agent_core.Context.create_sync ()
  ; pending_input = None
  ; working_context = None
  }

let completed_run_result () : Runtime_agent.run_result =
  { response =
      { Agent_core.Types.id = "response-test"
      ; model = "model-test"
      ; unreadable_tool_uses = []
      ; stop_reason = Agent_core.Types.EndTurn
      ; content = []
      ; usage = None
      ; telemetry = None
      }
  ; checkpoint = Some (checkpoint_with_session_id "selected-runtime")
  ; session_id = "selected-runtime"
  ; session_resumed = None
  ; turns = 1
  ; trace_ref = None
  ; run_validation = None
  ; runtime_observation = None
  ; cooperative_boundary = None
  ; stop_reason = (Runtime_agent.Completed { provider_turn_ordinal = 0 })
  }

let message ?(role = Agent_core.Types.Assistant) content : Agent_core.Types.message =
  { origin = Llm_provider.Types.Conversation;  role; content; name = None; tool_call_id = None; metadata = [] }

let test_recorder = Runtime_candidate_backpressure.keeper_recorder ~keeper_name:"failover-test"

let test_fleet_turn = { Keeper_walk_owner.keeper_name = "failover-test" }

let retryable_network_error message =
  Agent_core.Error.Api
    (Agent_core.Retry.NetworkError
       { message; kind = Llm_provider.Http_error.Unknown })

let attempt_without_effect result checkpoint =
  ( result
  , checkpoint
  , Masc.Keeper_provider_attempt_effect.No_effect_observed
  , Masc.Keeper_attempt_dispatch.Dispatched )
;;

let collecting_deferral continuation deferred =
  { Keeper_lane_walk.continuation; on_deferred = (fun hint -> deferred := hint :: !deferred) }
;;

(* The chat lane's continuation names the operation that would resume; only a
   lane running one can build it. *)
let resume_chat_operation =
  Keeper_lane_walk.Resume_operation_checkpoint
    { operation_id =
        (match Keeper_operation_id.of_string "kmsg-walk-under-test" with
         | Ok operation_id -> operation_id
         | Error detail -> failwith detail)
    ; start = Keeper_lane_walk.From_admitted_input { on_input_restart = (fun () -> false) }
    }
;;

(* A candidate the walk refuses before invoking anything: its error is the
   walk's own verdict, not the candidate's answer. *)
let attempt_rejected_before_dispatch error =
  ( Error error
  , None
  , Masc.Keeper_provider_attempt_effect.No_effect_observed
  , Masc.Keeper_attempt_dispatch.Rejected_before_dispatch )
;;

let accept_empty_no_progress_error scope =
  Keeper_internal_error.core_error_of_masc_internal_error
    (Keeper_internal_error.Accept_rejected
       { scope
       ; model = Some "runtime"
       ; reason_kind = Some Keeper_internal_error.Accept_no_usable_progress
       ; response_shape = Some Keeper_internal_error.Accept_response_empty
       ; stop_reason = None
       ; reason = "empty assistant response"
       })

let runtime_toml_with_lane =
  {|
[runtime]
default = "main"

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

(* The step of an order that makes a runtime of these tests. *)
let step_of_runtime_id runtime_id =
  match String.split_on_char '.' runtime_id with
  | [ account; model ] -> Printf.sprintf "{ service = %S, model = %S }" account model
  | _ -> Alcotest.failf "%S is not an account and a model" runtime_id

let runtime_toml_quota_lane_with_shared_credential
    ?(candidate_ids = ["shared_a.test_model"; "shared_b.test_model"; "other.test_model"])
    shared_credential =
  Printf.sprintf
    {|
[runtime]
default = "shared_a"

[runtime.orders.quota_lane]
steps = [ %s ]

[runtime.orders.shared_a]
steps = [{ service = "shared_a", model = "test_model" }]

[runtime.orders.shared_b]
steps = [{ service = "shared_b", model = "test_model" }]

[runtime.orders.other]
steps = [{ service = "other", model = "test_model" }]

[providers.shared_a]
display-name = "Shared account A"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1"

[providers.shared_a.credentials]
type = "env"
key = %S

[providers.shared_b]
display-name = "Shared account B"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:2"

[providers.shared_b.credentials]
type = "env"
key = %S

[providers.other]
display-name = "Other account"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:3"

[providers.other.credentials]
type = "env"
key = "OTHER_QUOTA_TEST_KEY"

[runtime.services.shared_a.models.test_model]
max-context = 200000
tools-support = true
streaming = true

[runtime.services.shared_b.models.test_model]
max-context = 200000
tools-support = true
streaming = true

[runtime.services.other.models.test_model]
max-context = 200000
tools-support = true
streaming = true
|}
    (String.concat ", " (List.map step_of_runtime_id candidate_ids))
    shared_credential
    shared_credential
;;

let runtime_toml_quota_lane =
  runtime_toml_quota_lane_with_shared_credential "SHARED_QUOTA_TEST_KEY"
;;

(* [quota_lane] declaring only [candidate_ids]; every runtime stays declared.
   A resumed walk covers its whole lane, so a test about a walk of some of the
   paths declares a lane of those paths. *)
let runtime_toml_quota_lane_of candidate_ids =
  runtime_toml_quota_lane_with_shared_credential ~candidate_ids "SHARED_QUOTA_TEST_KEY"
;;

let runtime_toml_checkpoint_lane =
  {|
[runtime]
default = "main"

[providers.codex]
protocol = "codex-app-server"
command = "/definitely/missing/masc-codex-app-server"

[providers.primary]
display-name = "Primary Provider"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1"
max-concurrent = 1

[runtime.orders.main]
steps = [{ service = "codex", model = "codex" }]

[runtime.orders.checkpoint_lane]
steps = [
  { service = "codex", model = "codex" },
  { service = "primary", model = "test_model" },
]

[runtime.services.codex.models.codex]
max-context = 400000

[runtime.services.primary.models.test_model]
max-context = 200000
tools-support = true
streaming = true
|}

let runtime_toml_media_lane_with_global_outside =
  {|
[runtime]
default = "main"

[runtime.media]
vision_reader = { service = "outsidevision", model = "vision_model" }

[providers.primary]
display-name = "Primary Provider"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1"
max-concurrent = 1

[providers.lanevision]
display-name = "Lane Vision Provider"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:2"
max-concurrent = 1

[providers.outsidevision]
display-name = "Outside Vision Provider"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:3"
max-concurrent = 1

[runtime.orders.main]
steps = [{ service = "primary", model = "text_model" }]

[runtime.orders.resilient]
steps = [
  { service = "primary", model = "text_model" },
  { service = "lanevision", model = "vision_model" },
]

[runtime.services.primary.models.text_model]
max-context = 200000
tools-support = true
streaming = true

[runtime.services.lanevision.models.vision_model]
max-context = 200000
tools-support = true
streaming = true

[runtime.services.lanevision.models.vision_model.capabilities]
supports-image-input = true

[runtime.services.outsidevision.models.vision_model]
max-context = 200000
tools-support = true
streaming = true

[runtime.services.outsidevision.models.vision_model.capabilities]
supports-image-input = true
|}

let with_runtime_config toml f =
  let snapshot = Runtime_config_commit.For_testing.snapshot () in
  let path = Filename.temp_file "runtime_failover_" ".toml" in
  write_file path toml;
  Fun.protect
    ~finally:(fun () ->
      Runtime_config_commit.For_testing.restore snapshot;
      try Sys.remove path with Sys_error _ -> ())
    (fun () ->
       match Runtime.init_default ~config_path:path with
       | Ok () -> f ()
       | Error e -> Alcotest.failf "Runtime.init_default failed: %s" e)

let reload_runtime_config toml =
  let path = Filename.temp_file "runtime_failover_reload_" ".toml" in
  Fun.protect
    ~finally:(fun () ->
      try Sys.remove path with
      | Sys_error _ -> ())
    (fun () ->
       write_file path toml;
       match Runtime.init_default ~config_path:path with
       | Ok () -> ()
       | Error e -> Alcotest.failf "Runtime.init_default reload failed: %s" e)

let assoc_member key = function
  | `Assoc fields -> List.assoc_opt key fields
  | _ -> None

let string_member key json =
  match assoc_member key json with
  | Some (`String value) -> value
  | _ -> Alcotest.failf "expected string member %S in %s" key (Yojson.Safe.to_string json)

let emit_manifest_collector events ?status ?decision event =
  events := (event, status, decision) :: !events

(* Use the actual agent transport projection. Mapping through
   Error.of_retry_api_error here would manufacture Provider.RateLimit and miss
   the Api.RateLimited variant returned by the real provider path. *)
let rate_limit_error_from_a_429 ?(retry_after_header = None) ~body () =
  Agent_core.Provider_failure_attribution.core_error_of_http_error
    (Llm_provider.Http_error.HttpError
       { code = 429
       ; body = Llm_provider.Http_error.Received body
       ; retry_after_header
       })
;;

let observed_candidate runtime_id =
  let runtime = Option.get (Runtime.get_runtime_by_id runtime_id) in
  Runtime_candidate_backpressure.candidate_backpressure
    ~now:(Unix.gettimeofday ()) ~candidate:runtime.candidate_backpressure
;;

(* The order demotion gives [runtime_ids]. The resumed walk adds the lane's
   other candidates after them; demotion places each candidate by its own
   evidence, so keeping only [runtime_ids] leaves their order as it is. *)
let backpressure_order runtime_ids =
  match runtime_ids with
  | [] -> []
  | next_runtime_id :: later_runtime_ids ->
    let hint = Keeper_turn_driver.For_testing.make_deferred_runtime_lane
      ~assignment_id:"quota_lane" ~failed_runtime_id:"previous.test_model"
      ~next_runtime_id ~later_runtime_ids
      ~failure:(retryable_network_error "previous attempt") in
    Keeper_walk_order.resumed_runtime_lane ~spill:Runtime.Own_assignment_only ~now:(Unix.gettimeofday ()) hint
    |> Keeper_walk_order.resumed_walk_ids
    |> List.filter (fun id -> List.mem id runtime_ids)
;;

let quota_lane_candidate id =
  (Option.get (Runtime.get_runtime_by_id id)).Runtime_instance.candidate_backpressure
;;

(* Every quota_lane path starts serving: no candidate observation, no quota
   window. *)
let reset_quota_lane_rests () =
  Runtime_quota_window.reset_for_testing ();
  List.iter
    (fun id ->
       Runtime_candidate_backpressure.note_candidate_success ~started_at:Float.infinity ~candidate:(quota_lane_candidate id))
    [ "shared_a.test_model"; "shared_b.test_model"; "other.test_model" ]
;;

let quota_lane_suffix ?(failure = retryable_network_error "previous attempt") = function
  | next_runtime_id :: later_runtime_ids ->
    Keeper_turn_driver.For_testing.make_deferred_runtime_lane
      ~assignment_id:"quota_lane" ~failed_runtime_id:"previous.test_model"
      ~next_runtime_id ~later_runtime_ids ~failure
  | [] -> Alcotest.fail "a deferred suffix names at least one path"
;;

let rate_limited_route =
  Keeper_runtime_failure_route.Retry_after_observed
    { retry_class = Keeper_runtime_failure_route.Rate_limited; retry_after = None }
;;

let describe_dispatch ~now = function
  | None -> "no provider wait"
  | Some (Keeper_walk_rest.Dispatch_now { runtime_id }) -> "dispatch " ^ runtime_id
  | Some (Keeper_walk_rest.Wait_until { release_at; waiting_on; basis = _ }) ->
    Printf.sprintf "wait %.0fs for %s" (release_at -. now) waiting_on
;;

let walk_once ?provider_answered ?read_usage_after_account_refusal ?on_attempt_error
    ?(emit_runtime_manifest = fun ?status:_ ?decision:_ _ -> ()) outcomes
    ids =
  Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
    ?provider_answered
    ?read_usage_after_account_refusal
    ?on_attempt_error
    ~runtime_id:"quota_lane" ~runtime_id_of:Fun.id
    ~emit_runtime_manifest
    ~run_attempt:(fun ~idx:_ ~runtime_id _ -> attempt_without_effect (outcomes runtime_id) None)
    ids
;;

external unsetenv : string -> unit = "masc_test_unsetenv"

let with_env key value f =
  let original = Sys.getenv_opt key in
  Unix.putenv key value;
  Fun.protect
    ~finally:(fun () ->
      match original with
      | Some previous -> Unix.putenv key previous
      | None -> unsetenv key)
    f
;;

let refused_without_reason_error =
  Agent_core.Error.Api
    (Agent_core.Retry.InvalidRequest
       { message = "refused"; reason = Agent_core.Retry.Unknown_invalid_request })

let payment_error =
  Agent_core.Error.Api (Agent_core.Retry.PaymentRequired
      { status = 402; retry_after = None; message = "pay" })

(* A wake flag of no registered Keeper, for a sleep on its own. *)
let wake_flag raised =
  let flag = Masc.Keeper_wake_flag.create ~base_path:"/sleep-test" ~keeper:"sleep-test" in
  Masc.Keeper_wake_flag.set flag raised;
  flag
;;

(* The endpoints a walk resuming a suffix frozen before [note_after_freeze]
   dispatches to, in order. The provider transform stops the walk at its
   first dispatch. *)
let dispatches_of_a_frozen_suffix ~note_after_freeze =
  with_runtime_config runtime_toml_quota_lane (fun () ->
    Runtime_quota_window.reset_for_testing ();
    Fun.protect
      ~finally:Runtime_quota_window.reset_for_testing
      (fun () ->
         let hint =
           Keeper_turn_driver.For_testing.make_deferred_runtime_lane
             ~assignment_id:"quota_lane"
             ~failed_runtime_id:"previous.test_model"
             ~next_runtime_id:"shared_a.test_model"
             ~later_runtime_ids:
               [ "shared_b.test_model"; "other.test_model" ]
             ~failure:(retryable_network_error "previous cycle failed")
         in
         let frozen =
           Keeper_walk_order.resumed_runtime_lane ~spill:Runtime.Own_assignment_only
             ~now:(Unix.gettimeofday ())
             hint
         in
         note_after_freeze
           ~scope:(Option.get (Runtime.quota_scope_of_runtime_id "shared_a.test_model"));
         Eio_main.run
         @@ fun env ->
         Eio.Switch.run
         @@ fun sw ->
         Masc_test_deps.init_eio_clock ~sw env;
         let transformed_urls = ref [] in
         let result =
           Keeper_turn_driver.run_named ~input_source:(Masc.Keeper_request_source.Keeper_history { trace_id = "deferred-frozen-quota-order" }) ~raw_trace:None ~walk_owner:Masc.Keeper_walk_owner.One_shot_walk
             ~system_prompt:"You are the runtime failover test Keeper."
             ~runtime_id:"quota_lane"
             ~keeper_name:"deferred-frozen-quota-order"
             ~base_path:(Filename.get_temp_dir_name ()) ~media_store:(Tool_blob_media_store.of_base_path ~base_path:(Filename.get_temp_dir_name ()))
             ~agent_core_tools:[]
             ~goal:"preserve the pre-dispatch runtime binding"
             ~deferred_runtime_lane:frozen
             ~provider_config_transform:(fun provider_config ->
               transformed_urls := provider_config.base_url :: !transformed_urls;
               Error
                 (Agent_core.Error.Config
                    (Agent_core.Error.InvalidConfig
                       { field = "provider-config-transform"
                       ; detail = "stop after observing the selected runtime"
                       })))
             ~sw
             ~net:env#net
             ()
         in
         (match result with
          | Error error when !transformed_urls = [] ->
            Alcotest.failf
              "dispatch did not reach the selected runtime: %s"
              (Agent_core.Error.to_string error)
          | Error _ -> ()
          | Ok _ -> Alcotest.fail "test provider transform unexpectedly succeeded");
         List.rev !transformed_urls))

(* #38174, RFC-0458 §3.4 (2026-09-23). A head that timed out once was held
   behind the fallback until it answered, and while the fallback answered it
   was never dispatched to answer. The Keeper that recorded the failure walks
   the declared order on its next fresh walk; every other walk keeps the head
   behind. *)
let keeper_a = Runtime_candidate_backpressure.keeper_recorder ~keeper_name:"keeper-a"

let turn_a = { Keeper_walk_owner.keeper_name = "keeper-a" }

let turn_b = { Keeper_walk_owner.keeper_name = "keeper-b" }

(* The same rule through [run_named]: the fresh lane order and the image
   reroute set are both built for the turn's owner. [provider_config_transform]
   stops the turn at its first dispatch, which is what these tests read. *)
let first_dispatch ~walk_owner ?goal_blocks runtime_id =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  Masc_test_deps.init_eio_clock ~sw env;
  let attempts = ref [] in
  let (_ : (Keeper_turn_driver.named_run_result, Agent_core.Error.t) result) =
    Keeper_turn_driver.run_named ~input_source:(Masc.Keeper_request_source.Keeper_history { trace_id = "keeper-a" }) ~raw_trace:None ~walk_owner
      ~system_prompt:"You are the runtime failover test Keeper."
      ~runtime_id
      ~keeper_name:"keeper-a"
      ~base_path:(Filename.get_temp_dir_name ()) ~media_store:(Tool_blob_media_store.of_base_path ~base_path:(Filename.get_temp_dir_name ()))
      ~agent_core_tools:[]
      ~goal:"walk the lane"
      ?goal_blocks
      ~on_runtime_attempt:(fun attempt ->
        attempts := !attempts @ [ attempt.Keeper_turn_driver.runtime_id ])
      ~provider_config_transform:(fun _ ->
        Error
          (Agent_core.Error.Config
             (Agent_core.Error.InvalidConfig
                { field = "provider-config-transform"
                ; detail = "stop after observing the first dispatch"
                })))
      ~sw
      ~net:env#net
      ()
  in
  match !attempts with
  | first :: _ -> first
  | [] -> Alcotest.fail "the turn dispatched nothing"
;;

let progress_snapshot stage =
  { Agent_core.Agent.stage
  ; turn = 1
  ; timestamp = 1.
  ; checkpoint =
      Masc.Keeper_context_runtime.checkpoint_of_context
        (Masc.Keeper_context_runtime.create ~eio:false ~system_prompt:"progress")
  }
;;

let context_overflow_error message =
  Agent_core.Error.Api
    (Agent_core.Retry.ContextOverflow { message; limit = Some 32768 })

let is_provider_context_overflow error =
  let module E = Masc.Keeper_unified_turn_execution.For_testing in
  match E.declared_lane_failure_of_error error with
  | E.Provider_context_overflow -> true
  | E.Declared_runtime_lane_exhausted -> false

let bad_gateway =
  Agent_core.Error.Api
    (Agent_core.Retry.ServerError { status = 502; message = "bad gateway" })
;;

let same_path_manifest_rows events =
  List.filter_map
    (function
      | _, Some "deferred_same_path", Some decision -> Some (string_member "runtime_id" decision)
      | _, _, _ -> None)
    (List.rev !events)
;;

(* What a keeper's checkpoint write did, as its sink sees it. *)
type write_outcome =
  | Wrote
  | Wrote_nothing
  | Write_failed

(* One chat-lane walk. [attempt ~save candidate] may save checkpoint stages
   through the production sink wrapper before it returns the candidate's
   error; the walk reads progress from the same value the driver does. *)
let same_path_walk ~continuation candidates attempt =
  let deferred = ref [] in
  let events = ref [] in
  let progress = Progress.create () in
  (* As the keeper's own sink does: the stage goes through the wrapper, and the
     owner marks what its write actually reached. [Wrote_nothing] is the
     store's stale no-op, which answers [Ok ()] and leaves the canonical
     checkpoint as it was. *)
  let save stage outcome =
    let answer =
      match outcome with
      | Wrote | Wrote_nothing -> Ok ()
      | Write_failed -> Error "disk full"
    in
    let (_ : (unit, string) result) =
      Progress.observe_sink progress
        (Some (fun _ -> answer))
        (progress_snapshot stage)
    in
    match outcome with
    | Wrote -> Progress.record_saved progress stage
    | Wrote_nothing | Write_failed -> ()
  in
  let result =
    Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
      ~allow_retry:(fun ~runtime_id:_ ~attempt:_ _ ->
        Progress.same_run_retry_allowed progress)
      ~retry_deferral:(collecting_deferral continuation deferred)
      ~tool_results_saved:(fun () -> Progress.can_resume_after_tools progress)
      ~runtime_id:"lane.chat"
      ~runtime_id_of:Fun.id
      ~emit_runtime_manifest:(emit_manifest_collector events)
      ~run_attempt:(fun ~idx:_ ~runtime_id:_ candidate ->
        attempt_without_effect (Error (attempt ~save candidate)) None)
      candidates
  in
  result, List.rev !deferred, same_path_manifest_rows events
;;

let rec remove_tree path =
  match Unix.lstat path with
  | { st_kind = Unix.S_DIR; _ } ->
    Sys.readdir path
    |> Array.iter (fun name -> remove_tree (Filename.concat path name));
    Unix.rmdir path
  | _ -> Unix.unlink path
  | exception Unix.Unix_error _ -> ()
;;

let with_deferred_store f =
  let base_path = Filename.temp_dir "masc-deferred-runtime-" "" in
  Fun.protect ~finally:(fun () -> remove_tree base_path) (fun () -> f base_path)
;;

(* A workspace keeps its keeper runtime state under [<base>/.masc/keepers]
   ([Workspace.keepers_runtime_dir]). *)
let workspace_keepers_dir base_path =
  Filename.concat (Filename.concat base_path ".masc") "keepers"
;;

(* The configured lane each restore sees, unchanged across the restart. *)
let unchanged_lane _assignment_id =
  Masc.Keeper_heartbeat_loop.For_testing.Lane_candidates
    [ "runtime.a"; "runtime.b"; "runtime.c" ]
;;
