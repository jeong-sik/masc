
(* These tests assert on the operator-facing wording, so the typed failure is
   rendered once here instead of at every call below. *)
let load_list_text ~config_path =
  Runtime_config_load.load_list ~config_path
  |> Result.map_error (Runtime_config_error.to_diagnostic_text ~config_path)
;;

module Runtime_manifest = Masc.Keeper_runtime_manifest
module Keeper_walk_owner = Masc.Keeper_walk_owner
module Keeper_walk_order = Masc.Keeper_walk_order
module Keeper_walk_rest = Masc.Keeper_walk_rest
module Keeper_lane_walk = Masc.Keeper_lane_walk
module Keeper_turn_driver = Masc.Keeper_turn_driver
module Keeper_attempt_admission = Masc.Keeper_attempt_admission
module Media = Masc.Keeper_turn_media
module Progress = Masc.Keeper_checkpoint_progress
module Attempt_checkpoint = Masc.Keeper_attempt_checkpoint
module Keeper_turn_input_limit = Masc.Keeper_turn_input_limit
module Keeper_carried_range = Masc.Keeper_carried_range
module Keeper_request_view = Masc.Keeper_request_view
module Keeper_turn_driver_try_provider = Masc.Keeper_turn_driver_try_provider
module Deferred_store = Masc.Keeper_deferred_runtime_lane_store
module Agent_run_receipt = Masc.Keeper_agent_run_receipt.For_testing
module Run_tools_setup = Masc.Keeper_run_tools_setup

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

let dispatch_disposition : Masc.Keeper_attempt_dispatch.t Alcotest.testable =
  Alcotest.testable
    (fun fmt d -> Format.pp_print_string fmt (Masc.Keeper_attempt_dispatch.to_string d))
    ( = )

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

(* The error of a turn that [runtime_id] ended after it may have changed
   something outside. *)
let effect_fence runtime_id =
  Keeper_internal_error.core_error_of_masc_internal_error
    (Keeper_internal_error.Provider_attempt_effect_fenced
       { runtime_id
       ; effect_disposition = Masc.Keeper_provider_attempt_effect.Effect_attempted
       ; cause =
           Keeper_internal_error.Fenced_core
             (Keeper_request_failure_core.of_core_error
                (retryable_network_error "the connection was reset"))
       })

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

let runtime_toml_official_provider_named_like_registry =
  {|
[runtime]
default = "main"

[providers.openai]
protocol = "codex-app-server"
command = "/definitely/missing/masc-codex-app-server"

[runtime.orders.main]
steps = [{ service = "codex", model = "official_model" }]

[runtime.services.codex.models.official_model]
max-context = 400000
|}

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

let runtime_toml_thinking_lane =
  {|
[runtime]
default = "main"

[providers.thinking]
display-name = "Thinking Provider"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1"
max-concurrent = 1

[providers.plain]
display-name = "Plain Provider"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:2"
max-concurrent = 1

[runtime.orders.main]
steps = [{ service = "thinking", model = "reasoning_big", thinking = true, preserve-thinking = true, temperature = 1.0 }]

[runtime.orders.mixed]
steps = [
  { service = "thinking", model = "reasoning_big", thinking = true, preserve-thinking = true, temperature = 1.0 },
  { service = "plain", model = "non_reasoning", thinking = false, preserve-thinking = false },
]

[runtime.services.thinking.models.reasoning_big]
max-context = 1000000
tools-support = true
thinking-support = true
streaming = true

[runtime.services.thinking.models.reasoning_big.capabilities]
thinking-control-format = "reasoning-enabled"

[runtime.services.plain.models.non_reasoning]
max-context = 200000
tools-support = true
thinking-support = false
streaming = true
|}

let runtime_thinking_lane_model_catalog =
  {|
[[models]]
model_id = "reasoning_big"
provider_name = "thinking"
base = "openai_chat"
max_context_tokens = 1000000
max_output_tokens = 200000
supports_tools = true
supports_reasoning = true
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

(* A lane that holds two image-capable candidates, with the vision reader
   of [runtime.media] outside it. *)
let runtime_toml_media_lane_with_two_vision_candidates =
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

[providers.backupvision]
display-name = "Backup Vision Provider"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:4"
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
  { service = "backupvision", model = "vision_model" },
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

[runtime.services.backupvision.models.vision_model]
max-context = 200000
tools-support = true
streaming = true

[runtime.services.backupvision.models.vision_model.capabilities]
supports-image-input = true

[runtime.services.outsidevision.models.vision_model]
max-context = 200000
tools-support = true
streaming = true

[runtime.services.outsidevision.models.vision_model.capabilities]
supports-image-input = true
|}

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

(* [runtime].spare: an operator Keeper's turn walks the spare lane's candidates
   after its own. [reserve] repeats [own_b], which the walk calls once, and holds
   [spare_d], whose window is smaller than the smallest of [mine]'s, which the
   walk never calls. *)
let spare_lane_toml ~spare =
  {|
[runtime]
default = "own_a"
|} ^ spare ^ {|

[providers.own_a]
display-name = "Own A"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1"

[providers.own_b]
display-name = "Own B"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:2"

[providers.spare_c]
display-name = "Spare C"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:3"

[providers.spare_d]
display-name = "Spare D"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:4"

[runtime.orders.own_a]
steps = [{ service = "own_a", model = "wide_model" }]

[runtime.orders.own_b]
steps = [{ service = "own_b", model = "wide_model" }]

[runtime.orders.mine]
steps = [
  { service = "own_a", model = "wide_model" },
  { service = "own_b", model = "wide_model" },
]

[runtime.orders.reserve]
steps = [
  { service = "own_b", model = "wide_model" },
  { service = "spare_c", model = "wide_model" },
  { service = "spare_d", model = "narrow_model" },
]

[runtime.services.own_a.models.wide_model]
max-context = 200000
tools-support = true
streaming = true

[runtime.services.own_b.models.wide_model]
max-context = 200000
tools-support = true
streaming = true

[runtime.services.spare_c.models.wide_model]
max-context = 200000
tools-support = true
streaming = true

[runtime.services.spare_d.models.narrow_model]
max-context = 100000
tools-support = true
streaming = true
|}

let runtime_toml_spare_lane = spare_lane_toml ~spare:{|spare = "reserve"|}

let spare_lane_ids = [ "own_a.wide_model"; "own_b.wide_model"; "spare_c.wide_model"; "spare_d.narrow_model" ]

let spare_lane_candidate id =
  (Option.get (Runtime.get_runtime_by_id id)).Runtime_instance.candidate_backpressure

let with_spare_lane ?(toml = runtime_toml_spare_lane) f =
  with_runtime_config toml (fun () ->
    let reset () =
      Runtime_quota_window.reset_for_testing ();
      List.iter
        (fun id ->
           Runtime_candidate_backpressure.note_candidate_success ~started_at:Float.infinity
             ~candidate:(spare_lane_candidate id))
        spare_lane_ids
    in
    reset ();
    Fun.protect ~finally:reset f)

let spare_walk_order ~spill ~walk =
  match Keeper_walk_order.assignment_walk_order ~spill ~walk ~now:(Unix.gettimeofday ()) "mine" with
  | Error _ -> Alcotest.fail "the lane resolves"
  | Ok order -> order

let test_an_operator_walk_goes_on_into_the_spare_lane () =
  with_spare_lane (fun () ->
    let operator = spare_walk_order ~spill:Runtime.Operator_keeper_spill ~walk:(Keeper_walk_owner.Fresh_walk_by test_recorder) in
    Alcotest.(check (list string)) "own first, then the spare candidates that fit, each once"
      [ "own_a.wide_model"; "own_b.wide_model"; "spare_c.wide_model" ] operator.Keeper_walk_order.order;
    Alcotest.(check (list string)) "the declared walk carries the same candidates"
      [ "own_a.wide_model"; "own_b.wide_model"; "spare_c.wide_model" ] operator.Keeper_walk_order.declared;
    let own_only = spare_walk_order ~spill:Runtime.Own_assignment_only ~walk:(Keeper_walk_owner.Fresh_walk_by test_recorder) in
    Alcotest.(check (list string)) "a walk that keeps to its assignment has no spare"
      [ "own_a.wide_model"; "own_b.wide_model" ] own_only.Keeper_walk_order.order)

(* Without [runtime].spare an operator Keeper's walk is the walk it always was. *)
let test_without_a_spare_an_operator_walk_keeps_its_lane () =
  with_runtime_config runtime_toml_with_lane (fun () ->
    match
      Keeper_walk_order.assignment_walk_order ~spill:Runtime.Operator_keeper_spill
        ~walk:(Keeper_walk_owner.Fresh_walk_by test_recorder) ~now:(Unix.gettimeofday ()) "resilient"
    with
    | Error _ -> Alcotest.fail "the lane resolves"
    | Ok walk ->
      Alcotest.(check (list string)) "the declared candidates alone"
        [ "primary.test_model"; "fallback.test_model" ] walk.Keeper_walk_order.order)

(* A failed attempt that may have had an effect holds this turn on that
   candidate: the walk calls neither its next own candidate nor a spare one.
   Both are left to the next turn. *)
let test_an_effect_fence_holds_the_walk_before_the_spare () =
  with_spare_lane (fun () ->
    let ids =
      (spare_walk_order ~spill:Runtime.Operator_keeper_spill
         ~walk:(Keeper_walk_owner.Fresh_walk_by test_recorder)).Keeper_walk_order.order
    in
    let attempts = ref [] and deferred = ref [] in
    let result =
      Keeper_turn_driver.For_testing.attempt_runtime_candidates
        ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
        ~allow_retry:(fun ~runtime_id:_ ~attempt:_ _ -> true)
        ~retry_deferral:(collecting_deferral Keeper_lane_walk.Restart_cycle deferred)
        ~runtime_id:"mine" ~runtime_id_of:Fun.id
        ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
        ~run_attempt:(fun ~idx:_ ~runtime_id _ ->
          attempts := !attempts @ [ runtime_id ];
          ( Error (retryable_network_error "failed after a possible effect")
          , None
          , Masc.Keeper_provider_attempt_effect.Effect_attempted
          , Masc.Keeper_attempt_dispatch.Dispatched ))
        ids
    in
    (match result with
     | Ok _ -> Alcotest.fail "the fenced walk succeeded"
     | Error _ -> ());
    Alcotest.(check (list string)) "only the candidate that may have had an effect is called"
      [ "own_a.wide_model" ] !attempts;
    Alcotest.(check (list (list string))) "the next turn gets the others, the spare last"
      [ [ "own_b.wide_model"; "spare_c.wide_model" ] ]
      (List.map Keeper_walk_order.deferred_runtime_ids !deferred))

(* Only an operator Keeper's own turn spills: a person's Keeper turn, a guest
   walk whoever hosts it, and a one-shot walk do not. *)
let test_only_an_operator_turn_spills () =
  let spill_name owner =
    match Keeper_walk_owner.spill_of_walk_owner owner with
    | Runtime.Operator_keeper_spill -> "operator_keeper_spill"
    | Runtime.Own_assignment_only -> "own_assignment_only"
  in
  let owner =
    match Authz_types.User_id.of_string (String.make 32 'a') with
    | Ok id -> id
    | Error _ -> Alcotest.fail "fixture user_id refused"
  in
  let keeper_id =
    match Authz_types.Keeper_id.of_string "person-keeper" with
    | Ok id -> id
    | Error _ -> Alcotest.fail "fixture keeper_id refused"
  in
  Alcotest.(check string) "an operator Keeper's turn" "operator_keeper_spill"
    (spill_name (Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn));
  Alcotest.(check string) "a person's Keeper turn" "own_assignment_only"
    (spill_name
       (Keeper_walk_owner.Person_keeper_turn
          { owner
          ; keeper_id
          ; engine_name = "person-keeper"
          ; channel = Authz_types.Channel.Direct
          ; stored_scope = Authz_types.Authorization_scope.all
          ; pat = Authz_types.Pat_binding.Not_pat
          }));
  Alcotest.(check string) "a guest's turn of a person's Keeper" "own_assignment_only"
    (spill_name
       (Keeper_walk_owner.Person_keeper_guest_turn { owner; keeper_id; engine_name = "person-keeper" }));
  Alcotest.(check string) "a one-shot walk" "own_assignment_only"
    (spill_name Keeper_walk_owner.One_shot_walk)

(* The walk [run_named] takes is the one its owner allows. The assignment is an
   order of one account, which rests until a time its provider stated; the
   spare lane holds a live listener. An operator Keeper's turn goes
   on into the spare lane and is answered there; a one-shot walk on the same
   assignment waits for the stated release and never reaches the listener. *)
let spare_run_catalog =
  {|[[models]]
model_id = "wide_model"
provider_name = "own_a"
base = "openai_chat"
max_context_tokens = 200000
max_output_tokens = 128
supports_tools = true
supports_native_streaming = false

[[models]]
model_id = "wide_model"
provider_name = "spare_c"
base = "openai_chat"
max_context_tokens = 200000
max_output_tokens = 128
supports_tools = true
supports_native_streaming = false
|}

let spare_run_toml ~spare_endpoint =
  Printf.sprintf
    {|
[runtime]
default = "main"
spare = "reserve"

[providers.own_a]
display-name = "Own A"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1"

[providers.spare_c]
display-name = "Spare C"
protocol = "openai-compatible-http"
endpoint = %S

[runtime.orders.main]
steps = [{ service = "own_a", model = "wide_model" }]

[runtime.orders.reserve]
steps = [{ service = "spare_c", model = "wide_model" }]

[runtime.services.own_a.models.wide_model]
max-context = 200000
tools-support = true
streaming = false

[runtime.services.spare_c.models.wide_model]
max-context = 200000
tools-support = true
streaming = false
|}
    spare_endpoint

(* Long enough that the rest written below does not end during the case. *)
let spare_run_rest_s = 3600.0

let test_run_named_spills_only_for_an_operator_turn () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  Masc_test_deps.init_eio_clock ~sw env;
  let server =
    Exact_output_fixture.start_server ~sw ~net:env#net ~clock:env#clock
      (Exact_output_fixture.Reply
         (Exact_output_fixture.openai_response (`Assoc [ "answer", `String "spare" ])))
  in
  with_model_catalog_content spare_run_catalog (fun () ->
    with_runtime_config
      (spare_run_toml ~spare_endpoint:server.Exact_output_fixture.base_url)
      (fun () ->
         Fun.protect ~finally:Runtime_quota_window.reset_for_testing (fun () ->
           (match Runtime.quota_scope_of_runtime_id "own_a.wide_model" with
            | Some scope ->
              Runtime_quota_window.note_exhausted ~scope
                ~source:Runtime_quota_window.Provider_quota_refused
                ~resets_at:(Unix.gettimeofday () +. spare_run_rest_s)
            | None -> Alcotest.fail "own_a.wide_model has no quota scope");
           let run walk_owner =
             Keeper_turn_driver.run_named
               ~input_source:(Masc.Keeper_request_source.Keeper_history { trace_id = "spare-run" })
               ~raw_trace:None ~walk_owner
               ~system_prompt:"You are the runtime failover test Keeper."
               ~runtime_id:"main" ~keeper_name:"failover-test"
               ~base_path:(Filename.get_temp_dir_name ())
               ~media_store:(Tool_blob_media_store.of_base_path ~base_path:(Filename.get_temp_dir_name ()))
               ~agent_core_tools:[] ~goal:"answer from the spare" ~sw ~net:env#net ()
           in
           (match run Keeper_walk_owner.One_shot_walk with
            | Ok _ -> Alcotest.fail "a one-shot walk was answered while its only candidate rests"
            | Error (_ : Agent_core.Error.t) -> ());
           Alcotest.(check int) "a one-shot walk does not reach the spare lane" 0
             (Exact_output_fixture.post_count server);
           (match run (Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn) with
            | Ok _ -> ()
            | Error error ->
              Alcotest.failf "the operator turn was not answered: %s" (Agent_core.Error.to_string error));
           Alcotest.(check int) "the operator turn is answered on the spare lane" 1
             (Exact_output_fixture.post_count server))))

(* A registered operator Keeper in a workspace with person homes. The
   primary client cannot disable its built-ins. A loopback listener
   observes exactly which turns reached the permitted spare. *)
let test_native_isolation_in_run_named () =
  let keeper_name = test_fleet_turn.keeper_name in
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  Eio_context.with_test_env ~net:env#net ~clock:env#clock ~mono_clock:env#mono_clock ~sw
  @@ fun () ->
  Eio_context.set_env env;
  Masc_test_deps.with_user_config_dir @@ fun _ ->
  Masc_test_rbac_fixture.with_fixture ~operator_keepers:[keeper_name] @@ fun fixture ->
  let base_path = fixture.base_path in
  let accounts =
    Filename.concat (Common.masc_dir_from_base_path ~base_path)
      Runtime_account_home_layout.accounts_dir in
  Fs_compat.mkdir_p accounts;
  (* Native tools are refused while a file a person left stays under accounts;
     an empty folder alone would not refuse them. *)
  Fs_compat.save_file (Filename.concat accounts "login") "";
  let marker = Filename.concat base_path "unexpected-codex" in
  let command = Filename.concat base_path "client.sh" in
  write_file command ("#!/bin/sh\n: > " ^ Filename.quote marker ^ "\nexit 97\n");
  Unix.chmod command 0o700;
  let server =
    Exact_output_fixture.start_server ~sw ~net:env#net ~clock:env#clock
      (Exact_output_fixture.Reply
         (Exact_output_fixture.openai_response (`Assoc ["answer", `String "spare"])))
  in
  let toml ?account_home () =
    let account =
      match account_home with
      | Some path -> Printf.sprintf "account-home = %S" path
      | None -> ""
    in
    spare_run_toml ~spare_endpoint:server.Exact_output_fixture.base_url
    ^ Printf.sprintf {|
[providers.codex]
protocol = "codex-app-server"
command = %S
%s
[runtime.orders.wide_primary]
steps = [{ service = "codex", model = "wide_primary" }]
[runtime.orders.codex]
steps = [{ service = "codex", model = "codex" }]
[runtime.services.codex.models.wide_primary]
max-context = 400000
[runtime.services.codex.models.codex]
max-context = 200000
|} command account
  in
  with_model_catalog_content spare_run_catalog @@ fun () ->
  with_runtime_config (toml ()) @@ fun () ->
  let run ?official_client_continuation ?on_request_execution_ready ?(held = [])
        ~walk_owner ~order ~expected ~answered () =
    let runtime_id = "codex." ^ order in
    let errors = ref [] and terminal = ref None in
    let before = Exact_output_fixture.post_count server in
    let result =
      Keeper_turn_driver.run_named
        ~input_source:(Masc.Keeper_request_source.Keeper_history { trace_id = "native-probe" })
        ~raw_trace:None ~walk_owner ~runtime_id:order ~keeper_name ~base_path
        ?official_client_continuation ?on_request_execution_ready
        ~runtime_retry_deferral:
          { Keeper_lane_walk.continuation = Keeper_lane_walk.Restart_cycle
          ; on_deferred = (fun _ -> Alcotest.fail "this turn cannot defer another candidate") }
        ~media_store:(Tool_blob_media_store.of_base_path ~base_path)
        ~system_prompt:"Test candidate admission." ~goal:"Answer from an admitted candidate."
        ~agent_core_tools:[] ~sw ~net:env#net
        ~on_runtime_attempt_error:(fun ~runtime_id ~attempt ~dispatch error ->
          errors := (runtime_id, attempt, dispatch, error) :: !errors)
        ~on_runtime_lane_terminal_error:(fun record -> terminal := Some record)
        ()
    in
    (match !terminal with
     | Some {origin_runtime_id; origin_attempt = 0; held = observed; _} when not answered ->
       Alcotest.(check string) "admission refusal origin" runtime_id origin_runtime_id;
       Alcotest.(check bool) "actual provider holds on the terminal" true (held = observed)
     | None when answered -> ()
     | _ -> Alcotest.fail "unexpected admission refusal terminal");
    (match List.rev !errors with
     | [(id, 0, Masc.Keeper_attempt_dispatch.Rejected_before_dispatch, err)]
       when id = runtime_id && Keeper_account_refusal.of_core_error err = Some expected -> ()
     | failures ->
       Alcotest.failf "unexpected attempts: %s"
         (String.concat ", " (List.map (fun (id, _, dispatch, err) ->
            id ^ " " ^ Masc.Keeper_attempt_dispatch.to_string dispatch ^ " "
            ^ Agent_core.Error.to_string err) failures)));
    (match result with
     | Ok _ when answered -> ()
     | Error err when not answered && Keeper_account_refusal.of_core_error err = Some expected -> ()
     | Error err -> Alcotest.fail (Agent_core.Error.to_string err)
     | Ok _ -> Alcotest.fail "a walk without an eligible alternative ran");
    Alcotest.(check int) "requests received by the only spare" (Bool.to_int answered)
      (Exact_output_fixture.post_count server - before);
    Alcotest.(check bool) "the incompatible client never started" false (Sys.file_exists marker);
    Alcotest.(check bool) "the incompatible client left no session" true
      (Masc.Keeper_official_client_session_store.load ~base_path ~keeper_name = Ok None)
  in
  Masc_test_deps.declare_fixture_keeper ~base_path ~sandbox_profile:None keeper_name;
  let walk_owner = Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn in
  let expected = Keeper_account_refusal.Client_needs_native_tools in
  (* A spare with a smaller context than the assignment remains ineligible. *)
  run ~walk_owner ~order:"wide_primary" ~expected ~answered:false ();
  let run = run ~order:"codex" in
  run ~walk_owner:Keeper_walk_owner.One_shot_walk ~expected ~answered:false ();
  (* A continuation belongs to this client alone. Even a callable spare
     cannot replace its refusal or carry the retained checkpoint. *)
  let official_client_continuation : Keeper_semantic_execution.official_client_checkpoint =
    { client_kind = Codex; runtime_id = "codex.codex"
    ; session_id = "retained-session"; turn_id = "retained-turn"
    ; tool_surface_sha256 = Masc.Keeper_official_client_session_store.tool_surface_sha256
        ~native_posture:Runtime_native_tools.Native_read []
    ; frame = Keeper_repetition_snapshot.empty }
  in
  run ~official_client_continuation ~walk_owner ~expected ~answered:false ();
  let absent = {official_client_continuation with runtime_id = "unassigned.client"} in
  (match Keeper_turn_driver.run_named
           ~input_source:(Masc.Keeper_request_source.Keeper_history { trace_id = "absent" })
           ~walk_owner ~runtime_id:"codex" ~keeper_name ~base_path
           ~official_client_continuation:absent
           ~on_runtime_attempt_error:(fun ~runtime_id:_ ~attempt:_ ~dispatch:_ _ ->
             Alcotest.fail "a missing retained runtime must not probe a different one")
           ~media_store:(Tool_blob_media_store.of_base_path ~base_path)
           ~system_prompt:"Test continuation admission." ~goal:"Resume." ~agent_core_tools:[]
           ~raw_trace:None ~sw ~net:env#net () with
   | Error err when Keeper_official_client_session_refusal.of_core_error err
       = Some Keeper_official_client_session_refusal.Continuation_on_other_runtime -> ()
   | Error err -> Alcotest.fail (Agent_core.Error.to_string err)
   | Ok _ -> Alcotest.fail "the retained runtime was outside the assignment");
  run ~walk_owner ~expected ~answered:true ();
  let profile = Config_dir_resolver.keeper_toml_path_for_base_path ~base_path keeper_name in
  let declare native =
    write_file profile (Printf.sprintf
      "[keeper]\ninstructions = \"fixture\"\n[keeper.tools]\nnative = %S\n" native)
  in
  declare "none";
  run ~walk_owner ~expected ~answered:true ();
  Fun.protect ~finally:Runtime_quota_window.reset_for_testing (fun () ->
    let runtime_id = "spare_c.wide_model" in
    let scope = Runtime.quota_scope_of_runtime_id runtime_id |> Option.get in
    let until = Unix.gettimeofday () +. spare_run_rest_s in
    Runtime_quota_window.note_exhausted ~scope ~source:Provider_quota_refused ~resets_at:until;
    run ~held:[{Keeper_runtime_walk_evidence.runtime_id; until}] ~walk_owner ~expected
      ~answered:false ();
    run ~official_client_continuation ~walk_owner ~expected ~answered:false ());
  (* A non-rotating account denial takes precedence over client capability. *)
  let account_home = Filename.concat accounts "fixture/codex" in
  Fs_compat.mkdir_p account_home;
  reload_runtime_config (toml ~account_home ());
  run ~walk_owner ~expected:Keeper_account_refusal.Operator_turn_refused ~answered:false ();
  reload_runtime_config (toml ());
  (* A rejected declaration cannot reach the owner callback or change
     its classification if that callback would rewrite the profile. *)
  let claimed = ref false in
  let on_request_execution_ready ~runtime_id:_ ~execution:_ =
    claimed := true;
    declare "none";
    Ok ()
  in
  List.iter (fun posture ->
    declare posture;
    run ~on_request_execution_ready ~walk_owner
      ~expected:Keeper_account_refusal.Native_posture_not_permitted ~answered:false ();
    Alcotest.(check bool) "the rejected client cannot bind the request owner" false !claimed)
    ["read"; "full"]
;;

(* Every own candidate rests until a time its provider stated, and a spare
   candidate can answer now: the walk serves on the spare candidate. When the
   spare rests too, the walk waits for the earliest release. *)
let test_a_spare_candidate_serves_while_every_own_candidate_rests () =
  with_spare_lane (fun () ->
    List.iter
      (fun id ->
         Runtime_candidate_backpressure.note_rate_limit ~candidate:(spare_lane_candidate id)
           ~retry_after:(Some 3600.0))
      [ "own_a.wide_model"; "own_b.wide_model" ];
    let now = Unix.gettimeofday () in
    (match Keeper_walk_rest.assignment_walk_rest ~keeper_name:"failover-test" ~spill:Runtime.Operator_keeper_spill ~now "mine" with
     | Keeper_walk_rest.Walk_head_serving { runtime_id } ->
       Alcotest.(check string) "the spare candidate serves" "spare_c.wide_model" runtime_id
     | Keeper_walk_rest.Walk_waits_until _ -> Alcotest.fail "a spare candidate can answer now");
    (match Keeper_walk_rest.assignment_walk_rest ~keeper_name:"failover-test" ~spill:Runtime.Own_assignment_only ~now "mine" with
     | Keeper_walk_rest.Walk_waits_until _ -> ()
     | Keeper_walk_rest.Walk_head_serving _ -> Alcotest.fail "without the spare, every candidate rests");
    Runtime_candidate_backpressure.note_rate_limit ~candidate:(spare_lane_candidate "spare_c.wide_model")
      ~retry_after:(Some 1800.0);
    match Keeper_walk_rest.assignment_walk_rest ~keeper_name:"failover-test" ~spill:Runtime.Operator_keeper_spill ~now:(Unix.gettimeofday ()) "mine" with
    | Keeper_walk_rest.Walk_waits_until { resting_runtime_id; release_at = _; release_basis = _ } ->
      Alcotest.(check string) "the walk waits for the earliest release" "spare_c.wide_model"
        resting_runtime_id
    | Keeper_walk_rest.Walk_head_serving { runtime_id } ->
      Alcotest.failf "every candidate rests, yet %s serves" runtime_id)

(* A failed attempt the Keeper recorded keeps its candidate ahead of the spare
   in that Keeper's next fresh walk; every other walk demotes it. *)
let test_a_marked_own_candidate_stays_ahead_of_the_spare () =
  with_spare_lane (fun () ->
    Runtime_candidate_backpressure.note_failed_attempt ~candidate:(spare_lane_candidate "own_a.wide_model")
      ~failure:Runtime_candidate_backpressure.Provider_timeout ~recorded_by:test_recorder;
    Alcotest.(check (list string)) "the Keeper's own mark keeps its place"
      [ "own_a.wide_model"; "own_b.wide_model"; "spare_c.wide_model" ]
      (spare_walk_order ~spill:Runtime.Operator_keeper_spill ~walk:(Keeper_walk_owner.Fresh_walk_by test_recorder)).Keeper_walk_order.order;
    Alcotest.(check (list string)) "another walk sends the marked candidate back"
      [ "own_b.wide_model"; "spare_c.wide_model"; "own_a.wide_model" ]
      (spare_walk_order ~spill:Runtime.Operator_keeper_spill ~walk:Keeper_walk_owner.Every_mark_demotes).Keeper_walk_order.order)

(* The walk that resumes a hint calls the spare candidate, which the hint
   does not name, before the runtime that failed; a spare candidate resting
   until a stated time goes behind that runtime. *)
let test_a_resumed_operator_walk_reaches_the_failed_runtime_after_the_spare () =
  with_spare_lane (fun () ->
    let hint =
      Keeper_turn_driver.For_testing.make_deferred_runtime_lane ~assignment_id:"mine"
        ~failed_runtime_id:"own_a.wide_model" ~next_runtime_id:"own_b.wide_model"
        ~later_runtime_ids:[] ~failure:(retryable_network_error "own_a failed")
    in
    let resumed () =
      Keeper_walk_order.resumed_runtime_lane ~keeper_name:"failover-test" ~spill:Runtime.Operator_keeper_spill
        ~now:(Unix.gettimeofday ()) hint
      |> Keeper_walk_order.resumed_walk_ids
    in
    Alcotest.(check (list string)) "the hint, the spare, then the failed runtime"
      [ "own_b.wide_model"; "spare_c.wide_model"; "own_a.wide_model" ] (resumed ());
    Runtime_candidate_backpressure.note_rate_limit ~candidate:(spare_lane_candidate "spare_c.wide_model")
      ~retry_after:(Some 3600.0);
    Alcotest.(check (list string)) "a resting spare goes behind the failed runtime"
      [ "own_b.wide_model"; "own_a.wide_model"; "spare_c.wide_model" ] (resumed ()))

(* Gate admission restores the saved suffix after the operator may have
   removed the spare. Its binding remains live for other assignments. *)
let test_a_gate_retry_cannot_restore_a_removed_spare () =
  with_spare_lane (fun () ->
    let hint =
      Keeper_walk_order.restore_deferred_runtime_lane ~assignment_id:"mine"
        ~failed_runtime_id:"own_a.wide_model" ~next_runtime_id:"spare_c.wide_model"
        ~later_runtime_ids:[ "own_b.wide_model" ] ~failure:(retryable_network_error "own_a failed")
    in
    let resume () =
      Keeper_walk_order.resumed_runtime_lane ~keeper_name:"failover-test" ~spill:Runtime.Operator_keeper_spill
        ~now:(Unix.gettimeofday ()) hint
    in
    Alcotest.(check (list string)) "the saved spare leads while admitted"
      [ "spare_c.wide_model"; "own_b.wide_model"; "own_a.wide_model" ]
      (Keeper_walk_order.resumed_walk_ids (resume ()));
    reload_runtime_config (spare_lane_toml ~spare:"");
    Alcotest.(check bool) "only the spare setting changed" true
      (Option.is_some (Runtime.get_runtime_by_id "spare_c.wide_model"));
    let resumed = resume () in
    Alcotest.(check (list string)) "the Gate's saved suffix is intact"
      [ "spare_c.wide_model"; "own_b.wide_model" ] (Keeper_walk_order.deferred_runtime_ids resumed);
    Alcotest.(check (list string)) "only the surviving suffix leads the resumed walk"
      [ "own_b.wide_model"; "own_a.wide_model" ] (Keeper_walk_order.resumed_walk_ids resumed))

(* While an own candidate stands ahead of a spare one, an image turn does not
   lead with that spare candidate. *)
let test_an_image_turn_does_not_lead_with_a_spare_behind_an_own_candidate () =
  let walk =
    Runtime_lane.with_spare ~admit:(fun _ -> true)
      (Runtime_lane.make ~id:"mine" [ "a"; "b" ])
      ~spare:(Runtime_lane.make ~id:"reserve" [ "b"; "c"; "d" ])
  in
  Alcotest.(check (list string)) "own, then the spare not already own" [ "a"; "b"; "c"; "d" ]
    (Runtime_lane.walk_ids walk);
  let leads ordered id = Runtime_lane.may_lead_media_walk walk ~ordered id in
  Alcotest.(check bool) "an own candidate may lead" true (leads [ "a"; "c"; "b"; "d" ] "b");
  Alcotest.(check bool) "a spare behind an own candidate may not" false (leads [ "a"; "c"; "b"; "d" ] "c");
  Alcotest.(check bool) "a spare ahead of every own candidate may" true (leads [ "c"; "d"; "a"; "b" ] "d");
  Alcotest.(check bool) "a spare after an own candidate may not" false (leads [ "c"; "a"; "d"; "b" ] "d")

(* The dispatch snapshot holds the spare candidates of an operator Keeper's
   walk, so an edit of the spare wakes a Keeper waiting on that snapshot. *)
let test_the_dispatch_snapshot_holds_the_spare_candidates () =
  with_spare_lane (fun () ->
    let keeper_name = "failover-test" in
    let before = Runtime.keeper_dispatch_snapshot ~keeper_name in
    reload_runtime_config runtime_toml_spare_lane;
    Alcotest.(check bool) "an unchanged reload keeps the snapshot" true
      (Runtime.same_keeper_dispatch before (Runtime.keeper_dispatch_snapshot ~keeper_name));
    reload_runtime_config (spare_lane_toml ~spare:"");
    Alcotest.(check bool) "dropping the spare changes the snapshot" false
      (Runtime.same_keeper_dispatch before (Runtime.keeper_dispatch_snapshot ~keeper_name)))

(* A direct retry saved by an operator Keeper's walk may name a spare
   candidate; a restart keeps it while the walk still calls that candidate. *)
let test_a_restored_direct_retry_keeps_its_spare_candidate () =
  let assigned = runtime_toml_spare_lane ^ "\n[runtime.assignments]\n\"failover-test\" = \"mine\"\n" in
  with_spare_lane ~toml:assigned (fun () ->
    let module Semantic = Keeper_semantic_execution in
    let checkpoint =
      Keeper_checkpoint_ref.of_persisted
        ~trace_id:(Keeper_id.Trace_id.of_string "spare-retry-trace" |> Result.get_ok)
        ~turn_count:1 ~sha256:(Keeper_checkpoint_ref.sha256_of_canonical_bytes "owned effects")
      |> Result.get_ok
    in
    let retry =
      Semantic.runtime_retry ~not_before:None ~checkpoint ~assignment_id:"mine"
        ~failed_runtime_id:"own_b.wide_model" ~next_runtime_id:"spare_c.wide_model"
        ~later_runtime_ids:[]
      |> Result.get_ok
    in
    match
      Masc.Keeper_direct_runtime_continuation.For_testing.restore_retry ~keeper_name:"failover-test"
        retry
    with
    | Ok restored ->
      Alcotest.(check string) "the spare candidate stays next" "spare_c.wide_model"
        restored.next_runtime_id
    | Error reason -> Alcotest.failf "the restart dropped the spare candidate: %s" reason)

let test_a_gate_retry_follows_the_keepers_current_assignment () =
  let keeper_name = "failover-test" in
  let assign id =
    spare_lane_toml ~spare:"" ^ "\n[runtime.assignments]\n\"failover-test\" = \"" ^ id ^ "\"\n" in
  with_spare_lane ~toml:(assign "mine") (fun () ->
    let checkpoint =
      Keeper_checkpoint_ref.of_persisted
        ~trace_id:(Keeper_id.Trace_id.of_string "gate-retry-trace" |> Result.get_ok)
        ~turn_count:1 ~sha256:(Keeper_checkpoint_ref.sha256_of_canonical_bytes "owned effects")
      |> Result.get_ok in
    let retry =
      Keeper_semantic_execution.runtime_retry ~not_before:None ~checkpoint ~assignment_id:"mine"
        ~failed_runtime_id:"own_a.wide_model" ~next_runtime_id:"spare_c.wide_model"
        ~later_runtime_ids:[] |> Result.get_ok in
    let resume () =
      Masc.Keeper_direct_gate_continuation.For_testing.resume_runtime_lane ~keeper_name retry
      |> Result.get_ok in
    let frozen = resume () in
    Alcotest.(check (list string)) "no saved candidate survives, failed one stays last"
      [ "own_b.wide_model"; "own_a.wide_model" ] (Keeper_walk_order.resumed_walk_ids frozen);
    reload_runtime_config (assign "own_b");
    let changed = resume () in
    Alcotest.(check string) "Gate follows the new assignment" "own_b"
      changed.assignment_id;
    Alcotest.(check (list string)) "old lane still exists but no longer participates"
      [ "own_b.wide_model" ] (Keeper_walk_order.resumed_walk_ids changed);
    Alcotest.(check (list string)) "the previously frozen order has not changed"
      [ "own_b.wide_model"; "own_a.wide_model" ] (Keeper_walk_order.resumed_walk_ids frozen))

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

let test_attempt_inference_policy_uses_attempt_runtime () =
  with_model_catalog_content runtime_thinking_lane_model_catalog @@ fun () ->
  with_runtime_config runtime_toml_thinking_lane (fun () ->
    (* Runtime candidates resolve their own thinking and temperature policy. *)
    let lane_policy =
      Keeper_turn_driver.For_testing.attempt_inference_policy
        ~runtime_id:"mixed"
        ~fallback_enable_thinking:None
        ()
    in
    Alcotest.(check (option bool))
      "lane id has no runtime thinking policy"
      None
      lane_policy.Keeper_turn_driver.attempt_enable_thinking;
    Alcotest.(check (option bool))
      "lane id has no preserve thinking policy"
      None
      lane_policy.Keeper_turn_driver.attempt_preserve_thinking;
    let thinking_policy =
      Keeper_turn_driver.For_testing.attempt_inference_policy
        ~runtime_id:"thinking.reasoning_big-thinking-true-preserve-thinking-true-temperature-1"
        ~fallback_enable_thinking:(Some false)
        ()
    in
    Alcotest.(check (option bool))
      "thinking candidate enables thinking"
      (Some true)
      thinking_policy.Keeper_turn_driver.attempt_enable_thinking;
    Alcotest.(check (option bool))
      "thinking candidate preserves thinking when configured"
      (Some true)
      thinking_policy.Keeper_turn_driver.attempt_preserve_thinking;
    let non_thinking_policy =
      Keeper_turn_driver.For_testing.attempt_inference_policy
        ~runtime_id:"plain.non_reasoning-thinking-false-preserve-thinking-false"
        ~fallback_enable_thinking:(Some true)
        ()
    in
    Alcotest.(check (option bool))
      "non-thinking candidate forces thinking off"
      (Some false)
      non_thinking_policy.Keeper_turn_driver.attempt_enable_thinking;
    Alcotest.(check (option bool))
      "non-thinking candidate disables preserve thinking"
      (Some false)
      non_thinking_policy.Keeper_turn_driver.attempt_preserve_thinking)

let advised_catalog =
  {|[[providers]]
id = "own"
kind = "openai_compat"
base_url = "http://127.0.0.1:9"
request_path = "/v1/chat/completions"
auth = "none"
capabilities_base = "openai_chat"

[[models]]
model_id = "advised"
provider_name = "own"
base = "openai_chat"
max_context_tokens = 200000
max_output_tokens = 128
supports_tools = true
supports_native_streaming = false
recommended_temperature = 1.0

[[models]]
model_id = "plain"
provider_name = "own"
base = "openai_chat"
max_context_tokens = 200000
max_output_tokens = 128
supports_tools = true
supports_native_streaming = false
|}

let advised_toml ~endpoint =
  Printf.sprintf
    {|
[runtime]
default = "silent"

[providers.own]
display-name = "Own"
protocol = "openai-compatible-http"
endpoint = %S

[runtime.orders.silent]
steps = [{ service = "own", model = "advised" }]

[runtime.orders.stated]
steps = [{ service = "own", model = "advised", temperature = 0.2 }]

[runtime.orders.unadvised]
steps = [{ service = "own", model = "plain" }]

[runtime.services.own.models.advised]
max-context = 200000
tools-support = true
streaming = false

[runtime.services.own.models.plain]
max-context = 200000
tools-support = true
streaming = false
|}
    endpoint

(* The Keeper's default is one number for every model, and the card of a model
   can ask for another. A turn names its order, so the number is the step's to
   say and not the turn's. *)
let test_a_silent_step_is_sent_what_its_model_recommends () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  Masc_test_deps.init_eio_clock ~sw env;
  let server =
    Exact_output_fixture.start_server ~sw ~net:env#net ~clock:env#clock
      (Exact_output_fixture.Reply
         (Exact_output_fixture.openai_response (`Assoc [ "answer", `String "asked" ])))
  in
  with_model_catalog_content advised_catalog (fun () ->
    with_runtime_config
      (advised_toml ~endpoint:server.Exact_output_fixture.base_url)
      (fun () ->
         let keeper_name = "advised-test" and trace_id = "advised-run" in
         let base_path = Filename.get_temp_dir_name () in
         let keeper_default = Masc.Keeper_config.keeper_unified_temperature () in
         let meta =
           match
             Masc_test_deps.meta_of_json_fixture
               (`Assoc [ "name", `String keeper_name; "trace_id", `String trace_id ])
           with
           | Ok meta -> meta
           | Error detail -> Alcotest.fail detail
         in
         let announced order =
           match
             Masc.Keeper_unified_turn_pre_dispatch.build_runtime_execution
               ~meta ~runtime_id:order ~deferred_runtime_lane:None
           with
           | Ok execution -> execution.temperature
           | Error error -> Alcotest.fail (Agent_core.Error.to_string error)
         in
         let sent order =
           match
             Keeper_turn_driver.run_named
               ~input_source:(Masc.Keeper_request_source.Keeper_history { trace_id })
               ~raw_trace:None ~walk_owner:Keeper_walk_owner.One_shot_walk
               ~system_prompt:"You are the runtime failover test Keeper."
               ~runtime_id:order ~keeper_name ~base_path
               ~media_store:(Tool_blob_media_store.of_base_path ~base_path)
               ~temperature:keeper_default ~agent_core_tools:[] ~goal:"answer once"
               ~sw ~net:env#net ()
           with
           | Error error ->
             Alcotest.failf "%s was not answered: %s" order (Agent_core.Error.to_string error)
           | Ok _ ->
             (match List.rev (Exact_output_fixture.request_bodies server) with
              | [] -> Alcotest.failf "%s asked nobody" order
              | body :: _ ->
                Yojson.Safe.Util.(
                  Yojson.Safe.from_string body |> member "temperature" |> to_number))
         in
         List.iter
           (fun (label, order, expected) ->
              Alcotest.(check (float 1e-9)) label expected (sent order);
              Alcotest.(check (float 1e-9)) (label ^ ", as announced") expected (announced order))
           [ "a step that says nothing", "silent", 1.0
           ; "a step that states one keeps it", "stated", 0.2
           ; "a model no card speaks for", "unadvised", keeper_default
           ]))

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

let assoc_member key = function
  | `Assoc fields -> List.assoc_opt key fields
  | _ -> None

let string_member key json =
  match assoc_member key json with
  | Some (`String value) -> value
  | _ -> Alcotest.failf "expected string member %S in %s" key (Yojson.Safe.to_string json)

let emit_manifest_collector events ?status ?decision event =
  events := (event, status, decision) :: !events

let event_name event = Runtime_manifest.event_kind_to_string event

let decision_runtime_id = function
  | _, _, Some decision -> string_member "runtime_id" decision
  | event, _, None ->
    Alcotest.failf "missing decision for event %s" (event_name event)

let test_prior_checkpoint_appends_current_goal_once () =
  with_runtime_config runtime_toml_with_lane (fun () ->
    Eio_main.run
    @@ fun env ->
    Eio.Switch.run
    @@ fun sw ->
    Masc_test_deps.init_eio_clock ~sw env;
    let prior_checkpoint =
      { (checkpoint_with_session_id "prior-session") with
        messages =
          [ message ~role:Agent_core.Types.User [ Agent_core.Types.Text "prior goal" ] ]
      }
    in
    let agent_ref = ref None in
    let current_goal = "current goal" in
    (match
       Keeper_turn_driver.run_named ~input_source:(Masc.Keeper_request_source.Keeper_history { trace_id = prior_checkpoint.session_id }) ~raw_trace:None ~walk_owner:Masc.Keeper_walk_owner.One_shot_walk
         ~system_prompt:"You are the runtime failover test Keeper."
         ~runtime_id:"primary.test_model"
         ~keeper_name:"prior-checkpoint-current-goal"
         ~base_path:(Filename.get_temp_dir_name ()) ~media_store:(Tool_blob_media_store.of_base_path ~base_path:(Filename.get_temp_dir_name ()))
         ~agent_core_tools:[]
         ~goal:current_goal

         ~agent_core_checkpoint:prior_checkpoint
         ~agent_ref
         ~sw
         ~net:env#net
         ()
     with
     | Error _ -> ()
     | Ok _ ->
       Alcotest.fail
         "invalid provider endpoints unexpectedly completed the resumed run");
    let messages =
      match !agent_ref with
      | Some agent -> (Agent_core.Agent.state agent).messages
      | None -> Alcotest.fail "expected resumed AGENT_CORE agent"
    in
    let user_messages =
      List.filter
        (fun (entry : Agent_core.Types.message) ->
           entry.role = Agent_core.Types.User)
        messages
    in
    let current_goal_count =
      List.fold_left
        (fun count (entry : Agent_core.Types.message) ->
           match entry.role, entry.content with
           | Agent_core.Types.User, [ Agent_core.Types.Text text ]
             when String.equal text current_goal ->
             count + 1
           | _ -> count)
        0
        messages
    in
    Alcotest.(check int)
      "prior user plus one current user"
      2
      (List.length user_messages);
    Alcotest.(check int)
      "current goal appended exactly once"
      1
      current_goal_count)

let test_text_only_lane_has_no_image_candidate () =
  with_runtime_config runtime_toml_with_lane (fun () ->
    match Runtime.resolve_assignment "resilient" with
    | `Missing ->
      Alcotest.fail "expected resilient assignment to resolve to a lane"
    | `Lane lane ->
      let first_candidate_id =
        match Runtime_lane.ordered_candidates lane with
        | first :: _ -> first
        | [] -> Alcotest.fail "expected non-empty lane candidates"
      in
      let first_candidate =
        match Runtime.get_runtime_by_id first_candidate_id with
        | Some runtime -> runtime
        | None ->
          Alcotest.failf
            "expected first candidate runtime %S to be configured"
            first_candidate_id
      in
      (* The whole lane, head included, so the assigned runtime is offered back to
         the decision as a candidate. It still must not be picked: a reroute to
         the runtime being rerouted away from is not an outcome the decision can
         produce. *)
      let remaining_runtimes =
        List.map
          (fun runtime_id ->
             match Runtime.get_runtime_by_id runtime_id with
             | Some runtime -> runtime
             | None -> Alcotest.failf "missing lane candidate %s" runtime_id)
          (Runtime_lane.ordered_candidates lane)
      in
      let image_block =
        Agent_core.Types.Image
          { media_type = "image/png"
          ; source = (stored_source ~media_type:"image/png" "image")
          }
      in
      (* The decision is produced, not hand-built: [reroute_decision] is private,
         so a degrade floor value can only come from the decision function. No
         candidate in this lane takes images, so that is what it returns. *)
      let decision_for_image =
        Keeper_turn_driver.For_testing.lane_modality_reroute_decision
          ~checkpoint_messages:[]
          ~initial_messages:[]
          ~goal_blocks:[ image_block ]
          ~first_candidate
          ~candidates:remaining_runtimes
      in
      (match decision_for_image with
       | Runtime_agent.No_capable_runtime { required } ->
         Alcotest.(check (list string))
           "degrade floor names the required modality"
           [ "image" ]
           required
       | Runtime_agent.No_reroute_needed ->
         Alcotest.fail "text-only lane should not admit an image turn"
       | Runtime_agent.Reroute { target; _ } ->
         Alcotest.failf "text-only lane rerouted to %s" target.Runtime_instance.id))

let test_run_named_media_degrade_emits_typed_manifest () =
  with_runtime_config runtime_toml_with_lane (fun () ->
    Eio_main.run
    @@ fun env ->
    Eio.Switch.run
    @@ fun sw ->
    Masc_test_deps.init_eio_clock ~sw env;
    let manifests = ref [] in
    let context : Runtime_manifest.turn_context =
      { manifest_keeper_name = "media-degrade-keeper"
      ; manifest_trace_id = "media-degrade-trace"
      ; manifest_keeper_turn_id = Some 1
      }
    in
    let audio =
      Agent_core.Types.audio_block
        ~media_type:"audio/wav"
        ~source:((stored_source ~media_type:"audio/wav" "synthetic-audio"))
    in
    ignore
      (Keeper_turn_driver.run_named ~input_source:(Masc.Keeper_request_source.Keeper_history { trace_id = "media-degrade-keeper" }) ~raw_trace:None ~walk_owner:Masc.Keeper_walk_owner.One_shot_walk
         ~system_prompt:"You are the runtime failover test Keeper."
         ~runtime_id:"resilient"
         ~keeper_name:"media-degrade-keeper"
         ~base_path:(Filename.get_temp_dir_name ()) ~media_store:(Tool_blob_media_store.of_base_path ~base_path:(Filename.get_temp_dir_name ()))
         ~agent_core_tools:[]
         ~goal:"inspect the audio"
         ~goal_blocks:[ audio ]
         ~runtime_manifest_context:context
         ~runtime_manifest_append:(fun manifest -> manifests := manifest :: !manifests)
         ~sw
         ~net:env#net
         ()
       : (Keeper_turn_driver.named_run_result, Agent_core.Error.t) result);
    let degraded =
      (* Manifest rows arrive newest-first here; [List.rev] puts them back in
         emission order so the walk takes the first row the run emitted, not
         the last. #33165 decides the degrade per lane candidate, so a turn
         that degrades on the head and falls through to the next candidate
         emits one degraded row per attempt, and the operator-facing account
         starts where the turn actually started. *)
      List.find_opt
        (fun (manifest : Runtime_manifest.t) ->
           manifest.event = Runtime_manifest.Runtime_routed
           && String.equal manifest.status "degraded")
        (List.rev !manifests)
    in
    match degraded with
    | None -> Alcotest.fail "run_named omitted the media degradation manifest"
    | Some manifest ->
      (* #33165 decides the degrade per lane candidate, so this turn degrades
         on both candidates: the head run first, then the fallback. Assert the
         full row set rather than the head alone, so this test cannot pass by
         accidentally reading whichever row happens to sit at the head of the
         collected list. *)
      let degraded_rows =
        List.rev
          (List.filter
             (fun (row : Runtime_manifest.t) ->
                row.event = Runtime_manifest.Runtime_routed
                && String.equal row.status "degraded")
             !manifests)
      in
      Alcotest.(check int)
        "degraded rows: one per lane candidate" 2
        (List.length degraded_rows);
      List.iter (fun (row : Runtime_manifest.t) ->
        let decision = Runtime_manifest.public_projection_of_decision row.decision in
        Alcotest.(check int) "unavailable audio is projected, not dropped" 0
          (Yojson.Safe.Util.(decision |> member "media_dropped_total" |> to_int));
        Alcotest.(check int) "one selected audio occurrence is projected" 1
          (Yojson.Safe.Util.(decision |> member "media_projected_total" |> to_int));
        Alcotest.(check string) "the projected occurrence keeps its modality"
          "audio=1" (string_member "media_projected_counts" decision)) degraded_rows;
      Alcotest.(check string)
        "first degraded row names the head runtime"
        "primary.test_model"
        (string_member "degraded_runtime_id"
           (Runtime_manifest.public_projection_of_decision
              (List.nth degraded_rows 0).decision));
      Alcotest.(check string)
        "second degraded row names the fallback runtime"
        "fallback.test_model"
        (string_member "degraded_runtime_id"
           (Runtime_manifest.public_projection_of_decision
              (List.nth degraded_rows 1).decision));
      let decision = Runtime_manifest.public_projection_of_decision manifest.decision in
      Alcotest.(check string)
        "typed routing action"
        "media_degraded_to_text"
        (string_member "routing_action" decision);
      Alcotest.(check string)
        "typed routing reason"
        "no_configured_runtime_accepts_required_media"
        (string_member "routing_reason" decision);
      Alcotest.(check string)
        "degraded runtime identity"
        "primary.test_model"
        (string_member "degraded_runtime_id" decision))

let routed_rows_with_status status manifests =
  List.filter
    (fun (manifest : Runtime_manifest.t) ->
       manifest.event = Runtime_manifest.Runtime_routed
       && String.equal manifest.status status)
    manifests

let image_count_in_blocks blocks =
  List.length
    (List.filter
       (function
         | Agent_core.Types.Image _ -> true
         | _ -> false)
       blocks)

let image_count_in_messages (messages : Agent_core.Types.message list) =
  List.fold_left
    (fun count (entry : Agent_core.Types.message) ->
       count + image_count_in_blocks entry.content)
    0
    messages

(* H5 (task-2187): audio and document carried by the turn must reach a
   text-only fallback as an attachment-bound reading, not only as an
   "omitted" count. Expected shape is documented in
   docs/KEEPER-MEDIA-FALLBACK-H5.md. These fixtures are red on main: the
   projection keeps only the degrade note. *)
let h5_fact_audio = "h5-audio-only-fact::the vault code is 4172"
let h5_fact_document = "h5-document-only-fact::the ledger year is 1987"

let h5_text_of_blocks blocks =
  blocks
  |> List.filter_map (function Agent_core.Types.Text t -> Some t | _ -> None)
  |> String.concat "\n"

(* One projector is one lane walk; a test that wants two walks builds two. *)
let h5_reader_identity =
  match Masc.Keeper_media_reading.reader_identity ~id:"h5-fixture-reader" ~revision:"1" with
  | Ok identity -> identity
  | Error Masc.Keeper_media_reading.Empty_id -> Alcotest.fail "fixture reader id must be nonempty"
  | Error Masc.Keeper_media_reading.Empty_revision -> Alcotest.fail "fixture reader revision must be nonempty"

let h5_resolve read ~kind ~media_type =
  Ok (Masc.Keeper_media_reading.reader ~identity:h5_reader_identity
    ~read:(fun ~bytes -> read ~kind ~media_type ~bytes))

let h5_stt_failure =
  Masc.Keeper_media_reading.Stt_failed
    (Masc.Voice_bridge.Endpoints_failed ["fixture-stt", "endpoint unavailable"])

let h5_projector ?base_path ~read () =
  Masc.Keeper_media_reading.project
    (Masc.Keeper_media_reading.projector ~media_store:test_media_store
       ?base_path
       ~keeper_name:"h5-media-fallback"
       ~resolve:(h5_resolve read)
       ())

let h5_preparer ?base_path ?source_reader ~read () =
  Masc.Keeper_media_reading.prepare ?source_reader
    (Masc.Keeper_media_reading.projector ~media_store:test_media_store
       ?base_path
       ~keeper_name:"h5-media-fallback"
       ~resolve:(h5_resolve read)
       ())

let h5_project_for_text_only ?project_media ~goal_blocks () =
  with_runtime_config runtime_toml_media_lane_with_global_outside (fun () ->
    let runtime =
      match Runtime.get_runtime_by_id "primary.text_model" with
      | Some runtime -> runtime
      | None -> Alcotest.fail "missing runtime primary.text_model"
    in
    let projected =
      Media.admit ~input_source:Masc.Keeper_request_source.(Sessionless Completion_review) ~media_store:test_media_store
        ?project_media
        ~project_images:
          (Masc.Keeper_vision_ingest.fallback_projector ~media_store:test_media_store
             ~keeper_name:"h5-media-fallback" ())
        ~keeper_name:"h5-media-fallback"
        ~emit_runtime_manifest:(emit_manifest_collector (ref []))
        ~goal_blocks:(Some goal_blocks)
        ~goal_metadata:[]
        ~initial_messages:[]
        ~agent_core_checkpoint:None
        ~runtime_id:"primary.text_model"
        runtime
    in
    match projected.Media.attempt_goal_blocks with
    | Some blocks -> h5_text_of_blocks blocks
    | None -> Alcotest.fail "the degraded goal must stay present")

let h5_audio_block () =
  Agent_core.Types.audio_block
    ~media_type:"audio/wav"
    ~source:((stored_source ~media_type:"audio/wav" h5_fact_audio))

let h5_document_block () =
  Agent_core.Types.document_block
    ~media_type:"application/pdf"
    ~source:((stored_source ~media_type:"application/pdf" h5_fact_document))

let h5_fresh_dir () =
  let dir = Filename.temp_file "h5-media-readings-" "" in
  Sys.remove dir;
  Sys.mkdir dir 0o755;
  dir

let h5_reader_counting calls ~answer ~kind:_ ~media_type:_ ~bytes:_ =
  incr calls;
  answer

let h5_reader_forbidden ~kind:_ ~media_type:_ ~bytes:_ =
  Alcotest.fail "a stored reading must be reused without calling the reader"

(* H5-S1: a fact only the audio holds. The text-only candidate's input names the
   attachment by the identity of its payload and carries the reading; a second
   projection that shares only the store (a restart) reuses it without reading
   again. *)
let test_h5_s1_audio_fact_reaches_text_only_fallback () =
  let dir = h5_fresh_dir () in
  let calls = ref 0 in
  let reader = h5_reader_counting calls ~answer:(Ok ("transcript: " ^ h5_fact_audio)) in
  let goal = [ Agent_core.Types.Text "what is the vault code?"; h5_audio_block () ] in
  let text =
    h5_project_for_text_only
      ~project_media:(h5_projector ~base_path:dir ~read:reader ())
      ~goal_blocks:goal
      ()
  in
  Alcotest.(check bool)
    "projection binds the audio by source sha256"
    true
    (contains ~needle:("sha256:" ^ (Agent_core.History.stored_of_raw h5_fact_audio).sha256) text);
  Alcotest.(check bool) "projection carries the audio-only fact" true
    (contains ~needle:"the vault code is 4172" text);
  Alcotest.(check int) "the reader ran once" 1 !calls;
  let restarted =
    h5_project_for_text_only
      ~project_media:(h5_projector ~base_path:dir ~read:h5_reader_forbidden ())
      ~goal_blocks:goal
      ()
  in
  Alcotest.(check bool) "a restart reuses the stored reading" true
    (contains ~needle:"the vault code is 4172" restarted)

(* H5-S2: the same for a document-only fact. *)
let test_h5_s2_document_fact_reaches_text_only_fallback () =
  let dir = h5_fresh_dir () in
  let calls = ref 0 in
  let reader = h5_reader_counting calls ~answer:(Ok ("extracted: " ^ h5_fact_document)) in
  let goal = [ Agent_core.Types.Text "what is the ledger year?"; h5_document_block () ] in
  let text =
    h5_project_for_text_only
      ~project_media:(h5_projector ~base_path:dir ~read:reader ())
      ~goal_blocks:goal
      ()
  in
  Alcotest.(check bool)
    "projection binds the document by source sha256"
    true
    (contains ~needle:("sha256:" ^ (Agent_core.History.stored_of_raw h5_fact_document).sha256) text);
  Alcotest.(check bool) "projection carries the document-only fact" true
    (contains ~needle:"the ledger year is 1987" text);
  let restarted =
    h5_project_for_text_only
      ~project_media:(h5_projector ~base_path:dir ~read:h5_reader_forbidden ())
      ~goal_blocks:goal
      ()
  in
  Alcotest.(check bool) "a restart reuses the stored reading" true
    (contains ~needle:"the ledger year is 1987" restarted)

(* H5-S3 (negative, never a substitute for S1/S2): when the reader cannot read
   the attachment the projection says so, keeps the original identity, and
   carries nothing derived from the media; a later success replaces it. *)
let test_h5_s3_unreadable_attachment_is_marked_unavailable () =
  let dir = h5_fresh_dir () in
  let goal = [ Agent_core.Types.Text "what is the vault code?"; h5_audio_block () ] in
  let failing = h5_reader_counting (ref 0) ~answer:(Error h5_stt_failure) in
  let text =
    h5_project_for_text_only
      ~project_media:(h5_projector ~base_path:dir ~read:failing ())
      ~goal_blocks:goal
      ()
  in
  Alcotest.(check bool) "projection says the attachment is unavailable" true
    (contains ~needle:"status=unavailable" text);
  Alcotest.(check bool) "projection says the original is kept" true
    (contains ~needle:"original is kept" text);
  Alcotest.(check bool) "projection keeps the original identity" true
    (contains ~needle:("sha256:" ^ (Agent_core.History.stored_of_raw h5_fact_audio).sha256) text);
  Alcotest.(check bool) "projection invents no media-derived content" false
    (contains ~needle:"4172" text);
  let recovered =
    h5_project_for_text_only
      ~project_media:
        (h5_projector ~base_path:dir
           ~read:(h5_reader_counting (ref 0) ~answer:(Ok ("transcript: " ^ h5_fact_audio)))
           ())
      ~goal_blocks:goal
      ()
  in
  Alcotest.(check bool) "an unavailable result is retried, not remembered" true
    (contains ~needle:"the vault code is 4172" recovered)

(* The walk shares attachment results, while each reader owns its own operation.
   A failed read cannot stop a different original from reaching its reader. *)
let h5_project_resolved ?base_path ~resolve blocks =
  Masc.Keeper_media_reading.project_blocks ~media_store:test_media_store
    ?base_path ~keeper_name:"h5-media-fallback"
    ~needs_projection:(fun _ -> true) ~resolve blocks

let h5_project_direct ?base_path ~read blocks =
  h5_project_resolved ?base_path ~resolve:(h5_resolve read) blocks

let h5_texts blocks =
  List.filter_map (function Agent_core.Types.Text t -> Some t | _ -> None) blocks

let test_h5_reader_failure_does_not_suppress_another_attachment () =
  let calls = ref [] in
  let read ~kind ~media_type:_ ~bytes:_ =
    calls := kind :: !calls;
    match kind with
    | Masc.Keeper_media_reading.Audio -> Error h5_stt_failure
    | Masc.Keeper_media_reading.Document -> Ok "document-only fact"
  in
  let blocks, _ = h5_project_direct ~read
    [ h5_audio_block (); h5_document_block (); h5_audio_block () ] in
  let texts = h5_texts blocks in
  Alcotest.(check int) "all attachment occurrences retain their representation" 3 (List.length texts);
  Alcotest.(check bool) "the failed audio is explicit" true
    (contains ~needle:"status=unavailable" (List.nth texts 0));
  Alcotest.(check bool) "a different attachment still reaches its reader" true
    (contains ~needle:"document-only fact" (List.nth texts 1));
  Alcotest.(check string) "the repeated failure reuses its original result"
    (List.nth texts 0) (List.nth texts 2);
  Alcotest.(check int) "each distinct attachment is attempted once" 2 (List.length !calls)

let test_h5_stored_reading_needs_no_reader () =
  let dir = h5_fresh_dir () in
  ignore
    (h5_project_direct ~base_path:dir
       ~read:(h5_reader_counting (ref 0) ~answer:(Ok ("transcript: " ^ h5_fact_audio)))
       [ h5_audio_block () ]);
  let blocks, _ =
    h5_project_direct ~base_path:dir ~read:h5_reader_forbidden [ h5_audio_block () ]
  in
  Alcotest.(check bool) "the stored reading answers without invoking a reader" true
    (contains ~needle:"the vault code is 4172" (String.concat "\n" (h5_texts blocks)))

let test_h5_later_projection_reads_new_attachment () =
  let calls = ref [] in
  let read ~kind:_ ~media_type:_ ~bytes =
    calls := bytes :: !calls; Ok ("reading: " ^ bytes) in
  let walk = Masc.Keeper_media_reading.projector ~media_store:test_media_store
    ~keeper_name:"h5-media-fallback" ~resolve:(h5_resolve read) () in
  let project blocks = Masc.Keeper_media_reading.project walk
    ~needs_projection:(fun _ -> true) blocks in
  ignore (project [ h5_audio_block () ]);
  let blocks, _ = project [ h5_audio_block (); h5_document_block () ] in
  Alcotest.(check int) "a later request reads the new original and reuses the first" 2 (List.length !calls);
  let texts = h5_texts blocks in
  Alcotest.(check bool) "the first attachment retains its reading" true
    (contains ~needle:h5_fact_audio (List.nth texts 0));
  Alcotest.(check bool) "the later request gets the new document fact" true
    (contains ~needle:h5_fact_document (List.nth texts 1))

(* Review finding (context-reviewer, #41983 75feda36): reuse is keyed by the
   media type as well, in memory and on disk. The same bytes presented as
   another type are another attachment. *)
let h5_doc_block ~media_type =
  Agent_core.Types.document_block
    ~media_type
    ~source:((stored_source ~media_type:media_type h5_fact_document))

let h5_pdf_resolver calls ~kind ~media_type =
  if media_type = "application/pdf" then
    h5_resolve (fun ~kind:_ ~media_type:_ ~bytes:_ ->
      incr calls; Ok ("pdf-reading: " ^ h5_fact_document)) ~kind ~media_type
  else Error Masc.Keeper_media_reading.No_matching_reader

let h5_same_bytes_two_types ?base_path ~first ~second () =
  let calls = ref 0 in
  let blocks, _ =
    h5_project_resolved ?base_path
      ~resolve:(h5_pdf_resolver calls)
      [ h5_doc_block ~media_type:first; h5_doc_block ~media_type:second ]
  in
  h5_texts blocks, !calls

let test_h5_same_bytes_other_type_is_not_a_memo_hit () =
  let texts, calls = h5_same_bytes_two_types ~first:"application/pdf" ~second:"text/plain" () in
  Alcotest.(check int) "only the matching PDF reader runs" 1 calls;
  Alcotest.(check bool) "the pdf was read" true
    (contains ~needle:"status=read" (List.nth texts 0));
  Alcotest.(check bool) "the other type is unavailable, not a copy of the pdf reading" true
    (contains ~needle:"status=unavailable" (List.nth texts 1)
     && not (contains ~needle:"pdf-reading" (List.nth texts 1))
     && not (contains ~needle:"application/pdf" (List.nth texts 1)))

let test_h5_same_bytes_other_type_reverse_order () =
  let texts, calls = h5_same_bytes_two_types ~first:"text/plain" ~second:"application/pdf" () in
  Alcotest.(check int) "the unavailable type does not suppress the PDF reader" 1 calls;
  Alcotest.(check bool) "the first stays unavailable" true
    (contains ~needle:"status=unavailable" (List.nth texts 0));
  Alcotest.(check bool) "the pdf is still read, not a copy of the failure" true
    (contains ~needle:"pdf-reading" (List.nth texts 1))

let test_h5_durable_reading_is_keyed_by_media_type () =
  let dir = h5_fresh_dir () in
  ignore (h5_same_bytes_two_types ~base_path:dir ~first:"application/pdf" ~second:"text/plain" ());
  let calls = ref 0 in
  let blocks, _ =
    h5_project_resolved ~base_path:dir
      ~resolve:(h5_pdf_resolver calls)
      [ h5_doc_block ~media_type:"text/plain"; h5_doc_block ~media_type:"application/pdf" ]
  in
  let texts = h5_texts blocks in
  Alcotest.(check int) "the PDF cache is reused and no reader accepts the other type" 0 !calls;
  Alcotest.(check bool) "the stored pdf reading is reused after a restart" true
    (contains ~needle:"pdf-reading" (List.nth texts 1));
  Alcotest.(check bool) "the other type was not served the pdf reading" false
    (contains ~needle:"pdf-reading" (List.nth texts 0))

(* H5 store location: readings live under the [.masc] directory of the base
   path, beside the other runtime state, and leave no folder in the workspace
   root. *)
let test_h5_store_lives_under_masc_dir () =
  let dir = h5_fresh_dir () in
  let calls = ref 0 in
  let _ =
    h5_project_direct ~base_path:dir
      ~read:(h5_reader_counting calls ~answer:(Ok "stored-reading"))
      [ h5_doc_block ~media_type:"application/pdf" ]
  in
  Alcotest.(check int) "the reader ran once" 1 !calls;
  Alcotest.(check bool) "the store is under .masc" true
    (Sys.file_exists (Filename.concat (Filename.concat dir ".masc") "media-readings"));
  Alcotest.(check bool) "no media-readings folder in the workspace root" false
    (Sys.file_exists (Filename.concat dir "media-readings"))

(* One lane walk reads a failing attachment once across candidates and messages.
   The next turn is a new walk and retries the failure. *)
let test_h5_walk_reads_a_failing_attachment_once () =
  let dir = h5_fresh_dir () in
  let calls = ref 0 in
  let failing = h5_reader_counting calls ~answer:(Error h5_stt_failure) in
  let goal =
    [ Agent_core.Types.Text "what is the vault code?"; h5_audio_block (); h5_audio_block () ]
  in
  let walk = h5_projector ~base_path:dir ~read:failing () in
  let first = h5_project_for_text_only ~project_media:walk ~goal_blocks:goal () in
  let second = h5_project_for_text_only ~project_media:walk ~goal_blocks:goal () in
  Alcotest.(check int) "two candidates and two occurrences read once" 1 !calls;
  Alcotest.(check bool) "the first candidate is told the attachment is unavailable" true
    (contains ~needle:"status=unavailable" first);
  Alcotest.(check bool) "the second candidate gets the same answer" true
    (String.equal first second);
  let _ =
    h5_project_for_text_only
      ~project_media:(h5_projector ~base_path:dir ~read:failing ())
      ~goal_blocks:goal
      ()
  in
  Alcotest.(check int) "the next turn retries the unavailable attachment" 2 !calls

let test_h5_native_projection_keeps_later_reading_available () =
  let calls = ref 0 in
  let walk = Masc.Keeper_media_reading.projector ~media_store:test_media_store
    ~keeper_name:"h5-media-fallback"
    ~resolve:(h5_resolve (h5_reader_counting calls ~answer:(Ok "fallback reading"))) () in
  let original = h5_audio_block () in
  let native, _ = Masc.Keeper_media_reading.project walk
    ~needs_projection:(fun _ -> false) [original] in
  Alcotest.(check bool) "native admission keeps the original" true (native = [original]);
  Alcotest.(check int) "native admission invokes no reader" 0 !calls;
  let projected, _ = Masc.Keeper_media_reading.project walk
    ~needs_projection:(fun _ -> true) [original] in
  Alcotest.(check int) "a later text-only candidate can read the original" 1 !calls;
  Alcotest.(check bool) "the later candidate receives the reading" true
    (contains ~needle:"fallback reading" (String.concat "\n" (h5_texts projected)))

let test_h5_stored_record_is_named_by_the_attachment_digest () =
  let dir = h5_fresh_dir () in
  let long_payload = String.init 300 (fun index -> Char.chr (Char.code 'a' + (index mod 26))) in
  let block =
    Agent_core.Types.audio_block
      ~media_type:"audio/wav"
      ~source:(stored_source ~media_type:"audio/wav" long_payload)
  in
  let _ =
    h5_project_direct ~base_path:dir
      ~read:(h5_reader_counting (ref 0) ~answer:(Ok "long-reading"))
      [ block ]
  in
  let keeper_dir =
    Filename.concat
      (Filename.concat (Filename.concat dir ".masc") Masc.Keeper_media_reading.store_dirname)
      "h5-media-fallback"
  in
  (* The sweep keeps the record while a durable consumer holds a Stored
     reference with the digest its name carries. *)
  match Array.to_list (Sys.readdir keeper_dir) with
  | [ name ] ->
    Alcotest.(check bool) "the record is named by the attachment digest" true
      (Masc.Keeper_media_reading_maintenance.is_record_name name
       && String.starts_with
            ~prefix:("audio-" ^ (Agent_core.History.stored_of_raw long_payload).sha256 ^ "-")
            name)
  | names -> Alcotest.failf "expected one record, got %d" (List.length names)

let synthetic_image () =
  Agent_core.Types.image_block
    ~media_type:"image/png"
    ~source:(Agent_core.Types.Url "https://example.invalid/screenshot.png")

(* Capability declarations describe documents independently from mixed input. *)
let h5_runtime_with_document_capabilities ~document ~multimodal =
  Printf.sprintf {|
[runtime]
default = "main"
[providers.media]
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1"
max-concurrent = 1
[runtime.orders.main]
steps = [{ service = "media", model = "test_model" }]
[runtime.services.media.models.test_model]
max-context = 200000
tools-support = true
streaming = true
[runtime.services.media.models.test_model.capabilities]
supports-image-input = true
supports-audio-input = true
supports-document-input = %b
supports-multimodal-inputs = %b
|} document multimodal

let h5_nested_media blocks =
  Agent_core.Types.ToolResult
    { tool_use_id = "media-tool"
    ; content = "original tool answer"
    ; outcome = Agent_core.Types.Tool_succeeded
    ; json = Some (`Assoc [ "artifact", `String "media-artifact" ])
    ; content_blocks = Some blocks
    }

let h5_check_attempt_admitted runtime (view : Media.attempt_input) =
  let checkpoint_messages = match view.attempt_agent_core_checkpoint with
    | None -> [] | Some checkpoint -> checkpoint.Agent_core.Checkpoint.messages in
  let goal_blocks = Option.value view.attempt_goal_blocks ~default:[] in
  match Runtime_agent.For_testing.validate_content_blocks_for_run_against_capabilities_with_checkpoint
    ~provider_label:runtime.Runtime_instance.id
    (Runtime_agent.input_capabilities_of_runtime runtime)
    ~checkpoint_messages ~initial_messages:view.attempt_initial_messages ~goal_blocks with
  | Ok () -> ()
  | Error error -> Alcotest.fail (Agent_core.Error.to_string error)

let test_h5_document_declaration_controls_every_input_surface () =
  List.iter (fun document -> List.iter (fun multimodal ->
    with_runtime_config (h5_runtime_with_document_capabilities ~document ~multimodal)
      (fun () ->
        let runtime = Option.get (Runtime.get_runtime_by_id "media.test_model") in
        let original = h5_document_block () in
        let goal = [original] in
        let history = [message ~role:Agent_core.Types.Tool [h5_nested_media [original]]] in
        let checkpoint = { (checkpoint_with_session_id "document-capabilities") with messages = history } in
        let calls = ref 0 in
        let view = Media.admit ~input_source:Masc.Keeper_request_source.(Sessionless Completion_review) ~media_store:test_media_store
          ~project_media:(h5_projector
            ~read:(h5_reader_counting calls ~answer:(Ok h5_fact_document)) ())
          ~project_images:(fun ~mode:_ _ -> Alcotest.fail "document-only input invoked image projection")
          ~keeper_name:"document-capabilities" ~runtime_id:runtime.id
          ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
          ~goal_blocks:(Some goal) ~goal_metadata:[] ~initial_messages:history
          ~agent_core_checkpoint:(Some checkpoint) runtime in
        h5_check_attempt_admitted runtime view;
        Alcotest.(check int) "only unsupported documents use the reader"
          (if document then 0 else 1) !calls;
        if document then (
          Alcotest.(check bool) "native document goal retained" true
            (view.attempt_goal_blocks = Some goal);
          Alcotest.(check bool) "native document history retained" true
            (view.attempt_initial_messages = history);
          Alcotest.(check bool) "native document checkpoint retained" true
            (view.attempt_agent_core_checkpoint = Some checkpoint))
        else (
          let required = Runtime_agent.For_testing.required_modalities_for_run_with_checkpoint
            ~checkpoint_messages:(Option.get view.attempt_agent_core_checkpoint).messages
            ~initial_messages:view.attempt_initial_messages
            ~goal_blocks:(Option.get view.attempt_goal_blocks) in
          Alcotest.(check (list string)) "all unsupported document surfaces became readings" [] required)))
    [false; true]) [false; true]

let test_h5_mixed_bundle_projects_all_media_and_restores_canonical_input () =
  let document = h5_document_block () in
  let audio = h5_audio_block () in
  let image = synthetic_image () in
  let goal = [document] in
  let original_tool = h5_nested_media [image; audio; h5_nested_media [document]] in
  let history = [message ~role:Agent_core.Types.Tool [original_tool]] in
  let checkpoint = { (checkpoint_with_session_id "mixed-capabilities") with messages = history } in
  with_runtime_config (h5_runtime_with_document_capabilities ~document:true ~multimodal:false)
    (fun () ->
      let runtime = Option.get (Runtime.get_runtime_by_id "media.test_model") in
      let caps = Runtime_agent.input_capabilities_of_runtime runtime in
      Alcotest.(check bool) "fixture accepts each media kind but refuses their bundle" true
        (caps.supports_image_input && caps.supports_audio_input && caps.supports_document_input
         && not caps.supports_multimodal_inputs);
      let calls = ref 0 in
      let view = Media.admit ~input_source:Masc.Keeper_request_source.(Sessionless Completion_review) ~media_store:test_media_store
        ~project_media:(h5_projector ~read:(fun ~kind:_ ~media_type:_ ~bytes ->
          incr calls; Ok bytes) ())
        ~project_images:(Masc.Keeper_vision_ingest.fallback_projector ~media_store:test_media_store
          ~keeper_name:"mixed-capabilities" ())
        ~keeper_name:"mixed-capabilities" ~runtime_id:runtime.id
        ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
        ~goal_blocks:(Some goal) ~goal_metadata:[] ~initial_messages:history
        ~agent_core_checkpoint:(Some checkpoint) runtime in
      h5_check_attempt_admitted runtime view;
      let projected_checkpoint = Option.get view.attempt_agent_core_checkpoint in
      Alcotest.(check (list string)) "mixed refusal is converted to admitted text"
        [] (Runtime_agent.For_testing.required_modalities_for_run_with_checkpoint
          ~checkpoint_messages:projected_checkpoint.messages
          ~initial_messages:view.attempt_initial_messages
          ~goal_blocks:(Option.get view.attempt_goal_blocks));
      Alcotest.(check int) "nested media share the same memo as goal and checkpoint" 2 !calls;
      (match (List.hd view.attempt_initial_messages).content, original_tool with
       | [Agent_core.Types.ToolResult projected], Agent_core.Types.ToolResult original ->
         Alcotest.(check bool) "tool identity and non-media result fields retained" true
           (projected.tool_use_id = original.tool_use_id
            && projected.content = original.content && projected.outcome = original.outcome
            && projected.json = original.json);
         (match projected.content_blocks with
          | Some [Agent_core.Types.Text image_ref; Agent_core.Types.Text audio_reading;
              Agent_core.Types.ToolResult { content_blocks = Some [Agent_core.Types.Text document_reading]; _ }] ->
            Alcotest.(check bool) "image reference keeps its source" true
              (contains ~needle:"https://example.invalid/screenshot.png" image_ref);
            Alcotest.(check bool) "nested audio keeps its fact and source digest" true
              (contains ~needle:h5_fact_audio audio_reading
               && contains ~needle:(Agent_core.History.stored_of_raw h5_fact_audio).sha256 audio_reading);
            Alcotest.(check bool) "nested document keeps its fact and source digest" true
              (contains ~needle:h5_fact_document document_reading
               && contains ~needle:(Agent_core.History.stored_of_raw h5_fact_document).sha256 document_reading)
          | _ -> Alcotest.fail "projection lost nested readings or their tool-result structure")
       | _ -> Alcotest.fail "projection lost the tool result");
      let projected_input = message ~role:Agent_core.Types.User (Option.get view.attempt_goal_blocks) in
      let canonical_input = message ~role:Agent_core.Types.User goal in
      let suffix = [message [Agent_core.Types.Text "read the attachments"]] in
      let dispatched_checkpoint =
        { projected_checkpoint with messages = projected_checkpoint.messages @ [projected_input] @ suffix } in
      let restored = Attempt_checkpoint.project
        ~projection:view.attempt_replay_prefix_projection
        (Ok { (completed_run_result ()) with checkpoint = Some dispatched_checkpoint }) in
      (match restored.Attempt_checkpoint.turn_result with
       | Ok { Runtime_agent.checkpoint = Some canonical; _ } ->
         Alcotest.(check bool) "checkpoint stores original nested media and current document" true
           (canonical.messages = history @ [canonical_input] @ suffix)
       | Ok _ -> Alcotest.fail "restored checkpoint missing"
       | Error error -> Alcotest.fail (Agent_core.Error.to_string error)));
  with_runtime_config (h5_runtime_with_document_capabilities ~document:true ~multimodal:true)
    (fun () ->
      let runtime = Option.get (Runtime.get_runtime_by_id "media.test_model") in
      let view = Media.admit ~input_source:Masc.Keeper_request_source.(Sessionless Completion_review) ~media_store:test_media_store
        ~project_media:(fun ~needs_projection:_ _ -> Alcotest.fail "capable fallback projected original media")
        ~project_images:(fun ~mode:_ _ -> Alcotest.fail "capable fallback projected original images")
        ~keeper_name:"mixed-capabilities" ~runtime_id:runtime.id
        ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
        ~goal_blocks:(Some goal) ~goal_metadata:[] ~initial_messages:history
        ~agent_core_checkpoint:(Some checkpoint) runtime in
      h5_check_attempt_admitted runtime view;
      Alcotest.(check bool) "next capable candidate receives original goal" true
        (view.attempt_goal_blocks = Some goal);
      Alcotest.(check bool) "next capable candidate receives original nested history" true
        (view.attempt_initial_messages = history && view.attempt_agent_core_checkpoint = Some checkpoint))

(* Request-time H5 uses the same production callback and request builder as a
   later Core round. The reader is controlled; no PDF/STT executable or provider
   is called by these fixtures. The input remains canonical Stored history. *)
let h5_request_result ?(first_atom = 0) ?to_wire ~runtime ~project messages =
  let module Window = Runtime_model_input_tail_window in
  let config = Llm_provider.Provider_config.make
      ~kind:Llm_provider.Provider_config.OpenAI_compat
      ~model_id:"media-test" ~base_url:"http://127.0.0.1:1"
      ~model_capabilities_override:(Runtime_agent.input_capabilities_of_runtime runtime) () in
  let digest = match Window.atom_opening_digest messages first_atom with
    | Some digest -> digest
    | None -> Alcotest.fail "request fixture must select an existing atom" in
  let to_wire = match to_wire with
    | Some convert -> convert
    | None -> Agent_core.History.to_wire_message test_media_store in
  Keeper_turn_driver_try_provider.For_testing.request_view
    ~provider_config:config
    ~measure_message_bytes:(fun message -> String.length
      (Yojson.Safe.to_string (Agent_core.Checkpoint.message_to_json message)))
    ~measure_wire_bytes:(Masc.Keeper_model_input_wire_bytes.measurer ~config)
    ~front:(Some { Masc.Keeper_carried_front.first_atom
      ; front = Model_input_front.At_atom digest; source = Masc.Keeper_carried_front.Ledger })
    ~accepted:None ~history_digest_at:(Window.atom_opening_digest messages)
    ~current_turn_results:Keeper_carried_range.Current_turn_verbatim ~base_path:""
    ~turn_boundary:(Masc.Keeper_carried_front.Turn_boundary { end_atom = 0 })
    ~materialize:(fun ~pending:_ _ -> Alcotest.fail "verbatim request unexpectedly materialized demotion")
    ~prepare_request_media:project ~to_wire messages

let h5_request_ok = function
  | Ok view -> view
  | Error error -> Alcotest.fail (Agent_core.Error.to_string error)

let h5_request_projection ~runtime ~prepare_media =
  let base_path = h5_fresh_dir () in
  Media.prepare_request ~eager_images:[]
    ~on_prepared:(fun ~required:_ ~projected:_ -> ()) ~prepare_media
    ~project_images:(Masc.Keeper_vision_ingest.fallback_projector
      ~base_path ~media_store:test_media_store ~keeper_name:"request-media" ()) runtime

let rec h5_nested_texts blocks =
  List.concat_map (function
    | Agent_core.Types.Text text -> [text]
    | Agent_core.Types.ToolResult {content_blocks = Some blocks; _} -> h5_nested_texts blocks
    | _ -> []) blocks

let h5_request_text (messages : Agent_core.Types.message list) =
  List.concat_map (fun (message : Agent_core.Types.message) -> h5_nested_texts message.content) messages
  |> String.concat "\n"

let h5_request_transmitted (view : Keeper_request_view.request_view) =
  match view.transmitted with
  | Ok messages -> messages
  | Error error -> Alcotest.fail
      (Llm_provider.Reasoning_history_projection.error_to_string error)

let h5_required messages =
  Runtime_agent.For_testing.required_modalities_for_run_with_checkpoint
    ~checkpoint_messages:[] ~initial_messages:messages ~goal_blocks:[]

let test_h5_request_selected_and_new_tool_media_preserve_canonical_history () =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let previous_pool = Domain_pool_ref.get () in
  Eio.Switch.on_release sw (fun () -> match previous_pool with
    | Some pool -> Domain_pool_ref.set pool
    | None -> Domain_pool_ref.clear_for_tests ());
  Domain_pool_ref.set (Domain_pool.create ~sw ~domain_count:1 env#domain_mgr);
  let owner_domain = Domain.self () in
  Alcotest.(check bool) "CPU preview really uses another domain" true
    (Keeper_turn_driver_try_provider.For_testing.offload_model_input_cpu Domain.self <> owner_domain);
  with_runtime_config runtime_toml_media_lane_with_global_outside (fun () ->
    let runtime = Option.get (Runtime.get_runtime_by_id "primary.text_model") in
    let reads = ref [] in
    let prepare_media = h5_preparer ~read:(fun ~kind:_ ~media_type:_ ~bytes ->
      Alcotest.(check bool) "reader remains on the owning Eio domain" true
        (Domain.self () = owner_domain);
      Eio.Fiber.yield ();
      reads := bytes :: !reads;
      Ok ("read: " ^ bytes)) () in
    let dropped = message ~role:Agent_core.Types.User
      [Agent_core.Types.document_block ~media_type:"application/pdf"
        ~source:(stored_source ~media_type:"application/pdf" "discarded-document")] in
    let selected = { (message ~role:Agent_core.Types.User [h5_document_block ()]) with
      name = Some "request-owner"; metadata = ["source", `String "selected"] } in
    let use = message [Agent_core.Types.ToolUse
      {id = "media-tool"; name = "read_media"; input = `Assoc []}] in
    let appended = { (message ~role:Agent_core.Types.Tool
      [h5_nested_media [h5_audio_block (); h5_nested_media [h5_document_block ()]]]) with
      tool_call_id = Some "media-tool"; metadata = ["source", `String "new-tool-result"] } in
    let before_tool = [dropped; message [Agent_core.Types.Text "earlier answer"]; selected; use] in
    let canonical = before_tool @ [appended] in
    let saved = { (checkpoint_with_session_id "request-media") with messages = canonical } in
    let checkpoint_json = Agent_core.Checkpoint.to_json saved in
    let project = h5_request_projection ~runtime ~prepare_media in
    ignore (h5_request_result ~first_atom:2 ~runtime ~project before_tool |> h5_request_ok);
    Alcotest.(check (list string)) "only selected document is read before the tool result"
      [h5_fact_document] !reads;
    let view = h5_request_result ~first_atom:2 ~runtime ~project canonical |> h5_request_ok in
    Alcotest.(check (list string)) "new audio is read once; old and dropped documents are not reread"
      [h5_fact_audio; h5_fact_document] !reads;
    Alcotest.(check bool) "canonical selected messages keep Stored blocks" true
      (List.mem selected view.carried && List.mem appended view.carried);
    let shape messages = List.map (fun (m : Agent_core.Types.message) -> {m with content = []}) messages in
    Alcotest.(check bool) "projection keeps every message occurrence and its envelope" true
      (shape view.carried = shape view.projected_carried);
    (match (List.hd (List.rev view.projected_carried)).content with
     | [Agent_core.Types.ToolResult outer] ->
       Alcotest.(check string) "outer ID" "media-tool" outer.tool_use_id;
       Alcotest.(check string) "original tool text" "original tool answer" outer.content;
       Alcotest.(check bool) "tool outcome and JSON preserved" true
         (outer.outcome = Agent_core.Types.Tool_succeeded
          && outer.json = Some (`Assoc ["artifact", `String "media-artifact"]));
       (match outer.content_blocks with
        | Some [Agent_core.Types.Text audio;
            Agent_core.Types.ToolResult { content_blocks = Some [Agent_core.Types.Text document]; _ }] ->
          Alcotest.(check bool) "nested audio reading reaches request" true (contains ~needle:h5_fact_audio audio);
          Alcotest.(check bool) "nested PDF reading reaches request" true (contains ~needle:h5_fact_document document)
        | _ -> Alcotest.fail "nested request media did not become readings")
     | _ -> Alcotest.fail "request projection removed tool-result structure");
    Alcotest.(check (list string)) "selected dispatch contains no unsupported media" []
      (h5_required view.projected_carried);
    let transmitted = h5_request_transmitted view in
    Alcotest.(check bool) "dialect sees both readings" true
      (contains ~needle:h5_fact_audio (h5_request_text transmitted)
       && contains ~needle:h5_fact_document (h5_request_text transmitted));
    let resolved = Agent_core.History.to_wire_messages test_media_store view.projected_carried
      |> Result.map_error (fun error -> Agent_core.Error.Media error) in
    Alcotest.(check bool) "wire uses the same projected message value" true
      (resolved = Ok view.carried_wire);
    Alcotest.(check bool) "request did not rewrite canonical checkpoint bytes" true
      (checkpoint_json = Agent_core.Checkpoint.to_json saved);
    let rec media_at reversed_path blocks =
      List.mapi (fun index (block : Agent_core.Types.content_block) ->
        let reversed_path = index :: reversed_path in
        match block with
        | Agent_core.Types.Image _ | Document _ | Audio _ ->
          [List.rev reversed_path, block]
        | ToolResult {content_blocks = Some nested; _} -> media_at reversed_path nested
        | Text _ | Thinking _ | ReasoningDetails _ | RedactedThinking _ | ToolUse _
        | ToolReference _ | ToolResult {content_blocks = None; _} -> []) blocks
      |> List.concat in
    let media_by_message messages =
      List.map (fun (message : Agent_core.Types.message) -> media_at [] message.content) messages in
    match Agent_core.Checkpoint.of_json checkpoint_json with
    | Ok restored ->
      (* History does not persist the parsed ToolResult.json field. Compare
         the durable document, then independently keep every envelope and
         typed media source at its original message and nested block path. *)
      Alcotest.(check bool) "checkpoint codec keeps the exact durable document" true
        (Agent_core.Checkpoint.to_json restored = checkpoint_json);
      Alcotest.(check bool) "checkpoint codec keeps every message envelope" true
        (shape restored.messages = shape canonical);
      Alcotest.(check bool) "checkpoint codec retains original selected and appended media" true
        (media_by_message restored.messages = media_by_message canonical)
    | Error error -> Alcotest.fail (Agent_core.Error.to_string error))

let test_h5_request_recomputes_mixed_bundle_and_reuses_reading () =
  with_runtime_config (h5_runtime_with_document_capabilities ~document:true ~multimodal:false)
    (fun () ->
      let frozen = Option.get (Runtime.get_runtime_by_id "media.test_model") in
      let calls = ref 0 in
      let prepare_media = h5_preparer ~read:(h5_reader_counting calls ~answer:(Ok h5_fact_document)) () in
      let project = h5_request_projection ~runtime:frozen ~prepare_media in
      let to_wire = Keeper_turn_driver_try_provider.For_testing.memoize_wire_message test_media_store in
      let document = message ~role:Agent_core.Types.User [h5_document_block ()] in
      let original = [document] in
      let native = h5_request_result ~runtime:frozen ~project ~to_wire original |> h5_request_ok in
      Alcotest.(check int) "native document starts no reader" 0 !calls;
      Alcotest.(check bool) "native document retained in request" true (native.projected_carried = original);
      let mixed = original @ [message ~role:Agent_core.Types.Tool [h5_nested_media [synthetic_image ()]]] in
      let first = h5_request_result ~runtime:frozen ~project ~to_wire mixed |> h5_request_ok in
      let retry = h5_request_result ~runtime:frozen ~project ~to_wire mixed |> h5_request_ok in
      Alcotest.(check int) "same walk reads document once across repeated requests" 1 !calls;
      Alcotest.(check (list string)) "new image forces complete mixed bundle into text" []
        (h5_required first.projected_carried);
      Alcotest.(check bool) "old native wire cache cannot bypass the reading" true
        (match (List.hd first.carried_wire).content with
         | [Llm_provider.Types.Text reading] -> contains ~needle:h5_fact_document reading
         | _ -> false);
      Alcotest.(check bool) "retry keeps identical projected wire" true
        (retry.carried_wire = first.carried_wire);
      let native_again = h5_request_result ~runtime:frozen ~project ~to_wire original |> h5_request_ok in
      Alcotest.(check bool) "request without image can use native document again" true
        (native_again.projected_carried = original && native_again.carried_wire = native.carried_wire);
      with_runtime_config (h5_runtime_with_document_capabilities ~document:true ~multimodal:true)
        (fun () ->
          let capable = Option.get (Runtime.get_runtime_by_id "media.test_model") in
          let old = h5_request_result ~runtime:frozen ~project ~to_wire mixed |> h5_request_ok in
          Alcotest.(check (list string)) "runtime reload cannot change an admitted request callback" []
            (h5_required old.projected_carried);
          let next_project = h5_request_projection ~runtime:capable
            ~prepare_media:(fun ~needs_projection:_ _ -> Alcotest.fail "capable runtime read canonical media") in
          let next = h5_request_result ~runtime:capable ~project:next_project ~to_wire mixed |> h5_request_ok in
          Alcotest.(check bool) "next capable candidate receives original media" true
            (next.projected_carried = mixed && next.carried = mixed)))

let test_h5_request_preserves_typed_projection_and_store_failures () =
  with_runtime_config runtime_toml_media_lane_with_global_outside (fun () ->
    let runtime = Option.get (Runtime.get_runtime_by_id "primary.text_model") in
    let source = [message ~role:Agent_core.Types.User [h5_document_block ()]] in
    let refusal = Agent_core.Error.Config
      (Agent_core.Error.InvalidConfig {field = "request-media"; detail = "refused by owner"}) in
    let resolutions = ref 0 in
    let to_wire message = incr resolutions; Agent_core.History.to_wire_message test_media_store message in
    (match h5_request_result ~runtime ~project:(fun _ -> Error refusal) ~to_wire source with
     | Error actual -> Alcotest.(check bool) "callback failure is not relabelled as missing media" true (actual == refusal)
     | Ok _ -> Alcotest.fail "request admitted after typed projection refusal");
    Alcotest.(check int) "refusal resolves no wire media" 0 !resolutions;
    let missing = Agent_core.History.stored_of_raw "request-missing-bytes" in
    let source = [message ~role:Agent_core.Types.User
      [Agent_core.Types.Document {media_type = "application/pdf"; source = Agent_core.Types.Stored missing}]] in
    match h5_request_result ~runtime ~project:(fun _ -> Ok (fun messages -> Ok messages)) source with
    | Error (Agent_core.Error.Media (Agent_core.History.Missing_bytes actual)) ->
      Alcotest.(check bool) "store error retains missing attachment identity" true (actual = missing)
    | Error error -> Alcotest.failf "unexpected request error: %s" (Agent_core.Error.to_string error)
    | Ok _ -> Alcotest.fail "request admitted unavailable native bytes")

let test_h5_request_missing_bytes_remain_explicit_without_a_reader_call () =
  with_runtime_config runtime_toml_media_lane_with_global_outside (fun () ->
    let runtime = Option.get (Runtime.get_runtime_by_id "primary.text_model") in
    let missing = Agent_core.History.stored_of_raw "request-unavailable-pdf" in
    let canonical = [message ~role:Agent_core.Types.Tool
      [h5_nested_media [Agent_core.Types.Document {media_type = "application/pdf"; source = Agent_core.Types.Stored missing}]]] in
    let project = h5_request_projection ~runtime
      ~prepare_media:(h5_preparer ~read:h5_reader_forbidden ()) in
    let view = h5_request_result ~runtime ~project canonical |> h5_request_ok in
    let text = h5_request_text (h5_request_transmitted view) in
    Alcotest.(check bool) "missing attachment has explicit unavailable status and digest" true
      (contains ~needle:"status=unavailable" text && contains ~needle:missing.sha256 text);
    Alcotest.(check bool) "canonical missing reference remains available for later recovery" true
      (view.carried = canonical))

let test_h5_request_keeps_reasoning_provenance_refusal () =
  with_runtime_config runtime_toml_media_lane_with_global_outside (fun () ->
    let runtime = Option.get (Runtime.get_runtime_by_id "primary.text_model") in
    let module Replay = Llm_provider.Reasoning_replay_contract in
    let provenance = match Agent_core.Types.Reasoning_source.create
      ~provider_kind:Llm_provider.Provider_config.OpenAI_compat
      ~provider_instance:(Agent_core.Types.Reasoning_source.provider_instance
        ~base_url:"http://127.0.0.1:1" ~request_path:"/v1/chat/completions")
      ~canonical_model_id:"media-test"
      ~replay_contract:{ Replay.replay_policy = Replay.No_replay
        ; streaming = Replay.No_streaming_reasoning
        ; output_wire = Replay.No_output_control; content_carrier = Canonical_blocks } with
      | Ok source -> source
      | Error detail -> Alcotest.fail detail in
    let malformed = { (message ~role:Agent_core.Types.User [h5_document_block ()]) with
      metadata = Agent_core.Types.Reasoning_source.metadata provenance } in
    let calls = ref 0 in
    let project = h5_request_projection ~runtime
      ~prepare_media:(h5_preparer ~read:(h5_reader_counting calls ~answer:(Ok h5_fact_document)) ()) in
    let view = h5_request_result ~runtime ~project [malformed] |> h5_request_ok in
    Alcotest.(check int) "request media was read before dialect inspection" 1 !calls;
    Alcotest.(check bool) "declined request retains projected reading and original provenance" true
      (contains ~needle:h5_fact_document (h5_request_text view.projected_carried)
       && (List.hd view.projected_carried).metadata = malformed.metadata
       && view.carried = [malformed]);
    match view.transmitted with
    | Error (Llm_provider.Reasoning_history_projection.Reasoning_source_on_non_assistant
        {message_index = 0; _}) -> ()
    | Error error -> Alcotest.failf "wrong typed provenance refusal: %s"
        (Llm_provider.Reasoning_history_projection.error_to_string error)
    | Ok _ -> Alcotest.fail "media projection bypassed malformed reasoning provenance")

let test_h5_selected_owned_readings_are_prepared_at_each_request_boundary () =
  with_runtime_config runtime_toml_media_lane_with_global_outside (fun () ->
    let module Reading = Masc.Keeper_media_reading in
    let runtime = Option.get (Runtime.get_runtime_by_id "primary.text_model") in
    let calls = ref [] in
    let outcome = ref (Reading.Unavailable (Reading.External_failed Reading.Reader_not_started)) in
    let source_reader ~kind:_ ~media_type:_ (source : Agent_core.History.stored) =
      calls := source.sha256 :: !calls;
      Reading.Owned !outcome in
    let doc bytes = Agent_core.Types.document_block ~media_type:"application/pdf"
        ~source:(stored_source ~media_type:"application/pdf" bytes) in
    let dropped = message ~role:Agent_core.Types.User [doc "dropped-owned"] in
    let selected = message ~role:Agent_core.Types.User [doc "selected-owned"] in
    let initial = [dropped; message [Agent_core.Types.Text "older answer"]; selected] in
    let checkpoint = { (checkpoint_with_session_id "owned-selected") with messages = initial } in
    let goal = [doc "selected-owned"] in
    let admitted = Media.admit
      ~input_source:(Masc.Keeper_request_source.Keeper_history {trace_id="owned-selected"})
      ~project_media:(fun ~needs_projection:_ _ -> Alcotest.fail "fresh Core input read media before selection")
      ~media_store:test_media_store
      ~project_images:(fun ~mode:_ _ -> Alcotest.fail "fresh Core input projected images before selection")
      ~keeper_name:"owned-selected" ~emit_runtime_manifest:(emit_manifest_collector (ref []))
      ~goal_blocks:(Some goal) ~goal_metadata:[] ~initial_messages:initial
      ~agent_core_checkpoint:(Some checkpoint) ~runtime_id:"primary.text_model" runtime in
    Alcotest.(check bool) "fresh Core admission preserves stored goal, history and checkpoint"
      true (admitted.attempt_goal_blocks = Some goal
        && admitted.attempt_initial_messages = initial
        && admitted.attempt_agent_core_checkpoint = Some checkpoint);
    Alcotest.(check int) "admission starts no declared reader" 0 (List.length !calls);
    let initial = admitted.attempt_initial_messages
      @ [message ~role:Agent_core.Types.User (Option.get admitted.attempt_goal_blocks)] in
    let project = h5_request_projection ~runtime
      ~prepare_media:(h5_preparer ~source_reader ~read:h5_reader_forbidden ()) in
    let first = h5_request_result ~first_atom:2 ~runtime ~project initial |> h5_request_ok in
    Alcotest.(check (list string)) "owned reader only sees the selected document"
      [(Agent_core.History.stored_of_raw "selected-owned").sha256] !calls;
    Alcotest.(check bool) "selected owner observation reaches the wire view" true
      (contains ~needle:"reader_not_started" (h5_request_text first.projected_carried));
    outcome := Reading.Unavailable (Reading.External_failed Reading.Declarations_unavailable);
    let appended = message ~role:Agent_core.Types.Tool
      [h5_nested_media [doc "new-owned-tool-document"; doc "new-owned-tool-document"]] in
    let next = h5_request_result ~first_atom:2 ~runtime ~project (initial @ [appended]) |> h5_request_ok in
    Alcotest.(check (list string)) "new request observes old owner once and prepares new nested identity once"
      [ (Agent_core.History.stored_of_raw "new-owned-tool-document").sha256
      ; (Agent_core.History.stored_of_raw "selected-owned").sha256
      ; (Agent_core.History.stored_of_raw "selected-owned").sha256 ] !calls;
    Alcotest.(check bool) "new request receives the new owner observation" true
      (contains ~needle:"reader_declarations_unavailable" (h5_request_text next.projected_carried));
    Alcotest.(check bool) "earlier prepared request remains unchanged" true
      (contains ~needle:"reader_not_started" (h5_request_text first.projected_carried));
    Alcotest.(check bool) "canonical attachments stay in the selected history" true
      (List.mem selected next.carried && List.mem appended next.carried))

let test_h5_request_freezes_image_references_before_prefix_comparison () =
  with_runtime_config runtime_toml_media_lane_with_global_outside (fun () ->
    let runtime = Option.get (Runtime.get_runtime_by_id "primary.text_model") in
    let image_calls = ref 0 in
    let observations = ref 0 in
    let images = [message ~role:Agent_core.Types.Tool
      [h5_nested_media [synthetic_image (); synthetic_image ()]]] in
    let prepare = Media.prepare_request ~eager_images:[]
      ~on_prepared:(fun ~required:_ ~projected:_ -> incr observations)
      ~prepare_media:(h5_preparer ~read:h5_reader_forbidden ())
      ~project_images:(fun ~mode blocks ->
        Alcotest.(check bool) "image preparation is store-only" true
          (mode = Masc.Keeper_vision_ingest.Store_only);
        incr image_calls;
        { Masc.Keeper_vision_ingest.blocks =
            List.map (fun _ -> Agent_core.Types.Text "captured image reference") blocks
        ; delegated_images = List.length blocks }) runtime in
    let project = match prepare images with
      | Ok project -> project
      | Error error -> Alcotest.fail (Agent_core.Error.to_string error) in
    Alcotest.(check int) "duplicate selected image is captured once during preparation" 1 !image_calls;
    let first = project images in
    Alcotest.(check bool) "repeated prefix view reuses exact image output" true
      (first = project images);
    Alcotest.(check int) "prefix comparison performs no additional image operation" 1 !image_calls;
    Alcotest.(check int) "preparation is observed once, not for each prefix comparison" 1 !observations;
    let changed = [message ~role:Agent_core.Types.Tool [h5_nested_media
      [Agent_core.Types.Image {media_type="image/png";
        source=Agent_core.Types.Url "https://example.invalid/not-prepared.png"}]]] in
    (match project changed with
     | Error (Agent_core.Error.Config (Agent_core.Error.InvalidConfig {field; _})) ->
       Alcotest.(check string) "new image has a typed preparation failure" "media.prepared_projection" field
     | Error error -> Alcotest.fail (Agent_core.Error.to_string error)
     | Ok _ -> Alcotest.fail "comparison admitted an image outside the selected preparation");
    Alcotest.(check int) "unprepared image starts no storage or reader operation" 1 !image_calls)

let test_h5_selected_projection_counts_are_observed_once () =
  with_runtime_config runtime_toml_media_lane_with_global_outside (fun () ->
    let runtime = Option.get (Runtime.get_runtime_by_id "primary.text_model") in
    let calls = ref 0 in
    let observations = ref [] in
    let audio = h5_audio_block () in
    let selected = [message ~role:Agent_core.Types.Tool
      [h5_nested_media [audio; audio; h5_document_block ()]]] in
    let prepare = Media.prepare_request ~eager_images:[]
      ~on_prepared:(fun ~required ~projected ->
        observations := (required, projected) :: !observations)
      ~prepare_media:(h5_preparer
        ~read:(h5_reader_counting calls ~answer:(Error h5_stt_failure)) ())
      ~project_images:(fun ~mode:_ _ -> Alcotest.fail "no selected image to project")
      runtime in
    let project = match prepare selected with
      | Ok project -> project
      | Error error -> Alcotest.fail (Agent_core.Error.to_string error) in
    Alcotest.(check int) "two distinct sources are prepared once each" 2 !calls;
    (match !observations with
     | [required, projected] ->
       Alcotest.(check (list string)) "selection records required modalities"
         ["audio"; "document"] (List.sort String.compare required);
       Alcotest.(check (list (pair string int)))
         "failed readings still project each selected occurrence"
         ["audio", 2; "document", 1] (List.sort Stdlib.compare projected)
     | [] | _ :: _ :: _ -> Alcotest.fail "selection must be observed exactly once");
    let first = match project selected with
      | Ok projected -> projected
      | Error error -> Alcotest.fail (Agent_core.Error.to_string error) in
    Alcotest.(check (list string)) "unavailable markers replace unsupported blocks"
      [] (h5_required first);
    Alcotest.(check bool) "prefix replay uses the captured projections" true
      (project selected = Ok first);
    ignore (project [] : (Agent_core.Types.message list, Agent_core.Error.t) result);
    Alcotest.(check int) "prefix comparisons do not read again" 2 !calls;
    Alcotest.(check int) "prefix comparisons do not emit more observations" 1
      (List.length !observations))

(* A provider document block carries PDF only, so a DOCX is read into text on
   a runtime that declares document input too: in the goal, the history, the
   checkpoint and inside a tool result. The PDF beside it stays a native
   block, and the DOCX does not steer routing. *)
let h5_docx_mime = "application/vnd.openxmlformats-officedocument.wordprocessingml.document"

let h5_docx_block raw =
  Agent_core.Types.document_block ~media_type:h5_docx_mime
    ~source:(stored_source ~media_type:h5_docx_mime raw)

let h5_unread_text_documents messages =
  List.filter_map (fun (message : Agent_core.Types.message) ->
    Runtime_agent.unread_text_document message.content) messages

let rec h5_native_documents blocks =
  List.concat_map (function
    | Agent_core.Types.Document { media_type; _ } -> [media_type]
    | Agent_core.Types.ToolResult { content_blocks = Some nested; _ } -> h5_native_documents nested
    | _ -> []) blocks

let h5_read_bytes ~kind:_ ~media_type:_ ~bytes = Ok bytes

let test_h5_non_pdf_documents_are_read_on_a_document_runtime () =
  with_runtime_config (h5_runtime_with_document_capabilities ~document:true ~multimodal:true)
    (fun () ->
      let runtime = Option.get (Runtime.get_runtime_by_id "media.test_model") in
      let caps = Runtime_agent.input_capabilities_of_runtime runtime in
      Alcotest.(check bool) "fixture takes documents natively" true caps.supports_document_input;
      let goal = [h5_docx_block "goal docx words"; h5_document_block ()] in
      let history = [message ~role:Agent_core.Types.Tool
        [h5_nested_media [h5_docx_block "tool docx words"]]] in
      let checkpoint =
        { (checkpoint_with_session_id "docx-on-document-runtime") with messages = history } in
      Alcotest.(check (list string)) "a DOCX asks no input modality" [] (h5_required history);
      Alcotest.(check int) "a DOCX turn has no media walk" 0
        (List.length (Runtime_agent.media_walk ~candidates:[runtime] ~initial_messages:history []));
      (match Runtime_agent.For_testing.validate_content_blocks_for_run_against_capabilities_with_checkpoint
         ~provider_label:runtime.Runtime_instance.id caps
         ~checkpoint_messages:[] ~initial_messages:history ~goal_blocks:[] with
       | Error _ -> ()
       | Ok () -> Alcotest.fail "the capability gate admitted an unread DOCX");
      let view = Media.admit
        ~input_source:Masc.Keeper_request_source.(Sessionless Completion_review)
        ~project_media:(h5_projector ~read:h5_read_bytes ())
        ~media_store:test_media_store
        ~project_images:(fun ~mode:_ _ -> Alcotest.fail "no image to project")
        ~keeper_name:"docx-on-document-runtime"
        ~emit_runtime_manifest:(emit_manifest_collector (ref []))
        ~goal_blocks:(Some goal) ~goal_metadata:[] ~initial_messages:history
        ~agent_core_checkpoint:(Some checkpoint) ~runtime_id:runtime.Runtime_instance.id runtime in
      let goal_blocks = Option.value view.attempt_goal_blocks ~default:[] in
      let checkpoint_messages = match view.attempt_agent_core_checkpoint with
        | Some checkpoint -> checkpoint.Agent_core.Checkpoint.messages
        | None -> Alcotest.fail "the checkpoint must stay present" in
      List.iter (fun (surface, messages) ->
          Alcotest.(check (list string)) (surface ^ ": no DOCX block remains") []
            (h5_unread_text_documents messages))
        [ "goal", [message ~role:Agent_core.Types.User goal_blocks]
        ; "history", view.attempt_initial_messages
        ; "checkpoint", checkpoint_messages ];
      Alcotest.(check (list string)) "the PDF stays a native block" ["application/pdf"]
        (h5_native_documents goal_blocks);
      Alcotest.(check bool) "the goal DOCX is read" true
        (contains ~needle:"goal docx words" (h5_text_of_blocks goal_blocks));
      Alcotest.(check bool) "the DOCX inside the tool result is read" true
        (contains ~needle:"tool docx words" (h5_request_text view.attempt_initial_messages));
      h5_check_attempt_admitted runtime view;
      Alcotest.(check int) "canonical history keeps its DOCX" 1
        (List.length (h5_unread_text_documents history)))

let test_h5_request_reads_non_pdf_documents_on_a_document_runtime () =
  with_runtime_config (h5_runtime_with_document_capabilities ~document:true ~multimodal:true)
    (fun () ->
      let runtime = Option.get (Runtime.get_runtime_by_id "media.test_model") in
      let observations = ref [] in
      let selected =
        [ message ~role:Agent_core.Types.User [h5_document_block ()]
        ; message ~role:Agent_core.Types.Tool [h5_nested_media [h5_docx_block "request docx words"]] ] in
      let prepare = Media.prepare_request ~eager_images:[]
        ~on_prepared:(fun ~required ~projected ->
          observations := (required, projected) :: !observations)
        ~prepare_media:(h5_preparer ~read:h5_read_bytes ())
        ~project_images:(fun ~mode:_ _ -> Alcotest.fail "no image to project") runtime in
      let project = match prepare selected with
        | Ok project -> project
        | Error error -> Alcotest.fail (Agent_core.Error.to_string error) in
      let projected = match project selected with
        | Ok messages -> messages
        | Error error -> Alcotest.fail (Agent_core.Error.to_string error) in
      Alcotest.(check (list string)) "no DOCX block reaches the request" []
        (h5_unread_text_documents projected);
      Alcotest.(check bool) "the DOCX is read into the request" true
        (contains ~needle:"request docx words" (h5_request_text projected));
      Alcotest.(check (list string)) "the PDF stays a native block" ["application/pdf"]
        (List.concat_map (fun (message : Agent_core.Types.message) ->
           h5_native_documents message.content) projected);
      match !observations with
      | [required, counts] ->
        Alcotest.(check (list string)) "the runtime takes the rest, so nothing else is required"
          [] required;
        Alcotest.(check (list (pair string int))) "one document is read" ["document", 1] counts
      | [] | _ :: _ :: _ -> Alcotest.fail "preparation must be observed once")

let test_h5_selected_goal_image_shares_one_captured_reading () =
  let base_path = h5_fresh_dir () in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) (fun () ->
    with_runtime_config runtime_toml_media_lane_with_global_outside (fun () ->
      let runtime = Option.get (Runtime.get_runtime_by_id "primary.text_model") in
      let goal_image = Agent_core.Types.Image { media_type="image/png";
        source=stored_source ~media_type:"image/png" "\x89PNG\r\n\x1a\ncurrent goal image fixture bytes" } in
      let other_image = Agent_core.Types.Image { media_type="image/png";
        source=stored_source ~media_type:"image/png" "\x89PNG\r\n\x1a\nanother retained image" } in
      let history = message ~role:Agent_core.Types.User [goal_image; other_image] in
      let goal = message ~role:Agent_core.Types.User [goal_image] in
      let calls = ref 0 in
      let prepare = Media.prepare_request ~eager_images:[goal_image]
        ~on_prepared:(fun ~required:_ ~projected:_ -> ())
        ~prepare_media:(h5_preparer ~read:h5_reader_forbidden ())
        ~project_images:(Masc.Keeper_vision_ingest.For_testing.fallback_projector
          ~base_path ~media_store:test_media_store ~keeper_name:"selected-goal-image"
          ~read:(fun ~exclude_runtime_ids:_ ~media_type:_ ~bytes:_ ->
            incr calls; Some (Ok "captured goal image description")) ()) runtime in
      let project = match prepare [history; goal] with
        | Ok project -> project
        | Error error -> Alcotest.fail (Agent_core.Error.to_string error) in
      let projected = match project [history; goal] with
        | Ok projected -> projected
        | Error error -> Alcotest.fail (Agent_core.Error.to_string error) in
      Alcotest.(check int) "same goal source in history and goal invokes vision once" 1 !calls;
      (match projected with
       | [{content=[Agent_core.Types.Text historical; Agent_core.Types.Text other]; _};
          {content=[Agent_core.Types.Text current]; _}] ->
         Alcotest.(check string) "same image source shares the prepared reading" current historical;
         Alcotest.(check bool) "current goal image remains eagerly described" true
           (contains ~needle:"captured goal image description" current);
         Alcotest.(check bool) "different historical image stays unread" true
           (not (contains ~needle:"captured goal image description" other))
       | _ -> Alcotest.fail "selected image projection changed message structure");
      Alcotest.(check bool) "repeated prefix check keeps the same image bytes" true
        (project [history; goal] = Ok projected);
      Alcotest.(check int) "prefix reconstruction performs no vision call" 1 !calls))

(* Per-attempt image projection: one image turn projected for the text-only
   candidate retains image references in the goal and the history and records
   delegation against that runtime; projected for the vision candidate it is
   untouched and records nothing. The view is a property of the runtime being
   dispatched, not of the lane head. *)
let test_attempt_input_is_projected_per_runtime () =
  with_runtime_config runtime_toml_media_lane_with_global_outside (fun () ->
    let runtime id =
      match Runtime.get_runtime_by_id id with
      | Some runtime -> runtime
      | None -> Alcotest.failf "missing runtime %s" id
    in
    let image = synthetic_image () in
    let history =
      [ message
          ~role:Agent_core.Types.User
          [ Agent_core.Types.Text "earlier image turn"; image ]
      ]
    in
    let project_images =
      Masc.Keeper_vision_ingest.fallback_projector ~media_store:test_media_store
        ~keeper_name:"per-attempt-projection" ()
    in
    let project runtime_id =
      let events = ref [] in
      let projected =
        Media.admit ~input_source:Masc.Keeper_request_source.(Sessionless Completion_review) ~media_store:test_media_store
          ~project_images
          ~keeper_name:"per-attempt-projection"
          ~emit_runtime_manifest:(emit_manifest_collector events)
          ~goal_blocks:(Some [ Agent_core.Types.Text "describe"; image ]) ~goal_metadata:[]
          ~initial_messages:history
          ~agent_core_checkpoint:None
          ~runtime_id
          (runtime runtime_id)
      in
      projected, List.rev !events
    in
    let text_view, text_events = project "primary.text_model" in
    (match text_view.Media.attempt_goal_blocks with
     | None -> Alcotest.fail "the degraded goal must stay present"
     | Some blocks ->
       Alcotest.(check int)
         "text-only goal loses the image"
         0
         (image_count_in_blocks blocks);
       Alcotest.(check bool)
         "the unread URL remains in the provider input"
         true
         (List.exists
            (function
              | Agent_core.Types.Text text ->
                contains ~needle:"https://example.invalid/screenshot.png" text
              | _ -> false)
            blocks);
       Alcotest.(check int)
         "text-only goal retains the image reference alongside the text"
         2
         (List.length blocks));
    Alcotest.(check int)
      "text-only history loses the image"
      0
      (image_count_in_messages text_view.Media.attempt_initial_messages);
    (match text_events with
     | [ (Runtime_manifest.Runtime_routed, Some "delegated", Some decision) ] ->
       Alcotest.(check string)
         "the delegation names the text-only runtime"
         "primary.text_model"
         (string_member "runtime_id" decision)
     | events ->
       Alcotest.failf "expected one delegated row, got %d" (List.length events));
    let vision_view, vision_events = project "lanevision.vision_model" in
    (match vision_view.Media.attempt_goal_blocks with
     | None -> Alcotest.fail "the vision goal must stay present"
     | Some blocks ->
       Alcotest.(check int)
         "vision goal keeps the image"
         1
         (image_count_in_blocks blocks);
       Alcotest.(check int) "vision goal is untouched" 2 (List.length blocks));
    Alcotest.(check int)
      "vision history keeps the image"
      1
      (image_count_in_messages vision_view.Media.attempt_initial_messages);
    Alcotest.(check int)
      "the vision projection records nothing"
      0
      (List.length vision_events))

let json_testable = Alcotest.testable Yojson.Safe.pp Yojson.Safe.equal

(* The per-candidate projection writes two media rows besides the degrade, and
   each keeps the field that tells it apart in the public view dashboards read.
   [delegated] is written by any image turn on a text-only candidate.
   [degrade_unavailable] is written only when the scan required media that
   neither the image projection nor the strip removed, so the projector here
   rewrites the image and reports no delegation: the disagreement that row is
   there to report. *)
let test_media_rows_keep_their_fields_in_the_public_view () =
  with_runtime_config runtime_toml_media_lane_with_global_outside (fun () ->
    let runtime_id = "primary.text_model" in
    let runtime =
      match Runtime.get_runtime_by_id runtime_id with
      | Some runtime -> runtime
      | None -> Alcotest.failf "missing runtime %s" runtime_id
    in
    let goal = [ Agent_core.Types.Text "describe"; synthetic_image () ] in
    let public_row ?project_media ~status ~project_images goal_blocks =
      let events = ref [] in
      ignore
        (Media.admit ~input_source:Masc.Keeper_request_source.(Sessionless Completion_review) ~media_store:test_media_store
           ?project_media ~project_images
           ~keeper_name:"media-row-public-view"
           ~emit_runtime_manifest:(emit_manifest_collector events)
           ~goal_blocks:(Some goal_blocks) ~goal_metadata:[]
           ~initial_messages:[]
           ~agent_core_checkpoint:None
           ~runtime_id
           runtime
         : Media.attempt_input);
      match
        List.find_opt
          (fun (event, row_status, _decision) ->
             event = Runtime_manifest.Runtime_routed && row_status = Some status)
          !events
      with
      | Some (_, _, Some decision) ->
        Runtime_manifest.public_projection_of_decision decision
      | Some (_, _, None) -> Alcotest.failf "the %s row carries no decision" status
      | None -> Alcotest.failf "no %s row was emitted" status
    in
    let delegated =
      public_row
        ~status:"delegated"
        ~project_images:
          (Masc.Keeper_vision_ingest.fallback_projector ~media_store:test_media_store
             ~keeper_name:"media-row-public-view"
             ()) goal
    in
    Alcotest.(check (option json_testable))
      "the delegated row keeps its image count"
      (Some (`Int 1))
      (assoc_member "image_occurrences" delegated);
    let unavailable =
      public_row
        ~status:"degrade_unavailable"
        ~project_images:(fun ~mode:_ blocks ->
          { Masc.Keeper_vision_ingest.blocks =
              List.map
                (function
                  | Agent_core.Types.Image _ -> Agent_core.Types.Text "[image reading]"
                  | block -> block)
                blocks
          ; delegated_images = 0
          }) goal
    in
    Alcotest.(check (option json_testable))
      "the degrade_unavailable row keeps the modality it could not remove"
      (Some (`String "image"))
      (assoc_member "required_modalities" unavailable);
    let dropped =
      public_row ~status:"degraded"
        ~project_images:(fun ~mode:_ blocks -> { Masc.Keeper_vision_ingest.blocks; delegated_images = 0 })
        ~project_media:(fun ~needs_projection:_ blocks -> blocks, [])
        [ synthetic_image (); h5_audio_block (); h5_audio_block () ]
    in
    List.iter (fun (key, expected) ->
      Alcotest.(check (option json_testable)) key (Some expected) (assoc_member key dropped))
      [ "routing_action", `String "media_degraded_to_text"
      ; "routing_reason", `String "no_configured_runtime_accepts_required_media"
      ; "degraded_runtime_id", `String runtime_id
      ; "media_dropped_total", `Int 3
      ; "media_dropped_counts", `String "audio=2,image=1"
      ; "payload_role", `String "operator_evidence"
      ])

let test_image_fallback_checkpoint_keeps_canonical_prefix () =
  with_runtime_config runtime_toml_media_lane_with_global_outside (fun () ->
    let runtime id =
      match Runtime.get_runtime_by_id id with
      | Some value -> value
      | None -> Alcotest.failf "missing runtime %s" id
    in
    let image = synthetic_image () in
    let nested =
      Agent_core.Types.ToolResult
        { tool_use_id = "screenshot"; content = "captured screenshot"
        ; outcome = Agent_core.Types.Tool_succeeded; json = None
        ; content_blocks = Some [ image ] }
    in
    let history = [ message [ nested ] ] in
    let checkpoint =
      { (checkpoint_with_session_id "image-fallback") with messages = history }
    in
    let project_images =
      Masc.Keeper_vision_ingest.fallback_projector ~media_store:test_media_store ~keeper_name:"image-checkpoint" ()
    in
    let project ?(goal_blocks = Some [ image ]) runtime_id =
      Media.admit ~input_source:Masc.Keeper_request_source.(Sessionless Completion_review) ~media_store:test_media_store
        ~project_images ~keeper_name:"image-checkpoint"
        ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
        ~goal_blocks ~goal_metadata:[] ~initial_messages:history
        ~agent_core_checkpoint:(Some checkpoint) ~runtime_id (runtime runtime_id)
    in
    let history_only = project ~goal_blocks:None "primary.text_model" in
    Alcotest.(check bool) "history projection preserves the separate plain goal"
      true (history_only.Media.attempt_goal_blocks = None);
    let text = project "primary.text_model" in
    let dispatch_checkpoint =
      match text.Media.attempt_agent_core_checkpoint with
      | Some value -> value
      | None -> Alcotest.fail "checkpoint disappeared"
    in
    Alcotest.(check (list string)) "nested images became text references" []
      (Runtime_agent.For_testing.required_modalities_for_run_with_checkpoint
         ~checkpoint_messages:dispatch_checkpoint.messages
         ~initial_messages:text.Media.attempt_initial_messages
         ~goal_blocks:(Option.value text.Media.attempt_goal_blocks ~default:[]));
    let suffix = [ message [ Agent_core.Types.Text "answer" ] ] in
    let current_input = Agent_core.Types.user_msg_blocks
        (Option.get text.Media.attempt_goal_blocks) in
    (match Masc.Keeper_replay_prefix.restore_messages
             text.Media.attempt_replay_prefix_projection
             (dispatch_checkpoint.messages @ [ current_input ] @ suffix) with
     | Error error -> Alcotest.fail (Masc.Keeper_replay_prefix.restore_error_to_string error)
     | Ok restored ->
       Alcotest.(check bool) "persisted prefix keeps the original image"
         true (restored = history @ [ Agent_core.Types.user_msg_blocks [ image ] ] @ suffix));
    let vision = project "lanevision.vision_model" in
    Alcotest.(check bool) "a later vision candidate gets the original checkpoint"
      true (vision.Media.attempt_agent_core_checkpoint = Some checkpoint);
    Alcotest.(check bool) "a later vision candidate gets the original goal"
      true (vision.Media.attempt_goal_blocks = Some [ image ]))

let test_current_image_checkpoint_survives_text_fallback () =
  with_runtime_config runtime_toml_media_lane_with_global_outside (fun () ->
    let runtime id = match Runtime.get_runtime_by_id id with
      | Some runtime -> runtime
      | None -> Alcotest.failf "missing runtime %s" id in
    let image = Agent_core.Types.image_block ~media_type:"image/png"
        ~source:((stored_source ~media_type:"image/png" "original current-goal pixels")) in
    let canonical_blocks = [ Agent_core.Types.Text "inspect this"; image ] in
    let history = [ message [ Agent_core.Types.Text "previous turn" ] ] in
    let checkpoint =
      { (checkpoint_with_session_id "current-image-checkpoint") with messages = history } in
    (* Only the semantic-reader boundary is substituted. The driver captures
       the exact current-input boundary and restores the emitted checkpoint. *)
    let project_images ~mode:_ blocks =
      { Masc.Keeper_vision_ingest.blocks =
          List.map (function
            | Agent_core.Types.Image _ -> Agent_core.Types.Text "[image reading: blue circle]"
            | block -> block) blocks
      ; delegated_images = image_count_in_blocks blocks } in
    (* AGENT_CORE stamps the input speaker on the dispatched
       User message. The restored canonical input must carry the same entry,
       or the replay prefix would no longer equal what was persisted. *)
    let goal_metadata =
      Masc.Keeper_input_speaker.metadata
        (Masc.Keeper_input_speaker.Person Masc.Keeper_input_speaker.Owner) in
    let text_view = Media.admit ~input_source:Masc.Keeper_request_source.(Sessionless Completion_review) ~media_store:test_media_store
        ~project_images ~keeper_name:"current-image-checkpoint"
        ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
        ~goal_blocks:(Some canonical_blocks) ~goal_metadata ~initial_messages:history
        ~agent_core_checkpoint:(Some checkpoint)
        ~runtime_id:"primary.text_model" (runtime "primary.text_model") in
    let projected_input = Agent_core.Types.make_message ~metadata:goal_metadata
        ~role:Agent_core.Types.User
        (Option.get text_view.Media.attempt_goal_blocks) in
    let canonical_input = Agent_core.Types.make_message ~metadata:goal_metadata
        ~role:Agent_core.Types.User canonical_blocks in
    let dispatch_prefix =
      (Option.get text_view.Media.attempt_agent_core_checkpoint).messages in
    let suffix =
      [ message [ Agent_core.Types.ToolUse
          { id = "status-call"; name = "status"; input = `Assoc [] } ]
      ; message ~role:Agent_core.Types.Tool
          [ Agent_core.Types.ToolResult
              { tool_use_id = "status-call"; content = "unchanged tool answer"
              ; outcome = Agent_core.Types.Tool_succeeded; json = None
              ; content_blocks = None } ]
      ; message ~role:Agent_core.Types.User [ Agent_core.Types.Text "injected context" ]
      ; message [ Agent_core.Types.Text "The circle is blue." ] ] in
    let provider_checkpoint =
      { checkpoint with messages = dispatch_prefix @ [ projected_input ] @ suffix } in
    let provider_result =
      { (completed_run_result ()) with checkpoint = Some provider_checkpoint } in
    let projection = text_view.Media.attempt_replay_prefix_projection in
    let restored =
      match Attempt_checkpoint.project
              ~projection (Ok provider_result)
            |> fun outcomes -> outcomes.Attempt_checkpoint.turn_result with
      | Ok { Runtime_agent.checkpoint = Some checkpoint; _ } -> checkpoint
      | Ok _ -> Alcotest.fail "successful text fallback lost its checkpoint"
      | Error error -> Alcotest.fail (Agent_core.Error.to_string error) in
    Alcotest.(check bool) "successful text fallback retains current-goal pixels and exact suffix"
      true (restored.messages = history @ [ canonical_input ] @ suffix);
    let sidecar = `Assoc ["original_task",`String "image-fallback-task"] in
    let failed = Attempt_checkpoint.project
      ~checkpoint_after:{provider_checkpoint with working_context=Some sidecar}
      ~projection (Error (retryable_network_error "checkpoint persistence failed")) in
    let failed_checkpoint = failed.Attempt_checkpoint.checkpoint_after |> Option.get in
    Alcotest.(check bool) "failed producer keeps canonical pixels and exact suffix"
      true (failed_checkpoint.messages=restored.messages);
    Alcotest.(check bool) "failed producer keeps its working context"
      true (failed_checkpoint.working_context=Some sidecar);
    let persisted = ref [] in
    let sink = Attempt_checkpoint.canonical_sink
        ~projection
        (fun (snapshot : Agent_core.Agent.checkpoint_snapshot) ->
          persisted := snapshot.checkpoint :: !persisted; Ok ()) in
    let snapshot checkpoint =
      { Agent_core.Agent.stage = Agent_core.Agent.After_tool_results_appended
      ; turn = 1; timestamp = 1.; checkpoint } in
    (match sink (snapshot provider_checkpoint) with
     | Ok () -> () | Error detail -> Alcotest.fail detail);
    Alcotest.(check bool) "mutation-boundary sink also stores canonical current input"
      true ((List.hd !persisted).messages = restored.messages);
    (match sink (snapshot restored) with
     | Ok () -> () | Error detail -> Alcotest.fail detail);
    Alcotest.(check bool) "already-canonical checkpoints remain identical"
      true ((List.hd !persisted).messages = restored.messages);
    let bad_inputs =
      [ suffix
      ; message ~role:Agent_core.Types.User [ Agent_core.Types.Text "different input" ]
        :: projected_input :: suffix
      ; { projected_input with role = Agent_core.Types.Assistant } :: suffix
      ; { projected_input with metadata = [ "unexpected", `Bool true ] } :: suffix ] in
    List.iter (fun bad_suffix ->
      match sink (snapshot { provider_checkpoint with messages = dispatch_prefix @ bad_suffix }) with
      | Error _ -> ()
      | Ok () -> Alcotest.fail "mismatched current input reached checkpoint persistence") bad_inputs;
    Alcotest.(check int) "invalid boundaries never call the persistence sink" 2 (List.length !persisted);
    let reloaded =
      match Agent_core.Checkpoint.of_json (Agent_core.Checkpoint.to_json restored) with
      | Ok checkpoint -> checkpoint
      | Error error -> Alcotest.fail (Agent_core.Error.to_string error) in
    let native_view = Media.admit ~input_source:Masc.Keeper_request_source.(Sessionless Completion_review) ~media_store:test_media_store
        ~project_images ~keeper_name:"current-image-checkpoint"
        ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
        ~goal_blocks:(Some [ Agent_core.Types.Text "inspect the earlier picture again" ]) ~goal_metadata:[]
        ~initial_messages:reloaded.messages ~agent_core_checkpoint:(Some reloaded)
        ~runtime_id:"lanevision.vision_model" (runtime "lanevision.vision_model") in
    Alcotest.(check bool) "fresh native turn recovers the persisted canonical image blocks"
      true (native_view.Media.attempt_initial_messages = history @ [ canonical_input ] @ suffix);
    Alcotest.(check bool) "native checkpoint replay retains original current-input bytes"
      true (native_view.Media.attempt_agent_core_checkpoint = Some reloaded))

(* Drives a two-candidate deferred lane through [run_named] on an image turn
   and records, per dispatched candidate, whether the history the provider
   request was built from still carried the image. Both endpoints refuse the
   connection, so each attempt fails at the wire and the walk moves on; under
   test is the view each candidate was handed before that. The projection
   runs when Agent Core prepares the selected request. Final capability
   validation must admit that projected payload, not reject its canonical
   media before preparation. *)
let run_deferred_lane_with_image ~next_runtime_id ~later_runtime_ids =
  with_runtime_config runtime_toml_media_lane_with_global_outside (fun () ->
    Eio_main.run
    @@ fun env ->
    Eio.Switch.run
    @@ fun sw ->
    Masc_test_deps.init_eio_clock ~sw env;
    let manifests = ref [] in
    let context : Runtime_manifest.turn_context =
      { manifest_keeper_name = "deferred-per-candidate"
      ; manifest_trace_id = "deferred-per-candidate-trace"
      ; manifest_keeper_turn_id = Some 1
      }
    in
    let image = synthetic_image () in
    let history =
      [ message
          ~role:Agent_core.Types.User
          [ Agent_core.Types.Text "earlier image turn"; image ]
      ]
    in
    let current_attempt = ref None in
    let observed = ref [] in
    let rec carries_reference blocks =
      List.exists
        (function
          | Agent_core.Types.Text text ->
            contains ~needle:"[unread image URL:" text
            && contains ~needle:"https://example.invalid/screenshot.png" text
          | Agent_core.Types.ToolResult { content_blocks = Some nested; _ } ->
            carries_reference nested
          | _ -> false)
        blocks
    in
    let deferred_runtime_lane =
      Keeper_turn_driver.For_testing.make_deferred_runtime_lane
        ~assignment_id:"resilient"
        ~failed_runtime_id:"previous.test_model"
        ~next_runtime_id
        ~later_runtime_ids
        ~failure:(retryable_network_error "previous cycle failed")
    in
    let result =
      Keeper_turn_driver.run_named ~input_source:(Masc.Keeper_request_source.Keeper_history { trace_id = "deferred-per-candidate" }) ~raw_trace:None ~walk_owner:Masc.Keeper_walk_owner.One_shot_walk
        ~system_prompt:"You are the runtime failover test Keeper."
        ~runtime_id:"resilient"
        ~keeper_name:"deferred-per-candidate"
        ~base_path:(Filename.get_temp_dir_name ()) ~media_store:(Tool_blob_media_store.of_base_path ~base_path:(Filename.get_temp_dir_name ()))
        ~agent_core_tools:[]
        ~goal:"describe the image"
        ~goal_blocks:[ Agent_core.Types.Text "describe the image"; image ]
        ~initial_messages:history
        ~model_input_projection:(fun messages ->
          observed :=
            ( !current_attempt
            , image_count_in_messages messages > 0
            , List.exists (fun (message : Agent_core.Types.message) ->
                carries_reference message.content) messages ) :: !observed;
          Ok messages)
        ~on_runtime_attempt:(fun attempt ->
          current_attempt := Some attempt.Keeper_turn_driver.runtime_id)
        ~runtime_manifest_context:context
        ~runtime_manifest_append:(fun manifest -> manifests := manifest :: !manifests)
        ~deferred_runtime_lane
        ~sw
        ~net:env#net
        ()
    in
    result, List.rev !observed, !manifests)

let check_deferred_lane_views ~order (result, observed, manifests) =
  let saw_image runtime_id =
    match
      List.filter_map
        (fun (attempt, has_image, _) ->
           match attempt with
           | Some id when String.equal id runtime_id -> Some has_image
           | Some _ | None -> None)
        observed
    with
    | [] -> Alcotest.failf "no provider request was built for %s" runtime_id
    | first :: rest ->
      if List.for_all (Bool.equal first) rest
      then first
      else Alcotest.failf "%s was handed inconsistent views" runtime_id
  in
  let first_seen =
    List.fold_left
      (fun seen (attempt, _, _) ->
         match attempt with
         | Some id when not (List.mem id seen) -> seen @ [ id ]
         | Some _ | None -> seen)
      []
      observed
  in
  Alcotest.(check (list string))
    "requests were built for the candidates in lane order"
    order
    first_seen;
  Alcotest.(check bool)
    "the vision candidate keeps the image"
    true
    (saw_image "lanevision.vision_model");
  Alcotest.(check bool)
    "the text-only candidate receives references instead of image blocks"
    false
    (saw_image "primary.text_model");
  Alcotest.(check bool)
    "real driver includes the surviving image reference in the text request"
    true
    (List.exists
       (fun (runtime_id, _, has_reference) ->
         runtime_id = Some "primary.text_model" && has_reference)
       observed);
  let prepared = routed_rows_with_status "prepared" manifests in
  let text_requests = List.filter (fun (runtime_id, _, _) ->
      runtime_id = Some "primary.text_model") observed in
  Alcotest.(check int) "each selected text request has one preparation observation"
    (List.length text_requests) (List.length prepared);
  List.iter (fun (manifest : Runtime_manifest.t) ->
     let decision =
       Runtime_manifest.public_projection_of_decision manifest.decision
     in
     Alcotest.(check string)
       "preparation names the text-only candidate"
       "primary.text_model"
       (string_member "runtime_id" decision)) prepared;
  match result with
  | Error
      (Agent_core.Error.Config
         (Agent_core.Error.InvalidConfig { field = "multimodal_input"; detail })) ->
    Alcotest.failf
      "a candidate hit the multimodal gate instead of its own degrade: %s"
      detail
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "connection-refused endpoints cannot complete a turn"

(* Order [vision; text-only]: the vision head admits the image, so nothing is
   stripped for it; when it fails over, the text-only tail must receive its own
   degraded view rather than the head's images (which hit the multimodal gate
   #33034 moved the deferred head off). *)
let test_deferred_lane_vision_then_text_projects_per_candidate () =
  run_deferred_lane_with_image
    ~next_runtime_id:"lanevision.vision_model"
    ~later_runtime_ids:[ "primary.text_model" ]
  |> check_deferred_lane_views
       ~order:[ "lanevision.vision_model"; "primary.text_model" ]

(* Order [text-only; vision]: the text-only head is degraded; when it fails
   over, the vision tail must receive the original image, not the head's
   stripped view. *)
let test_deferred_lane_text_then_vision_projects_per_candidate () =
  run_deferred_lane_with_image
    ~next_runtime_id:"primary.text_model"
    ~later_runtime_ids:[ "lanevision.vision_model" ]
  |> check_deferred_lane_views
       ~order:[ "primary.text_model"; "lanevision.vision_model" ]

let checkpoint_lane_keeper = "checkpoint-runtime-compat-keeper"

let run_checkpoint_lane_turn ~history_messages ~on_manifests =
  with_runtime_config runtime_toml_checkpoint_lane (fun () ->
    Eio_main.run
    @@ fun env ->
    Eio.Switch.run
    @@ fun sw ->
    Masc_test_deps.init_eio_clock ~sw env;
    let manifests = ref [] in
    let context : Runtime_manifest.turn_context =
      { manifest_keeper_name = checkpoint_lane_keeper
      ; manifest_trace_id = "checkpoint-runtime-compat-trace"
      ; manifest_keeper_turn_id = Some 1
      }
    in
    let checkpoint =
      { (checkpoint_with_session_id "agent_core-session") with
        messages = history_messages
      }
    in
    match
      Keeper_turn_driver.run_named ~input_source:(Masc.Keeper_request_source.Keeper_history { trace_id = checkpoint_lane_keeper }) ~raw_trace:None ~walk_owner:Masc.Keeper_walk_owner.One_shot_walk
        ~system_prompt:"You are the runtime failover test Keeper."
        ~runtime_id:"checkpoint_lane"
        ~keeper_name:checkpoint_lane_keeper
        ~base_path:(Filename.get_temp_dir_name ()) ~media_store:(Tool_blob_media_store.of_base_path ~base_path:(Filename.get_temp_dir_name ()))
        ~agent_core_tools:[]
        ~goal:"continue the AGENT_CORE turn"
        ~initial_messages:history_messages
        ~agent_core_checkpoint:checkpoint
        ~runtime_manifest_context:context
        ~runtime_manifest_append:(fun manifest -> manifests := manifest :: !manifests)
        ~sw
        ~net:env#net
        ()
    with
    | Ok _ -> Alcotest.fail "the AGENT_CORE fixture endpoint unexpectedly completed"
    | Error
        (Agent_core.Error.Config
           (Agent_core.Error.InvalidConfig { field = "agent_core_checkpoint"; _ })) ->
      Alcotest.fail "the official-client runtime must start without AGENT_CORE resume"
    | Error
        (Agent_core.Error.Config
           (Agent_core.Error.InvalidConfig { field = "initial_messages"; _ })) ->
      Alcotest.fail
        "canonical official-client history must stay representable"
    | Error _ -> on_manifests !manifests)

let test_agent_core_checkpoint_preserves_official_client_history () =
  let history_messages =
    [ message
        ~role:Agent_core.Types.User
        [ Agent_core.Types.Text "prior user turn" ]
    ; message
        [ Agent_core.Types.Thinking
            { content = "prior provider reasoning"; signature = None }
        ; Agent_core.Types.ToolUse
            { id = "prior-tool-call"
            ; name = "prior_tool"
            ; input = `Assoc []
            }
        ]
    ; Agent_core.Types.tool_result_msg
        ~tool_use_id:"prior-tool-call"
        ~content:"prior tool result"
        ()
    ]
  in
  let since_seq = (Log.Ring.bounds ()).total - 1 in
  run_checkpoint_lane_turn ~history_messages ~on_manifests:(fun manifests ->
    let checkpoint_notice =
      Log.Ring.recent ~since_seq ~module_filter:"Keeper" ()
      |> List.find_opt (fun (entry : Log.Ring.entry) ->
             String.starts_with
               ~prefix:(checkpoint_lane_keeper ^ ": official-client runtime codex.codex resolves start-or-resume")
               entry.message)
    in
    (match checkpoint_notice with
     | None -> Alcotest.fail "the official-client checkpoint decision was not logged"
     | Some entry ->
       Alcotest.(check (option string))
         "official-client checkpoint decision has a structured Keeper identity"
         (Some checkpoint_lane_keeper)
         entry.keeper_name);
    (match routed_rows_with_status "fresh_session" manifests with
     | [] -> ()
     | _ :: _ ->
       Alcotest.fail "the retired fresh_session manifest row must not reappear");
    (match routed_rows_with_status "checkpoint_not_replayed" manifests with
     | [ manifest ] ->
       let decision =
         Runtime_manifest.public_projection_of_decision manifest.decision
       in
       Alcotest.(check string)
         "checkpoint routing action"
         "official_client_checkpoint_not_replayed"
         (string_member "routing_action" decision);
       Alcotest.(check string)
         "checkpoint routing reason"
         "official_client_session_store_owns_resume"
         (string_member "routing_reason" decision)
     | [] ->
       Alcotest.fail "checkpoint_not_replayed manifest row was not observable"
     | _ :: _ :: _ ->
       Alcotest.fail "expected exactly one checkpoint_not_replayed row");
    ())

let test_text_official_client_history_stays_admissible () =
  let history_messages =
    [ message
        ~role:Agent_core.Types.User
        [ Agent_core.Types.Text "prior user turn" ]
    ; message [ Agent_core.Types.Text "prior assistant reply" ]
    ]
  in
  run_checkpoint_lane_turn ~history_messages ~on_manifests:(fun manifests ->
    (match routed_rows_with_status "fresh_session" manifests with
     | [] -> ()
     | _ :: _ ->
       Alcotest.fail "the retired fresh_session manifest row must not reappear");
    (match routed_rows_with_status "checkpoint_not_replayed" manifests with
     | [ _ ] -> ()
     | [] ->
       Alcotest.fail "checkpoint_not_replayed manifest row was not observable"
     | _ :: _ :: _ ->
       Alcotest.fail "expected exactly one checkpoint_not_replayed row");
    ())

let test_lane_media_reroute_prefers_lane_candidate () =
  with_runtime_config runtime_toml_media_lane_with_global_outside (fun () ->
    match Runtime.resolve_assignment "resilient" with
    | `Missing ->
      Alcotest.fail "expected resilient assignment to resolve to a lane"
    | `Lane lane ->
      let first_candidate_id, remaining_candidate_ids =
        match Runtime_lane.ordered_candidates lane with
        | first :: rest -> first, rest
        | [] -> Alcotest.fail "expected non-empty lane candidates"
      in
      let first_candidate =
        match Runtime.get_runtime_by_id first_candidate_id with
        | Some runtime -> runtime
        | None -> Alcotest.fail "missing first candidate"
      in
      let remaining_runtimes =
        List.map
          (fun runtime_id ->
             match Runtime.get_runtime_by_id runtime_id with
             | Some runtime -> runtime
             | None -> Alcotest.failf "missing lane candidate %s" runtime_id)
          remaining_candidate_ids
      in
      let image_block =
        Agent_core.Types.Image
          { media_type = "image/png"
          ; source = (stored_source ~media_type:"image/png" "image")
          }
      in
      match
        Keeper_turn_driver.For_testing.lane_modality_reroute_decision
          ~checkpoint_messages:[]
          ~initial_messages:[]
          ~goal_blocks:[ image_block ]
          ~first_candidate
          ~candidates:
            (Keeper_turn_driver.For_testing.modality_reroute_candidates ~walk:(Keeper_walk_owner.Fresh_walk_by test_recorder)
               ~now:(Unix.gettimeofday ())
               ~deferred_runtime_lane:None
               ~first_candidate
               ~remaining_runtimes)
      with
      | Runtime_agent.Reroute { target; _ } ->
        Alcotest.(check string)
          "the reroute picks the lane's capable candidate"
          "lanevision.vision_model"
          target.Runtime_instance.id
      | Runtime_agent.No_reroute_needed ->
        Alcotest.fail "text-only first candidate should require image reroute"
      | Runtime_agent.No_capable_runtime _ ->
        Alcotest.fail "lane second candidate should be image-capable")

(* An image turn reroutes over its lane only. A lane with no candidate that
   takes the image gets [No_capable_runtime] and walks its own runtime, even
   though [runtime.media] names an image-capable model; a deferred
   lane offers no candidates, because its walk dispatches the frozen suffix
   and would never perform the move. *)
let test_lane_media_reroute_stays_in_lane () =
  with_runtime_config runtime_toml_media_lane_with_global_outside (fun () ->
    let runtime id =
      match Runtime.get_runtime_by_id id with
      | Some runtime -> runtime
      | None -> Alcotest.failf "missing runtime %s" id
    in
    let ids = List.map (fun (runtime : Runtime_instance.t) -> runtime.Runtime_instance.id) in
    let head = runtime "primary.text_model" in
    let image_block =
      Agent_core.Types.Image
        { media_type = "image/png"
        ; source = (stored_source ~media_type:"image/png" "image")
        }
    in
    let candidates remaining_runtimes =
      Keeper_turn_driver.For_testing.modality_reroute_candidates ~walk:(Keeper_walk_owner.Fresh_walk_by test_recorder)
        ~now:(Unix.gettimeofday ())
        ~deferred_runtime_lane:None
        ~first_candidate:head
        ~remaining_runtimes
    in
    Alcotest.(check (list string))
      "the reroute set is the lane"
      [ "primary.text_model"; "lanevision.vision_model" ]
      (ids (candidates [ runtime "lanevision.vision_model" ]));
    let text_only_lane = candidates [] in
    Alcotest.(check (list string))
      "a text-only lane's reroute set holds only its own runtime"
      [ "primary.text_model" ]
      (ids text_only_lane);
    (match
       Keeper_turn_driver.For_testing.lane_modality_reroute_decision
         ~checkpoint_messages:[]
         ~initial_messages:[]
         ~goal_blocks:[ image_block ]
         ~first_candidate:head
         ~candidates:text_only_lane
     with
     | Runtime_agent.No_capable_runtime _ -> ()
     | Runtime_agent.Reroute { target; _ } ->
       Alcotest.failf "an image turn left its lane for %s" target.Runtime_instance.id
     | Runtime_agent.No_reroute_needed ->
       Alcotest.fail "a text-only head must not claim the image");
    Alcotest.(check (list string))
      "the turn walks its own runtime and nothing outside the lane"
      [ "primary.text_model" ]
      (ids
         (Keeper_turn_driver.For_testing.attempt_runtimes_for_turn
            ~media_walk:
              (Runtime_agent.media_walk ~candidates:text_only_lane [ image_block ])
            ~lane:[ head ]));
    let deferred =
      Keeper_turn_driver.For_testing.make_deferred_runtime_lane
        ~assignment_id:"resilient"
        ~failed_runtime_id:"primary.text_model"
        ~next_runtime_id:"lanevision.vision_model"
        ~later_runtime_ids:[]
        ~failure:(retryable_network_error "previous cycle failed")
    in
    Alcotest.(check (list string))
      "a deferred lane offers no reroute candidates"
      []
      (ids
         (Keeper_turn_driver.For_testing.modality_reroute_candidates ~walk:(Keeper_walk_owner.Fresh_walk_by test_recorder)
            ~now:(Unix.gettimeofday ())
            ~deferred_runtime_lane:(Some deferred)
            ~first_candidate:head
            ~remaining_runtimes:[ runtime "lanevision.vision_model" ])))

(* A lane candidate whose account answered a hard quota rejection with no
   stated reset rests until the fallback cap. Until then the reroute picks the
   live candidate, the image walk leaves the resting one out, and the turn
   reaches it only in the degrade tail; after the cap it is back in the image
   walk. A text turn keeps its lane order. *)
let test_lane_media_reroute_walks_past_exhausted_candidate () =
  with_runtime_config runtime_toml_media_lane_with_two_vision_candidates (fun () ->
    Runtime_quota_window.reset_for_testing ();
    Fun.protect ~finally:Runtime_quota_window.reset_for_testing (fun () ->
      let runtime id =
        match Runtime.get_runtime_by_id id with
        | Some runtime -> runtime
        | None -> Alcotest.failf "missing runtime %s" id
      in
      let ids = List.map (fun (runtime : Runtime_instance.t) -> runtime.Runtime_instance.id) in
      let head = runtime "primary.text_model" in
      let lanevision = runtime "lanevision.vision_model" in
      let backupvision = runtime "backupvision.vision_model" in
      Runtime_quota_window.note_observed_exhausted ~source:Runtime_quota_window.Provider_quota_refused
        ~scope:(Runtime_instance.quota_scope_of_runtime lanevision);
      let now = Unix.gettimeofday () in
      let candidates_at now =
        Keeper_turn_driver.For_testing.modality_reroute_candidates ~walk:(Keeper_walk_owner.Fresh_walk_by test_recorder)
          ~now
          ~deferred_runtime_lane:None
          ~first_candidate:head
          ~remaining_runtimes:[ lanevision; backupvision ]
      in
      let candidates = candidates_at now in
      Alcotest.(check (list string))
        "the resting lane candidate is left out until the cap"
        [ "primary.text_model"; "backupvision.vision_model" ]
        (ids candidates);
      let image_block =
        Agent_core.Types.Image
          { media_type = "image/png"
          ; source = (stored_source ~media_type:"image/png" "image")
          }
      in
      (match
         Keeper_turn_driver.For_testing.lane_modality_reroute_decision
           ~checkpoint_messages:[]
           ~initial_messages:[]
           ~goal_blocks:[ image_block ]
           ~first_candidate:head
           ~candidates
       with
       | Runtime_agent.Reroute { target; _ } ->
         Alcotest.(check string)
           "the reroute picks the live candidate"
           "backupvision.vision_model"
           target.Runtime_instance.id
       | Runtime_agent.No_reroute_needed ->
         Alcotest.fail "a text-only head must reroute an image turn"
       | Runtime_agent.No_capable_runtime _ ->
         Alcotest.fail "two image-capable candidates are in the lane");
      let media_walk = Runtime_agent.media_walk ~candidates [ image_block ] in
      Alcotest.(check (list string))
        "the image walk holds only the live image-capable candidate"
        [ "backupvision.vision_model" ]
        (ids media_walk);
      (* The text-only head is still walked after the image candidates, where
         per-attempt projection turns the image into a reading, so a turn whose
         media candidates all answer 402 degrades instead of ending in an
         error. The resting candidate keeps its lane place in that tail. *)
      Alcotest.(check (list string))
        "the turn walks the live candidate, degrades on the head, then reaches the resting one"
        [ "backupvision.vision_model"
        ; "primary.text_model"
        ; "lanevision.vision_model"
        ]
        (ids
           (Keeper_turn_driver.For_testing.attempt_runtimes_for_turn
              ~media_walk
              ~lane:[ head; lanevision; backupvision ]));
      let after_the_cap =
        now +. Env_config_keeper.KeeperKeepalive.rate_limit_backoff_cap_sec () +. 1.0
      in
      Alcotest.(check (list string))
        "after the cap the image walk holds both candidates in lane order"
        [ "lanevision.vision_model"; "backupvision.vision_model" ]
        (ids
           (Runtime_agent.media_walk ~candidates:(candidates_at after_the_cap)
              [ image_block ]));
      (* The degrade tail keeps the lane's declared order. Stand-ins: the
         function orders by identity, so any three runtimes show it. *)
      Alcotest.(check (list string))
        "text candidates after the image walk keep the declared order"
        [ "lanevision.vision_model"
        ; "primary.text_model"
        ; "backupvision.vision_model"
        ]
        (ids
           (Keeper_turn_driver.For_testing.attempt_runtimes_for_turn
              ~media_walk:[ lanevision ]
              ~lane:[ head; lanevision; backupvision ]));
      Alcotest.(check (list string))
        "a text turn keeps the lane order"
        [ "primary.text_model"
        ; "lanevision.vision_model"
        ; "backupvision.vision_model"
        ]
        (ids
           (Keeper_turn_driver.For_testing.attempt_runtimes_for_turn
              ~media_walk:
                (Runtime_agent.media_walk ~candidates
                   [ Agent_core.Types.Text "hello" ])
              ~lane:[ head; lanevision; backupvision ]))))

(* An assigned runtime that takes the image itself never reroutes -- the
   decision reads capability, not the account -- so the exhausted head is still
   the head after the decision. The turn must start from the walk anyway, or
   every image turn calls the dead account first while a live lane candidate
   sits behind it. The head's quota observation states no reset, so it rests
   until the fallback cap: the walk leaves it out, and the turn reaches it at
   its lane place after the live candidate. *)
let test_media_turn_starts_from_the_live_walk_head () =
  with_runtime_config runtime_toml_media_lane_with_two_vision_candidates (fun () ->
    Runtime_quota_window.reset_for_testing ();
    Fun.protect ~finally:Runtime_quota_window.reset_for_testing (fun () ->
      let runtime id =
        match Runtime.get_runtime_by_id id with
        | Some runtime -> runtime
        | None -> Alcotest.failf "missing runtime %s" id
      in
      let ids = List.map (fun (runtime : Runtime_instance.t) -> runtime.Runtime_instance.id) in
      let assigned = runtime "lanevision.vision_model" in
      let text_only = runtime "primary.text_model" in
      let backupvision = runtime "backupvision.vision_model" in
      Runtime_quota_window.note_observed_exhausted ~source:Runtime_quota_window.Provider_quota_refused
        ~scope:(Runtime_instance.quota_scope_of_runtime assigned);
      let image_block =
        Agent_core.Types.Image
          { media_type = "image/png"
          ; source = (stored_source ~media_type:"image/png" "image")
          }
      in
      let candidates =
        Keeper_turn_driver.For_testing.modality_reroute_candidates ~walk:(Keeper_walk_owner.Fresh_walk_by test_recorder)
          ~now:(Unix.gettimeofday ())
          ~deferred_runtime_lane:None
          ~first_candidate:assigned
          ~remaining_runtimes:[ text_only; backupvision ]
      in
      (match
         Keeper_turn_driver.For_testing.lane_modality_reroute_decision
           ~checkpoint_messages:[]
           ~initial_messages:[]
           ~goal_blocks:[ image_block ]
           ~first_candidate:assigned
           ~candidates
       with
       | Runtime_agent.No_reroute_needed -> ()
       | Runtime_agent.Reroute { target; _ } ->
         Alcotest.failf
           "an image-capable head must not reroute, got %s"
           target.Runtime_instance.id
       | Runtime_agent.No_capable_runtime _ ->
         Alcotest.fail "the assigned runtime takes the image");
      let media_walk = Runtime_agent.media_walk ~candidates [ image_block ] in
      Alcotest.(check (list string))
        "the walk leaves the resting head out and leads with the live candidate"
        [ "backupvision.vision_model" ]
        (ids media_walk);
      Alcotest.(check (list string))
        "the turn starts from the live candidate, not the exhausted head"
        [ "backupvision.vision_model"
        ; "lanevision.vision_model"
        ; "primary.text_model"
        ]
        (ids
           (Keeper_turn_driver.For_testing.attempt_runtimes_for_turn
              ~media_walk
              ~lane:[ assigned; text_only; backupvision ]))))

(* A text-only lane head and one image-capable candidate whose path rests: the
   lane shape that sent every image turn to a weekly-limited account and back
   to the head (2026-10-20). Every rest ends at a known time -- a rate limit
   with or without a stated wait, a quota window with a stated reset, a quota
   observation at the fallback cap -- and keeps the candidate out of the
   reroute until then, so the turn degrades on the serving head and reaches
   the resting one only after it; at the release the candidate leads image
   turns again. *)
let test_image_turn_degrades_while_its_capable_candidate_rests () =
  let stated_sec = 3600.0 in
  let rests =
    [ ( "stated rate limit"
      , (fun (runtime : Runtime_instance.t) ->
          Runtime_candidate_backpressure.note_rate_limit
            ~candidate:runtime.candidate_backpressure
            ~retry_after:(Some stated_sec))
      , stated_sec )
    ; ( "unstated rate limit"
      , (fun (runtime : Runtime_instance.t) ->
          Runtime_candidate_backpressure.note_rate_limit
            ~candidate:runtime.candidate_backpressure
            ~retry_after:None)
      , Env_config_keeper.KeeperKeepalive.rate_limit_backoff_floor_sec )
    ; ( "dated quota window"
      , (fun (runtime : Runtime_instance.t) ->
          Runtime_quota_window.note_exhausted ~source:Runtime_quota_window.Provider_quota_refused
            ~scope:(Runtime_instance.quota_scope_of_runtime runtime)
            ~resets_at:(Unix.gettimeofday () +. stated_sec))
      , stated_sec )
    ; ( "quota observation"
      , (fun (runtime : Runtime_instance.t) ->
          Runtime_quota_window.note_observed_exhausted ~source:Runtime_quota_window.Provider_quota_refused
            ~scope:(Runtime_instance.quota_scope_of_runtime runtime))
      , Env_config_keeper.KeeperKeepalive.rate_limit_backoff_cap_sec () )
    ]
  in
  List.iter
    (fun (store, rest, release_after) ->
       with_runtime_config runtime_toml_media_lane_with_global_outside (fun () ->
         Runtime_quota_window.reset_for_testing ();
         Fun.protect ~finally:Runtime_quota_window.reset_for_testing (fun () ->
           let runtime id =
             match Runtime.get_runtime_by_id id with
             | Some runtime -> runtime
             | None -> Alcotest.failf "missing runtime %s" id
           in
           let ids =
             List.map (fun (runtime : Runtime_instance.t) -> runtime.Runtime_instance.id)
           in
           rest (runtime "lanevision.vision_model");
           let image_block =
             Agent_core.Types.Image
               { media_type = "image/png"
               ; source = (stored_source ~media_type:"image/png" "image")
               }
           in
           let walk = Keeper_walk_owner.Fresh_walk_by test_recorder in
           (* The lane as [run_agent_turn] holds it: the fresh walk's order. *)
           let lane_at now =
             match Keeper_walk_order.assignment_walk_order ~spill:Runtime.Own_assignment_only ~now ~walk "resilient" with
             | Ok { Keeper_walk_order.order; _ } -> List.map runtime order
             | Error _ -> Alcotest.fail "expected the resilient lane"
           in
           let turn_at now =
             match lane_at now with
             | [] -> Alcotest.fail "expected a non-empty lane"
             | first_candidate :: remaining_runtimes ->
               let candidates =
                 Keeper_turn_driver.For_testing.modality_reroute_candidates
                   ~walk
                   ~now
                   ~deferred_runtime_lane:None
                   ~first_candidate
                   ~remaining_runtimes
               in
               let decision =
                 Keeper_turn_driver.For_testing.lane_modality_reroute_decision
                   ~checkpoint_messages:[]
                   ~initial_messages:[]
                   ~goal_blocks:[ image_block ]
                   ~first_candidate
                   ~candidates
               in
               let attempts =
                 Keeper_turn_driver.For_testing.attempt_runtimes_for_turn
                   ~media_walk:(Runtime_agent.media_walk ~candidates [ image_block ])
                   ~lane:(first_candidate :: remaining_runtimes)
               in
               decision, ids attempts
           in
           let candidate_leads now what =
             match turn_at now with
             | Runtime_agent.Reroute { target; _ }, attempts ->
               Alcotest.(check string)
                 (store ^ ": " ^ what ^ ", the candidate takes the image")
                 "lanevision.vision_model"
                 target.Runtime_instance.id;
               Alcotest.(check (list string))
                 (store ^ ": " ^ what ^ ", the candidate leads the turn")
                 [ "lanevision.vision_model"; "primary.text_model" ]
                 attempts
             | (Runtime_agent.No_capable_runtime _ | Runtime_agent.No_reroute_needed), _ ->
               Alcotest.failf "%s: %s, the candidate must lead the image turn" store what
           in
           let now = Unix.gettimeofday () in
           (match turn_at now with
            | Runtime_agent.No_capable_runtime { required }, attempts ->
              Alcotest.(check (list string))
                (store ^ ": the turn degrades for the image")
                [ "image" ]
                required;
              Alcotest.(check (list string))
                (store ^ ": the serving head runs first, the resting candidate after it")
                [ "primary.text_model"; "lanevision.vision_model" ]
                attempts
            | Runtime_agent.Reroute { target; _ }, _ ->
              Alcotest.failf
                "%s: the image turn rerouted to %s while it rests"
                store
                target.Runtime_instance.id
            | Runtime_agent.No_reroute_needed, _ ->
              Alcotest.failf "%s: a text-only head must not claim the image" store);
           candidate_leads (now +. release_after +. 1.0) "after its release")))
    rests

(* A 402 belongs to the candidate's account, so the walk moves to
   the next candidate in the same turn and does not call the first one again. *)
let test_attempt_loop_moves_past_payment_required () =
  let attempts = ref [] in
  let events = ref [] in
  let result =
    Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
      ~runtime_id:"resilient"
      ~runtime_id_of:(fun runtime_id -> runtime_id)
      ~emit_runtime_manifest:(emit_manifest_collector events)
      ~run_attempt:(fun ~idx:_ ~runtime_id candidate ->
        attempts := !attempts @ [ runtime_id ];
        match candidate with
        | "dead.vision_model" ->
          attempt_without_effect
            (Error
               (Agent_core.Error.Api
                  (Llm_provider.Retry.PaymentRequired
                     { status = 402; retry_after = None; message = "Insufficient Balance" })))
            None
        | "live.vision_model" -> attempt_without_effect (Ok runtime_id) None
        | other -> Alcotest.failf "unexpected candidate %s" other)
      [ "dead.vision_model"; "live.vision_model" ]
  in
  (match result with
   | Ok runtime_id ->
     Alcotest.(check string) "the live candidate answers" "live.vision_model" runtime_id
   | Error error ->
     Alcotest.failf
       "the walk stopped at the 402: %s"
       (Agent_core.Error.to_string error));
  Alcotest.(check (list string))
    "each candidate is called once, in order"
    [ "dead.vision_model"; "live.vision_model" ]
    !attempts

(* A candidate a reload removed is a binding that cannot serve, so the walk
   moves to the next candidate in the same turn instead of stopping at the
   missing head with live candidates still untried. *)
let test_attempt_loop_moves_past_missing_candidate () =
  let missing_error =
    match
      Keeper_turn_driver.For_testing.resolve_runtime_candidates [ "runtime.definitely-missing" ]
    with
    | Error e -> e
    | Ok _ -> Alcotest.fail "missing candidate unexpectedly resolved"
  in
  let attempts = ref [] in
  let events = ref [] in
  let result =
    Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
      ~runtime_id:"resilient"
      ~runtime_id_of:(fun runtime_id -> runtime_id)
      ~emit_runtime_manifest:(emit_manifest_collector events)
      ~run_attempt:(fun ~idx:_ ~runtime_id candidate ->
        attempts := !attempts @ [ runtime_id ];
        match candidate with
        | "gone.test_model" -> attempt_without_effect (Error missing_error) None
        | "live.test_model" -> attempt_without_effect (Ok runtime_id) None
        | other -> Alcotest.failf "unexpected candidate %s" other)
      [ "gone.test_model"; "live.test_model" ]
  in
  (match result with
   | Ok runtime_id ->
     Alcotest.(check string) "the live candidate answers" "live.test_model" runtime_id
   | Error error ->
     Alcotest.failf
       "the walk stopped at the missing head: %s"
       (Agent_core.Error.to_string error));
  Alcotest.(check (list string))
    "each candidate is called once, in order"
    [ "gone.test_model"; "live.test_model" ]
    !attempts

(* #38402: an official-client Gate or checkpoint continuation is bound to the
   runtime that settled its vendor session. The turn driver asks every
   candidate the same admission question; a candidate that is another runtime
   is refused with a refusal the walk moves past, so a lane that lists the
   continuation's runtime second still reaches it. A task-reference
   (checkpoint) continuation and a Gate continuation pass the same admission:
   the task reference and the Gate session check run inside the runtime's
   adapter, after it, so no other runtime reaches either check. *)
let continuation_walk ~continuation_runtime_id ~original_attempt candidates =
  let attempts = ref [] in
  let events = ref [] in
  let result =
    Keeper_turn_driver.For_testing.attempt_runtime_candidates
      ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
      ~runtime_id:"resilient"
      ~runtime_id_of:(fun runtime_id -> runtime_id)
      ~emit_runtime_manifest:(emit_manifest_collector events)
      ~run_attempt:(fun ~idx:_ ~runtime_id candidate ->
        attempts := !attempts @ [ runtime_id ];
        let admitted =
          Keeper_attempt_admission.continuation
            ~continuation_runtime_id:(Some continuation_runtime_id)
            ~attempt_runtime_id:candidate
            ~checkpoint_owner:Runtime_execution.Official_client
        in
        match admitted with
        | Error error -> attempt_without_effect (Error error) None
        | Ok () -> attempt_without_effect (original_attempt runtime_id) None)
      candidates
  in
  result, !attempts

let test_continuation_walk_reaches_its_original_runtime () =
  let result, attempts =
    continuation_walk ~continuation_runtime_id:"claude.original_model"
      ~original_attempt:(fun runtime_id -> Ok runtime_id)
      [ "codex.other_model"; "claude.original_model" ]
  in
  (match result with
   | Ok runtime_id ->
     Alcotest.(check string) "the original runtime takes the continuation"
       "claude.original_model" runtime_id
   | Error error ->
     Alcotest.failf "the walk stopped before the original runtime: %s"
       (Agent_core.Error.to_string error));
  Alcotest.(check (list string))
    "the other runtime is refused, then the original runs"
    [ "codex.other_model"; "claude.original_model" ]
    attempts

let test_continuation_admission_names_other_runtime () =
  let refusal_of = function
    | Ok () -> None
    | Error error -> Keeper_official_client_session_refusal.of_core_error error
  in
  Alcotest.(check bool) "another runtime is refused as bound to another runtime" true
    (refusal_of
       (Keeper_attempt_admission.continuation
          ~continuation_runtime_id:(Some "claude.original_model")
          ~attempt_runtime_id:"codex.other_model"
          ~checkpoint_owner:Runtime_execution.Official_client)
     = Some Keeper_official_client_session_refusal.Continuation_on_other_runtime);
  Alcotest.(check bool) "the original runtime is admitted" true
    (Keeper_attempt_admission.continuation
       ~continuation_runtime_id:(Some "claude.original_model")
       ~attempt_runtime_id:"claude.original_model"
       ~checkpoint_owner:Runtime_execution.Official_client
     = Ok ());
  Alcotest.(check bool) "a turn without a continuation is admitted" true
    (Keeper_attempt_admission.continuation
       ~continuation_runtime_id:None
       ~attempt_runtime_id:"codex.other_model"
       ~checkpoint_owner:Runtime_execution.Masc_agent_core
     = Ok ());
  Alcotest.(check bool)
    "the original id now running Agent Core is not a refusal the walk passes"
    true
    (refusal_of
       (Keeper_attempt_admission.continuation
          ~continuation_runtime_id:(Some "claude.original_model")
          ~attempt_runtime_id:"claude.original_model"
          ~checkpoint_owner:Runtime_execution.Masc_agent_core)
     = None)

(* A refusal of the durable session itself stops the walk where it is met:
   the next candidate is never called. *)
let test_session_refusal_every_candidate_meets_stops_walk () =
  List.iter
    (fun refusal ->
       let code = Keeper_official_client_session_refusal.code refusal in
       let result, attempts =
         continuation_walk ~continuation_runtime_id:"claude.original_model"
           ~original_attempt:(fun (_ : string) ->
             Error (Keeper_official_client_session_refusal.core_error refusal))
           [ "claude.original_model"; "codex.other_model" ]
       in
       (match result with
        | Ok runtime_id -> Alcotest.failf "%s: the walk answered from %s" code runtime_id
        | Error error ->
          Alcotest.(check bool) (code ^ ": the walk ends with the refusal") true
            (Keeper_official_client_session_refusal.of_core_error error = Some refusal));
       Alcotest.(check (list string))
         (code ^ ": the next candidate is never called")
         [ "claude.original_model" ]
         attempts)
    [ Keeper_official_client_session_refusal.Task_reference_unbound
    ; Keeper_official_client_session_refusal.Gate_continuation_unresumable
    ]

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

let test_attempt_loop_stops_on_nonretryable_failure () =
  let attempts = ref [] in
  let events = ref [] in
  let result =
    Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
      ~runtime_id:"resilient"
      ~runtime_id_of:(fun runtime_id -> runtime_id)
      ~emit_runtime_manifest:(emit_manifest_collector events)
      ~run_attempt:(fun ~idx:_ ~runtime_id candidate ->
        attempts := !attempts @ [ runtime_id ];
        match candidate with
        | "primary.test_model" ->
          attempt_without_effect
            (Error (Agent_core.Error.Internal "primary terminal failure"))
            None
        | "fallback.test_model" -> attempt_without_effect (Ok runtime_id) None
        | other -> Alcotest.failf "unexpected candidate %s" other)
      [ "primary.test_model"; "fallback.test_model" ]
  in
  (match result with
   | Ok runtime_id -> Alcotest.failf "unexpected fallback success: %s" runtime_id
   | Error (Agent_core.Error.Internal msg) ->
     Alcotest.(check string) "primary error preserved" "primary terminal failure" msg
   | Error e ->
     Alcotest.failf "expected primary Internal error, got %s" (Agent_core.Error.to_string e));
  Alcotest.(check (list string))
    "attempted candidates"
    [ "primary.test_model" ]
    !attempts;
  let events = List.rev !events in
  Alcotest.(check (list string))
    "manifest events"
    (List.map event_name
       [
         Runtime_manifest.Runtime_routed;
         Runtime_manifest.Runtime_failed;
       ])
    (List.map (fun (event, _, _) -> event_name event) events);
  Alcotest.(check (list string))
    "manifest runtime ids"
    [ "primary.test_model"; "primary.test_model" ]
    (List.map decision_runtime_id events);
  List.iter (fun (event, _, decision) ->
      match event, decision with
      | Runtime_manifest.Runtime_failed, Some json ->
          let open Yojson.Safe.Util in
          Alcotest.(check string) "failed attempt usage is unresolved" "unresolved"
            (json |> member "attempt_usage_status" |> to_string);
          Alcotest.(check bool) "failure is not zero-token consumption" true
            (json |> member "attempt_total_usage" = `Null)
      | _ -> ()) events

let test_failed_lane_receipt_counts_missing_tail () =
  let last_attempt_index = ref None in
  let result =
    Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
      ~runtime_id:"resilient"
      ~runtime_id_of:Fun.id
      ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
      ~on_attempt_error:(fun ~runtime_id:_ ~attempt ~dispatch:_ _error ->
        Run_tools_setup.record_lane_attempt_index last_attempt_index attempt)
      ~run_attempt:(fun ~idx ~runtime_id:_ candidate ->
        match candidate with
        | "resolved.test_model" ->
          (* Production's [on_runtime_attempt] sees this materialized runtime
             before dispatch. *)
          Run_tools_setup.record_lane_attempt_index last_attempt_index idx;
          attempt_without_effect
            (Error (retryable_network_error "resolved candidate failed"))
            None
        | "missing.test_model" ->
          (* A disappeared runtime never reaches [on_runtime_attempt]; its
             typed attempt error is the only receipt observation. *)
          attempt_without_effect
            (Error (Agent_core.Error.Internal "runtime candidate missing"))
            None
        | other -> Alcotest.failf "unexpected candidate %s" other)
      [ "resolved.test_model"; "missing.test_model" ]
  in
  (match result with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "a lane with no winning candidate must fail");
  let count, fallback =
    Agent_run_receipt.lane_attempt_facts
      ~turn_succeeded:false
      ~last_attempt_index:!last_attempt_index
  in
  Alcotest.(check int) "receipt retains both routed candidates" 2 count;
  Alcotest.(check bool) "total failure is not a successful fallback" false fallback

let test_attempt_loop_retries_transport_failure_before_checkpoint () =
  let attempts = ref [] in
  let events = ref [] in
  let checkpoint_progress = Progress.create () in
  let result =
    Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
      ~runtime_id:"resilient"
      ~runtime_id_of:(fun runtime_id -> runtime_id)
      ~emit_runtime_manifest:(emit_manifest_collector events)
      ~allow_retry:(fun ~runtime_id:_ ~attempt:_ _error ->
        Progress.same_run_retry_allowed checkpoint_progress)
      ~run_attempt:(fun ~idx:_ ~runtime_id candidate ->
        attempts := !attempts @ [ runtime_id ];
        match candidate with
        | "primary.test_model" ->
          attempt_without_effect
            (Error (retryable_network_error "primary network failed"))
            None
        | "fallback.test_model" -> attempt_without_effect (Ok runtime_id) None
        | other -> Alcotest.failf "unexpected candidate %s" other)
      [ "primary.test_model"; "fallback.test_model" ]
  in
  (match result with
   | Ok runtime_id ->
     Alcotest.(check string) "fallback selected" "fallback.test_model" runtime_id
   | Error e ->
     Alcotest.failf
       "expected fallback success, got %s"
       (Agent_core.Error.to_string e));
  Alcotest.(check (list string))
    "attempted candidates"
    [ "primary.test_model"; "fallback.test_model" ]
    !attempts;
  Alcotest.(check bool)
    "transport failed before any checkpoint stage"
    true
    (Progress.same_run_retry_allowed checkpoint_progress);
  let events = List.rev !events in
  Alcotest.(check (list string))
    "manifest events"
    (List.map event_name
       [
         Runtime_manifest.Runtime_routed;
         Runtime_manifest.Runtime_failed;
         Runtime_manifest.Runtime_routed;
         Runtime_manifest.Runtime_completed;
       ])
    (List.map (fun (event, _, _) -> event_name event) events)

let native_settlement_fixture runtime_id : Masc.Keeper_official_client_session_store.t =
  {client_kind=Masc.Keeper_official_client_session_store.Codex;runtime_id;
   phase=Masc.Keeper_official_client_session_store.Settled {session_id="winning-session";turn_id="winning-turn"};
   turn_count=1;
   tool_surface_sha256=String.make 64 'a';last_recovery_resolution=None;
   last_transient_release=None;context_frontier=None;updated_at=1.}

let test_cross_owner_fallback_returns_winning_runtime_authority () =
  with_runtime_config runtime_toml_checkpoint_lane (fun () ->
    let runtime runtime_id =
      match Runtime.get_runtime_by_id runtime_id with
      | Some runtime -> runtime
      | None -> Alcotest.failf "missing runtime %s" runtime_id
    in
    let primary = runtime "codex.codex" in
    let fallback = runtime "primary.test_model" in
    let result =
      Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
        ~runtime_id:"checkpoint_lane"
        ~runtime_id_of:(fun (runtime : Runtime_instance.t) -> runtime.id)
        ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
        ~run_attempt:(fun ~idx ~runtime_id runtime ->
          if String.equal runtime_id primary.id
          then
            attempt_without_effect
              (Keeper_turn_driver.For_testing.selected_runtime_result
                 ~official_client_settlement:(native_settlement_fixture primary.id)
                 runtime ~lane_attempt_index:idx
                 (Error (retryable_network_error "primary failed")))
              None
          else
            attempt_without_effect
              (Keeper_turn_driver.For_testing.selected_runtime_result
                 runtime
                 ~lane_attempt_index:idx
                 (Ok (completed_run_result ())))
              None)
        [ primary; fallback ]
    in
    match result with
    | Error error ->
      Alcotest.failf
        "expected fallback success, got %s"
        (Agent_core.Error.to_string error)
    | Ok selected ->
      Alcotest.(check bool) "failed native candidate cannot transfer its receipt to Core fallback"
        true (selected.official_client_settlement = None);
      Alcotest.(check string)
        "selected runtime id"
        "primary.test_model"
        selected.Keeper_turn_driver.selected_runtime_id;
      Alcotest.(check int)
        "selected context window"
        (Runtime_instance.max_context_of_runtime fallback)
        selected.selected_max_context;
      Alcotest.(check int)
        "fallback candidate wins at lane index 1 (primary at 0 failed first)"
        1
        selected.lane_attempt_index;
      (match selected.checkpoint_owner with
       | Runtime_execution.Masc_agent_core -> ()
       | Runtime_execution.Official_client ->
         Alcotest.fail "fallback checkpoint owner must be AGENT_CORE"))

let test_first_candidate_success_keeps_lane_attempt_index_zero () =
  with_runtime_config runtime_toml_checkpoint_lane (fun () ->
    let primary = Runtime.get_runtime_by_id "codex.codex" in
    let primary =
      match primary with
      | Some runtime -> runtime
      | None -> Alcotest.fail "missing runtime codex.codex"
    in
    let result =
      Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
        ~runtime_id:"checkpoint_lane"
        ~runtime_id_of:(fun (runtime : Runtime_instance.t) -> runtime.id)
        ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
        ~run_attempt:(fun ~idx ~runtime_id:_ (runtime : Runtime_instance.t) ->
          attempt_without_effect
            (Keeper_turn_driver.For_testing.selected_runtime_result
               ~official_client_settlement:(native_settlement_fixture runtime.id)
               runtime
               ~lane_attempt_index:idx
               (Ok (completed_run_result ())))
            None)
        [ primary ]
    in
    match result with
    | Error error ->
      Alcotest.failf
        "expected first-candidate success, got %s"
        (Agent_core.Error.to_string error)
    | Ok selected ->
      Alcotest.(check bool) "winning native candidate keeps its exact producer settlement"
        true (selected.official_client_settlement = Some (native_settlement_fixture primary.id));
      Alcotest.(check int)
        "no rotation: lane_attempt_index stays 0"
        0
        selected.Keeper_turn_driver.lane_attempt_index)

let test_official_protocol_time () =
  let module Attempt = Masc.Keeper_official_client_attempt in
  let module Clock = Attempt.Response_clock in
  let run report =
    Eio_main.run (fun _ ->
      Attempt.run ~event_bus:None ~keeper_name:"protocol-clock"
        ~effect_cell:(Attempt.Effect_cell.create ())
        (fun ~result_scope:_ recorder ->
          report recorder.response_clock;
          Error (retryable_network_error "fixture")))
  in
  let retry clock =
    Clock.record ~quota_reset_at:800. clock 5.;
    Clock.restart clock
  in
  let local = run retry in
  Alcotest.(check (option (float 0.))) "restarting forgets the previous reset" None
    local.quota_reset_at;
  Alcotest.(check (float 0.)) "local refusal uses its own return time" 12.
    (Attempt.result_time ~now:(fun () -> 12.) local);
  let finished = run (fun clock ->
      retry clock;
      Clock.record ~quota_reset_at:900. clock 10.) in
  Alcotest.(check (float 0.)) "cleanup cannot move the return time" 10.
    (Attempt.result_time ~now:(fun () -> Alcotest.fail "sampled after cleanup") finished);
  Alcotest.(check (option (float 0.))) "the reset belongs to the final attempt"
    (Some 900.) finished.quota_reset_at;
  let recovered = run (fun clock ->
      Clock.record ~quota_reset_at:800. clock 5.;
      Clock.record clock 6.) in
  Alcotest.(check (option (float 0.))) "the last return replaces both fields"
    None recovered.quota_reset_at

let test_a_stated_date_dates_every_refusal_of_the_account () =
  let module Route = Keeper_runtime_failure_route in
  let a_day = 86_400. in
  let observed_at = 1_000. in
  let stated = observed_at +. (5. *. a_day) in
  List.iter
    (fun (label, source) ->
       Alcotest.(check (option (float 0.))) label (Some stated)
         (Keeper_walk_rest.failure_deadline ~observed_at ~quota_reset_at:(Some stated)
            (Route.Retry_after_observed
               { retry_class = Route.Hard_quota source; retry_after = Some a_day })))
    [ "a spent limit", Route.Provider_quota_refused; "an unpaid account", Route.Payment_refused ]

let test_preparation_marker_requires_no_prior_dispatch () =
  let module Internal = Keeper_internal_error in
  let error = Internal.guidance_preparation_unavailable ~field:"managed.guidance" "missing asset" in
  let run ?(probe = false) first =
    Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
      ~runtime_id:"preparation" ~runtime_id_of:Fun.id
      ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
      ~composed_request_of:(fun ~attempt ->
        if probe && attempt = 0 then Keeper_lane_walk.Scope_probe_only else Keeper_lane_walk.Not_composed)
      ~run_attempt:(fun ~idx:_ ~runtime_id _ ->
        if String.equal runtime_id "entered" then
          let cause =
            if probe then Agent_core.Error.Api
              (Llm_provider.Retry.RateLimited { retry_after = Some 60.; message = "probe" })
            else retryable_network_error "unknown transport result"
          in
          attempt_without_effect (Error cause) None
        else attempt_rejected_before_dispatch error)
      (if first then ["entered";"preparation"] else ["preparation"]) in
  let failure = function Error error -> error | Ok _ -> Alcotest.fail "expected preparation failure" in
  Alcotest.(check bool) "positive preparation failure retains marker" true
    (Option.is_some (Internal.guidance_preparation_failure (failure (run false))));
  Alcotest.(check bool) "prior entered/unknown transport removes retry authority" true
    (Option.is_none (Internal.guidance_preparation_failure (failure (run true))));
  Alcotest.(check bool) "a probe did not send the turn before the next preparation failure" true
    (Option.is_some (Internal.guidance_preparation_failure (failure (run ~probe:true true))));
  let module Attempt = Masc.Keeper_official_client_attempt in
  let enter error =
    Eio_main.run (fun _ ->
      Attempt.run ~event_bus:None ~keeper_name:"dispatch-test"
        ~effect_cell:(Attempt.Effect_cell.create ())
        (fun ~result_scope:_ _recorder -> Error error))
  in
  let prepared = enter error in
  Alcotest.check dispatch_disposition "finalized preparation marker retains local refusal"
    Masc.Keeper_attempt_dispatch.Rejected_before_dispatch
    (Attempt.dispatch_evidence prepared ~finalized:prepared.result);
  let ordinary = Agent_core.Error.Config (Agent_core.Error.InvalidConfig {field="other";detail="not a witness"}) in
  Alcotest.check dispatch_disposition "finalized Config supersedes the entered client's preparation marker"
    Masc.Keeper_attempt_dispatch.Dispatched
    (Attempt.dispatch_evidence prepared ~finalized:(Error ordinary));
  Alcotest.check dispatch_disposition "unknown transport failure keeps conservative dispatch"
    Masc.Keeper_attempt_dispatch.Dispatched
    (Attempt.dispatch_of_client_result (Error (retryable_network_error "partial write or unknown outcome")));
  Alcotest.check dispatch_disposition "binding refusal is rejected before dispatch"
    Masc.Keeper_attempt_dispatch.Rejected_before_dispatch
    (Attempt.dispatch_of_client_result (Error
         (Agent_core.Error.Api
            (Llm_provider.Retry.InvalidRequest
               { message = "auth status: invalid JSON"
               ; reason = Llm_provider.Retry.Attempt_rejected }))));
  let busy =
    Keeper_provider_refusal.core_error
      (Keeper_provider_refusal.Account_busy { provider = "provider"; account_id = "account" })
  in
  let before = Attempt.refused_before_dispatch busy in
  let entered = enter busy in
  Alcotest.check dispatch_disposition "account admission declined before calling the client"
    Masc.Keeper_attempt_dispatch.Rejected_before_dispatch
    (Attempt.dispatch_evidence before ~finalized:before.result);
  Alcotest.check dispatch_disposition "the same error from an entered client has no local witness"
    Masc.Keeper_attempt_dispatch.Dispatched
    (Attempt.dispatch_evidence entered ~finalized:entered.result)
;;

let test_attempt_loop_retries_provider_wire_failure_same_turn () =
  let attempts = ref [] in
  let deferred = ref 0 in
  let events = ref [] in
  let provider_wire_error =
    Agent_core.Error.Provider
      (Llm_provider.Error.ProviderWireError
         { provider = "test-provider"
         ; format = Llm_provider.Http_error.Sse
         ; kind = Llm_provider.Http_error.Malformed_payload
         ; detail = "malformed SSE payload"
         })
  in
  let result =
    Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
      ~runtime_id:"resilient"
      ~runtime_id_of:(fun runtime_id -> runtime_id)
      ~emit_runtime_manifest:(emit_manifest_collector events)
      ~retry_deferral:
        { Keeper_lane_walk.continuation = Keeper_lane_walk.Restart_cycle
        ; on_deferred = (fun _ -> incr deferred)
        }
      ~run_attempt:(fun ~idx:_ ~runtime_id candidate ->
        attempts := !attempts @ [ runtime_id ];
        match candidate with
        | "primary.test_model" ->
          attempt_without_effect (Error provider_wire_error) None
        | "fallback.test_model" -> attempt_without_effect (Ok runtime_id) None
        | other -> Alcotest.failf "unexpected candidate %s" other)
      [ "primary.test_model"; "fallback.test_model" ]
  in
  (match result with
   | Ok runtime_id ->
     Alcotest.(check string)
       "malformed provider stream rotates within the same turn"
       "fallback.test_model"
       runtime_id
   | Error error ->
     Alcotest.failf
       "expected same-turn provider-wire fallback, got %s"
       (Agent_core.Error.to_string error));
  Alcotest.(check (list string))
    "provider-wire failure advances to the next lane candidate"
    [ "primary.test_model"; "fallback.test_model" ]
    !attempts;
  Alcotest.(check int)
    "provider-wire failure does not create a deferred whole-runtime retry"
    0
    !deferred;
  let events = List.rev !events in
  Alcotest.(check int) "both candidate attempts remain observable" 4 (List.length events)

let check_effect_disposition_blocks_same_turn_retry label effect_disposition =
  let attempts = ref [] in
  let deferred = ref [] in
  let result =
    Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
      ~allow_retry:(fun ~runtime_id:_ ~attempt:_ _ -> true)
      ~retry_deferral:(collecting_deferral Keeper_lane_walk.Restart_cycle deferred)
      ~runtime_id:"primary.test_model"
      ~runtime_id_of:Fun.id
      ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
      ~run_attempt:(fun ~idx:_ ~runtime_id candidate ->
        attempts := !attempts @ [ runtime_id ];
        match candidate with
        | "primary.test_model" ->
          ( Error (retryable_network_error "primary failed after possible effect")
          , None
          , effect_disposition
          , Masc.Keeper_attempt_dispatch.Dispatched )
        | "fallback.test_model" ->
          Alcotest.failf "%s allowed duplicate-capable fallback" label
        | other -> Alcotest.failf "unexpected candidate %s" other)
      [ "primary.test_model"; "fallback.test_model" ]
  in
  (match result with
   | Error error ->
     (match Keeper_internal_error.classify_masc_internal_error error with
      | Some
          (Keeper_internal_error.Provider_attempt_effect_fenced
             { runtime_id = "primary.test_model"
             ; effect_disposition = observed
             ; cause
             }) ->
        Alcotest.(check bool)
          (label ^ " keeps the exact effect disposition")
          true
          (observed = effect_disposition);
        Alcotest.(check bool)
          (label ^ " keeps what failed the attempt")
          true
          (match cause with
           | Keeper_internal_error.Fenced_core core ->
             String.length core.Keeper_request_failure_core.message > 0
           | Keeper_internal_error.Fenced_masc _ -> true)
      | Some other ->
        Alcotest.failf
          "%s returned wrong typed failure %s"
          label
          (Keeper_internal_error.kind_of_masc_internal_error other)
      | None -> Alcotest.failf "%s dropped the typed effect fence" label)
   | Ok _ -> Alcotest.failf "%s unexpectedly succeeded" label);
  Alcotest.(check (list string))
    (label ^ " attempts only the effect owner")
    [ "primary.test_model" ]
    !attempts;
  (* The input is still queued. Without a suffix the next turn would send it to
     the candidate that just failed. The suffix does not start that turn: the
     input could change something outside a second time. *)
  Alcotest.(check (list (pair string (list string))))
    (label ^ " hands the candidate it did not reach to the next turn")
    [ "primary.test_model", [ "fallback.test_model" ] ]
    (List.map
       (fun (hint : Keeper_walk_order.deferred_runtime_lane) ->
          hint.Keeper_walk_order.failed_runtime_id, Keeper_walk_order.deferred_runtime_ids hint)
       !deferred);
  Alcotest.(check (list bool))
    (label ^ " gives no reason for that turn")
    [ false ]
    (List.map Keeper_walk_order.deferred_lane_opens_a_turn !deferred)

let test_attempt_loop_stops_after_effect_attempt () =
  check_effect_disposition_blocks_same_turn_retry
    "effect attempted"
    Masc.Keeper_provider_attempt_effect.Effect_attempted

let test_attempt_loop_fails_closed_without_effect_observation () =
  check_effect_disposition_blocks_same_turn_retry
    "observation unavailable"
    Masc.Keeper_provider_attempt_effect.Observation_unavailable

(* A tool that failed by itself says nothing against the runtime that called
   it, so the next cycle stays with that runtime. *)
let test_a_tools_own_failure_hands_nothing_to_the_next_cycle () =
  let deferred = ref [] in
  let result =
    Keeper_turn_driver.For_testing.attempt_runtime_candidates
      ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
      ~retry_deferral:(collecting_deferral Keeper_lane_walk.Restart_cycle deferred)
      ~runtime_id:"primary.test_model"
      ~runtime_id_of:Fun.id
      ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
      ~run_attempt:(fun ~idx:_ ~runtime_id:_ _ ->
        ( Error
            (Keeper_internal_error.core_error_of_masc_internal_error
               (Keeper_internal_error.Terminal_effect_failed
                  { failure_class = Tool_result.Runtime_failure
                  ; effect_disposition = Tool_result.Effect_outcome_unknown
                  ; detail =
                      Keeper_terminal_effect_detail.Agent_core_terminal_effect
                        { detail = "the tool failed" }
                  }))
        , None
        , Masc.Keeper_provider_attempt_effect.Effect_attempted
        , Masc.Keeper_attempt_dispatch.Dispatched ))
      [ "primary.test_model"; "fallback.test_model" ]
  in
  Alcotest.(check bool) "the turn fails" true (Result.is_error result);
  Alcotest.(check int) "no suffix is handed on" 0 (List.length !deferred)

(* A fence keeps an operation from every other candidate, now and later. A chat
   operation with saved tool results still resumes on the candidate it failed
   on when the failure passes with time, as it does without a fence. An
   attempted effect stays terminal: the handler's result may not be saved. *)
let check_fence_resumes_on_the_failed_path label effect_disposition ~resumed =
  let deferred = ref [] in
  let result =
    Keeper_turn_driver.For_testing.attempt_runtime_candidates
      ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
      ~allow_retry:(fun ~runtime_id:_ ~attempt:_ _ -> true)
      ~tool_results_saved:(fun () -> true)
      ~retry_deferral:(collecting_deferral resume_chat_operation deferred)
      ~runtime_id:"primary.test_model"
      ~runtime_id_of:Fun.id
      ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
      ~run_attempt:(fun ~idx:_ ~runtime_id:_ _ ->
        ( Error (retryable_network_error "stream stalled after text was shown")
        , None
        , effect_disposition
        , Masc.Keeper_attempt_dispatch.Dispatched ))
      [ "primary.test_model"; "fallback.test_model" ]
  in
  (match result with
   | Error error ->
     (match Keeper_internal_error.classify_masc_internal_error error with
      | Some (Keeper_internal_error.Provider_attempt_effect_fenced _) -> ()
      | Some _ | None ->
        Alcotest.failf "%s lost the typed effect fence" label)
   | Ok _ -> Alcotest.failf "%s unexpectedly succeeded" label);
  match resumed, !deferred with
  | true, [ hint ] ->
    Alcotest.(check string)
      (label ^ " resumes on the candidate it failed on")
      "primary.test_model"
      hint.Keeper_walk_order.next_runtime_id
  | false, [] -> ()
  | true, hints ->
    Alcotest.failf "%s deferred %d times, expected once" label (List.length hints)
  | false, hints ->
    Alcotest.failf "%s deferred %d times, expected none" label (List.length hints)

let test_fence_on_unobserved_effect_resumes_the_chat_operation () =
  check_fence_resumes_on_the_failed_path
    "observation unavailable"
    Masc.Keeper_provider_attempt_effect.Observation_unavailable
    ~resumed:true

let test_fence_on_attempted_effect_does_not_resume () =
  check_fence_resumes_on_the_failed_path
    "effect attempted"
    Masc.Keeper_provider_attempt_effect.Effect_attempted
    ~resumed:false

(* A stalled chat turn takes one of two ways on, by whether tool results were
   saved: it resumes from its checkpoint, or, with nothing to resume from, it
   runs again from its admitted input. A failure the clock does not heal, and
   an attempted effect, take neither. *)
type stalled_turn_start =
  | Ran_admitted_input
  | Resumed_runtime_retry
  | Resumed_other_continuation

let check_stalled_turn_takes_one_way ~start ~label ~tool_results_saved ~error
    ~effect_disposition ~expected_resumes ~expected_restarts =
  let deferred = ref [] in
  let restarts = ref 0 in
  let start =
    match start with
    | Ran_admitted_input ->
      Keeper_lane_walk.From_admitted_input { on_input_restart = (fun () -> incr restarts; true) }
    | Resumed_runtime_retry -> Keeper_lane_walk.From_runtime_retry
    | Resumed_other_continuation -> Keeper_lane_walk.From_other_continuation
  in
  let continuation =
    Keeper_lane_walk.Resume_operation_checkpoint
      { operation_id =
          (match Keeper_operation_id.of_string "kmsg-walk-under-test" with
           | Ok operation_id -> operation_id
           | Error detail -> failwith detail)
      ; start
      }
  in
  let _ =
    Keeper_turn_driver.For_testing.attempt_runtime_candidates
      ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
      ~allow_retry:(fun ~runtime_id:_ ~attempt:_ _ -> true)
      ~tool_results_saved:(fun () -> tool_results_saved)
      ~retry_deferral:(collecting_deferral continuation deferred)
      ~runtime_id:"primary.test_model"
      ~runtime_id_of:Fun.id
      ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
      ~run_attempt:(fun ~idx:_ ~runtime_id:_ _ ->
        ( Error error
        , None
        , effect_disposition
        , Masc.Keeper_attempt_dispatch.Dispatched ))
      [ "primary.test_model" ]
  in
  Alcotest.(check int) (label ^ ": resumes") expected_resumes (List.length !deferred);
  Alcotest.(check int) (label ^ ": restarts from the input") expected_restarts !restarts

let test_a_stall_with_nothing_saved_restarts_from_the_input () =
  check_stalled_turn_takes_one_way
    ~start:Ran_admitted_input
    ~label:"stall, nothing saved"
    ~tool_results_saved:false
    ~error:(retryable_network_error "stream went silent")
    ~effect_disposition:Masc.Keeper_provider_attempt_effect.No_effect_observed
    ~expected_resumes:0
    ~expected_restarts:1

let test_a_fenced_stall_with_nothing_saved_restarts_from_the_input () =
  check_stalled_turn_takes_one_way
    ~start:Ran_admitted_input
    ~label:"fenced stall, nothing saved"
    ~tool_results_saved:false
    ~error:(retryable_network_error "stream stalled after text was shown")
    ~effect_disposition:Masc.Keeper_provider_attempt_effect.Observation_unavailable
    ~expected_resumes:0
    ~expected_restarts:1

let test_a_stall_with_tool_results_saved_resumes_and_does_not_restart () =
  check_stalled_turn_takes_one_way
    ~start:Ran_admitted_input
    ~label:"stall, tool results saved"
    ~tool_results_saved:true
    ~error:(retryable_network_error "stream went silent")
    ~effect_disposition:Masc.Keeper_provider_attempt_effect.No_effect_observed
    ~expected_resumes:1
    ~expected_restarts:0

(* A turn that resumed a runtime retry and saved nothing goes back to the
   checkpoint it resumed when its request was not sent: the provider received
   nothing, so the operation is where the turn found it. *)
let test_a_resumed_retry_whose_request_was_not_sent_waits_on_its_checkpoint () =
  check_stalled_turn_takes_one_way
    ~start:Resumed_runtime_retry
    ~label:"resumed retry, connection did not open"
    ~tool_results_saved:false
    ~error:
      (Agent_core.Error.Api
         (Agent_core.Retry.Connect_failed
            { message = "failed to resolve hostname"
            ; kind = Llm_provider.Http_error.Dns_failure
            }))
    ~effect_disposition:Masc.Keeper_provider_attempt_effect.No_effect_observed
    ~expected_resumes:1
    ~expected_restarts:0

(* A request that went out and then stalled may have reached the provider, so
   a resumed retry that saved nothing does not wait on its checkpoint again. *)
let test_a_resumed_retry_whose_sent_request_stalled_does_not_wait_again () =
  check_stalled_turn_takes_one_way
    ~start:Resumed_runtime_retry
    ~label:"resumed retry, sent request stalled"
    ~tool_results_saved:false
    ~error:(retryable_network_error "stream went silent")
    ~effect_disposition:Masc.Keeper_provider_attempt_effect.No_effect_observed
    ~expected_resumes:0
    ~expected_restarts:0

(* A native, Gate or official checkpoint continuation has no way back, so a
   request that was not sent still ends its turn. *)
let test_another_continuation_whose_request_was_not_sent_does_not_wait () =
  check_stalled_turn_takes_one_way
    ~start:Resumed_other_continuation
    ~label:"other continuation, connection did not open"
    ~tool_results_saved:false
    ~error:
      (Agent_core.Error.Api
         (Agent_core.Retry.Connect_failed
            { message = "failed to resolve hostname"
            ; kind = Llm_provider.Http_error.Dns_failure
            }))
    ~effect_disposition:Masc.Keeper_provider_attempt_effect.No_effect_observed
    ~expected_resumes:0
    ~expected_restarts:0

let test_an_attempted_effect_neither_resumes_nor_restarts () =
  check_stalled_turn_takes_one_way
    ~start:Ran_admitted_input
    ~label:"attempted effect"
    ~tool_results_saved:false
    ~error:(retryable_network_error "stream stalled inside a tool call")
    ~effect_disposition:Masc.Keeper_provider_attempt_effect.Effect_attempted
    ~expected_resumes:0
    ~expected_restarts:0

let test_a_failure_the_clock_does_not_heal_does_not_restart () =
  check_stalled_turn_takes_one_way
    ~start:Ran_admitted_input
    ~label:"server error"
    ~tool_results_saved:false
    ~error:
      (Agent_core.Error.Api
         (Agent_core.Retry.ServerError { status = 503; message = "unavailable" }))
    ~effect_disposition:Masc.Keeper_provider_attempt_effect.No_effect_observed
    ~expected_resumes:0
    ~expected_restarts:0

let test_no_effect_observed_and_account_busy_rotate_to_backup () =
  (* Observed stream drop with zero tool calls ([No_effect_observed]) and
     non-blocking seat contention ([Account_busy]) both rotate cleanly to
     candidate #2 without fencing. *)
  let attempts = ref [] in
  let result =
    Keeper_turn_driver.For_testing.attempt_runtime_candidates
      ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
      ~runtime_id:"resilient"
      ~runtime_id_of:Fun.id
      ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
      ~run_attempt:(fun ~idx:_ ~runtime_id candidate ->
        attempts := !attempts @ [ runtime_id ];
        match candidate with
        | "primary.test_model" ->
          attempt_without_effect
            (Error
               (Keeper_provider_refusal.core_error
                  (Keeper_provider_refusal.Account_busy
                     { provider = "primary"; account_id = "acct-1" })))
            None
        | "secondary.test_model" ->
          attempt_without_effect
            (Error (retryable_network_error "observed stream dropped before any tool call"))
            None
        | "backup.test_model" ->
          attempt_without_effect (Ok "backup-answered") None
        | other -> Alcotest.failf "unexpected candidate %s" other)
      [ "primary.test_model"; "secondary.test_model"; "backup.test_model" ]
  in
  Alcotest.(check (list string))
    "Account_busy and No_effect_observed rotate cleanly to backup"
    [ "primary.test_model"; "secondary.test_model"; "backup.test_model" ]
    !attempts;
  match result with
  | Ok "backup-answered" -> ()
  | Ok other -> Alcotest.failf "unexpected ok %s" other
  | Error err ->
    Alcotest.failf "expected backup success after Account_busy + No_effect_observed, got %s"
      (Agent_core.Error.to_string err)

let test_effect_fence_outranks_an_earlier_overflow () =
  let result =
    Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
      ~runtime_id:"resilient"
      ~runtime_id_of:Fun.id
      ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
      ~run_attempt:(fun ~idx:_ ~runtime_id:_ candidate ->
        match candidate with
        | "small.test_model" ->
          attempt_without_effect
            (Error
               (Agent_core.Error.Api
                  (Agent_core.Retry.ContextOverflow
                     { message = "small context"; limit = Some 1024 })))
            None
        | "effect-owner.test_model" ->
          ( Error (retryable_network_error "failed after an effect")
          , None
          , Masc.Keeper_provider_attempt_effect.Effect_attempted
          , Masc.Keeper_attempt_dispatch.Dispatched )
        | other -> Alcotest.failf "unexpected candidate %s" other)
      [ "small.test_model"; "effect-owner.test_model" ]
  in
  match result with
  | Error error ->
    (match Keeper_internal_error.classify_masc_internal_error error with
     | Some
         (Keeper_internal_error.Provider_attempt_effect_fenced
            { runtime_id = "effect-owner.test_model"
            ; effect_disposition =
                Masc.Keeper_provider_attempt_effect.Effect_attempted
            ; _
            }) ->
       ()
     | Some other ->
       Alcotest.failf
         "later effect fence was replaced by %s"
         (Keeper_internal_error.kind_of_masc_internal_error other)
     | None -> Alcotest.fail "later effect fence was replaced by the first overflow")
  | Ok _ -> Alcotest.fail "effect-fenced lane unexpectedly succeeded"

let test_attempt_loop_blocks_no_progress_when_gate_denies () =
  let attempts = ref [] in
  let gate_calls = ref [] in
  let events = ref [] in
  let checkpoint_after_primary = checkpoint_with_session_id "after-primary" in
  let primary_error = accept_empty_no_progress_error "primary.test_model" in
  let result =
    Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
      ~runtime_id:"resilient"
      ~runtime_id_of:(fun runtime_id -> runtime_id)
      ~emit_runtime_manifest:(emit_manifest_collector events)
      ~allow_accept_no_progress_retry:(fun ~runtime_id ~attempt error ->
        gate_calls
        := ( runtime_id,
             attempt,
             Keeper_turn_driver.For_testing.accept_no_progress_should_try_next error )
           :: !gate_calls;
        false)
      ~run_attempt:(fun ~idx:_ ~runtime_id candidate ->
        attempts := !attempts @ [ runtime_id ];
        match candidate with
        | "primary.test_model" ->
          attempt_without_effect
            (Error primary_error)
            (Some checkpoint_after_primary)
        | "fallback.test_model" ->
          Alcotest.fail "no-progress retry gate should block fallback candidate"
        | other -> Alcotest.failf "unexpected candidate %s" other)
      [ "primary.test_model"; "fallback.test_model" ]
  in
  (match result with
   | Error err ->
     Alcotest.(check string)
       "primary no-progress error preserved"
       (Agent_core.Error.to_string primary_error)
       (Agent_core.Error.to_string err)
   | Ok runtime_id ->
     Alcotest.failf "unexpected fallback success: %s" runtime_id);
  Alcotest.(check (list string))
    "attempted candidates"
    [ "primary.test_model" ]
    !attempts;
  (match List.rev !gate_calls with
   | [ (runtime_id, attempt, should_try_next) ] ->
     Alcotest.(check string) "gate runtime" "primary.test_model" runtime_id;
     Alcotest.(check int) "gate attempt" 0 attempt;
     Alcotest.(check bool)
       "gate sees no-progress error"
       true
       should_try_next
   | calls ->
     Alcotest.failf "expected one no-progress gate call, got %d"
       (List.length calls));
  let events = List.rev !events in
  Alcotest.(check (list string))
    "manifest events"
    (List.map event_name
       [
         Runtime_manifest.Runtime_routed;
         Runtime_manifest.Runtime_failed;
       ])
    (List.map (fun (event, _, _) -> event_name event) events)

let accept_no_progress_error ~response_shape ~stop_reason scope =
  Keeper_internal_error.core_error_of_masc_internal_error
    (Keeper_internal_error.Accept_rejected
       { scope
       ; model = Some "runtime"
       ; reason_kind = Some Keeper_internal_error.Accept_no_usable_progress
       ; response_shape
       ; stop_reason
       ; reason = "no usable progress"
       })

(* The three answers the accept gate reads as no progress: nothing, thinking
   only, and a reply cut off at the token limit. *)
let no_progress_heads =
  [ ( "empty"
    , accept_no_progress_error
        ~response_shape:(Some Keeper_internal_error.Accept_response_empty)
        ~stop_reason:None )
  ; ( "thinking only"
    , accept_no_progress_error
        ~response_shape:(Some Keeper_internal_error.Accept_response_thinking_only)
        ~stop_reason:None )
  ; ( "truncated"
    , accept_no_progress_error
        ~response_shape:(Some Keeper_internal_error.Accept_response_blank_text_only)
        ~stop_reason:(Some Agent_core.Types.MaxTokens) )
  ]

(* This pins a premise the deletion of the direct-path rotation relies on, not
   code that deletion changed: with that rotation gone, the lane walk is the
   only way a turn reaches another runtime after a head that made no progress.
   If the walk ever stops at the head, the deletion becomes a regression, and
   this test is what breaks.

   With the walk's default gates, a head that made no progress moves the same
   turn to the lane's next candidate. The defaults are what the one production
   caller passes while no checkpoint stage has been reached: [allow_retry] is
   [same_run_retry_allowed], which is true before a checkpoint and false after
   it, and then the head defers to the next keeper cycle instead. *)
let test_attempt_loop_moves_past_no_progress_by_default () =
  List.iter
    (fun (shape, head_error) ->
       Alcotest.(check bool)
         (shape ^ " is a no-progress answer")
         true
         (Keeper_turn_driver.For_testing.accept_no_progress_should_try_next
            (head_error "primary.test_model"));
       let attempts = ref [] in
       let events = ref [] in
       let result =
         Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
           ~runtime_id:"resilient"
           ~runtime_id_of:(fun runtime_id -> runtime_id)
           ~emit_runtime_manifest:(emit_manifest_collector events)
           ~run_attempt:(fun ~idx:_ ~runtime_id candidate ->
             attempts := !attempts @ [ runtime_id ];
             match candidate with
             | "primary.test_model" ->
               attempt_without_effect (Error (head_error "primary.test_model")) None
             | "fallback.test_model" -> attempt_without_effect (Ok runtime_id) None
             | other -> Alcotest.failf "unexpected candidate %s" other)
           [ "primary.test_model"; "fallback.test_model" ]
       in
       (match result with
        | Ok runtime_id ->
          Alcotest.(check string)
            (shape ^ ": the next lane candidate served")
            "fallback.test_model"
            runtime_id
        | Error err ->
          Alcotest.failf
            "%s: no-progress head ended the walk: %s"
            shape
            (Agent_core.Error.to_string err));
       Alcotest.(check (list string))
         (shape ^ ": the walk tried the head, then the next lane candidate")
         [ "primary.test_model"; "fallback.test_model" ]
         !attempts)
    no_progress_heads

let test_attempt_loop_does_not_gate_network_retry () =
  let attempts = ref [] in
  let gate_called = ref false in
  let events = ref [] in
  let result =
    Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
      ~runtime_id:"resilient"
      ~runtime_id_of:(fun runtime_id -> runtime_id)
      ~emit_runtime_manifest:(emit_manifest_collector events)
      ~allow_accept_no_progress_retry:(fun ~runtime_id:_ ~attempt:_ _ ->
        gate_called := true;
        false)
      ~run_attempt:(fun ~idx:_ ~runtime_id candidate ->
        attempts := !attempts @ [ runtime_id ];
        match candidate with
        | "primary.test_model" ->
          attempt_without_effect
            (Error (retryable_network_error "primary network failed"))
            None
        | "fallback.test_model" -> attempt_without_effect (Ok runtime_id) None
        | other -> Alcotest.failf "unexpected candidate %s" other)
      [ "primary.test_model"; "fallback.test_model" ]
  in
  (match result with
   | Ok runtime_id ->
     Alcotest.(check string) "fallback selected" "fallback.test_model" runtime_id
   | Error e ->
     Alcotest.failf
       "expected fallback success, got %s"
       (Agent_core.Error.to_string e));
  Alcotest.(check bool)
    "network retry does not call no-progress gate"
    false
    !gate_called;
  Alcotest.(check (list string))
    "attempted candidates"
    [ "primary.test_model"; "fallback.test_model" ]
    !attempts;
  Alcotest.(check int)
    "network retry still emits all manifest events"
    4
    (List.length !events)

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

let test_http_429_preserves_unknown_scope_and_fallback () =
  with_runtime_config runtime_toml_quota_lane (fun () ->
    Runtime_quota_window.reset_for_testing ();
    Fun.protect ~finally:Runtime_quota_window.reset_for_testing (fun () ->
      let attempts = ref [] in
      let result = Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
        ~runtime_id:"quota_lane" ~runtime_id_of:Fun.id
        ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
        ~run_attempt:(fun ~idx:_ ~runtime_id _ ->
          attempts := !attempts @ [runtime_id];
          attempt_without_effect (match runtime_id with
            | "shared_a.test_model" -> Error (rate_limit_error_from_a_429
                ~body:{|{"error":{"message":"rate limited"}}|} ())
            | "shared_b.test_model" -> Error (Agent_core.Error.Provider
                (Llm_provider.Error.RateLimit
                  { provider = "shared_b"; retry_after = None; detail = "rate limited" }))
            | "other.test_model" -> Ok runtime_id
            | other -> Alcotest.failf "unexpected candidate %s" other) None)
        ["shared_a.test_model"; "shared_b.test_model"; "other.test_model"] in
      Alcotest.(check (list string)) "both unknown-scope refusals allow sibling and disjoint fallback"
        ["shared_a.test_model"; "shared_b.test_model"; "other.test_model"] !attempts;
      (match result with
       | Ok id -> Alcotest.(check string) "disjoint candidate completes" "other.test_model" id
       | Error error -> Alcotest.failf "fallback failed: %s" (Agent_core.Error.to_string error));
      List.iter (fun id ->
        (match observed_candidate id with
         | Some
             { Runtime_candidate_backpressure.rate_limit =
                 Some (Runtime_candidate_backpressure.Unknown_scope_rate_limit { retry_after = None; _ })
             ; failed_attempt = None
             } -> ()
         | Some _ | None ->
           Alcotest.fail "rate limit must retain unknown scope and absent hint");
        let scope = Option.get (Runtime.quota_scope_of_runtime_id id) in
        Alcotest.(check bool) "no credential quota inferred" false
          (Runtime_quota_window.is_exhausted ~scope ~now:(Unix.gettimeofday ())))
        ["shared_a.test_model"; "shared_b.test_model"];
      Alcotest.(check (list string)) "independent later resolution demotes only observed candidates"
        ["other.test_model"; "shared_a.test_model"; "shared_b.test_model"]
        (backpressure_order ["shared_a.test_model"; "shared_b.test_model"; "other.test_model"])))
;;

(* A 429 that named no wait is a rest MASC chose: it orders the walk and
   takes no candidate out of it (RFC-provider-path-rest 6.1, K4). A wait the
   provider stated is the tests further down. *)
let test_rate_limit_order_never_excludes_and_success_clears () =
  with_runtime_config runtime_toml_quota_lane (fun () ->
    let ids = ["shared_a.test_model"; "shared_b.test_model"] in
    List.iter (fun id ->
      let runtime = Option.get (Runtime.get_runtime_by_id id) in
      Runtime_candidate_backpressure.note_rate_limit ~candidate:runtime.candidate_backpressure
        ~retry_after:None) ids;
    Alcotest.(check (list string)) "all observed candidates remain in declared order"
      ids (backpressure_order ids);
    let attempts = ref [] in
    let result = Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
      ~runtime_id:"quota_lane" ~runtime_id_of:Fun.id
      ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
      ~run_attempt:(fun ~idx:_ ~runtime_id _ ->
        attempts := !attempts @ [runtime_id];
        attempt_without_effect
          (if String.equal runtime_id "shared_a.test_model" then
            Error (rate_limit_error_from_a_429 ~retry_after_header:(Some 300.) ~body:"{}" ())
           else Ok ()) None)
      (backpressure_order ids) in
    (match result with Ok () -> () | Error _ -> Alcotest.fail "all-demoted fallback was blocked");
    Alcotest.(check (list string)) "a rest without a stated time is ordering, not admission"
      ids !attempts;
    Alcotest.(check bool) "success clears the mark" true
      (Option.is_none (observed_candidate "shared_b.test_model"));
    match observed_candidate "shared_a.test_model" with
    | Some
        { Runtime_candidate_backpressure.rate_limit =
            Some (Runtime_candidate_backpressure.Unknown_scope_rate_limit { retry_after = Some seconds; _ })
        ; failed_attempt = _
        } ->
        Alcotest.(check (float 0.)) "actual HTTP header survives driver ingress" 300. seconds
    | Some _ | None ->
        Alcotest.fail "actual Retry-After hint was lost")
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

let failed_attempt_of runtime_id =
  match observed_candidate runtime_id with
  | Some
      { Runtime_candidate_backpressure.failed_attempt =
          Some (Runtime_candidate_backpressure.Failed_attempt { failure; noted_at = _; recorded_by = _ })
      ; rate_limit = _
      } -> Some failure
  | Some { Runtime_candidate_backpressure.failed_attempt = None; rate_limit = _ } | None -> None
;;

let attempt_failure : Runtime_candidate_backpressure.attempt_failure option Alcotest.testable =
  Alcotest.testable
    (fun fmt failure ->
       Format.pp_print_string fmt
         (match failure with
          | None -> "none"
          | Some Runtime_candidate_backpressure.Server_error -> "server_error"
          | Some Runtime_candidate_backpressure.Provider_capacity -> "provider_capacity"
          | Some Runtime_candidate_backpressure.Network_transient -> "network_transient"
          | Some Runtime_candidate_backpressure.Provider_timeout -> "provider_timeout"))
    ( = )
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

(* The manifest sink may yield. An independent walk on the exact same
   candidate can finish before this walk publishes its observation. *)
let test_result_time_precedes_manifest_io () =
  let module B = Runtime_candidate_backpressure in
  with_runtime_config runtime_toml_quota_lane (fun () ->
    reset_quota_lane_rests ();
    Fun.protect ~finally:reset_quota_lane_rests (fun () ->
      let id = "shared_a.test_model" in
      let candidate = quota_lane_candidate id in
      let run outcome =
        let later = ref None in
        let emit_runtime_manifest ?status ?decision:_ _ =
          if status = Some "failed" || status = Some "completed" then (
            (* A strictly later request even on a coarse clock. *)
            let started_at = Float.succ (B.mark_attempt_started ()) in
            later := Some started_at;
            B.note_candidate_success_at ~candidate ~started_at ~answered_at:started_at)
        in
        let result = walk_once ~emit_runtime_manifest (fun _ -> outcome) [id] in
        Alcotest.(check bool) "the original result" (Result.is_ok outcome) (Result.is_ok result);
        Alcotest.(check bool) "the later attempt ran" true (Option.is_some !later);
        let held, answered = B.standing_evidence ~candidate ~now:(Unix.gettimeofday ()) in
        Alcotest.(check bool) "no delayed failure" true (Option.is_none held.failed_attempt);
        Alcotest.(check bool) "no delayed 429" true (Option.is_none held.rate_limit);
        Alcotest.(check (option (float 0.))) "the manifest cannot redate the prior answer"
          !later (Option.map (fun (answer : B.answered) -> answer.at) answered)
      in
      run (Error (retryable_network_error "overlap"));
      run (Error (rate_limit_error_from_a_429 ~retry_after_header:(Some 120.)
        ~body:{|{"error":{"message":"limited"}}|} ()));
      run (Ok ())))
;;

(* A timeout, a server error and a network failure leave the
   same kind of evidence a 429 does, carry no time and make no dispatch wait,
   and an answer from that candidate clears it. Before, the driver recorded
   only 429, 402 and HardQuota, and the next turn led with the dead head. *)
let test_failed_attempts_demote_until_the_candidate_answers () =
  with_runtime_config runtime_toml_quota_lane (fun () ->
    reset_quota_lane_rests ();
    Fun.protect ~finally:reset_quota_lane_rests (fun () ->
      let ids = ["shared_a.test_model"; "shared_b.test_model"; "other.test_model"] in
      let result =
        walk_once
          (function
            | "shared_a.test_model" ->
              Error (Agent_core.Error.Api
                (Agent_core.Retry.Timeout { message = "no first token"; phase = None }))
            | "shared_b.test_model" ->
              Error (Agent_core.Error.Api
                (Agent_core.Retry.ServerError { status = 503; message = "unavailable" }))
            | "other.test_model" -> Ok ()
            | other -> Alcotest.failf "unexpected candidate %s" other)
          ids
      in
      (match result with
       | Ok () -> ()
       | Error error -> Alcotest.failf "fallback failed: %s" (Agent_core.Error.to_string error));
      Alcotest.check attempt_failure "a timeout is evidence"
        (Some Runtime_candidate_backpressure.Provider_timeout) (failed_attempt_of "shared_a.test_model");
      Alcotest.check attempt_failure "a server error is evidence"
        (Some Runtime_candidate_backpressure.Server_error) (failed_attempt_of "shared_b.test_model");
      Alcotest.check attempt_failure "the candidate that answered holds none"
        None (failed_attempt_of "other.test_model");
      Alcotest.(check (list string)) "the next walk leads with the candidate that answered"
        ["other.test_model"; "shared_a.test_model"; "shared_b.test_model"]
        (backpressure_order ids);
      let now = Unix.gettimeofday () in
      List.iter
        (fun id ->
           match Keeper_walk_rest.path_rest ~now id with
           | Keeper_walk_rest.Path_serving -> ()
           | Keeper_walk_rest.Path_resting _ -> Alcotest.failf "%s: a failed attempt made the path rest" id)
        ["shared_a.test_model"; "shared_b.test_model"];
      let (_ : (unit, Agent_core.Error.t) result) =
        walk_once
          (function
            | "shared_a.test_model" -> Ok ()
            | other -> Alcotest.failf "unexpected candidate %s" other)
          ["shared_a.test_model"]
      in
      Alcotest.check attempt_failure "an answer clears the timeout"
        None (failed_attempt_of "shared_a.test_model");
      Alcotest.(check (list string)) "the answered candidate returns to its declared place"
        ["shared_a.test_model"; "other.test_model"; "shared_b.test_model"]
        (backpressure_order ids)))
;;

(* #38061: a head that answers HTTP 529 every turn is a provider out of
   capacity, the same fact a 503 is. The turn walks on to the next candidate,
   the head leaves failed-attempt evidence, and the next walk starts from the
   candidate that answered. Before, the route called a 529 MASC's own
   capacity: no evidence was kept and every turn led with the same head. *)
let test_a_529_head_is_demoted_and_the_walk_moves_on () =
  with_runtime_config runtime_toml_quota_lane (fun () ->
    reset_quota_lane_rests ();
    Fun.protect ~finally:reset_quota_lane_rests (fun () ->
      let head = "shared_a.test_model" and next = "shared_b.test_model" in
      let ids = [ head; next; "other.test_model" ] in
      let attempts = ref [] in
      let result =
        walk_once
          (fun runtime_id ->
             attempts := runtime_id :: !attempts;
             if String.equal runtime_id head
             then Error (Agent_core.Error.Api (Agent_core.Retry.Overloaded { message = "overloaded" }))
             else Ok ())
          ids
      in
      (match result with
       | Ok () -> ()
       | Error error -> Alcotest.failf "the walk did not move on: %s" (Agent_core.Error.to_string error));
      Alcotest.(check (list string)) "the turn walks from the 529 head to the next candidate"
        [ head; next ] (List.rev !attempts);
      Alcotest.check attempt_failure "the 529 head keeps failed-attempt evidence"
        (Some Runtime_candidate_backpressure.Provider_capacity) (failed_attempt_of head);
      Alcotest.(check (list string)) "the next walk leads with the candidate that answered"
        [ next; "other.test_model"; head ]
        (backpressure_order ids);
      let now = Unix.gettimeofday () in
      (match Keeper_walk_rest.path_rest ~now head with
       | Keeper_walk_rest.Path_serving -> ()
       | Keeper_walk_rest.Path_resting _ -> Alcotest.fail "a 529 made the path rest instead of demoting it");
      let overloaded_route =
        Keeper_runtime_failure_route.route_of_error
          ~boundary:Keeper_runtime_failure_route.Agent_core_execution
          (Agent_core.Error.Api (Agent_core.Retry.Overloaded { message = "overloaded" }))
      in
      Alcotest.(check string) "a 529 on the last candidate keeps the cadence, not a capacity wait"
        "no provider wait"
        (describe_dispatch ~now
           (Keeper_walk_rest.next_dispatch_after_failure ~spill:Runtime.Own_assignment_only ~now ~route:overloaded_route
              ~assignment_id:"quota_lane" None))))
;;

(* An attributed empty completion is still an answer from the candidate. It
   must clear stale failure and undated-quota evidence even though the turn
   itself remains an error because it produced no usable assistant content. *)
let test_an_empty_completion_clears_stale_unavailability_evidence () =
  with_runtime_config runtime_toml_quota_lane (fun () ->
    reset_quota_lane_rests ();
    Fun.protect ~finally:reset_quota_lane_rests (fun () ->
      let id = "shared_a.test_model" in
      let runtime = Option.get (Runtime.get_runtime_by_id id) in
      Runtime_candidate_backpressure.note_failed_attempt
        ~candidate:runtime.candidate_backpressure
        ~failure:Runtime_candidate_backpressure.Provider_timeout
        ~recorded_by:test_recorder;
      Runtime_candidate_backpressure.note_rate_limit
        ~candidate:runtime.candidate_backpressure ~retry_after:None;
      let scope = Option.get (Runtime.quota_scope_of_runtime_id id) in
      Runtime_quota_window.note_observed_exhausted ~source:Runtime_quota_window.Provider_quota_refused ~scope;
      let error =
        Agent_core.Error.Provider
          (Llm_provider.Error.EmptyCompletion
             { provider = "openrouter"
             ; stop_reason = Llm_provider.Types.MaxTokens
             ; detail = "empty assistant turn"
             })
      in
      let result = walk_once (fun _ -> Error error) [ id ] in
      (match result with
       | Error _ -> ()
       | Ok () -> Alcotest.fail "an empty completion unexpectedly succeeded");
      Alcotest.(check bool) "the stale candidate evidence is cleared" true
        (Option.is_none (observed_candidate id));
      Alcotest.(check bool) "the undated quota observation is cleared" false
        (Runtime_quota_window.is_exhausted ~scope ~now:(Unix.gettimeofday ()))))
;;
(* A credential denial (401) rotates to the next candidate
   within the turn and leaves no evidence. The next turn tries the head first,
   so a head whose credential works again answers without waiting for a
   restart. A 403 refuses the account instead; the test after this one covers
   it. *)
let test_access_refusal_rotates_this_turn_and_the_next_turn_tries_the_head () =
  with_runtime_config runtime_toml_quota_lane (fun () ->
    Fun.protect ~finally:reset_quota_lane_rests (fun () ->
      let refused = "shared_a.test_model" and fallback = "shared_b.test_model" in
      let ids = [ refused; fallback ] in
      (* 401 is AuthError, which routes to [Auth_failed]. *)
      List.iter
        (fun code ->
           reset_quota_lane_rests ();
           let label what = Printf.sprintf "HTTP %d: %s" code what in
           let attempts = ref [] in
           let access_refusal =
             Agent_core.Provider_failure_attribution.core_error_of_http_error
               ~provider:"candidate-access-fixture"
               (Llm_provider.Http_error.HttpError
                  { code
                  ; body = Llm_provider.Http_error.Received "arbitrary provider denial"
                  ; retry_after_header = None
                  })
           in
           let head_refuses = ref true in
           let turn () =
             walk_once
               (fun runtime_id ->
                  attempts := runtime_id :: !attempts;
                  if String.equal runtime_id refused && !head_refuses
                  then Error access_refusal
                  else Ok ())
               ids
           in
           (match turn () with
            | Ok () -> ()
            | Error error ->
              Alcotest.failf "%s" (label ("access fallback failed: " ^ Agent_core.Error.to_string error)));
           Alcotest.(check (list string)) (label "the refused turn rotates within the declared lane")
             ids (List.rev !attempts);
           Alcotest.(check bool) (label "the refusal leaves no candidate evidence") true
             (Option.is_none (observed_candidate refused));
           Alcotest.(check (list string)) (label "the next turn keeps the declared order")
             ids (backpressure_order ids);
           attempts := [];
           head_refuses := false;
           (match turn () with
            | Ok () -> ()
            | Error error ->
              Alcotest.failf "%s" (label ("restored head failed: " ^ Agent_core.Error.to_string error)));
           Alcotest.(check (list string)) (label "the next turn tries the head first and it answers")
             [ refused ] (List.rev !attempts))
        [ 401 ]))
;;

(* Kimi For Coding answers a spent 5-hour window with this 403, captured from
   api.kimi.com/coding/v1 on 2026-09-25. [type] is the only machine-readable
   field and the same value also answers a client the plan does not admit, so
   nothing here reads it; the status is the fact. *)
let kimi_usage_limit_403_body =
  {|{"error":{"message":"You've reached your 5-hour usage limit. Your quota will reset when the current 5-hour window ends. To continue now, purchase extra usage or upgrade your plan: https://www.kimi.com/membership/subscription?tab=quota","type":"access_terminated_error"}}|}
;;

(* The [other] account of [runtime_toml_quota_lane] with a Kimi usage
   endpoint declared. The fetch is injected, so no request leaves the test. *)
let runtime_toml_quota_lane_with_usage_read =
  runtime_toml_quota_lane
  ^ {|
[providers.other.usage-read]
shape = "kimi-coding-usages"
url = "https://127.0.0.1/coding/v1/usages"
|}
;;

let rfc3339_of_epoch seconds =
  let tm = Unix.gmtime seconds in
  Printf.sprintf "%04d-%02d-%02dT%02d:%02d:%02dZ" (tm.Unix.tm_year + 1900)
    (tm.Unix.tm_mon + 1) tm.Unix.tm_mday tm.Unix.tm_hour tm.Unix.tm_min tm.Unix.tm_sec
;;

(* The shape GET /coding/v1/usages answered on 2026-09-25 while the 5-hour
   window was spent (the plan-period counts and the reset are the test's).
   [usages.limit_5h.used_ratio] is 0 there as well, as it was live
   (MoonshotAI/kimi-code#3951); nothing reads it. *)
let kimi_usages_body ~five_hour_used ~five_hour_reset =
  Printf.sprintf
    {|{"usage":{"limit":"100","used":"66","remaining":"34","resetTime":"2099-09-30T10:10:16.485718Z"},"limits":[{"window":{"duration":300,"timeUnit":"TIME_UNIT_MINUTE"},"detail":{"limit":"100","used":"%d","remaining":"%d","resetTime":"%s"}}],"usages":{"limit_5h":{"used_ratio":0,"reset_time":"%s"},"limit_7d":{"used_ratio":0,"reset_time":"2099-09-30T10:10:15Z"}}}|}
    five_hour_used (100 - five_hour_used) five_hour_reset five_hour_reset
;;

let kimi_account_refusal () =
  Agent_core.Provider_failure_attribution.core_error_of_http_error
    ~provider:"kimi_coding"
    (Llm_provider.Http_error.HttpError
       { code = 403
       ; body = Llm_provider.Http_error.Received kimi_usage_limit_403_body
       ; retry_after_header = None
       })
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

module Usage_read = Runtime_provider_usage_read

(* The production read ([read_runtime_after_account_refusal]) with only the
   GET replaced, asked as the walk asks it: only for a runtime whose provider
   declares a usage read. *)
let read_usage_with ~fetch runtime_id =
  match Runtime.get_runtime_by_id runtime_id with
  | None -> Alcotest.failf "no runtime %s" runtime_id
  | Some runtime ->
    (match Usage_read.http_read_of_runtime runtime with
     | None -> ()
     | Some http ->
       let (_ : Usage_read.account_refusal_outcome) =
         Usage_read.read_runtime_after_account_refusal ~fetch runtime http
       in
       ())
;;

let outcome_label : Usage_read.account_refusal_outcome -> string = function
  | Read (Spent_until _) -> "read: spent until"
  | Read Spent_without_reset -> "read: spent without reset"
  | Read No_window_spent -> "read: no window spent"
  | Read_failed _ -> "read failed"
  | Read_raised name -> "raised " ^ name
  | Skipped Scope_rest_dated -> "skipped: scope rest already dated"
  | Skipped Scope_read_found_no_reset -> "skipped: a read found no reset"
  | Skipped Running_read_rested_nothing -> "skipped: the running read rested nothing"
  | Skipped No_net_or_clock -> "skipped: no net or clock"
;;

(* 2026-09-25: after a restart the lane heads rested on their quota and Kimi,
   declared last, was the one candidate with no mark, so every walk led with
   it and failed 17 of 17 times. The 403 alone rests nothing; the usage read
   it triggers decides. *)
let with_refusal_lane ~toml f =
  with_env "OTHER_QUOTA_TEST_KEY" "fixture-kimi-key" (fun () ->
    with_runtime_config toml (fun () ->
      Fun.protect ~finally:reset_quota_lane_rests (fun () ->
        reset_quota_lane_rests ();
        f ())))
;;

let refused_walk_case ~toml ~usages_body ~refusal check =
  with_refusal_lane ~toml (fun () ->
    let head = "shared_a.test_model"
    and sibling = "shared_b.test_model"
    and refused = "other.test_model" in
    let lane = [ head; sibling; refused ] in
    Runtime_quota_window.note_observed_exhausted ~source:Runtime_quota_window.Provider_quota_refused
      ~scope:(Option.get (Runtime.quota_scope_of_runtime_id head));
    Alcotest.(check (list string)) "the unmarked last candidate leads while the heads rest"
      [ refused; head; sibling ] (backpressure_order lane);
    let fetched = ref [] in
    let fetch ~api_key:_ url =
      fetched := url :: !fetched;
      Ok usages_body
    in
    (match
       walk_once
         ~read_usage_after_account_refusal:(read_usage_with ~fetch)
         (fun _ -> Error refusal)
         [ refused ]
     with
     | Error _ -> ()
     | Ok () -> Alcotest.fail "the refused candidate unexpectedly answered");
    check
      ~fetched:(List.rev !fetched)
      ~refused
      ~refused_scope:(Option.get (Runtime.quota_scope_of_runtime_id refused))
      ~order:(backpressure_order lane)
      ~lane)
;;

let account_refusal_case ~toml ~usages_body check =
  let account_refusal = kimi_account_refusal () in
  (match account_refusal with
   | Agent_core.Error.Api (Llm_provider.Retry.AuthorizationError _) -> ()
   | other ->
     Alcotest.failf "the 403 is not an authorization error: %s"
       (Agent_core.Error.to_string other));
  refused_walk_case ~toml ~usages_body ~refusal:account_refusal
    (fun ~fetched ~refused ~refused_scope ~order ~lane ->
      Alcotest.check attempt_failure "a 403 is never a failed attempt" None
        (failed_attempt_of refused);
      check ~fetched ~refused_scope ~order ~lane)
;;

let test_a_403_with_a_spent_window_rests_until_its_reset () =
  let resets_at = Float.round (Unix.gettimeofday () +. 3600.0) in
  account_refusal_case
    ~toml:runtime_toml_quota_lane_with_usage_read
    ~usages_body:
      (kimi_usages_body ~five_hour_used:100 ~five_hour_reset:(rfc3339_of_epoch resets_at))
    (fun ~fetched ~refused_scope ~order ~lane ->
      Alcotest.(check (list string)) "the declared usage endpoint is read once"
        [ "https://127.0.0.1/coding/v1/usages" ] fetched;
      Alcotest.(check (option (float 0.0))) "the scope rests until the spent window resets"
        (Some resets_at)
        (Runtime_quota_window.active_until ~scope:refused_scope ~now:(Unix.gettimeofday ()));
      Alcotest.(check (list string)) "the refused account rests with the heads in declared order"
        lane order)
;;

let test_a_403_with_spent_window_promotes_before_report_and_deferral () =
  let resets_at = Float.round (Unix.gettimeofday () +. 3600.0) in
  with_refusal_lane ~toml:runtime_toml_quota_lane_with_usage_read (fun () ->
    let refused = "other.test_model" in
    let usages_body =
      kimi_usages_body ~five_hour_used:100 ~five_hour_reset:(rfc3339_of_epoch resets_at)
    in
    let fetch ~api_key:_ _url = Ok usages_body in
    let reported = ref None and release = ref None in
    let deferred = ref false in
    let result =
      Keeper_turn_driver.For_testing.attempt_runtime_candidates
        ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
        ~runtime_id:"quota_lane"
        ~runtime_id_of:Fun.id
        ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
        ~quota_scope_of:Runtime.quota_scope_of_runtime_id
        ~read_usage_after_account_refusal:(read_usage_with ~fetch)
        ~on_lane_terminal_error:(fun t -> release := t.failure_release_at)
        ~on_attempt_error:(fun ~runtime_id:_ ~attempt:_ ~dispatch:_ err ->
          reported := Some err)
        ~tool_results_saved:(fun () -> true)
        ~retry_deferral:
          { Keeper_lane_walk.continuation = resume_chat_operation
          ; on_deferred = (fun _ -> deferred := true)
          }
        ~run_attempt:(fun ~idx:_ ~runtime_id:_ _ ->
          attempt_without_effect (Error (kimi_account_refusal ())) None)
        [ refused ]
    in
    Alcotest.(check (option (float 0.))) "the original usage-read reset" (Some resets_at) !release;
    (match !reported with
     | Some (Agent_core.Error.Provider (Llm_provider.Error.HardQuota { retry_after = Some wait; _ }))
       when wait > 0.0 -> ()
     | Some other ->
       Alcotest.failf "expected on_attempt_error to observe promoted HardQuota, got %s"
         (Agent_core.Error.to_string other)
     | None -> Alcotest.fail "on_attempt_error was not invoked");
    Alcotest.(check bool)
      "promoted HardQuota route admits same-path deferral after saved tool results"
      true !deferred;
    (match result with
     | Error (Agent_core.Error.Provider (Llm_provider.Error.HardQuota { retry_after = Some _; _ })) ->
       ()
     | Error other ->
       Alcotest.failf "expected promoted HardQuota terminal error, got %s"
         (Agent_core.Error.to_string other)
     | Ok () -> Alcotest.fail "unexpected Ok"))
;;

let test_a_403_with_headroom_rests_nothing () =
  account_refusal_case
    ~toml:runtime_toml_quota_lane_with_usage_read
    ~usages_body:
      (kimi_usages_body ~five_hour_used:20 ~five_hour_reset:"2099-09-24T15:10:16Z")
    (fun ~fetched ~refused_scope ~order ~lane ->
      Alcotest.(check int) "the usage endpoint is read" 1 (List.length fetched);
      Alcotest.(check bool) "a refusal with headroom is not a spent quota" false
        (Runtime_quota_window.is_exhausted ~scope:refused_scope ~now:(Unix.gettimeofday ()));
      Alcotest.(check (list string)) "the order is what it was before the 403"
        (match lane with
         | [ head; sibling; refused ] -> [ refused; head; sibling ]
         | _ -> lane)
        order)
;;

let test_a_403_without_usage_read_rests_nothing () =
  account_refusal_case
    ~toml:runtime_toml_quota_lane
    ~usages_body:(kimi_usages_body ~five_hour_used:100 ~five_hour_reset:"2099-09-24T15:10:16Z")
    (fun ~fetched ~refused_scope ~order:_ ~lane:_ ->
      Alcotest.(check (list string)) "nothing is read without usage-read" [] fetched;
      Alcotest.(check bool) "the status alone rests nothing" false
        (Runtime_quota_window.is_exhausted ~scope:refused_scope ~now:(Unix.gettimeofday ())))
;;

(* Ollama Cloud answered a spent session window with this 429 on 2026-10-05
   and 10-06 (the account name and the request ref are the test's). It states
   no wait: no [Retry-After] header and no [retry_after] in the body. *)
let ollama_session_limit_429_body =
  {|{"error":{"message":"you (fixture) have reached your session usage limit, add usage credits: https://ollama.com/settings","type":"api_error","code":null}}|}
;;

let ollama_rate_limit ?retry_after_header () =
  Agent_core.Provider_failure_attribution.core_error_of_http_error
    ~provider:"ollama_cloud"
    (Llm_provider.Http_error.HttpError
       { code = 429
       ; body = Llm_provider.Http_error.Received ollama_session_limit_429_body
       ; retry_after_header
       })
;;

let runtime_toml_quota_lane_with_ollama_balance =
  runtime_toml_quota_lane
  ^ {|
[providers.other.usage-read]
shape = "ollama-balance"
url = "https://127.0.0.1/api/balance"
|}
;;

(* The legacy-plan shape GET /api/balance answers; the percentages and the
   resets are the test's. *)
let ollama_balance_body ~session_remaining ~session_reset =
  Printf.sprintf
    {|{"included":{"session":{"remaining_percent":%s,"resets_at":"%s"},"weekly":{"remaining_percent":40.5,"resets_at":"2099-10-12T00:00:00Z"}},"purchased":{"balance_usd":0}}|}
    session_remaining session_reset
;;

let rate_limit_case ?retry_after_header ~usages_body check =
  let refusal = ollama_rate_limit ?retry_after_header () in
  (match refusal with
   | Agent_core.Error.Api (Llm_provider.Retry.RateLimited _) -> ()
   | other ->
     Alcotest.failf "the 429 is not a rate limit: %s" (Agent_core.Error.to_string other));
  refused_walk_case
    ~toml:runtime_toml_quota_lane_with_ollama_balance
    ~usages_body
    ~refusal
    (fun ~fetched ~refused ~refused_scope ~order:_ ~lane:_ ->
      check ~fetched ~refused ~refused_scope ~now:(Unix.gettimeofday ()))
;;

(* 2026-10-05 and 10-06: after the session window ran out, every keeper on
   the lane called Ollama again about once a minute, because a 429 that
   states no wait rests a path only the throttle floor. *)
let test_a_429_without_a_wait_and_a_spent_window_rests_until_its_reset () =
  let resets_at = Float.round (Unix.gettimeofday () +. 3600.0) in
  rate_limit_case
    ~usages_body:
      (ollama_balance_body ~session_remaining:"0" ~session_reset:(rfc3339_of_epoch resets_at))
    (fun ~fetched ~refused ~refused_scope ~now ->
      Alcotest.(check (list string)) "the declared usage endpoint is read once"
        [ "https://127.0.0.1/api/balance" ] fetched;
      Alcotest.(check (option (float 0.0))) "the scope rests until the spent window resets"
        (Some resets_at)
        (Runtime_quota_window.active_until ~scope:refused_scope ~now);
      match Keeper_walk_rest.path_rest ~now refused with
      | Keeper_walk_rest.Path_resting { release_at; release_basis } ->
        Alcotest.(check (float 0.0)) "the path rests until the reset, not the throttle floor"
          resets_at release_at;
        Alcotest.(check bool) "the reset the read found is the provider's" true
          (match release_basis with
           | Keeper_walk_rest.Stated_by_provider -> true
           | Keeper_walk_rest.Bounded_by_masc -> false)
      | Keeper_walk_rest.Path_serving -> Alcotest.fail "the refused path serves again")
;;

let test_a_429_without_a_wait_and_headroom_rests_only_the_floor () =
  rate_limit_case
    ~usages_body:
      (ollama_balance_body ~session_remaining:"31.5" ~session_reset:"2099-10-07T08:00:00Z")
    (fun ~fetched ~refused ~refused_scope ~now ->
      Alcotest.(check int) "the usage endpoint is read" 1 (List.length fetched);
      Alcotest.(check bool) "a throttle with headroom is not a spent quota" false
        (Runtime_quota_window.is_exhausted ~scope:refused_scope ~now);
      match Keeper_walk_rest.path_rest ~now refused with
      | Keeper_walk_rest.Path_resting { release_at; release_basis = _ } ->
        Alcotest.(check bool) "the path rests the throttle floor" true
          (Float.compare
             release_at
             (now +. Env_config_keeper.KeeperKeepalive.rate_limit_backoff_floor_sec)
           <= 0)
      | Keeper_walk_rest.Path_serving -> Alcotest.fail "a throttled path serves at once")
;;

(* Who set a path's release is read from the rest that ends last, because
   that end is the release. A 429 that states a wait past the fallback cap
   outlasts a quota observation, so the provider set the release; a shorter
   stated wait is outlasted by the cap, so MASC bounded it. *)
let test_the_rest_that_ends_last_names_who_set_the_release () =
  let cap = Env_config_keeper.KeeperKeepalive.rate_limit_backoff_cap_sec () in
  let basis_name = function
    | Keeper_walk_rest.Stated_by_provider -> "stated_by_provider"
    | Keeper_walk_rest.Bounded_by_masc -> "bounded_by_masc"
  in
  List.iter
    (fun (stated_sec, expected, label) ->
       with_runtime_config runtime_toml_quota_lane (fun () ->
         reset_quota_lane_rests ();
         Fun.protect ~finally:reset_quota_lane_rests (fun () ->
           let id = "shared_a.test_model" in
           let runtime = Option.get (Runtime.get_runtime_by_id id) in
           Runtime_candidate_backpressure.note_rate_limit
             ~candidate:runtime.candidate_backpressure ~retry_after:(Some stated_sec);
           Runtime_quota_window.note_observed_exhausted ~source:Runtime_quota_window.Provider_quota_refused
             ~scope:(Option.get (Runtime.quota_scope_of_runtime_id id));
           match Keeper_walk_rest.path_rest ~now:(Unix.gettimeofday ()) id with
           | Keeper_walk_rest.Path_resting { release_basis; release_at = _ } ->
             Alcotest.(check string) label (basis_name expected) (basis_name release_basis)
           | Keeper_walk_rest.Path_serving -> Alcotest.failf "%s: the path serves" label)))
    [ ( cap +. 3600.0
      , Keeper_walk_rest.Stated_by_provider
      , "a stated wait past the cap: the provider set the release" )
    ; ( cap /. 2.0
      , Keeper_walk_rest.Bounded_by_masc
      , "a stated wait inside the cap: MASC bounded the release" )
    ]
;;

let test_a_429_that_states_its_wait_reads_nothing () =
  rate_limit_case
    ~retry_after_header:30.0
    ~usages_body:(ollama_balance_body ~session_remaining:"0" ~session_reset:"2099-10-07T08:00:00Z")
    (fun ~fetched ~refused:_ ~refused_scope ~now ->
      Alcotest.(check (list string)) "a stated wait is not asked about" [] fetched;
      Alcotest.(check bool) "the stated wait rests the path, not the scope" false
        (Runtime_quota_window.is_exhausted ~scope:refused_scope ~now))
;;

(* [quota_lane] as the 2026-11-06 chain [sonnet-500k-then-glm]: a head whose
   account rests for days, then [other] standing for GLM with Z.AI's usage
   endpoint declared. The fetch is injected, so no request leaves the test. *)
let runtime_toml_resting_head_then_glm =
  runtime_toml_quota_lane_of [ "shared_a.test_model"; "other.test_model" ]
  ^ {|
[providers.other.usage-read]
shape = "zai-quota-limit"
url = "https://127.0.0.1/api/monitor/usage/quota/limit"
|}
;;

(* The shape GET /api/monitor/usage/quota/limit answers while the 5-hour
   token window is spent (the reset is the test's). *)
let zai_spent_five_hour_body ~resets_at =
  Printf.sprintf
    {|{"code":200,"msg":"Operation successful","success":true,"data":{"limits":[{"type":"TOKENS_LIMIT","unit":3,"number":5,"percentage":100,"nextResetTime":%.0f}]}}|}
    (resets_at *. 1000.0)
;;

(* The same answer when Z.AI names no reset for the spent window. *)
let zai_spent_five_hour_body_without_reset =
  {|{"code":200,"msg":"Operation successful","success":true,"data":{"limits":[{"type":"TOKENS_LIMIT","unit":3,"number":5,"percentage":100}]}}|}
;;

(* What Agent Core returns for GLM's 1308 (a spent usage window): a hard quota
   whose reset is not stated, because Z.AI writes it only in the message. *)
let glm_spent_window_refusal () =
  Agent_core.Provider_failure_attribution.core_error_of_http_error
    ~provider:"glm-coding"
    (Llm_provider.Http_error.ProviderFailure
       { kind = Llm_provider.Http_error.Hard_quota { retry_after = None }
       ; message =
           "Glm error 1308: Usage limit reached for 5 hour. Your limit will reset at \
            2026-11-06 14:20:44"
       })
;;

(* The 2026-11-06 chain at the moment GLM refused it: the head's account rests
   for three days, GLM's 5-hour window resets in 976 s. [f] gets the two
   runtime ids, GLM's quota scope, GLM's reset, a walk of GLM alone that
   answers [refusal] (GLM's 1308 unless named) and reads its usage with
   [read], and the runtimes whose failure the walks reported, in order. *)
let with_glm_refusing_behind_a_resting_head f =
  with_refusal_lane ~toml:runtime_toml_resting_head_then_glm (fun () ->
    let head = "shared_a.test_model" and glm = "other.test_model" in
    let now = Unix.gettimeofday () in
    let glm_resets_at = Float.round (now +. 976.0) in
    Runtime_quota_window.note_exhausted ~source:Runtime_quota_window.Provider_quota_refused
      ~scope:(Option.get (Runtime.quota_scope_of_runtime_id head))
      ~resets_at:(now +. (3.0 *. 86400.0));
    let refusal = glm_spent_window_refusal () in
    (match refusal with
     | Agent_core.Error.Provider (Llm_provider.Error.HardQuota { retry_after = None; _ }) -> ()
     | other ->
       Alcotest.failf "the refusal is not a hard quota without a reset: %s"
         (Agent_core.Error.to_string other));
    let reported = ref [] in
    let walk ?(refusal = refusal) ~read () =
      match
        walk_once
          ~read_usage_after_account_refusal:read
          ~on_attempt_error:(fun ~runtime_id ~attempt:_ ~dispatch:_ _ ->
            reported := runtime_id :: !reported)
          (fun _ -> Error refusal)
          [ glm ]
      with
      | Error _ -> ()
      | Ok () -> Alcotest.fail "the refused candidate unexpectedly answered"
    in
    f ~now ~head ~glm
      ~glm_scope:(Option.get (Runtime.quota_scope_of_runtime_id glm))
      ~glm_resets_at ~walk ~reported:(fun () -> List.rev !reported))
;;

let hard_quota_without_a_reset =
  Keeper_runtime_failure_route.Retry_after_observed
    { retry_class = (Keeper_runtime_failure_route.Hard_quota Keeper_runtime_failure_route.Provider_quota_refused); retry_after = None }
;;

let quota_lane_wait ~now =
  describe_dispatch ~now
    (Keeper_walk_rest.next_dispatch_after_failure ~spill:Runtime.Own_assignment_only ~now ~route:hard_quota_without_a_reset
       ~assignment_id:"quota_lane" None)
;;

(* 2026-11-06 06:04:32Z: GLM refused wkbl-front's chain with 1308 and came back
   at 06:20:44Z, but the failed cycle planned a 323,727 s wait for the resting
   head: GLM's rest named no time, and the walk then did not promote such a
   path at its release. The usage read dates GLM's rest, so the wait ends when
   GLM's window resets. *)
let test_a_hard_quota_without_a_reset_waits_for_the_dated_usage_window () =
  with_glm_refusing_behind_a_resting_head
    (fun ~now ~head:_ ~glm ~glm_scope:_ ~glm_resets_at ~walk ~reported:_ ->
      let fetched = ref [] in
      let fetch ~api_key:_ url =
        fetched := url :: !fetched;
        Ok (zai_spent_five_hour_body ~resets_at:glm_resets_at)
      in
      walk ~read:(read_usage_with ~fetch) ();
      Alcotest.(check (list string)) "the declared usage endpoint is read once"
        [ "https://127.0.0.1/api/monitor/usage/quota/limit" ] (List.rev !fetched);
      (match Keeper_walk_rest.path_rest ~now glm with
       | Keeper_walk_rest.Path_resting { release_at; release_basis } ->
         Alcotest.(check (float 0.0)) "GLM rests until its window resets" glm_resets_at
           release_at;
         Alcotest.(check bool) "the reset is the one Z.AI stated" true
           (match release_basis with
            | Keeper_walk_rest.Stated_by_provider -> true
            | Keeper_walk_rest.Bounded_by_masc -> false)
       | Keeper_walk_rest.Path_serving -> Alcotest.fail "the refused path serves again");
      Alcotest.(check string) "the failed cycle waits for GLM, not for the resting head"
        (Printf.sprintf "wait %.0fs for %s" (glm_resets_at -. now) glm)
        (quota_lane_wait ~now))
;;

(* The same chain when GLM first answered a 429 that named no wait (a throttle
   such as 1302) and then the 1308. Until 2026-11-06 the throttle's mark held
   GLM behind the resting head until GLM answered, so the window the read
   dated did not shorten the wait and the cycle waited for the head. The
   throttle now holds GLM back only for the floor. *)
let test_a_429_without_a_wait_before_the_1308_still_waits_for_the_dated_window () =
  with_glm_refusing_behind_a_resting_head
    (fun ~now ~head:_ ~glm ~glm_scope:_ ~glm_resets_at ~walk ~reported:_ ->
      walk
        ~refusal:
          (Agent_core.Error.Api
             (Agent_core.Retry.RateLimited { retry_after = None; message = "Glm error 1302" }))
        ~read:(fun _ -> ())
        ();
      walk
        ~read:
          (read_usage_with ~fetch:(fun ~api_key:_ _ ->
             Ok (zai_spent_five_hour_body ~resets_at:glm_resets_at)))
        ();
      Alcotest.(check string) "the failed cycle waits for GLM's reset, not for the resting head"
        (Printf.sprintf "wait %.0fs for %s" (glm_resets_at -. now) glm)
        (quota_lane_wait ~now))
;;

(* A read that fails leaves the refusal's undated rest. That rest must not stop
   the next refusal's read, or the rest stays undated until GLM answers. *)
let test_an_undated_rest_from_a_failed_read_is_dated_by_the_next_refusal () =
  with_glm_refusing_behind_a_resting_head
    (fun ~now ~head:_ ~glm ~glm_scope ~glm_resets_at ~walk ~reported:_ ->
      walk ~read:(read_usage_with ~fetch:(fun ~api_key:_ _ -> failwith "usage read timed out")) ();
      Alcotest.(check bool) "the failed read leaves the refusal's rest" true
        (Runtime_quota_window.is_exhausted ~scope:glm_scope ~now);
      Alcotest.(check (option (float 0.0))) "that rest names no time" None
        (Runtime_quota_window.active_until ~scope:glm_scope ~now);
      let fetched = ref 0 in
      let fetch ~api_key:_ _ =
        incr fetched;
        Ok (zai_spent_five_hour_body ~resets_at:glm_resets_at)
      in
      walk ~read:(read_usage_with ~fetch) ();
      Alcotest.(check int) "the next refusal reads the undated scope" 1 !fetched;
      Alcotest.(check string) "the dated rest lets the cycle wait for GLM"
        (Printf.sprintf "wait %.0fs for %s" (glm_resets_at -. now) glm)
        (quota_lane_wait ~now))
;;

(* A read that found the window spent with no reset has answered what the
   refusal asks; the next refusal reads nothing until a success clears it. A
   read on every refusal would only find the same. *)
let test_a_read_that_found_no_reset_is_not_asked_again () =
  with_glm_refusing_behind_a_resting_head
    (fun ~now ~head:_ ~glm:_ ~glm_scope ~glm_resets_at:_ ~walk ~reported:_ ->
      let fetched = ref 0 in
      let fetch ~api_key:_ _ =
        incr fetched;
        Ok zai_spent_five_hour_body_without_reset
      in
      walk ~read:(read_usage_with ~fetch) ();
      Alcotest.(check int) "the first refusal reads the usage endpoint" 1 !fetched;
      Alcotest.(check bool) "the read rests GLM" true
        (Runtime_quota_window.is_exhausted ~scope:glm_scope ~now);
      walk ~read:(read_usage_with ~fetch) ();
      Alcotest.(check int) "the next refusal does not read again" 1 !fetched)
;;

(* A payment refusal (HTTP 402) takes the hard-quota route but names no usage
   window, so a usage read cannot date its rest; it is not asked. *)
let test_a_payment_refusal_reads_no_usage () =
  with_glm_refusing_behind_a_resting_head
    (fun ~now ~head:_ ~glm:_ ~glm_scope ~glm_resets_at ~walk ~reported:_ ->
      let fetched = ref 0 in
      let fetch ~api_key:_ _ =
        incr fetched;
        Ok (zai_spent_five_hour_body ~resets_at:glm_resets_at)
      in
      walk
        ~refusal:(Agent_core.Error.Api (Agent_core.Retry.PaymentRequired
            { status = 402; retry_after = None; message = "pay" }))
        ~read:(read_usage_with ~fetch)
        ();
      Alcotest.(check int) "a 402 reads no usage" 0 !fetched;
      Alcotest.(check bool) "the 402 still rests the account" true
        (Runtime_quota_window.is_exhausted ~scope:glm_scope ~now))
;;

(* The read is an HTTP GET inside the walk. A turn cancelled while it runs (a
   person queued, a yield) must still leave the refusal recorded, or the next
   turn starts on the spent path, and must still report the failure, or the
   turn's walk evidence loses the refusal that ended it. *)
let test_a_turn_cancelled_during_the_read_still_records_the_refusal () =
  with_glm_refusing_behind_a_resting_head
    (fun ~now ~head:_ ~glm ~glm_scope ~glm_resets_at:_ ~walk ~reported ->
      (match walk ~read:(fun _ -> raise (Eio.Cancel.Cancelled Exit)) () with
       | exception Eio.Cancel.Cancelled _ -> ()
       | () -> Alcotest.fail "the cancelled read did not end the walk");
      Alcotest.(check bool) "the refusal rests GLM before the read starts" true
        (Runtime_quota_window.is_exhausted ~scope:glm_scope ~now);
      Alcotest.(check (list string)) "the cancelled walk still reports GLM's failure"
        [ glm ] (reported ()))
;;

let test_usage_observer_preserves_the_response_clock () =
  with_refusal_lane ~toml:runtime_toml_resting_head_then_glm (fun () ->
    let refused = Option.get (Runtime.get_runtime_by_id "other.test_model") in
    let scope = Runtime_instance.quota_scope_of_runtime refused in
    let http = Option.get (Usage_read.http_read_of_runtime refused) in
    let module Usage = Runtime_provider_usage_window in
    let answered = ref false in
    Fun.protect ~finally:(fun () ->
      Usage.set_record_observer (fun ~scope:_ ~observed_at:_ _ -> ())) @@ fun () ->
    Usage.set_record_observer (fun ~scope:seen ~observed_at _ ->
      if Runtime_quota_window.scope_equal scope seen then (
        answered := true;
        Runtime_quota_window.note_succeeded_at ~scope ~answered_at:observed_at));
    let fetch ~api_key:_ _ = Ok zai_spent_five_hour_body_without_reset in
    (match Usage_read.read_after_account_refusal ~fetch ~scope http with
     | Ok Spent_without_reset -> ()
     | _ -> Alcotest.fail "expected usage without a reset");
    Alcotest.(check bool) "a sibling answered while recording the report" true !answered;
    Alcotest.(check bool) "a late rest cannot cross that answer" false
      (Runtime_quota_window.is_exhausted ~scope ~now:(Unix.gettimeofday ())))
;;

(* The seams of the production read: no Eio context, a raising GET, one read
   per scope at a time that a second caller waits for, and no second read once
   the scope rests. *)
let test_the_read_after_a_403_skips_and_contains_its_failures () =
  with_refusal_lane ~toml:runtime_toml_quota_lane_with_usage_read (fun () ->
    let refused = Option.get (Runtime.get_runtime_by_id "other.test_model") in
    let scope = Runtime_instance.quota_scope_of_runtime refused in
    let http = Option.get (Usage_read.http_read_of_runtime refused) in
    let read ?fetch () =
      outcome_label (Usage_read.read_runtime_after_account_refusal ?fetch refused http)
    in
    Alcotest.(check string) "outside a server there is no net or clock to read with"
      "skipped: no net or clock" (read ());
    Alcotest.(check string) "a raising GET is contained and named by its constructor"
      "raised Failure"
      (read ~fetch:(fun ~api_key:_ _ -> failwith "boom with a secret") ());
    Alcotest.(check bool) "a raising GET rests nothing" false
      (Runtime_quota_window.is_exhausted ~scope ~now:(Unix.gettimeofday ()));
    let resets_at = Float.round (Unix.gettimeofday () +. 3600.0) in
    (* 2026-11-06 06:04:32Z: a Keeper refused while a sibling read the same
       account skipped the read, waited the 60 s floor and was refused again
       (#49193). The second caller now waits for the running read. *)
    let race ~five_hour_used =
      let entered, enter = Eio.Promise.create () in
      let finish, allow_finish = Eio.Promise.create () in
      let first = ref "" and second = ref "" in
      Eio_main.run (fun _env ->
        Eio.Fiber.both
          (fun () ->
            first := read ~fetch:(fun ~api_key:_ _ ->
              Eio.Promise.resolve enter ();
              Eio.Promise.await finish;
              Ok (kimi_usages_body ~five_hour_used ~five_hour_reset:(rfc3339_of_epoch resets_at)))
              ())
          (fun () ->
            Eio.Promise.await entered;
            Eio.Fiber.both
              (fun () ->
                second := read ~fetch:(fun ~api_key:_ _ ->
                  Alcotest.fail "a second read ran while one held the scope") ())
              (fun () -> Eio.Promise.resolve allow_finish ())));
      !first, !second
    in
    let first, second = race ~five_hour_used:20 in
    Alcotest.(check string) "a read with headroom rests nothing" "read: no window spent" first;
    Alcotest.(check string) "the waiting caller does not read again after a read that rested nothing"
      "skipped: the running read rested nothing" second;
    let first, second = race ~five_hour_used:100 in
    Alcotest.(check string) "the first read rests the scope" "read: spent until" first;
    Alcotest.(check string) "a read for the same scope while one runs waits and sees its rest"
      "skipped: scope rest already dated" second;
    Alcotest.(check string) "a scope whose rest is dated is not read again"
      "skipped: scope rest already dated"
      (read ~fetch:(fun ~api_key:_ _ -> Alcotest.fail "a resting scope was read again") ()))
;;

(* A refreshable credential is not refreshed for the diagnostic read after a
   refusal: the read fails without a request. *)
let test_the_read_after_a_403_does_not_refresh_a_credential () =
  Runtime_quota_window.reset_for_testing ();
  let refreshed = ref false in
  let http : Usage_read.http_read =
    { credential =
        ( Llm_provider.Provider_config.Refreshable_credential
            (fun () ->
              refreshed := true;
              Ok (Llm_provider.Secret.of_string "fresh"))
        , Llm_provider.Secret.of_string "materialized" )
    ; usage_read =
        { Runtime_schema.shape = Runtime_schema.Kimi_coding_usages
        ; url = "https://127.0.0.1/coding/v1/usages"
        ; refresh_s = None
        ; credit_url = None
        }
    }
  in
  let scope = Runtime_quota_window.scope_of_credential ~provider_id:"refresh-fixture" None in
  (match
     Usage_read.read_after_account_refusal
       ~fetch:(fun ~api_key:_ _ -> Alcotest.fail "a refreshable credential was sent")
       ~scope
       http
   with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "the read ran with a refreshable credential");
  Alcotest.(check bool) "the credential is not refreshed" false !refreshed
;;
(* The evidence follows the failure route. A closed runtime connection is
   routed as a server error, so it is evidence; MASC's own capacity, a
   candidate that answered badly, and a failure of the turn's input are not
   facts about the candidate. *)
let test_only_the_candidates_own_failures_are_evidence () =
  with_runtime_config runtime_toml_quota_lane (fun () ->
    reset_quota_lane_rests ();
    Fun.protect ~finally:reset_quota_lane_rests (fun () ->
      let one id error =
        let (_ : (unit, Agent_core.Error.t) result) =
          walk_once (fun _ -> Error error) [id]
        in
        failed_attempt_of id
      in
      Alcotest.check attempt_failure "a closed runtime connection"
        (Some Runtime_candidate_backpressure.Server_error)
        (one "shared_a.test_model"
           (Keeper_internal_error.core_error_of_masc_internal_error
              (Keeper_internal_error.Runtime_connection_closed
                 { runtime_id = "shared_a.test_model"; detail = "stdout closed"; turn_accepted = true })));
      Alcotest.check attempt_failure "a network failure"
        (Some Runtime_candidate_backpressure.Network_transient)
        (one "shared_b.test_model" (retryable_network_error "connection refused"));
      reset_quota_lane_rests ();
      (* #38403: the request never left, so it is no fact about the
         candidate (RFC #52028 §3.6). *)
      Alcotest.check attempt_failure "a connection that did not open"
        None
        (one "shared_b.test_model"
           (Agent_core.Error.Api
              (Agent_core.Retry.Connect_failed
                 { message = "connection refused"; kind = Llm_provider.Http_error.Connection_refused })));
      reset_quota_lane_rests ();
      Alcotest.check attempt_failure "a provider overload (HTTP 529)"
        (Some Runtime_candidate_backpressure.Provider_capacity)
        (one "shared_a.test_model"
           (Agent_core.Error.Api (Agent_core.Retry.Overloaded { message = "overloaded" })));
      reset_quota_lane_rests ();
      Alcotest.check attempt_failure "a provider that sent no first token"
        (Some Runtime_candidate_backpressure.Provider_timeout)
        (one "shared_a.test_model"
           (Agent_core.Error.Provider
              (Llm_provider.Error.Timeout
                 { provider = "shared_a"
                 ; timeout_phase = Some Llm_provider.Http_error.First_token
                 ; detail = "no first token"
                 })));
      reset_quota_lane_rests ();
      List.iter
        (fun (label, error) ->
           Alcotest.check attempt_failure label None (one "other.test_model" error);
           Alcotest.(check bool) (label ^ " leaves no rate limit either") true
             (Option.is_none (observed_candidate "other.test_model")))
        [ "a permit that MASC's own queue never granted"
        , Agent_core.Error.Provider
            (Llm_provider.Error.Timeout
               { provider = "other"
               ; timeout_phase = Some Llm_provider.Http_error.Queue
               ; detail = "no admission permit"
               })
        ; "local capacity that expired before sending"
        , Agent_core.Error.Api
            (Agent_core.Retry.Timeout
               { message = "capacity"; phase = Some Llm_provider.Http_error.Capacity_backpressure })
        ; "a model the provider does not serve"
        , Agent_core.Error.Api (Agent_core.Retry.NotFound { message = "no such model" })
        ; "a context overflow is the turn's input"
        , Agent_core.Error.Api
            (Agent_core.Retry.ContextOverflow { message = "too long"; limit = None })
        ]))
;;

(* #38403: a host without network fails every candidate with a connection that
   did not open. The walk still moves on, but no candidate moves in any
   Keeper's order, and a mark already held is neither replaced nor cleared.
   A failure after the request left still marks the candidate (RFC-0458
   §3.4): the recorder's next fresh walk calls it again, every other walk
   puts it behind (RFC #52028 §3.6). *)
let test_a_connection_that_did_not_open_keeps_the_order () =
  with_runtime_config runtime_toml_quota_lane (fun () ->
    reset_quota_lane_rests ();
    Fun.protect ~finally:reset_quota_lane_rests (fun () ->
      let ids = [ "shared_a.test_model"; "shared_b.test_model"; "other.test_model" ] in
      let peer = Runtime_candidate_backpressure.keeper_recorder ~keeper_name:"peer-keeper" in
      let fresh_order recorder =
        match
          Keeper_walk_order.assignment_walk_order ~spill:Runtime.Own_assignment_only ~walk:(Keeper_walk_owner.Fresh_walk_by recorder)
            ~now:(Unix.gettimeofday ()) "quota_lane"
        with
        | Ok { Keeper_walk_order.order; _ } -> order
        | Error Keeper_walk_order.Assignment_missing ->
          Alcotest.fail "the lane resolves"
      in
      let not_opened kind =
        Error
          (Agent_core.Error.Api
             (Agent_core.Retry.Connect_failed { message = "could not open"; kind }))
      in
      let attempts = ref [] in
      let walk outcomes =
        walk_once
          (fun id ->
             attempts := !attempts @ [ id ];
             outcomes id)
          ids
      in
      (match
         walk (function
           | "shared_a.test_model" -> not_opened Llm_provider.Http_error.Dns_failure
           | "shared_b.test_model" -> not_opened Llm_provider.Http_error.Connection_refused
           | "other.test_model" -> Ok ()
           | other -> Alcotest.failf "unexpected candidate %s" other)
       with
       | Ok () -> ()
       | Error error -> Alcotest.failf "the walk stopped: %s" (Agent_core.Error.to_string error));
      Alcotest.(check (list string)) "the walk still moves past both" ids !attempts;
      List.iter
        (fun id -> Alcotest.check attempt_failure (id ^ " holds no mark") None (failed_attempt_of id))
        ids;
      Alcotest.(check (list string)) "a deferred walk keeps the declared order" ids
        (backpressure_order ids);
      Alcotest.(check (list string)) "the recorder's fresh walk keeps it" ids
        (fresh_order test_recorder);
      Alcotest.(check (list string)) "a peer's fresh walk keeps it" ids (fresh_order peer);
      reset_quota_lane_rests ();
      Runtime_candidate_backpressure.note_failed_attempt
        ~candidate:(quota_lane_candidate "shared_a.test_model")
        ~failure:Runtime_candidate_backpressure.Provider_timeout
        ~recorded_by:peer;
      let (_ : (unit, Agent_core.Error.t) result) =
        walk_once
          (fun _ -> not_opened Llm_provider.Http_error.Dns_failure)
          [ "shared_a.test_model" ]
      in
      Alcotest.check attempt_failure "a mark already held stays as it was"
        (Some Runtime_candidate_backpressure.Provider_timeout)
        (failed_attempt_of "shared_a.test_model");
      Alcotest.(check (list string)) "and keeps the peer's mark for this Keeper"
        [ "shared_b.test_model"; "other.test_model"; "shared_a.test_model" ]
        (fresh_order test_recorder);
      reset_quota_lane_rests ();
      let (_ : (unit, Agent_core.Error.t) result) =
        walk (function
          | "shared_a.test_model" ->
            Error
              (Agent_core.Error.Api
                 (Agent_core.Retry.NetworkError
                    { message = "reset"; kind = Llm_provider.Http_error.Connection_reset }))
          | "shared_b.test_model" ->
            Error
              (Agent_core.Error.Provider
                 (Llm_provider.Error.Timeout
                    { provider = "shared_b"
                    ; timeout_phase = Some Llm_provider.Http_error.First_token
                    ; detail = "no first token"
                    }))
          | "other.test_model" -> Ok ()
          | other -> Alcotest.failf "unexpected candidate %s" other)
      in
      Alcotest.check attempt_failure "a network failure after sending marks"
        (Some Runtime_candidate_backpressure.Network_transient)
        (failed_attempt_of "shared_a.test_model");
      Alcotest.check attempt_failure "a provider timeout marks"
        (Some Runtime_candidate_backpressure.Provider_timeout)
        (failed_attempt_of "shared_b.test_model");
      Alcotest.(check (list string)) "the recorder calls both again" ids
        (fresh_order test_recorder);
      Alcotest.(check (list string)) "a peer puts both behind"
        [ "other.test_model"; "shared_a.test_model"; "shared_b.test_model" ]
        (fresh_order peer);
      Alcotest.(check (list string)) "a deferred walk puts both behind"
        [ "other.test_model"; "shared_a.test_model"; "shared_b.test_model" ]
        (backpressure_order ids)))
;;

(* An attempt that yielded before its first token never heard from the
   candidate, so it must not clear evidence that it was down. *)
let test_a_yield_before_the_first_token_clears_no_evidence () =
  with_runtime_config runtime_toml_quota_lane (fun () ->
    reset_quota_lane_rests ();
    Fun.protect ~finally:reset_quota_lane_rests (fun () ->
      let id = "shared_a.test_model" in
      let runtime = Option.get (Runtime.get_runtime_by_id id) in
      Runtime_candidate_backpressure.note_failed_attempt
        ~candidate:runtime.candidate_backpressure
        ~failure:Runtime_candidate_backpressure.Provider_timeout
        ~recorded_by:test_recorder;
      Runtime_candidate_backpressure.note_rate_limit
        ~candidate:runtime.candidate_backpressure ~retry_after:None;
      let scope = Option.get (Runtime.quota_scope_of_runtime_id id) in
      Runtime_quota_window.note_observed_exhausted ~source:Runtime_quota_window.Provider_quota_refused ~scope;
      let (_ : (unit, Agent_core.Error.t) result) =
        walk_once ~provider_answered:(fun () -> false) (fun _ -> Ok ()) [id]
      in
      Alcotest.(check bool) "the observed quota survives the yield" true
        (Runtime_quota_window.is_exhausted ~scope ~now:(Unix.gettimeofday ()));
      Alcotest.check attempt_failure "the timeout survives the yield"
        (Some Runtime_candidate_backpressure.Provider_timeout) (failed_attempt_of id);
      Alcotest.(check bool) "the rate limit survives the yield" true
        (match observed_candidate id with
         | Some { Runtime_candidate_backpressure.rate_limit = Some _; failed_attempt = _ } -> true
         | Some { Runtime_candidate_backpressure.rate_limit = None; failed_attempt = _ } | None -> false)))
;;

(* The review of this change found a failed path waiting for a resting one:
   with the failed attempt behind a path told to rest, the next dispatch waited
   for that head's release though the failed path could serve now. *)
let test_a_path_that_only_failed_walks_before_one_told_to_rest () =
  with_runtime_config runtime_toml_quota_lane (fun () ->
    reset_quota_lane_rests ();
    Fun.protect ~finally:reset_quota_lane_rests (fun () ->
      let resting = "shared_a.test_model" and failed = "other.test_model" in
      Runtime_quota_window.note_observed_exhausted ~source:Runtime_quota_window.Provider_quota_refused
        ~scope:(Option.get (Runtime.quota_scope_of_runtime_id resting));
      Runtime_candidate_backpressure.note_failed_attempt
        ~candidate:(quota_lane_candidate failed)
        ~failure:Runtime_candidate_backpressure.Provider_timeout
        ~recorded_by:test_recorder;
      Alcotest.(check (list string)) "the failed path walks before the resting one"
        [ failed; resting ]
        (backpressure_order [ resting; failed ]);
      let now = Unix.gettimeofday () in
      Alcotest.(check string) "and the next dispatch goes to it now"
        ("dispatch " ^ failed)
        (describe_dispatch ~now
           (Keeper_walk_rest.next_dispatch_after_failure ~spill:Runtime.Own_assignment_only ~now ~route:rate_limited_route
              ~assignment_id:"quota_lane" (Some (quota_lane_suffix [ resting; failed ]))))))
;;

(* 402 still records through the route: the credential's quota window. *)
let test_payment_required_still_exhausts_the_quota_scope () =
  with_runtime_config runtime_toml_quota_lane (fun () ->
    reset_quota_lane_rests ();
    Fun.protect ~finally:reset_quota_lane_rests (fun () ->
      let id = "other.test_model" in
      let (_ : (unit, Agent_core.Error.t) result) =
        walk_once
          (fun _ -> Error (Agent_core.Error.Api (Agent_core.Retry.PaymentRequired
              { status = 402; retry_after = None; message = "pay" })))
          [ id ]
      in
      Alcotest.(check bool) "the quota scope is exhausted" true
        (Runtime_quota_window.is_exhausted
           ~scope:(Option.get (Runtime.quota_scope_of_runtime_id id))
           ~now:(Unix.gettimeofday ()))))
;;

(* A refused credential is kept for the runtime list until a call on the same
   credential is answered. It is not a rest: the scope stays callable. *)
let test_a_refused_credential_is_shown_until_the_scope_answers () =
  with_runtime_config runtime_toml_quota_lane (fun () ->
    reset_quota_lane_rests ();
    Fun.protect ~finally:reset_quota_lane_rests (fun () ->
      let id = "other.test_model" in
      let scope = Option.get (Runtime.quota_scope_of_runtime_id id) in
      let before = Unix.gettimeofday () in
      let (_ : (unit, Agent_core.Error.t) result) =
        walk_once
          (fun _ ->
             Error (Agent_core.Error.Api (Agent_core.Retry.AuthError { message = "invalid x-api-key" })))
          [ id ]
      in
      (match Runtime_credential_refusal.refused_at ~scope with
       | Some at -> Alcotest.(check bool) "noted at the refusal" true (Float.compare at before >= 0)
       | None -> Alcotest.fail "the refused credential left no observation");
      Alcotest.(check bool) "a refused credential rests nothing" false
        (Runtime_quota_window.is_exhausted ~scope ~now:(Unix.gettimeofday ()));
      Runtime_candidate_standing.observe ~candidate:None ~quota_scope:(Some scope)
        (Runtime_candidate_standing.Answered { started_at = None });
      Alcotest.(check (option (float 0.))) "an answer clears it" None
        (Runtime_credential_refusal.refused_at ~scope)))
;;

(* The refusal table is one per process and keyed by credential, so the
   runtime test snapshot carries it: a refusal one case notes is gone when the
   case restores, and one held before the case comes back. *)
let test_the_runtime_test_snapshot_carries_credential_refusals () =
  let scope = Runtime_quota_window.scope_of_key_file "/runtime-snapshot-test-key" in
  let refused () = Runtime_credential_refusal.refused_at ~scope in
  Runtime_credential_refusal.note_answered ~scope;
  let snapshot = Runtime_config_commit.For_testing.snapshot () in
  Runtime_credential_refusal.note_refused ~scope ~at:1.
    Runtime_credential_refusal.Credential_rejected;
  Runtime_config_commit.For_testing.restore snapshot;
  Alcotest.(check (option (float 0.))) "a refusal noted after the snapshot is gone" None
    (refused ());
  Runtime_credential_refusal.note_refused ~scope ~at:2.
    Runtime_credential_refusal.Credential_rejected;
  let snapshot = Runtime_config_commit.For_testing.snapshot () in
  Runtime_credential_refusal.note_answered ~scope;
  Runtime_config_commit.For_testing.restore snapshot;
  Alcotest.(check (option (float 0.))) "a refusal held at the snapshot comes back" (Some 2.)
    (refused ());
  Runtime_credential_refusal.note_answered ~scope
;;

(* RFC quotas-says-who-works-what-is-usable-and-when-limits-free §4 Q1 (라):
   a refusal without a reason is told from a scope that refuses every
   request by the smallest request on the same credential, sent before the
   scope's next attempt. *)
module Scope_probe = Masc.Keeper_scope_probe

let refused_without_reason_error =
  Agent_core.Error.Api
    (Agent_core.Retry.InvalidRequest
       { message = "refused"; reason = Agent_core.Retry.Unknown_invalid_request })

let payment_error =
  Agent_core.Error.Api (Agent_core.Retry.PaymentRequired
      { status = 402; retry_after = None; message = "pay" })

let with_probe_scope f =
  with_runtime_config runtime_toml_quota_lane (fun () ->
    let scope = Option.get (Runtime.quota_scope_of_runtime_id "other.test_model") in
    let clear () =
      Runtime_quota_window.reset_for_testing ();
      Runtime_credential_refusal.note_answered ~scope
    in
    clear ();
    Fun.protect ~finally:clear (fun () -> f scope))
;;

type probe_attempt =
  | Sent of (unit, Agent_core.Error.t) result
  | Skipped of Agent_core.Error.t

(* [around_attempt] over a counted probe that answers [probe_answers] in
   order and a send that answers [sent]. *)
let run_probe_attempt ~scope ~probe_answers ~sent =
  let probes = ref 0 and sends = ref 0 in
  let answers = ref probe_answers in
  let probe () =
    incr probes;
    match !answers with
    | answer :: rest ->
      answers := rest;
      answer
    | [] -> Alcotest.fail "the attempt asked for more probes than the test gave"
  in
  let result =
    Scope_probe.around_attempt
      ~now:(fun () -> 1_000.) ~result_time:(fun () -> 1_000.)
      ~scope
      ~candidate:(quota_lane_candidate "other.test_model")
      ~waiting_error:(fun ~release_at:_ -> Alcotest.fail "unexpected provider wait")
      ~probe
      ~send:(fun () ->
        incr sends;
        Sent sent)
      ~error_of:(function
        | Sent (Error error) | Skipped error -> Some error
        | Sent (Ok ()) -> None)
      ~skipped:(fun error -> Skipped error)
  in
  result, !probes, !sends
;;

let refusal_kind =
  Alcotest.testable
    (fun fmt -> function
       | Runtime_credential_refusal.Credential_rejected ->
         Format.pp_print_string fmt "credential_rejected"
       | Runtime_credential_refusal.Refused_without_reason ->
         Format.pp_print_string fmt "refused_without_reason"
       | Runtime_credential_refusal.Every_request_refused ->
         Format.pp_print_string fmt "every_request_refused")
    ( = )

let check_note label scope expected =
  Alcotest.(check (option refusal_kind)) label expected
    (Option.map fst (Runtime_credential_refusal.refused ~scope))

let test_a_refusal_without_a_reason_is_told_apart_by_type () =
  Alcotest.(check bool) "an unknown 400 is a refusal without a reason" true
    (Scope_probe.refused_without_reason refused_without_reason_error);
  List.iter
    (fun (label, error) ->
       Alcotest.(check bool) label false (Scope_probe.refused_without_reason error))
    [ ( "a size refusal names its reason"
      , Agent_core.Error.Api
          (Agent_core.Retry.InvalidRequest
             { message = "too large"
             ; reason = Agent_core.Retry.Request_body_refused_by_provider { status = 413 }
             }) )
    ; ( "a status no arm names is not a 400"
      , Agent_core.Error.Api
          (Agent_core.Retry.InvalidRequest
             { message = "timeout"; reason = Agent_core.Retry.Unclassified_status { status = 408 } }) )
    ; ( "a refused key is a credential fact"
      , Agent_core.Error.Api (Agent_core.Retry.AuthError { message = "invalid x-api-key" }) )
    ; "a 402 is a payment fact", payment_error
    ]
;;

let test_the_smallest_request_carries_one_sentence_and_the_bindings_bounds () =
  let config =
    { (Llm_provider.Provider_config.make
         ~kind:Llm_provider.Provider_config.Anthropic
         ~model_id:"probe-test" ~base_url:"http://127.0.0.1:1" ())
      with
      system_prompt = Some "a long Keeper prompt"
    ; system_prompt_cache_prefix = Some "a long"
    ; explicit_context_cache_ttl_s = Some 60
    ; cache_session_key = Some "a real turn"
    ; store = Some true
    ; cache_system_prompt = true
    ; cache_extended_ttl = true
    ; prompt_cache_retention = Some Llm_provider.Provider_config.Prompt_cache_24h
    ; max_tokens = Some 32_000
    ; enable_thinking = Some true
    ; response_format = Llm_provider.Types.JsonMode
    ; tool_choice = Some Llm_provider.Types.Auto
    ; output_media = Some Llm_provider.Provider_config.default_image_generation_options
    ; previous_response_id = Some "resp-earlier-turn"
    }
  in
  let sent, messages = Scope_probe.probe_request config in
  Alcotest.(check (option int)) "the binding's output bound" config.max_tokens sent.max_tokens;
  Alcotest.(check (option bool)) "the binding's thinking" config.enable_thinking
    sent.enable_thinking;
  Alcotest.(check (option string)) "no earlier response" None sent.previous_response_id;
  Alcotest.(check (option string)) "no system prompt" None sent.system_prompt;
  Alcotest.(check (option string)) "no prefix" None sent.system_prompt_cache_prefix;
  Alcotest.(check (option int)) "no explicit cache" None sent.explicit_context_cache_ttl_s;
  Alcotest.(check (option string)) "no turn routing key" None sent.cache_session_key;
  Alcotest.(check (option bool)) "do not store the probe" (Some false) sent.store;
  Alcotest.(check bool) "no prefix caching" false sent.cache_system_prompt;
  Alcotest.(check bool) "no cache extension" false sent.cache_extended_ttl;
  Alcotest.(check bool) "no turn retention" true (Option.is_none sent.prompt_cache_retention);
  Alcotest.(check bool) "no output format" true (sent.response_format = Llm_provider.Types.Off);
  Alcotest.(check bool) "no tool choice" true (Option.is_none sent.tool_choice);
  Alcotest.(check bool) "no output media" true (Option.is_none sent.output_media);
  Alcotest.(check string) "the same binding" config.model_id sent.model_id;
  Alcotest.(check int) "one message" 1 (List.length messages)
;;

let test_a_refusal_without_a_reason_is_noted_and_sends_nothing_more () =
  with_probe_scope (fun scope ->
    let result, probes, sends =
      run_probe_attempt ~scope ~probe_answers:[] ~sent:(Error refused_without_reason_error)
    in
    Alcotest.(check int) "the turn request went once" 1 sends;
    Alcotest.(check int) "no smallest request in the failing attempt" 0 probes;
    Alcotest.(check bool) "the turn's own error is returned" true
      (result = Sent (Error refused_without_reason_error));
    check_note "the scope is noted" scope
      (Some Runtime_credential_refusal.Refused_without_reason);
    Alcotest.(check (option (float 0.))) "a note alone is no account fact" None
      (Runtime_credential_refusal.refused_at ~scope))
;;

let test_a_noted_scope_whose_smallest_request_is_refused_is_not_sent_the_turn () =
  with_probe_scope (fun scope ->
    List.iter
      (fun noted ->
         Runtime_credential_refusal.note_refused ~scope ~at:1. noted;
         let result, probes, sends =
           run_probe_attempt ~scope
             ~probe_answers:[ Scope_probe.Refused_without_reason refused_without_reason_error ]
             ~sent:(Ok ())
         in
         Alcotest.(check int) "the turn request is not sent" 0 sends;
         Alcotest.(check int) "one smallest request" 1 probes;
         Alcotest.(check bool) "the smallest request's refusal is the attempt's" true
           (result = Skipped refused_without_reason_error);
         check_note "the scope refuses every request" scope
           (Some Runtime_credential_refusal.Every_request_refused);
         Alcotest.(check (option (float 0.))) "an account fact, noted now" (Some 1_000.)
           (Runtime_credential_refusal.refused_at ~scope))
      [ Runtime_credential_refusal.Refused_without_reason
      ; Runtime_credential_refusal.Every_request_refused
      ])
;;

let test_an_answered_smallest_request_clears_the_note_and_sends_the_turn () =
  with_probe_scope (fun scope ->
    Runtime_credential_refusal.note_refused ~scope ~at:1.
      Runtime_credential_refusal.Every_request_refused;
    let result, probes, sends =
      run_probe_attempt ~scope ~probe_answers:[ Scope_probe.Answered ] ~sent:(Ok ())
    in
    Alcotest.(check int) "the turn request is sent" 1 sends;
    Alcotest.(check int) "one smallest request" 1 probes;
    Alcotest.(check bool) "the turn's answer is returned" true (result = Sent (Ok ()));
    check_note "the answer cleared the note" scope None;
    let (_ : probe_attempt), probes, (_ : int) =
      run_probe_attempt ~scope ~probe_answers:[ Scope_probe.Answered ]
        ~sent:(Error refused_without_reason_error)
    in
    Alcotest.(check int) "a cleared scope sends no smallest request" 0 probes;
    check_note "the turn's own refusal is noted again" scope
      (Some Runtime_credential_refusal.Refused_without_reason))
;;

let test_an_inconclusive_smallest_request_sends_the_turn_and_keeps_the_account_fact () =
  with_probe_scope (fun scope ->
    Runtime_credential_refusal.note_refused ~scope ~at:1.
      Runtime_credential_refusal.Every_request_refused;
    let (_ : probe_attempt), probes, sends =
      run_probe_attempt ~scope
        ~probe_answers:[ Scope_probe.Inconclusive (retryable_network_error "probe timed out") ]
        ~sent:(Error refused_without_reason_error)
    in
    Alcotest.(check int) "the turn request is sent" 1 sends;
    Alcotest.(check int) "one smallest request" 1 probes;
    check_note "the turn's refusal does not weaken the account fact" scope
      (Some Runtime_credential_refusal.Every_request_refused))
;;

let test_other_outcomes_send_no_smallest_request_and_note_nothing () =
  with_probe_scope (fun scope ->
    let (_ : probe_attempt), probes, (_ : int) =
      run_probe_attempt ~scope ~probe_answers:[] ~sent:(Error payment_error)
    in
    Alcotest.(check int) "a failure with a reason sends none" 0 probes;
    check_note "a failure with a reason notes nothing here" scope None;
    let (_ : probe_attempt), probes, (_ : int) =
      run_probe_attempt ~scope ~probe_answers:[] ~sent:(Ok ())
    in
    Alcotest.(check int) "an answer sends none" 0 probes;
    Runtime_credential_refusal.note_refused ~scope ~at:1.
      Runtime_credential_refusal.Credential_rejected;
    let (_ : probe_attempt), probes, (_ : int) =
      run_probe_attempt ~scope ~probe_answers:[] ~sent:(Ok ())
    in
    Alcotest.(check int) "a refused credential sends none" 0 probes)
;;

(* A hint that names no time -- zero, negative, NaN -- must not be planted as
   a reset: that window is already over, and it replaces the observation the
   scope was carrying, leaving an exhausted account looking available. *)
let test_a_quota_hint_that_names_no_time_is_recorded_as_observed () =
  with_runtime_config runtime_toml_quota_lane (fun () ->
    List.iter
      (fun retry_after ->
         reset_quota_lane_rests ();
         let id = "other.test_model" in
         let (_ : (unit, Agent_core.Error.t) result) =
           walk_once
             (fun _ ->
                Error
                  (Agent_core.Error.Provider
                     (Llm_provider.Error.HardQuota
                        { provider = "other"
                        ; refusal = Llm_provider.Retry.Limit_spent
                        ; retry_after
                        ; detail = "out of credit"
                        })))
             [ id ]
         in
         Alcotest.(check bool)
           (match retry_after with
            | None -> "no hint"
            | Some hint -> Printf.sprintf "a hint of %.1f" hint)
           true
           (Runtime_quota_window.is_exhausted
              ~scope:(Option.get (Runtime.quota_scope_of_runtime_id id))
              ~now:(Unix.gettimeofday () +. 1.0)))
      [ None; Some 0.0; Some (-30.0); Some Float.nan ];
    reset_quota_lane_rests ())
;;

let test_a_wait_learned_during_check_leaves_another_account_callable () =
  with_runtime_config runtime_toml_quota_lane (fun () ->
    reset_quota_lane_rests ();
    Fun.protect ~finally:reset_quota_lane_rests (fun () ->
      let first = "shared_a.test_model" and other = "other.test_model" in
      let scope = Option.get (Runtime.quota_scope_of_runtime_id first) in
      let attempted = ref [] in
      let try_candidate runtime_id =
        attempted := runtime_id :: !attempted;
        if String.equal runtime_id first then (
          let release_at = Unix.gettimeofday () +. 60. in
          Runtime_quota_window.note_exhausted ~scope ~source:Payment_refused
            ~resets_at:release_at;
          Error (Keeper_internal_error.core_error_of_masc_internal_error
                   (Provider_paths_waiting { runtime_id; release_at })))
        else Ok ()
      in
      let result = walk_once try_candidate [first; "shared_b.test_model"; other] in
      Alcotest.(check bool) "other account answers" true (Result.is_ok result);
      Alcotest.(check (list string)) "skip the held sibling, try the other account"
        [first; other] (List.rev !attempted)))
;;

let test_the_production_answer_test_reads_provider_turns () =
  let yielded =
    { (completed_run_result ()) with
      stop_reason = Runtime_agent.Yielded_to_durable_stimulus
        { turns_used = 0; provider_turn_ordinal = 17 } }
  in
  Alcotest.(check bool) "actual yield ordinal witnesses an answer even when count is zero" true
    (Keeper_turn_driver.For_testing.run_result_answered yielded);
  Alcotest.(check bool) "restored count does not replace the successful ordinal" true
    (Keeper_turn_driver.For_testing.run_result_answered
       { yielded with stop_reason = Runtime_agent.Yielded_to_durable_stimulus
           { turns_used = 91; provider_turn_ordinal = 17 } });
  Alcotest.(check bool) "the valid first ordinal zero witnesses a completed response" true
    (Keeper_turn_driver.For_testing.run_result_answered
       { yielded with stop_reason = Runtime_agent.Completed { provider_turn_ordinal = 0 } });
  let request : Agent_core.Error.input_required =
    { request_id = "restored-input-only"; participant_name = None
    ; question = "Which repository?"; schema = None; timeout_s = None
    ; created_at = 1_000.0 } in
  Alcotest.(check bool) "a large restored input-required count cannot clear candidate evidence" false
    (Keeper_turn_driver.For_testing.run_result_answered
       { yielded with turns = 91
       ; stop_reason = Runtime_agent.InputRequired { turns_used = 91; request } })
;;

(* RFC-provider-path-rest §3.3 and #34653: the head of a deferred suffix in
   walk order decides whether a failed cycle waits. A serving head takes the
   input at once. A resting head waits until the next turn's head can serve,
   and that wait does not serve a wakeup before it ends, so a stimulus arriving
   meanwhile cannot re-dispatch a resting path. The lane is the two shared
   paths, so the two-path walk is the whole lane. *)
let test_a_deferred_suffix_waits_only_while_its_walk_head_rests () =
  with_runtime_config
    (runtime_toml_quota_lane_of [ "shared_a.test_model"; "shared_b.test_model" ])
    (fun () ->
    Fun.protect ~finally:Runtime_quota_window.reset_for_testing (fun () ->
      reset_quota_lane_rests ();
      let now = Unix.gettimeofday () in
      Runtime_candidate_backpressure.note_rate_limit
        ~candidate:(quota_lane_candidate "shared_a.test_model") ~retry_after:(Some 300.);
      Runtime_candidate_backpressure.note_rate_limit
        ~candidate:(quota_lane_candidate "shared_b.test_model") ~retry_after:(Some 120.);
      let describe = function
        | Keeper_walk_rest.Walk_head_serving { runtime_id } -> "serving " ^ runtime_id
        | Keeper_walk_rest.Walk_waits_until { release_at; release_basis; resting_runtime_id } ->
          Printf.sprintf "resting %s for %.0fs (%s)" resting_runtime_id (release_at -. now)
            (Keeper_walk_rest.release_basis_to_wire release_basis)
      in
      let all_three = [ "shared_a.test_model"; "shared_b.test_model"; "other.test_model" ] in
      let both_shared = [ "shared_a.test_model"; "shared_b.test_model" ] in
      Alcotest.(check string) "a serving head in walk order takes the input"
        "serving other.test_model"
        (describe (Keeper_walk_rest.deferred_lane_rest ~spill:Runtime.Own_assignment_only ~now (quota_lane_suffix all_three)));
      Alcotest.(check string) "a resting head waits for the earliest promoted release"
        "resting shared_b.test_model for 120s (stated_by_provider)"
        (describe (Keeper_walk_rest.deferred_lane_rest ~spill:Runtime.Own_assignment_only ~now (quota_lane_suffix both_shared)));
      Runtime_quota_window.note_exhausted ~source:Runtime_quota_window.Provider_quota_refused
        ~scope:(Option.get (Runtime.quota_scope_of_runtime_id "other.test_model"))
        ~resets_at:(now +. 30.);
      Alcotest.(check string) "a stated quota reset is a release too"
        "resting other.test_model for 30s (stated_by_provider)"
        (describe (Keeper_walk_rest.deferred_lane_rest ~spill:Runtime.Own_assignment_only ~now (quota_lane_suffix all_three)));
      (* An unstated rest ends at the throttle floor, and the walk promotes the
         path then (RFC-provider-path-rest §3.3, 2026-11-06): its release
         shortens the wait as a stated one does. *)
      Runtime_candidate_backpressure.note_candidate_success ~started_at:Float.infinity
        ~candidate:(quota_lane_candidate "shared_b.test_model");
      Runtime_candidate_backpressure.note_rate_limit
        ~candidate:(quota_lane_candidate "shared_b.test_model") ~retry_after:None;
      Alcotest.(check string) "an unstated rest behind the head shortens the wait to its floor"
        (Printf.sprintf "resting shared_b.test_model for %.0fs (bounded_by_masc)"
           Env_config_keeper.KeeperKeepalive.rate_limit_backoff_floor_sec)
        (describe (Keeper_walk_rest.deferred_lane_rest ~spill:Runtime.Own_assignment_only ~now (quota_lane_suffix both_shared)));
      Alcotest.(check (list string)) "and at the floor the walk leads with that path"
        [ "shared_b.test_model"; "shared_a.test_model" ]
        (match
           Keeper_walk_order.assignment_walk_order ~spill:Runtime.Own_assignment_only ~walk:Keeper_walk_owner.Every_mark_demotes
             ~now:(now +. Env_config_keeper.KeeperKeepalive.rate_limit_backoff_floor_sec +. 1.0)
             "quota_lane"
         with
         | Ok walk -> walk.Keeper_walk_order.order
         | Error _ -> Alcotest.fail "the lane resolves");
      let decision =
        Masc.Keeper_heartbeat_loop.For_testing.after_failure
          ~now
          ~assignment_id:"quota_lane"
          { Masc.Keeper_unified_turn.error = retryable_network_error "rate limited"
          ; runtime_id = "previous.test_model"
          ; route = rate_limited_route
          ; source_disposition = Masc.Keeper_unified_turn.Follow_failure_route
          ; deferred_runtime_lane = Some (quota_lane_suffix both_shared)
          }
      in
      let waits_for_the_path =
        match decision with
        | Some
            (Masc.Keeper_heartbeat_loop.Wait_for_path_release
               { release_at = _; waiting_on = _; basis = _ }) ->
          true
        | Some
            ( Masc.Keeper_heartbeat_loop.Continue_on_deferred_lane _
            | Masc.Keeper_heartbeat_loop.Turn_stalled _ )
        | None ->
          false
      in
      Alcotest.(check bool) "a failed cycle whose walk head rests waits for the path"
        true waits_for_the_path;
      (* A later path that releases at the same moment as the head does not
         serve sooner, so the head still names the wait. Each path's quota
         scope gets the same stated reset, so both rest until one instant. *)
      reset_quota_lane_rests ();
      List.iter
        (fun id ->
           Runtime_quota_window.note_exhausted ~source:Runtime_quota_window.Provider_quota_refused
             ~scope:(Option.get (Runtime.quota_scope_of_runtime_id id))
             ~resets_at:(now +. 60.))
        both_shared;
      Alcotest.(check string) "a later path releasing with the head leaves the head named"
        "resting shared_a.test_model for 60s (stated_by_provider)"
        (describe (Keeper_walk_rest.deferred_lane_rest ~spill:Runtime.Own_assignment_only ~now (quota_lane_suffix both_shared)))))
;;

(* The roster row and the forecast write a basis and the TUI reads it back. *)
let test_a_release_basis_reads_back_from_its_own_spelling () =
  List.iter
    (fun basis ->
       let wire = Keeper_walk_rest.release_basis_to_wire basis in
       Alcotest.(check bool) (wire ^ " reads back") true
         (Keeper_walk_rest.release_basis_of_wire wire = Some basis))
    [ Keeper_walk_rest.Stated_by_provider; Keeper_walk_rest.Bounded_by_masc ];
  Alcotest.(check bool) "another spelling is no basis" true
    (Keeper_walk_rest.release_basis_of_wire "Stated_by_provider" = None)
;;

let test_provider_reset_tied_with_a_local_floor () =
  let head = "shared_a.test_model" in
  with_runtime_config (runtime_toml_quota_lane_of [ head ]) (fun () ->
    reset_quota_lane_rests ();
    Fun.protect ~finally:reset_quota_lane_rests (fun () ->
      let now = Runtime_candidate_backpressure.mark_attempt_started () in
      let ends = now +. Keeper_walk_order.rate_limit_rest_sec ~retry_after:None in
      Runtime_candidate_backpressure.note_rate_limit_at
        ~candidate:(quota_lane_candidate head) ~noted_at:now ~retry_after:None;
      Runtime_quota_window.note_exhausted ~source:Runtime_quota_window.Provider_quota_refused
        ~scope:(Option.get (Runtime.quota_scope_of_runtime_id head)) ~resets_at:ends;
      match Keeper_walk_rest.path_rest ~now head with
      | Keeper_walk_rest.Path_resting { release_at; release_basis = Keeper_walk_rest.Stated_by_provider } ->
        Alcotest.(check (float 0.)) "scope reset" ends release_at
      | Keeper_walk_rest.Path_resting { release_basis = Keeper_walk_rest.Bounded_by_masc; _ }
      | Keeper_walk_rest.Path_serving -> Alcotest.fail "provider scope lost a tie to the local floor"))
;;

let test_short_provider_wait_does_not_hide_a_later_throttle () =
  let head = "shared_a.test_model" in
  with_runtime_config (runtime_toml_quota_lane_of [ head ]) (fun () ->
    reset_quota_lane_rests ();
    Fun.protect ~finally:reset_quota_lane_rests (fun () ->
      let module B = Runtime_candidate_backpressure in
      let candidate = quota_lane_candidate head in
      let start = B.mark_attempt_started () in
      B.note_rate_limit_at ~candidate ~noted_at:start ~retry_after:(Some 10.);
      B.note_rate_limit_at ~candidate ~noted_at:(start +. 1.) ~retry_after:None;
      let now = start +. 2. in
      let stated = Runtime_candidate_standing.stated_until ~now ~quota_scope_of:(fun _ -> None)
          ~candidate_backpressure_of:(fun _ -> Some candidate) head in
      Alcotest.(check (option (float 0.))) "only the first refusal dated a reset"
        (Some (start +. 10.)) stated;
      match Keeper_walk_rest.path_rest ~now head with
      | Keeper_walk_rest.Path_resting { release_at; release_basis = Keeper_walk_rest.Bounded_by_masc } ->
        Alcotest.(check (float 0.)) "Keeper retries after both rests"
          (start +. 1. +. Env_config_keeper.KeeperKeepalive.rate_limit_backoff_floor_sec)
          release_at
      | Keeper_walk_rest.Path_resting { release_basis = Keeper_walk_rest.Stated_by_provider; _ }
      | Keeper_walk_rest.Path_serving -> Alcotest.fail "the newer throttle was hidden"))
;;

let test_provider_resets_outlive_the_fallback_cap () =
  with_runtime_config
    (runtime_toml_quota_lane_of [ "shared_a.test_model"; "other.test_model" ])
    (fun () ->
    reset_quota_lane_rests ();
    Fun.protect ~finally:reset_quota_lane_rests (fun () ->
      let now = Unix.gettimeofday () in
      let cap = Env_config_keeper.KeeperKeepalive.rate_limit_backoff_cap_sec () in
      let head = "shared_a.test_model" and next = "other.test_model" in
      Runtime_candidate_backpressure.note_rate_limit
        ~candidate:(quota_lane_candidate head) ~retry_after:(Some (cap +. 7200.));
      Runtime_quota_window.note_exhausted ~source:Runtime_quota_window.Provider_quota_refused
        ~scope:(Option.get (Runtime.quota_scope_of_runtime_id next))
        ~resets_at:(now +. cap +. 3600.);
      let suffix = quota_lane_suffix [head; next] in
      (match Keeper_walk_rest.deferred_lane_rest ~spill:Runtime.Own_assignment_only ~now suffix with
       | Keeper_walk_rest.Walk_waits_until { release_at; release_basis; resting_runtime_id } ->
         Alcotest.(check (float 0.01)) "wait until the earliest stated reset"
           (now +. cap +. 3600.) release_at;
         Alcotest.(check string) "the quota path releases first" next resting_runtime_id;
         Alcotest.(check string) "the provider stated that release" "stated_by_provider"
           (Keeper_walk_rest.release_basis_to_wire release_basis)
       | Keeper_walk_rest.Walk_head_serving _ -> Alcotest.fail "both paths are resting");
      (match Keeper_walk_rest.deferred_lane_rest ~spill:Runtime.Own_assignment_only ~now:(now +. cap +. 3601.) suffix with
       | Keeper_walk_rest.Walk_head_serving { runtime_id } ->
         Alcotest.(check string) "the released path takes the continuation" next runtime_id
       | Keeper_walk_rest.Walk_waits_until _ -> Alcotest.fail "the quota path is released")))
;;

(* The Keeper list publishes the same walk the failed-cycle wait reads, so a
   Keeper whose lane is out of quota no longer looks the same as one that can
   dispatch. A resting row carries the time the walk releases and who set it.
   A quota the provider did not date ends at MASC's cap, fixed when it was
   noted, so the row does not move between reads. *)
let quota_lane_path_rest ~now =
  Masc.Keeper_tool_surface_ops.runtime_path_rest_json ~keeper_name:"failover-test" ~now
    "quota_lane"
;;

let check_path_rest label ~status ~runtime_id ~release_basis json =
  let member key = Yojson.Safe.Util.member key json in
  Alcotest.(check string) (label ^ ": status") status
    (Yojson.Safe.Util.to_string (member "status"));
  Alcotest.(check string) (label ^ ": runtime") runtime_id
    (Yojson.Safe.Util.to_string (member "runtime_id"));
  Alcotest.(check bool) (label ^ ": release basis") true
    (Yojson.Safe.equal release_basis (member "release_basis"))
;;

let row_release_at json =
  match Yojson.Safe.Util.member "release_at" json with
  | `Float at -> Some at
  | _ -> None
;;

let test_the_list_row_says_serving_when_no_path_rests () =
  with_runtime_config runtime_toml_quota_lane (fun () ->
    Fun.protect ~finally:reset_quota_lane_rests (fun () ->
      reset_quota_lane_rests ();
      let row = quota_lane_path_rest ~now:(Unix.gettimeofday ()) in
      check_path_rest "the declared head serves"
        ~status:"serving" ~runtime_id:"shared_a.test_model" ~release_basis:`Null row;
      Alcotest.(check (option (float 0.))) "a serving row names no release" None
        (row_release_at row)))
;;

let test_the_list_row_says_resting_when_every_path_is_out_of_quota () =
  with_runtime_config runtime_toml_quota_lane (fun () ->
    Fun.protect ~finally:reset_quota_lane_rests (fun () ->
      reset_quota_lane_rests ();
      let now = Unix.gettimeofday () in
      List.iter
        (fun id ->
           Runtime_quota_window.note_exhausted ~source:Runtime_quota_window.Provider_quota_refused
             ~scope:(Option.get (Runtime.quota_scope_of_runtime_id id))
             ~resets_at:(now +. 600.))
        [ "shared_a.test_model"; "shared_b.test_model"; "other.test_model" ];
      let row = quota_lane_path_rest ~now in
      check_path_rest "a lane whose paths all rest is resting"
        ~status:"resting" ~runtime_id:"shared_a.test_model"
        ~release_basis:(`String "stated_by_provider") row;
      Alcotest.(check (option (float 0.01))) "until the stated reset" (Some (now +. 600.))
        (row_release_at row);
      check_path_rest "the row is serving again once the window ends"
        ~status:"serving" ~runtime_id:"shared_a.test_model" ~release_basis:`Null
        (quota_lane_path_rest ~now:(now +. 601.))))
;;

let test_an_undated_quota_row_does_not_move_between_reads () =
  with_runtime_config runtime_toml_quota_lane (fun () ->
    Fun.protect ~finally:reset_quota_lane_rests (fun () ->
      reset_quota_lane_rests ();
      let now = Unix.gettimeofday () in
      List.iter
        (fun id ->
           Runtime_quota_window.note_observed_exhausted ~source:Runtime_quota_window.Provider_quota_refused
             ~scope:(Option.get (Runtime.quota_scope_of_runtime_id id)))
        [ "shared_a.test_model"; "shared_b.test_model"; "other.test_model" ];
      let first = quota_lane_path_rest ~now in
      check_path_rest "an undated quota is resting until MASC's cap"
        ~status:"resting" ~runtime_id:"shared_a.test_model"
        ~release_basis:(`String "bounded_by_masc") first;
      Alcotest.(check bool) "at the cap after it was noted" true
        (match row_release_at first with
         | Some at ->
           Float.abs (at -. (now +. Env_config_keeper.KeeperKeepalive.rate_limit_backoff_cap_sec ()))
           < 5.0
         | None -> false);
      Alcotest.(check bool) "a later read says the same thing" true
        (Yojson.Safe.equal first (quota_lane_path_rest ~now:(now +. 60.)))))
;;

(* Exhausting a lane does not turn the last candidate's quota reset into a
   deadline for every sibling. Use the observed fresh-walk rest and otherwise
   let the normal failed-cycle cadence run. *)
let test_a_failure_without_a_suffix_waits_until_a_fresh_walk_head_serves () =
  with_runtime_config runtime_toml_quota_lane (fun () ->
    Fun.protect ~finally:Runtime_quota_window.reset_for_testing (fun () ->
      reset_quota_lane_rests ();
      let now = Unix.gettimeofday () in
      let decide () =
        describe_dispatch ~now
          (Keeper_walk_rest.next_dispatch_after_failure ~spill:Runtime.Own_assignment_only
             ~now ~route:rate_limited_route ~assignment_id:"quota_lane" None)
      in
      Alcotest.(check string) "a serving sibling keeps ordinary cadence"
        "no provider wait" (decide ());
      Runtime_candidate_backpressure.note_rate_limit
        ~candidate:(quota_lane_candidate "shared_a.test_model") ~retry_after:(Some 600.);
      Runtime_candidate_backpressure.note_rate_limit
        ~candidate:(quota_lane_candidate "shared_b.test_model") ~retry_after:None;
      Runtime_quota_window.note_exhausted ~source:Runtime_quota_window.Provider_quota_refused
        ~scope:(Option.get (Runtime.quota_scope_of_runtime_id "other.test_model"))
        ~resets_at:(now +. 900.);
      let floor = Env_config_keeper.KeeperKeepalive.rate_limit_backoff_floor_sec in
      Alcotest.(check string) "a resting fresh walk waits for its earliest release"
        (Printf.sprintf "wait %.0fs for shared_b.test_model" floor)
        (decide ());
      let last_quota = Keeper_runtime_failure_route.Retry_after_observed
        {retry_class = (Keeper_runtime_failure_route.Hard_quota Keeper_runtime_failure_route.Provider_quota_refused); retry_after = Some 3600.} in
      Alcotest.(check string) "last candidate quota cannot outlast the next walk's release"
        (Printf.sprintf "wait %.0fs for shared_b.test_model" floor)
        (describe_dispatch ~now
          (Keeper_walk_rest.next_dispatch_after_failure ~spill:Runtime.Own_assignment_only ~now ~route:last_quota
            ~assignment_id:"quota_lane" None));
      Runtime_candidate_backpressure.note_candidate_success ~started_at:Float.infinity
        ~candidate:(quota_lane_candidate "shared_a.test_model");
      Alcotest.(check string) "an available sibling is not held by the last quota response"
        "no provider wait"
        (describe_dispatch ~now
          (Keeper_walk_rest.next_dispatch_after_failure ~spill:Runtime.Own_assignment_only ~now ~route:last_quota
            ~assignment_id:"quota_lane" None))))
;;

(* A Muse turn refused for a spent subscription ends fenced
   ([Observation_unavailable]), so its route is [Exhausted_visible_alive]
   while its attempt rested the one path until the stated reset. On 2026-11-05
   a one-path Keeper sent that path 457 refused turns in 7 hours, each woken by
   the stimuli the last failed turn kept. The next dispatch reads the walk's
   rest whatever the route. *)
let test_a_fenced_failure_waits_for_the_rest_its_attempt_recorded () =
  with_runtime_config (runtime_toml_quota_lane_of [ "other.test_model" ]) (fun () ->
    Fun.protect ~finally:Runtime_quota_window.reset_for_testing (fun () ->
      reset_quota_lane_rests ();
      let now = Unix.gettimeofday () in
      let fenced =
        Keeper_runtime_failure_route.Exhausted_visible_alive
          { terminal =
              Keeper_runtime_failure_route.Provider_attempt_effect_fenced
                Keeper_runtime_failure_route.Fenced_observation_unavailable
          }
      in
      let decide ~now =
        describe_dispatch ~now
          (Keeper_walk_rest.next_dispatch_after_failure ~spill:Runtime.Own_assignment_only ~now ~route:fenced
             ~assignment_id:"quota_lane" None)
      in
      Alcotest.(check string) "a fenced failure on a serving path keeps ordinary cadence"
        "no provider wait" (decide ~now);
      Runtime_quota_window.note_exhausted ~source:Runtime_quota_window.Provider_quota_refused
        ~scope:(Option.get (Runtime.quota_scope_of_runtime_id "other.test_model"))
        ~resets_at:(now +. 88441.0);
      Alcotest.(check string) "a fenced failure waits for the quota its attempt recorded"
        "wait 88441s for other.test_model" (decide ~now);
      let rotated =
        Keeper_walk_rest.next_dispatch_after_failure ~spill:Runtime.Own_assignment_only ~now
          ~route:(Keeper_runtime_failure_route.Rotate_now
                    { rotate = Keeper_runtime_failure_route.Auth_failed })
          ~assignment_id:"quota_lane" None
      in
      Alcotest.(check string) "a rotation with no candidate left waits for the same rest"
        "wait 88441s for other.test_model" (describe_dispatch ~now rotated);
      Alcotest.(check bool) "the wait is the walk's observed rest" true
        (match rotated with
         | Some (Keeper_walk_rest.Wait_until { basis = Keeper_walk_rest.Observed_path_rest; _ }) -> true
         | Some (Keeper_walk_rest.Wait_until { basis = Keeper_walk_rest.Failure_response | Keeper_walk_rest.Retry_floor _ | Keeper_walk_rest.Stated_walk_wait _; _ })
         | Some (Keeper_walk_rest.Dispatch_now _) | None -> false);
      Alcotest.(check string) "the stated reset ends the wait"
        "no provider wait" (decide ~now:(now +. 88442.0))))
;;

(* A failed turn that may have changed something outside, and its suffix. No
   cycle follows at once: not on an untried runtime, and not on the one that
   failed while the untried ones rest. That one starts the next turn only while
   they rest. *)
let test_a_suffix_after_a_possible_effect_waits_for_the_cadence () =
  let module Loop = Masc.Keeper_heartbeat_loop in
  with_runtime_config runtime_toml_quota_lane (fun () ->
    reset_quota_lane_rests ();
    Fun.protect ~finally:reset_quota_lane_rests (fun () ->
      let now = Unix.gettimeofday () in
      let failed = "shared_a.test_model" in
      let error = effect_fence failed in
      let suffix =
        Keeper_turn_driver.For_testing.make_deferred_runtime_lane
          ~assignment_id:"quota_lane" ~failed_runtime_id:failed
          ~next_runtime_id:"shared_b.test_model" ~later_runtime_ids:[ "other.test_model" ]
          ~failure:error
      in
      let next_cycle () =
        match
          Loop.For_testing.after_failure ~now ~assignment_id:"quota_lane"
            { Masc.Keeper_unified_turn.error
            ; runtime_id = failed
            ; route =
                Keeper_runtime_failure_route.Exhausted_visible_alive
                  { terminal =
                      Keeper_runtime_failure_route.Provider_attempt_effect_fenced
                        Keeper_runtime_failure_route.Fenced_effect_attempted
                  }
            ; source_disposition = Masc.Keeper_unified_turn.Follow_failure_route
            ; deferred_runtime_lane = Some suffix
            }
        with
        | None -> "at the ordinary cadence"
        | Some (Loop.Continue_on_deferred_lane { next_runtime_id }) ->
          "at once on " ^ next_runtime_id
        | Some (Loop.Wait_for_path_release { release_at; waiting_on; basis = _ }) ->
          Printf.sprintf "in %.0fs, when %s is released" (release_at -. now) waiting_on
        | Some (Loop.Turn_stalled { runtime_id }) -> "after a stall of " ^ runtime_id
      in
      let starts_with ~at =
        Keeper_walk_order.resumed_head
          (Keeper_walk_order.resumed_runtime_lane ~spill:Runtime.Own_assignment_only ~now:at suffix)
      in
      let rest ~seconds id =
        Runtime_candidate_backpressure.note_rate_limit_at ~noted_at:now
          ~candidate:(quota_lane_candidate id) ~retry_after:(Some seconds)
      in
      Alcotest.(check string) "nobody rests" "at the ordinary cadence" (next_cycle ());
      Alcotest.(check string) "an untried runtime starts that turn" "shared_b.test_model"
        (starts_with ~at:now);
      rest ~seconds:120. "shared_b.test_model";
      rest ~seconds:200. "other.test_model";
      Alcotest.(check string) "the untried runtimes rest" "at the ordinary cadence"
        (next_cycle ());
      Alcotest.(check string) "the runtime that failed starts a turn that comes meanwhile"
        failed (starts_with ~at:now);
      rest ~seconds:300. failed;
      Alcotest.(check string) "every runtime rests"
        "in 120s, when shared_b.test_model is released" (next_cycle ());
      Alcotest.(check string) "an untried runtime starts a turn that comes after the rests"
        "shared_b.test_model" (starts_with ~at:(now +. 3600.))))
;;

(* A provider's dated quota refusal rests the Keeper; it is not a turn failure
   (MASC task-3264). On 2026-11-06, 26 of the 37 refused cycles after 03:00Z
   had this shape, and each one added to the turn-failure streak that reads
   the Keeper as failing. [provider_rest_of_failure] answers [Some] only
   for [Hard_quota] with a usable reset whose next dispatch waits, and the
   rest it names is that wait. *)
let test_delayed_failure_release () =
  let module Route = Keeper_runtime_failure_route in
  let module Failure = Masc.Keeper_unified_turn_failure in
  let module Loop = Masc.Keeper_heartbeat_loop in
  let module Turn = Masc.Keeper_unified_turn in
  let id = "other.test_model" and assignment_id = "quota_lane" in
  with_runtime_config (runtime_toml_quota_lane_of [id]) (fun () ->
    reset_quota_lane_rests ();
    Fun.protect ~finally:reset_quota_lane_rests (fun () ->
      let terminal = ref None in
      let err = Agent_core.Error.Provider
          (Llm_provider.Error.HardQuota
             { provider = id; refusal = Llm_provider.Retry.Limit_spent
             ; retry_after = Some 5.; detail = "quota" }) in
      let result = Keeper_turn_driver.For_testing.attempt_runtime_candidates
          ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
          ~runtime_id:assignment_id ~runtime_id_of:Fun.id
          ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
          ~on_lane_terminal_error:(fun t -> terminal := Some t)
          ~run_attempt:(fun ~idx:_ ~runtime_id:_ _ -> attempt_without_effect (Error err) None)
          [id] in
      Alcotest.(check bool) "the refusal is terminal" true (Result.is_error result);
      let failure_release_at = match !terminal with
        | Some { Keeper_lane_walk.failure_release_at = Some at; _ } -> at
        | None | Some { failure_release_at = None; _ } -> Alcotest.fail "missing release time" in
      let scope = Option.get (Runtime.quota_scope_of_runtime_id id) in
      Alcotest.(check (option (float 0.))) "one deadline for the scope and the result"
        (Some failure_release_at)
        (Runtime_quota_window.active_until ~scope ~now:(failure_release_at -. 1.));
      let route = Route.route_of_error ~boundary:Route.Agent_core_execution err in
      let rest now expected =
        match
          Failure.rest_of_turn_failure ~failure_release_at ~keeper_name:"failover-rest-keeper" ~now
            ~assignment_id ~route ~err None
        with
        | Failure.Quota_rest { release_at; _ } ->
          Alcotest.(check (float 0.)) "original release or zero remaining wait" expected release_at
        | Failure.Not_a_rest | Failure.Seat_contention_rest _ ->
          Alcotest.fail "an elapsed dated quota still counts as a rest" in
      rest (failure_release_at -. 2.) failure_release_at;
      let later = failure_release_at +. 3. in
      rest later later;
      let after expected =
        let response =
          { Turn.error = rate_limit_error_from_a_429 ~body:"{}" ~retry_after_header:(Some 5.) ()
          ; runtime_id = id
          ; route = Route.Retry_after_observed { retry_class = Rate_limited; retry_after = Some 5. }
          ; source_disposition = Turn.Response_releases_at failure_release_at
          ; deferred_runtime_lane = None } in
        match Loop.For_testing.after_failure ~now:later ~assignment_id response with
        | Some (Loop.Wait_for_path_release { release_at; _ }) ->
          Alcotest.(check (float 0.)) "heartbeat never restarts the response timer"
            expected release_at
        | Some (Loop.Continue_on_deferred_lane _ | Loop.Turn_stalled _) | None ->
          Alcotest.fail "expected the response wait" in
      after later;
      Runtime_quota_window.note_exhausted ~scope ~source:Provider_quota_refused
        ~resets_at:(later +. 20.);
      rest later (later +. 20.);
      after (later +. 20.)))
;;

let test_a_dated_quota_refusal_is_a_rest () =
  let hard_quota retry_after =
    Keeper_runtime_failure_route.Retry_after_observed
      { retry_class = (Keeper_runtime_failure_route.Hard_quota Keeper_runtime_failure_route.Provider_quota_refused); retry_after }
  in
  let describe_rest ~now = function
    | None -> "no rest"
    | Some { Keeper_walk_rest.release_at; waiting_on; basis } ->
      Printf.sprintf
        "rest %.0fs on %s (%s)"
        (release_at -. now)
        waiting_on
        (match basis with
         | Keeper_walk_rest.Failure_response -> "failure response"
         | Keeper_walk_rest.Observed_path_rest -> "observed rest"
         | Keeper_walk_rest.Retry_floor _ -> "minimum retry interval"
         | Keeper_walk_rest.Stated_walk_wait _ -> "stated walk wait")
  in
  with_runtime_config (runtime_toml_quota_lane_of [ "other.test_model" ]) (fun () ->
    Fun.protect ~finally:Runtime_quota_window.reset_for_testing (fun () ->
      reset_quota_lane_rests ();
      let now = Unix.gettimeofday () in
      let rest route =
        describe_rest ~now
          (Keeper_walk_rest.provider_rest_of_failure ~spill:Runtime.Own_assignment_only ~now ~route ~assignment_id:"quota_lane" None)
      in
      Alcotest.(check string) "a dated quota refusal rests until the stated reset"
        "rest 3600s on quota_lane (failure response)"
        (rest (hard_quota (Some 3600.)));
      Alcotest.(check string) "a quota refusal with no stated reset is a failure"
        "no rest" (rest (hard_quota None));
      Alcotest.(check string) "a zero reset hint states no time"
        "no rest" (rest (hard_quota (Some 0.)));
      Alcotest.(check string) "a rate limit is a failure even with a stated wait"
        "no rest"
        (rest
           (Keeper_runtime_failure_route.Retry_after_observed
              { retry_class = Keeper_runtime_failure_route.Rate_limited
              ; retry_after = Some 3600.
              }));
      Runtime_quota_window.note_exhausted ~source:Runtime_quota_window.Provider_quota_refused
        ~scope:(Option.get (Runtime.quota_scope_of_runtime_id "other.test_model"))
        ~resets_at:(now +. 7200.);
      Alcotest.(check string) "the rest is the walk's later release when its path records one"
        "rest 7200s on other.test_model (observed rest)"
        (rest (hard_quota (Some 3600.)));
      Alcotest.(check string) "a fenced quota refusal is a failure though its path rests"
        "no rest"
        (rest
           (Keeper_runtime_failure_route.Exhausted_visible_alive
              { terminal =
                  Keeper_runtime_failure_route.Provider_attempt_effect_fenced
                    Keeper_runtime_failure_route.Fenced_observation_unavailable
              }))));
  with_runtime_config runtime_toml_quota_lane (fun () ->
    Fun.protect ~finally:Runtime_quota_window.reset_for_testing (fun () ->
      reset_quota_lane_rests ();
      let now = Unix.gettimeofday () in
      Alcotest.(check string) "a lane whose next walk serves does not rest"
        "no rest"
        (describe_rest ~now
           (Keeper_walk_rest.provider_rest_of_failure ~spill:Runtime.Own_assignment_only ~now ~route:(hard_quota (Some 3600.))
              ~assignment_id:"quota_lane" None))))
;;

let test_attempt_context_tracks_remaining_untried_candidates () =
  let observed = ref [] in
  let busy_err =
    Keeper_provider_refusal.core_error
      (Keeper_provider_refusal.Account_busy { provider = "p1"; account_id = "acct-1" })
  in
  let _ =
    Keeper_turn_driver.For_testing.attempt_runtime_candidates
      ~walk_owner:Keeper_walk_owner.One_shot_walk
      ~runtime_id:"seat_lane"
      ~runtime_id_of:Fun.id
      ~candidate_dispatchable:(fun _ -> true)
      ~on_attempt_context:(fun ~has_remaining_candidates ->
        observed := has_remaining_candidates :: !observed)
      ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
      ~run_attempt:(fun ~idx:_ ~runtime_id:_ _ ->
        attempt_without_effect (Error busy_err) None)
      [ "primary.m"; "backup.m" ]
  in
  Alcotest.(check (list bool))
    "primary sees remaining untried backup; final candidate sees none"
    [ true; false ]
    (List.rev !observed);
  let observed_resumed = ref [] in
  let _ =
    Keeper_turn_driver.For_testing.attempt_runtime_candidates
      ~walk_owner:Keeper_walk_owner.One_shot_walk
      ~runtime_id:"seat_lane"
      ~runtime_id_of:Fun.id
      ~candidate_dispatchable:(fun _ -> true)
      ~member_of:(fun id ->
        if String.equal id "already_failed.m" then Keeper_walk_order.Failed_last else Keeper_walk_order.Untried)
      ~on_attempt_context:(fun ~has_remaining_candidates ->
        observed_resumed := has_remaining_candidates :: !observed_resumed)
      ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
      ~run_attempt:(fun ~idx:_ ~runtime_id:_ _ ->
        attempt_without_effect (Error busy_err) None)
      [ "last_untried.m"; "already_failed.m" ]
  in
  Alcotest.(check (list bool))
    "Failed_last tail does not count as an untried backup candidate"
    [ false; false ]
    (List.rev !observed_resumed)
;;

let test_seat_contention_rest_of_failure_is_non_fault_backoff () =
  let now = 1_700_000_000.0 in
  let account_busy =
    Keeper_provider_refusal.core_error
      (Keeper_provider_refusal.Account_busy { provider = "claude"; account_id = "acct-seat-1" })
  in
  let key_refused =
    Keeper_provider_refusal.core_error
      (Keeper_provider_refusal.Key_refused { provider = "openai"; detail = "401" })
  in
  (match
     Keeper_walk_rest.seat_contention_rest_of_failure
       ~now ~error:account_busy ~assignment_id:"lane-a" None
   with
   | Some { Keeper_walk_rest.release_at; waiting_on; basis = Keeper_walk_rest.Failure_response } ->
     Alcotest.(check bool) "rest releases strictly in the future" true (release_at > now);
     Alcotest.(check string) "waiting_on identifies contended account" "acct-seat-1" waiting_on
   | Some { Keeper_walk_rest.basis = Keeper_walk_rest.Observed_path_rest | Keeper_walk_rest.Retry_floor _ | Keeper_walk_rest.Stated_walk_wait _; _ } | None ->
     Alcotest.fail "expected non-fault contention rest for Account_busy without deferred suffix");
  let deferred =
    Keeper_turn_driver.For_testing.make_deferred_runtime_lane
      ~assignment_id:"lane-a"
      ~failed_runtime_id:"a.m"
      ~next_runtime_id:"b.m"
      ~later_runtime_ids:[]
      ~failure:account_busy
  in
  Alcotest.(check bool)
    "deferred backup suffix does not rest on Account_busy"
    true
    (Option.is_none
       (Keeper_walk_rest.seat_contention_rest_of_failure
          ~now ~error:account_busy ~assignment_id:"lane-a" (Some deferred)));
  Alcotest.(check bool)
    "Key_refused is not classified as seat contention backoff"
    true
    (Option.is_none
       (Keeper_walk_rest.seat_contention_rest_of_failure
          ~now ~error:key_refused ~assignment_id:"lane-a" None));
  Alcotest.(check bool)
    "ordinary server error is not classified as seat contention backoff"
    true
    (Option.is_none
       (Keeper_walk_rest.seat_contention_rest_of_failure
          ~now
          ~error:(Agent_core.Error.Api (Llm_provider.Retry.ServerError { status = 500; message = "err" }))
          ~assignment_id:"lane-a"
          None))
;;

(* RFC-provider-path-rest §3.4: the chat lane's deferred retry reads the same
   next dispatch as the heartbeat. A suffix whose walk head serves is claimable
   at once; a resting head holds the retry until its release; a provider's
   capacity refusal is walked like a server error (#38061). The lane is the
   one resting path, so a suffix of it alone has nothing else to walk. *)
let test_a_chat_retry_follows_the_shared_next_dispatch () =
  with_runtime_config (runtime_toml_quota_lane_of [ "shared_a.test_model" ]) (fun () ->
    Fun.protect ~finally:Runtime_quota_window.reset_for_testing (fun () ->
      reset_quota_lane_rests ();
      let now = Unix.gettimeofday () in
      Runtime_candidate_backpressure.note_rate_limit
        ~candidate:(quota_lane_candidate "shared_a.test_model") ~retry_after:(Some 300.);
      let not_before lane =
        let open Masc.Keeper_direct_runtime_continuation.For_testing in
        match retry_start ~now lane with
        | Claimable_now -> "claimable now"
        | After_path_rest at -> Printf.sprintf "claimable in %.0fs" (at -. now)
        | After_stall_interval at ->
          Printf.sprintf "after the stall interval in %.0fs" (at -. now)
      in
      let not_opened =
        Agent_core.Error.Api
          (Agent_core.Retry.Connect_failed
             { message = "failed to resolve hostname"
             ; kind = Llm_provider.Http_error.Dns_failure
             })
      in
      let rate_limited =
        Agent_core.Error.Provider
          (Llm_provider.Error.RateLimit
             { provider = "shared_a"; retry_after = None; detail = "rate limited" })
      in
      let capacity =
        Agent_core.Error.Provider
          (Llm_provider.Error.CapacityExhausted
             { scope = Llm_provider.Http_error.Failure_scope_unknown
             ; affected = []
             ; retry_after = Some 5.0
             ; detail = "pool saturated"
             })
      in
      Alcotest.(check string) "a serving walk head is claimable at once"
        "claimable now"
        (not_before
           (quota_lane_suffix ~failure:rate_limited
              [ "shared_a.test_model"; "other.test_model" ]));
      Alcotest.(check string) "a resting walk head holds the retry until its release"
        "claimable in 300s"
        (not_before (quota_lane_suffix ~failure:rate_limited [ "shared_a.test_model" ]));
      Alcotest.(check string) "a provider's capacity refusal walks to a serving suffix head"
        "claimable now"
        (not_before (quota_lane_suffix ~failure:capacity [ "other.test_model" ]));
      (* A connection that did not open marks no path, so the head still
         serves. A retry that would call the runtime that could not connect
         waits the heartbeat's stall interval instead of being claimed again
         at once; a suffix headed by another candidate is claimable at once,
         as the heartbeat continues on it. *)
      Alcotest.(check string) "a connection that did not open waits the stall interval"
        (Printf.sprintf "after the stall interval in %.0fs"
           (Env_config_keeper.KeeperKeepalive.stall_retry_interval_sec ()))
        (not_before
           (Keeper_turn_driver.For_testing.make_deferred_runtime_lane
              ~assignment_id:"quota_lane" ~failed_runtime_id:"other.test_model"
              ~next_runtime_id:"other.test_model" ~later_runtime_ids:[] ~failure:not_opened));
      Alcotest.(check string) "a suffix headed by another candidate is claimable at once"
        "claimable now"
        (not_before (quota_lane_suffix ~failure:not_opened [ "other.test_model" ]))))
;;

let test_rate_limit_candidate_survives_unchanged_reload_only () =
  with_runtime_config runtime_toml_quota_lane (fun () ->
    let old = Option.get (Runtime.get_runtime_by_id "shared_a.test_model") in
    let run_single runtime ~run_attempt =
      Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
        ~runtime_id:"quota_lane" ~runtime_id_of:(fun (rt : Runtime_instance.t) -> rt.id)
        ~quota_scope_of:(fun rt -> Some (Runtime_instance.quota_scope_of_runtime rt))
        ~candidate_backpressure_of:(fun (rt : Runtime_instance.t) -> Some rt.candidate_backpressure)
        ~candidate_dispatchable:(fun _ -> true)
        ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
        ~run_attempt
        [runtime]
    in
    let attempt runtime reload =
      let result =
        run_single runtime ~run_attempt:(fun ~idx:_ ~runtime_id:_ _ ->
          reload ();
          attempt_without_effect (Error (rate_limit_error_from_a_429
            ~body:{|{"error":{"message":"rate limited","retry_after":300.0}}|} ())) None)
      in
      match result with
      | Error (Agent_core.Error.Api (Llm_provider.Retry.RateLimited { retry_after = Some seconds; _ })) ->
          Alcotest.(check (float 0.)) "body hint preserved" 300. seconds
      | Error _ | Ok _ -> Alcotest.fail "real transport 429 variant/hint changed"
    in
    attempt old (fun () -> ());
    let assert_order () = Alcotest.(check (list string)) "same binding remains demoted"
      ["other.test_model"; "shared_a.test_model"]
      (backpressure_order ["shared_a.test_model"; "other.test_model"]) in
    assert_order ();
    reload_runtime_config runtime_toml_quota_lane;
    assert_order ();
    (* After an unchanged reload, the preserved provider-stated wait holds a
       single-candidate walk without calling the provider again (K3). *)
    let k3_calls = ref 0 in
    let k3_result =
      run_single old ~run_attempt:(fun ~idx:_ ~runtime_id:_ _ ->
        incr k3_calls;
        Alcotest.fail "K3 stated wait must not call resting candidate")
    in
    Alcotest.(check int) "unchanged reload preserves K3 zero-call wait" 0 !k3_calls;
    (match k3_result with
     | Error err ->
       (match Keeper_internal_error.classify_masc_internal_error err with
        | Some (Keeper_internal_error.Provider_paths_waiting { runtime_id; release_at = _ }) ->
          Alcotest.(check string) "preserved wait names resting binding"
            "shared_a.test_model" runtime_id
        | Some other ->
          Alcotest.failf "expected Provider_paths_waiting after unchanged reload, got %s"
            (Keeper_internal_error.kind_of_masc_internal_error other)
        | None ->
          Alcotest.failf "expected typed Provider_paths_waiting after unchanged reload, got %s"
            (Agent_core.Error.to_string err))
     | Ok _ -> Alcotest.fail "expected K3 Provider_paths_waiting error after unchanged reload");
    (* A frozen dispatch started on a serving binding finishes after the same id
       is bound to another credential reference. It must update only the old
       observation cell, leaving the replacement clean. *)
    reload_runtime_config
      (runtime_toml_quota_lane_with_shared_credential "FRESH_QUOTA_TEST_KEY");
    let frozen = Option.get (Runtime.get_runtime_by_id "shared_a.test_model") in
    Alcotest.(check bool) "freshly rebound binding starts without backpressure" true
      (Option.is_none (Runtime_candidate_backpressure.candidate_backpressure
        ~now:(Unix.gettimeofday ()) ~candidate:frozen.candidate_backpressure));
    attempt frozen (fun () -> reload_runtime_config
      (runtime_toml_quota_lane_with_shared_credential "REBOUND_QUOTA_TEST_KEY"));
    Alcotest.(check bool) "old response lands on old frozen binding" true
      (Option.is_some (Runtime_candidate_backpressure.candidate_backpressure
        ~now:(Unix.gettimeofday ()) ~candidate:frozen.candidate_backpressure));
    Alcotest.(check bool) "replacement does not inherit old response" true
      (Option.is_none (observed_candidate "shared_a.test_model"));
    Alcotest.(check (list string)) "replacement starts in declared order"
      ["shared_a.test_model"; "other.test_model"]
      (backpressure_order ["shared_a.test_model"; "other.test_model"]))
;;

let test_direct_retry_owner_revalidates_recovery_and_reassignment () =
  let module Keeper_owner_error = Masc.Keeper_owner_error in
  let module Keeper_operation_runner = Masc.Keeper_operation_runner in
  let module Keeper_owner = Masc.Keeper_owner in
  let module Operation = Keeper_chat_operation in
  let module Semantic = Keeper_semantic_execution in
  let module Continuation = Masc.Keeper_direct_runtime_continuation in
  let ok = function Ok value -> value | Error error -> Alcotest.fail (Keeper_owner_error.error_to_string error) in
  let string_ok = function Ok value -> value | Error error -> Alcotest.fail error in
  List.iter (fun reassign ->
    let keeper_name = "direct-wait-recovery" in
    let config route = runtime_toml_quota_lane
      ^ Printf.sprintf "\n[runtime.assignments]\n%S = %S\n" keeper_name route in
    with_runtime_config (config "shared_a") (fun () ->
      reset_quota_lane_rests ();
      Fun.protect ~finally:reset_quota_lane_rests (fun () ->
      Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
      Eio_context.with_test_env ~sw ~net:env#net ~clock:env#clock
        ~mono_clock:env#mono_clock @@ fun () ->
      let now () = Unix.gettimeofday () in
      let ready = ref false in
      let resumed, resolve_resumed = Eio.Promise.create () in
      let owner_p, resolve_owner = Eio.Promise.create () in
      let operation_id = Operation.Operation_id.of_string "direct-wait-owned-operation" |> string_ok in
      let checkpoint = Keeper_checkpoint_ref.of_persisted
        ~trace_id:(Keeper_id.Trace_id.of_string "direct-wait-trace" |> string_ok)
        ~turn_count:3 ~sha256:(Keeper_checkpoint_ref.sha256_of_canonical_bytes "original input and completed effects")
        |> Result.get_ok in
      let runner : Keeper_operation_runner.operation_runner =
        { ready=(fun ~keeper_name:_ -> !ready)
        ; execute=(fun ~sw:_ ~keeper_name:_ ~claim ->
            let owner = Eio.Promise.await owner_p in
            let operation = claim () |> ok |> Option.get in
            let observed = Keeper_owner.direct_runtime_retry owner ~operation_id |> ok |> Option.get in
            Alcotest.(check bool) "checkpoint and completed effects retained" true
              (Keeper_checkpoint_ref.equal checkpoint observed.checkpoint);
            Alcotest.(check string) "current candidate dispatch"
              (if reassign then "other.test_model" else "shared_a.test_model") observed.next_runtime_id;
            Keeper_owner.resume_direct_runtime_retry owner ~operation_id ~observed |> ok;
            Eio.Promise.resolve resolve_resumed operation.operation_id;
            Keeper_operation_runner.Operation_succeeded {outcome_ref="same-operation-finished"})
        ; on_execution_settled=(fun ~keeper_name:_ ~claimed_operation_id:_ ~operations:_ ~execution:_ -> ()) ; on_interrupted_by_restart = (fun ~keeper_name:_ ~operations:_ -> ()); on_queued_operation_cancelled = (fun ~keeper_name:_ ~operations:_ -> ())}
      in
      let path = Filename.temp_file "direct-retry-owner" ".sqlite3" in
      Sys.remove path;
      Eio.Switch.on_release sw (fun () -> if Sys.file_exists path then Sys.remove path);
      let meta = Masc_test_deps.meta_of_json_fixture (`Assoc [
        "name", `String keeper_name; "trace_id", `String "direct-wait-trace";
        "activation_mode", `String "manual"]) |> string_ok in
      let owner = Keeper_owner.start ~base_path:(Filename.dirname path) ~sw ~store:{replace=(fun _ -> Ok ()); remove=(fun _ -> Ok ())}
        ~operation_store_path:path ~session_root:(Filename.concat (Filename.dirname path) "traces") ~now ~operation_runner:(Some runner)
        ~keeper_name ~initial_meta:(Some meta) |> ok in
      Eio.Promise.resolve resolve_owner owner;
      Keeper_owner.submit_operation owner ~operation_id ~source:(`Assoc ["kind", `String "dashboard"])
        ~input:(`Assoc ["message", `String "continue original effects"]) |> ok |> ignore;
      let operation = Keeper_owner.claim_next_operation owner |> ok |> Option.get in
      Runtime_candidate_backpressure.note_rate_limit
        ~candidate:(quota_lane_candidate "shared_a.test_model") ~retry_after:(Some 3600.);
      let snapshot = Runtime.keeper_dispatch_snapshot ~keeper_name in
      let lane = Keeper_walk_order.restore_deferred_runtime_lane ~assignment_id:"shared_a"
        ~failed_runtime_id:"shared_a.test_model" ~next_runtime_id:"shared_a.test_model"
        ~later_runtime_ids:[] ~failure:(Agent_core.Error.Internal "refused") in
      let old_deadline = now () +. 3600. in
      let continuation = Semantic.runtime_retry ~not_before:(Some old_deadline) ~checkpoint
        ~assignment_id:"shared_a" ~failed_runtime_id:"shared_a.test_model"
        ~next_runtime_id:"shared_a.test_model" ~later_runtime_ids:[] |> string_ok in
      let retry_wait = Continuation.For_testing.retry_wait ~keeper_name ~dispatch_snapshot:snapshot ~lane in
      Keeper_owner.defer_direct_runtime_retry ~retry_wait owner ~operation_id
        ~execution_digest:operation.execution_digest ~continuation |> ok |> ignore;
      Keeper_owner.wake_operation_drain owner |> ok;
      Alcotest.(check bool) "unrelated wake cannot bypass old rest" false
        (Keeper_owner.operation_projection owner).has_claimable_queued;
      let next_order = if reassign then "other" else "shared_a" in
      let next = next_order ^ ".test_model" in
      let refused_at = Float.ceil (now ()) in
      Runtime_candidate_backpressure.note_rate_limit_at ~noted_at:refused_at
        ~candidate:(quota_lane_candidate next) ~retry_after:(Some 7200.);
      if reassign then reload_runtime_config (config next_order);
      Keeper_owner.wake_operation_drain owner |> ok;
      let replaced = Keeper_owner.direct_runtime_retry owner ~operation_id |> ok |> Option.get in
      Alcotest.(check string) "current route persisted while resting" next_order replaced.assignment_id;
      Alcotest.(check bool) "extension preserves the saved checkpoint" true
        (Keeper_checkpoint_ref.equal checkpoint replaced.checkpoint);
      Alcotest.(check (option (float 0.))) "later release survives the first deadline"
        (Some (refused_at +. 7200.)) replaced.not_before;
      Alcotest.(check (option (float 0.))) "owner wake follows the persisted release"
        replaced.not_before (Keeper_owner.operation_projection owner).next_runtime_retry_wake;
      Keeper_owner.wake_operation_drain owner |> ok;
      Alcotest.(check bool) "the same evidence never moves the deadline forward" true
        (Keeper_owner.direct_runtime_retry owner ~operation_id |> ok = Some replaced);
      ready := true;
      Runtime_candidate_backpressure.note_candidate_success ~started_at:Float.infinity
        ~candidate:(quota_lane_candidate next);
      let actual = Eio.Time.with_timeout_exn env#clock 2.0 (fun () -> Eio.Promise.await resumed) in
      Alcotest.(check bool) "owner automatically resumes original operation before old reset" true
        (Operation.Operation_id.equal operation_id actual && now () < old_deadline)))) [false; true]
;;

let test_direct_retry_resumes_after_another_operation ~remove_candidate () =
  let open Masc in
  let module Registry = Keeper_owner_registry in
  let module Store = Keeper_checkpoint_store in
  let module Retry = Keeper_direct_runtime_continuation in
  let module Scope = Keeper_repetition_snapshot in
  let require label = function Ok v -> v | Error _ -> Alcotest.fail label in
  let keeper_name = "direct-history" and session_id = "direct-history-trace" in
  let config candidates =
    runtime_toml_quota_lane_of candidates
    ^ Printf.sprintf "\n[runtime.assignments]\n%S = \"quota_lane\"\n" keeper_name
  in
  let candidates = ["shared_a.test_model"; "other.test_model"] in
  with_runtime_config (config candidates) @@ fun () ->
  reset_quota_lane_rests ();
  Masc_test_deps.with_server_state_ready @@ fun () ->
  Eio_main.run @@ fun env ->
  let base_path = Filename.temp_dir "direct-retry-history-" "" |> Unix.realpath in
  Fun.protect ~finally:(fun () -> Eio.Path.rmtree Eio.Path.(env#fs / base_path)) @@ fun () ->
  Eio.Switch.run @@ fun sw ->
  Eio_context.with_test_env ~sw ~net:env#net ~clock:env#clock
    ~mono_clock:env#mono_clock @@ fun () ->
  Fs_compat.set_fs env#fs;
  let workspace = Workspace.default_config base_path in
  ignore (Workspace.init workspace ~agent_name:(Some keeper_name));
  let meta = Masc_test_deps.meta_of_json_fixture (`Assoc
      ["name", `String keeper_name; "trace_id", `String session_id;
       "activation_mode", `String "manual"]) |> require "make retry Keeper" in
  Keeper_meta_store.replace_snapshot workspace meta |> require "save retry Keeper";
  Registry.install_from_store ~sw ~operation_runner:None workspace
  |> require "install retry owner" |> ignore;
  let owner = Registry.get ~base_path ~keeper_name |> require "get owner" in
  let id name = Keeper_chat_operation.Operation_id.of_string name |> require "operation id" in
  let operation_id = id "original-operation" in
  let message = "Continue the original operation" in
  let input = Keeper_chat_operation_payload.input_to_json ~message ~user_blocks:[]
      ~turn_instructions:None ~surface_context:None ~attachments:[]
    |> Keeper_chat_operation.canonical_json |> require "canonical input" in
  Registry.submit_operation ~base_path ~keeper_name ~operation_id ~source:(`Assoc []) ~input
  |> require "submit original" |> ignore;
  let claim () =
    let claimed = Keeper_owner.claim_next_operation owner |> require "claim" |> Option.get in
    Alcotest.(check bool) "same operation" true
      (Keeper_chat_operation.Operation_id.equal claimed.operation_id operation_id)
  in
  claim ();
  let session_dir = Keeper_fs.keeper_session_dir workspace session_id in
  Fs_compat.mkdir_p session_dir;
  let save turn_count current messages =
    let checkpoint = checkpoint_with_session_id session_id in
    let scope = Keeper_execution_scope_id.direct_operation current in
    let frame = Scope.admit Scope.empty (Scope.Fresh scope) |> require "install scope" in
    Keeper_repetition_scope.save checkpoint.context frame;
    Store.save_agent_core_classified ~session_dir ~history_retained:1
      ~boundary:Agent_core.Checkpoint_objects.Turn_closes
      { checkpoint with agent_name = keeper_name; turn_count; messages }
    |> require "save checkpoint" |> ignore
  in
  let original = Agent_core.Types.[user_msg message; assistant_msg "Saved result"] in
  save 1 operation_id original;
  let lane = Keeper_walk_order.restore_deferred_runtime_lane ~assignment_id:"quota_lane"
      ~failed_runtime_id:"shared_a.test_model" ~next_runtime_id:"other.test_model"
      ~later_runtime_ids:[] ~failure:(Agent_core.Error.Internal "hand off saved work") in
  Retry.defer ~base_path ~keeper_name ~operation_id ~session_dir ~session_id
    ~dispatch_snapshot:(Runtime.keeper_dispatch_snapshot ~keeper_name) lane
  |> require "defer retry";
  let newer = original @ Agent_core.Types.[user_msg "Another request"; assistant_msg "Answered"] in
  save 2 (id "another-operation") newer;
  claim ();
  let load () = Retry.load ~base_path ~keeper_name ~operation_id ~session_dir ~session_id in
  if remove_candidate then (
    let pending () = Keeper_owner.direct_runtime_retry owner ~operation_id
      |> require "read pending retry" |> Option.get in
    let observed = pending () in
    let head () =
      let path = Store.agent_core_checkpoint_path ~session_dir ~session_id in
      In_channel.with_open_bin path In_channel.input_all
    in
    let before = head () in
    (* Keep the assignment name, but remove every saved candidate. *)
    reload_runtime_config (config ["shared_b.test_model"]);
    let refusal = match Retry.For_testing.restore_retry ~keeper_name observed with
      | Error detail -> detail
      | Ok _ -> Alcotest.fail "the saved candidate is still available" in
    (match load () with
     | Error detail -> Alcotest.(check string) "missing retry candidate" refusal detail
     | Ok _ -> Alcotest.fail "the removed candidate resumed");
    Alcotest.(check bool) "the newer scope and messages remain byte-for-byte intact" true
      (String.equal before (head ()));
    Alcotest.(check bool) "the failed load did not consume the retry" true
      (pending () = observed);
    let retained = Store.load_retained_exact_snapshot ~session_dir ~reference:observed.checkpoint
      |> require "read original checkpoint after refusal" in
    Alcotest.(check bool) "original input and result are still available" true
      (Store.exact_snapshot_messages retained = original);
    reload_runtime_config (config candidates));
  let resumed = load () |> require "resume the original operation" |> Option.get in
  let checkpoint = Retry.checkpoint resumed in
  Retry.For_testing.validate_scope ~operation_id checkpoint |> require "restore original scope";
  Alcotest.(check bool) "newer history survives" true
    (List.take (List.length newer) checkpoint.messages = newer);
  (match List.drop (List.length newer) checkpoint.messages with
   | [resume] when resume.origin = Agent_core.Types.Recovery_instruction
                   && resume.role = Agent_core.Types.User ->
     Alcotest.(check bool) "the instruction carries the original input" true
       (contains ~needle:message (Agent_core.Types.text_of_message resume))
   | _ -> Alcotest.fail "expected one recovery instruction after the newer history");
  Retry.consume ~base_path ~keeper_name ~operation_id resumed |> require "consume once";
  Alcotest.(check bool) "no pending retry after consumption" true
    (load () |> require "read consumed retry" = None);
  Keeper_owner.succeed_running_operation owner ~operation_id ~outcome_ref:"turn:resumed"
  |> require "complete resumed operation" |> ignore
;;

let test_direct_retry_retains_turn_entry_dispatch_witness () =
  let module Keeper_owner_error = Masc.Keeper_owner_error in
  let module Keeper_operation_runner = Masc.Keeper_operation_runner in
  let module Keeper_owner = Masc.Keeper_owner in
  let module Semantic = Keeper_semantic_execution in
  let keeper_name = "direct-wait-inflight" in
  let config candidates = runtime_toml_quota_lane_with_shared_credential
    ~candidate_ids:candidates "SHARED_QUOTA_TEST_KEY"
    ^ Printf.sprintf "\n[runtime.assignments]\n%S = \"quota_lane\"\n" keeper_name in
  with_runtime_config (config ["shared_a.test_model"; "other.test_model"]) (fun () ->
    reset_quota_lane_rests ();
    Fun.protect ~finally:reset_quota_lane_rests (fun () ->
      let snapshot = Runtime.keeper_dispatch_snapshot ~keeper_name in
      let checkpoint = Keeper_checkpoint_ref.of_persisted
        ~trace_id:(Keeper_id.Trace_id.of_string "inflight-retry-trace" |> Result.get_ok)
        ~turn_count:1 ~sha256:(Keeper_checkpoint_ref.sha256_of_canonical_bytes "owned effects") |> Result.get_ok in
      let lane = Keeper_walk_order.restore_deferred_runtime_lane ~assignment_id:"quota_lane"
        ~failed_runtime_id:"shared_a.test_model" ~next_runtime_id:"shared_a.test_model"
        ~later_runtime_ids:["other.test_model"] ~failure:(Agent_core.Error.Internal "refused") in
      List.iter (fun id -> Runtime_candidate_backpressure.note_rate_limit
        ~candidate:(quota_lane_candidate id) ~retry_after:(Some 3600.))
        ["shared_a.test_model"; "other.test_model"];
      (* The operator edits the same lane while the provider call is in flight,
         before its continuation and live revalidation callback are created. *)
      reload_runtime_config (config ["other.test_model"; "shared_a.test_model"]);
      let now = Unix.gettimeofday () in
      let observed = Semantic.runtime_retry ~not_before:(Some (now +. 3600.)) ~checkpoint
        ~assignment_id:"quota_lane" ~failed_runtime_id:"shared_a.test_model"
        ~next_runtime_id:"shared_a.test_model" ~later_runtime_ids:["other.test_model"] |> Result.get_ok in
      let wait = Masc.Keeper_direct_runtime_continuation.For_testing.retry_wait
        ~keeper_name ~dispatch_snapshot:snapshot ~lane in
      match wait ~now ~observed with
      | Ok (Keeper_owner.Update_retry_wait {replacement; next_wait}) ->
        Alcotest.(check string) "same-name edit changes durable next candidate" "other.test_model" replacement.next_runtime_id;
        Alcotest.(check bool) "new rest remains explicit" true (Option.is_some replacement.not_before);
        (match next_wait ~now:(now +. 1.) ~observed:replacement with
         | Ok Keeper_owner.Keep_retry_wait -> ()
         | Ok (Keeper_owner.Update_retry_wait _) | Error _ -> Alcotest.fail "unchanged replacement must not extend its deadline")
      | Ok Keeper_owner.Keep_retry_wait | Error _ -> Alcotest.fail "turn-entry witness lost same-name lane change"));
  with_runtime_config (config ["shared_a.test_model"; "other.test_model"]) (fun () ->
    let checkpoint = Keeper_checkpoint_ref.of_persisted
      ~trace_id:(Keeper_id.Trace_id.of_string "restart-retry-trace" |> Result.get_ok)
      ~turn_count:1 ~sha256:(Keeper_checkpoint_ref.sha256_of_canonical_bytes "owned effects") |> Result.get_ok in
    let retry = Semantic.runtime_retry ~not_before:(Some 100.) ~checkpoint
      ~assignment_id:"quota_lane" ~failed_runtime_id:"shared_a.test_model"
      ~next_runtime_id:"other.test_model" ~later_runtime_ids:["shared_a.test_model"] |> Result.get_ok in
    let restore () = Masc.Keeper_direct_runtime_continuation.For_testing.restore_retry
      ~keeper_name retry in
    let original = restore () |> Result.get_ok in
    Alcotest.(check bool) "restart keeps suffix reordered by quota evidence" true (original = retry);
    reload_runtime_config (config ["other.test_model"]);
    let survivor = restore () |> Result.get_ok in
    Alcotest.(check string) "restart retains surviving next candidate" "other.test_model" survivor.next_runtime_id;
    Alcotest.(check (list string)) "removed later candidate is filtered" [] survivor.later_runtime_ids;
    Alcotest.(check (option (float 0.))) "restart preserves durable deadline" retry.not_before survivor.not_before;
    reload_runtime_config (config ["shared_a.test_model"]);
    let later = restore () |> Result.get_ok in
    Alcotest.(check string) "removed head advances to saved later candidate" "shared_a.test_model" later.next_runtime_id;
    reload_runtime_config (config ["shared_b.test_model"]);
    Alcotest.(check bool) "empty saved suffix cannot restart the full lane" true
      (Result.is_error (restore ())))
;;

let test_retry_floor_distinguishes_expiry_from_recovery () =
  let module B = Runtime_candidate_backpressure in
  let module Loop = Masc.Keeper_heartbeat_loop in
  let module Route = Keeper_runtime_failure_route in
  let keeper_name = "short-hint" and assignment_id = "other" in
  let runtime_id = "other.test_model" in
  let config = runtime_toml_quota_lane
    ^ Printf.sprintf "\n[runtime.assignments]\n%S = %S\n" keeper_name assignment_id in
  with_runtime_config config (fun () ->
    reset_quota_lane_rests ();
    Fun.protect ~finally:reset_quota_lane_rests (fun () ->
      let candidate = quota_lane_candidate runtime_id in
      let dispatch_snapshot = Runtime.keeper_dispatch_snapshot ~keeper_name in
      let err = rate_limit_error_from_a_429
          ~body:{|{"error":{"message":"slow down"},"retry_after":0.25}|} () in
      let terminal = ref None and mark = ref None in
      let result = Keeper_turn_driver.For_testing.attempt_runtime_candidates
          ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
          ~runtime_id:assignment_id ~runtime_id_of:Fun.id
          ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
          ~on_attempt_error:(fun ~runtime_id:_ ~attempt:_ ~dispatch:_ _ ->
            mark := (fst (B.standing_evidence ~candidate ~now:0.)).rate_limit)
          ~on_lane_terminal_error:(fun t -> terminal := Some t)
          ~run_attempt:(fun ~idx:_ ~runtime_id:_ _ -> attempt_without_effect (Error err) None)
          [runtime_id] in
      Alcotest.(check bool) "an actual refusal reached the caller" true (Result.is_error result);
      let noted_at, failure_release_at, route = match !mark, !terminal with
        | Some (B.Unknown_scope_rate_limit {noted_at; retry_after = Some hint}),
          Some {Keeper_lane_walk.failure_release_at = Some floor; lane_error; _} ->
          Alcotest.(check (float 0.)) "the wire hint" 0.25 hint;
          noted_at, floor, Route.route_of_error ~boundary:Route.Agent_core_execution lane_error
        | _ -> Alcotest.fail "a 429 should supply both the hint and its retry floor" in
      let at seconds = noted_at +. seconds in
      let interrupt_at now =
        match Keeper_walk_rest.next_dispatch_after_failure ~spill:Runtime.Own_assignment_only ~now ~failure_release_at
                ~route ~assignment_id None with
        | Some (Keeper_walk_rest.Wait_until { basis; release_at; _ }) ->
          Alcotest.(check (float 0.)) "the retry minimum" (at 1.) release_at;
          Loop.For_testing.provider_wait_interrupt ~keeper_name ~dispatch_snapshot
            ~assignment_id ~deferred_runtime_lane:None ~basis
        | None | Some (Keeper_walk_rest.Dispatch_now _) -> Alcotest.fail "no retry floor" in
      Alcotest.(check (option (float 0.))) "path release is the provider's own deadline"
        (Some (at 0.25))
        (Keeper_walk_rest.assignment_next_dated_release ~now:(at 0.1) ~spill:Runtime.Own_assignment_only
           assignment_id);
      let before = interrupt_at (at 0.1) in
      Alcotest.(check bool) "a clock tick does not prove recovery" false (before ~now:(at 0.3));
      let after = interrupt_at (at 0.3) in
      Alcotest.(check bool) "late reporting sees the same floor" false (after ~now:(at 0.4));
      B.note_candidate_success_at ~candidate ~started_at:noted_at ~answered_at:(at 0.5);
      Alcotest.(check bool) "a simultaneous start is insufficient" false (before ~now:(at 0.5));
      B.note_candidate_success_at ~candidate ~started_at:(at 0.3) ~answered_at:(at 0.6);
      B.note_unstarted_answer_at ~candidate ~answered_at:(at 0.7);
      Alcotest.(check bool) "a later successful attempt releases both decisions" true
        (before ~now:(at 0.7) && after ~now:(at 0.7));
      B.note_rate_limit_at ~candidate ~noted_at:(at 0.8) ~retry_after:(Some 30.);
      Alcotest.(check bool) "a newer wait remains authoritative" false (before ~now:(at 0.9))))
;;

(* A sub-second 429 on an assignment of one candidate: a walk that keeps to
   the assignment waits out the retry floor, while an operator Keeper's walk
   holds the spare candidates too, so its next turn keeps the ordinary cadence
   and starts on a spare candidate. *)
let test_a_short_429_on_a_lone_candidate_sends_an_operator_turn_to_the_spare () =
  let module B = Runtime_candidate_backpressure in
  let module Route = Keeper_runtime_failure_route in
  let assignment_id = "own_a" and runtime_id = "own_a.wide_model" in
  with_spare_lane (fun () ->
    let candidate = spare_lane_candidate runtime_id in
    let err = rate_limit_error_from_a_429
        ~body:{|{"error":{"message":"slow down"},"retry_after":0.25}|} () in
    let terminal = ref None and mark = ref None in
    let result = Keeper_turn_driver.For_testing.attempt_runtime_candidates
        ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
        ~runtime_id:assignment_id ~runtime_id_of:Fun.id
        ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
        ~on_attempt_error:(fun ~runtime_id:_ ~attempt:_ ~dispatch:_ _ ->
          mark := (fst (B.standing_evidence ~candidate ~now:0.)).rate_limit)
        ~on_lane_terminal_error:(fun t -> terminal := Some t)
        ~run_attempt:(fun ~idx:_ ~runtime_id:_ _ -> attempt_without_effect (Error err) None)
        [runtime_id] in
    Alcotest.(check bool) "the refusal reached the caller" true (Result.is_error result);
    let noted_at, failure_release_at, route = match !mark, !terminal with
      | Some (B.Unknown_scope_rate_limit { noted_at; retry_after = Some _ }),
        Some { Keeper_lane_walk.failure_release_at = Some floor; lane_error; _ } ->
        noted_at, floor, Route.route_of_error ~boundary:Route.Agent_core_execution lane_error
      | _ -> Alcotest.fail "a 429 should supply both the hint and its retry floor" in
    let now = noted_at +. 0.1 in
    let next spill =
      Keeper_walk_rest.next_dispatch_after_failure ~keeper_name:"failover-test" ~spill ~now
        ~failure_release_at ~route ~assignment_id None in
    (match next Runtime.Own_assignment_only with
     | Some (Keeper_walk_rest.Wait_until { basis = Keeper_walk_rest.Retry_floor _; _ }) -> ()
     | Some (Keeper_walk_rest.Wait_until _ | Keeper_walk_rest.Dispatch_now _) | None ->
       Alcotest.fail "a walk of its one candidate waits out the retry floor");
    (match next Runtime.Operator_keeper_spill with
     | None -> ()
     | Some (Keeper_walk_rest.Wait_until _ | Keeper_walk_rest.Dispatch_now _) ->
       Alcotest.fail "an operator turn keeps the ordinary cadence while a spare candidate serves");
    match
      Keeper_walk_rest.assignment_walk_rest ~keeper_name:"failover-test" ~spill:Runtime.Operator_keeper_spill
        ~now assignment_id
    with
    | Keeper_walk_rest.Walk_head_serving { runtime_id } ->
      Alcotest.(check string) "the next turn starts on a spare candidate" "own_b.wide_model" runtime_id
    | Keeper_walk_rest.Walk_waits_until _ -> Alcotest.fail "a spare candidate can answer now")
;;

let test_provider_wait_follows_dispatch_changes_and_path_recovery () =
  let keeper_name = "wait-dependency" in
  let config route =
    runtime_toml_quota_lane
    ^ Printf.sprintf "\n[runtime.assignments]\n%S = %S\n" keeper_name route
  in
  with_runtime_config (config "shared_a") (fun () ->
    reset_quota_lane_rests ();
    Fun.protect ~finally:reset_quota_lane_rests (fun () ->
      let now = Unix.gettimeofday () in
      let snapshot () = Runtime.keeper_dispatch_snapshot ~keeper_name in
      Runtime_candidate_backpressure.note_rate_limit
        ~candidate:(quota_lane_candidate "shared_a.test_model") ~retry_after:(Some 3600.);
      let original = snapshot () in
      let basis =
        match Keeper_walk_rest.next_dispatch_after_failure ~spill:Runtime.Own_assignment_only ~now ~route:rate_limited_route
                ~assignment_id:"shared_a" None with
        | Some (Keeper_walk_rest.Wait_until { basis; _ }) -> basis
        | Some (Keeper_walk_rest.Dispatch_now _) | None -> Alcotest.fail "a refused path must wait"
      in
      let interrupt =
        Masc.Keeper_heartbeat_loop.For_testing.provider_wait_interrupt
          ~keeper_name ~dispatch_snapshot:original ~assignment_id:"shared_a"
          ~deferred_runtime_lane:None ~basis
      in
      Alcotest.(check bool) "the same refusal keeps its wait" false (interrupt ~now);
      reload_runtime_config (config "shared_a");
      Alcotest.(check bool) "an unchanged reload keeps its wait" false (interrupt ~now);
      Runtime_candidate_backpressure.note_candidate_success ~started_at:Float.infinity
        ~candidate:(quota_lane_candidate "shared_a.test_model");
      Alcotest.(check bool) "an observed recovery ends the old wait" true (interrupt ~now);
      let prepared_after_recovery =
        Masc.Keeper_heartbeat_loop.For_testing.provider_wait_interrupt
          ~keeper_name ~dispatch_snapshot:original ~assignment_id:"shared_a"
          ~deferred_runtime_lane:None ~basis
      in
      Alcotest.(check bool) "recovery between the wait decision and sleep also releases it"
        true (prepared_after_recovery ~now);
      reload_runtime_config (config "other");
      Alcotest.(check bool) "reassignment invalidates the old dispatch" false
        (Runtime.same_keeper_dispatch original (snapshot ()));
      reload_runtime_config (config "quota_lane");
      let lane = snapshot () in
      let reordered =
        runtime_toml_quota_lane_with_shared_credential
          ~candidate_ids:["other.test_model"; "shared_a.test_model"]
          "SHARED_QUOTA_TEST_KEY"
        ^ Printf.sprintf "\n[runtime.assignments]\n%S = \"quota_lane\"\n" keeper_name
      in
      reload_runtime_config reordered;
      Alcotest.(check bool) "same lane name with edited candidates differs" false
        (Runtime.same_keeper_dispatch lane (snapshot ()));
      let rebound =
        runtime_toml_quota_lane_with_shared_credential "REBOUND_QUOTA_TEST_KEY"
        ^ Printf.sprintf "\n[runtime.assignments]\n%S = \"quota_lane\"\n" keeper_name
      in
      reload_runtime_config rebound;
      Alcotest.(check bool) "same IDs with a rebound credential differ" false
        (Runtime.same_keeper_dispatch lane (snapshot ()))))
;;

(* A wake flag of no registered Keeper, for a sleep on its own. *)
let wake_flag raised =
  let flag = Masc.Keeper_wake_flag.create ~base_path:"/sleep-test" ~keeper:"sleep-test" in
  Masc.Keeper_wake_flag.set flag raised;
  flag
;;

let test_reassignment_releases_an_actual_provider_sleep () =
  let keeper_name = "sleep-reassignment" in
  let config route =
    runtime_toml_quota_lane
    ^ Printf.sprintf "\n[runtime.assignments]\n%S = %S\n" keeper_name route
  in
  with_runtime_config (config "shared_a") (fun () ->
    reset_quota_lane_rests ();
    Fun.protect ~finally:reset_quota_lane_rests (fun () ->
      Runtime_candidate_backpressure.note_rate_limit
        ~candidate:(quota_lane_candidate "shared_a.test_model") ~retry_after:(Some 3600.);
      let interrupt =
        Masc.Keeper_heartbeat_loop.For_testing.provider_wait_interrupt
          ~keeper_name
          ~dispatch_snapshot:(Runtime.keeper_dispatch_snapshot ~keeper_name)
          ~assignment_id:"shared_a" ~deferred_runtime_lane:None
          ~basis:Keeper_walk_rest.Observed_path_rest
      in
      Eio_main.run (fun env ->
        let module Signal = Masc.Keeper_keepalive_signal in
        let clock = Eio.Stdenv.clock env in
        let sleeping, enter_sleep = Eio.Promise.create () in
        let wakeup = wake_flag true in
        Eio.Time.with_timeout_exn clock 10.0 (fun () ->
          Eio.Fiber.both
            (fun () ->
              let outcome =
                Signal.interruptible_sleep
                  ~wake_policy:Signal.Serve_wakeup_after_duration
                  ~interrupt_when:(fun () -> interrupt ~now:(Unix.gettimeofday ()))
                  ~clock ~stop:(Atomic.make false) ~wakeup
                  (fun () -> Eio.Promise.resolve enter_sleep (); 3600.0)
              in
              Alcotest.(check bool) "the new assignment releases the sleeping lane" true
                (match outcome with Signal.Woken -> true | Signal.Stopped | Signal.Timeout -> false);
              Alcotest.(check bool) "pending hint is consumed" false (Masc.Keeper_wake_flag.get wakeup))
            (fun () ->
              Eio.Promise.await sleeping;
              Alcotest.(check bool) "a Board hint alone kept the refusal waiting" true
                (Masc.Keeper_wake_flag.get wakeup);
              reload_runtime_config (config "other"))))))
;;

(* An official client (Codex app server here) has no HTTP identity. A reload
   that leaves its provider, model and binding as they were must keep its
   observation cell, or any runtime.toml save puts a demoted head back at the
   front of its lane. *)
let test_official_client_rate_limit_survives_unchanged_reload () =
  with_runtime_config runtime_toml_checkpoint_lane (fun () ->
    let head = Option.get (Runtime.get_runtime_by_id "codex.codex") in
    Runtime_candidate_backpressure.note_rate_limit
      ~candidate:head.Runtime_instance.candidate_backpressure ~retry_after:None;
    let order () =
      match Keeper_walk_order.assignment_walk_order ~spill:Runtime.Own_assignment_only ~walk:(Keeper_walk_owner.Fresh_walk_by test_recorder) ~now:(Unix.gettimeofday ()) "checkpoint_lane" with
      | Ok walk -> walk.Keeper_walk_order.order
      | Error _ -> Alcotest.fail "the lane resolves"
    in
    Alcotest.(check (list string)) "the resting official client walks last"
      [ "primary.test_model"; "codex.codex" ] (order ());
    reload_runtime_config runtime_toml_checkpoint_lane;
    Alcotest.(check bool) "the reloaded row keeps its observation" true
      (Option.is_some (observed_candidate "codex.codex"));
    Alcotest.(check (list string)) "it still walks last after the reload"
      [ "primary.test_model"; "codex.codex" ] (order ()))
;;

let test_rate_limit_credential_rotation_under_same_reference () =
  let key = "MASC_HTTP429_CANDIDATE_ROTATION_TEST_KEY" in
  let original = Sys.getenv_opt key in
  Fun.protect
    ~finally:(fun () -> Unix.putenv key (Option.value original ~default:""))
    (fun () ->
      Unix.putenv key "fixture-credential-before";
      let toml = runtime_toml_quota_lane_with_shared_credential key in
      with_runtime_config toml (fun () ->
        let old = Option.get (Runtime.get_runtime_by_id "shared_a.test_model") in
        let result = Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
          ~runtime_id:"quota_lane" ~runtime_id_of:(fun (rt : Runtime_instance.t) -> rt.id)
          ~quota_scope_of:(fun rt -> Some (Runtime_instance.quota_scope_of_runtime rt))
          ~candidate_backpressure_of:(fun (rt : Runtime_instance.t) -> Some rt.candidate_backpressure)
          ~candidate_dispatchable:(fun _ -> true)
          ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
          ~run_attempt:(fun ~idx:_ ~runtime_id:_ _ ->
            Unix.putenv key "fixture-credential-after";
            reload_runtime_config toml;
            attempt_without_effect (Error (rate_limit_error_from_a_429 ~body:"{}" ())) None)
          [old] in
        (match result with
         | Error (Agent_core.Error.Api (Llm_provider.Retry.RateLimited _)) -> ()
         | Error _ | Ok _ -> Alcotest.fail "expected actual transport rate limit");
        Alcotest.(check bool) "old observation stays attached to dispatched value" true
          (Option.is_some (Runtime_candidate_backpressure.candidate_backpressure
            ~now:(Unix.gettimeofday ()) ~candidate:old.candidate_backpressure));
        Alcotest.(check bool) "same reference with new resolved credential has no old observation" true
          (Option.is_none (observed_candidate "shared_a.test_model"))))
;;

let test_attempt_loop_reorders_shared_quota_sibling_same_turn () =
  with_runtime_config runtime_toml_quota_lane (fun () ->
    Runtime_quota_window.reset_for_testing ();
    Fun.protect
      ~finally:Runtime_quota_window.reset_for_testing
      (fun () ->
         let attempts = ref [] in
         let result =
           Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
             ~runtime_id:"quota_lane"
             ~runtime_id_of:Fun.id
             ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
             ~run_attempt:(fun ~idx:_ ~runtime_id _candidate ->
               attempts := !attempts @ [ runtime_id ];
               match runtime_id with
               | "shared_a.test_model" ->
                 attempt_without_effect
                   (Error
                      (Agent_core.Error.Provider
                         (Llm_provider.Error.HardQuota
                            { provider = "shared_a"
                            ; refusal = Llm_provider.Retry.Limit_spent
                            ; retry_after = Some 300.0
                            ; detail = "account quota exhausted"
                            })))
                   None
               | "other.test_model" -> attempt_without_effect (Ok runtime_id) None
               | "shared_b.test_model" ->
                 Alcotest.fail
                   "same-credential sibling must move behind the unrelated account"
               | other -> Alcotest.failf "unexpected candidate %s" other)
             [ "shared_a.test_model"; "shared_b.test_model"; "other.test_model" ]
         in
         (match result with
          | Ok runtime_id ->
            Alcotest.(check string)
              "unrelated account serves the turn"
              "other.test_model"
              runtime_id
          | Error error ->
            Alcotest.failf
              "expected unrelated fallback success: %s"
              (Agent_core.Error.to_string error));
         Alcotest.(check (list string))
           "new quota window reorders the remaining walk immediately"
           [ "shared_a.test_model"; "other.test_model" ]
           !attempts))

let test_attempt_quota_scope_survives_runtime_reload () =
  with_runtime_config runtime_toml_quota_lane (fun () ->
    Runtime_quota_window.reset_for_testing ();
    Fun.protect
      ~finally:Runtime_quota_window.reset_for_testing
      (fun () ->
         let attempted_runtime =
           Option.get (Runtime.get_runtime_by_id "shared_a.test_model")
         in
         let attempted_scope = Runtime_instance.quota_scope_of_runtime attempted_runtime in
         let result =
           Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
             ~runtime_id:"quota_lane"
             ~runtime_id_of:(fun (runtime : Runtime_instance.t) -> runtime.id)
             ~quota_scope_of:(fun runtime ->
               Some (Runtime_instance.quota_scope_of_runtime runtime))
             ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
             ~run_attempt:(fun ~idx:_ ~runtime_id:_ _candidate ->
               reload_runtime_config
                 (runtime_toml_quota_lane_with_shared_credential
                    "REBOUND_QUOTA_TEST_KEY");
               attempt_without_effect
                 (Error
                    (Agent_core.Error.Provider
                       (Llm_provider.Error.HardQuota
                          { provider = "shared_a"
                          ; refusal = Llm_provider.Retry.Limit_spent
                          ; retry_after = Some 300.0
                          ; detail = "old account quota exhausted"
                          })))
                 None)
             [ attempted_runtime ]
         in
         (match result with
          | Error (Agent_core.Error.Provider (Llm_provider.Error.HardQuota _)) -> ()
          | Error error ->
            Alcotest.failf
              "expected hard-quota result, got %s"
              (Agent_core.Error.to_string error)
          | Ok _ -> Alcotest.fail "hard-quota attempt unexpectedly succeeded");
         let rebound_scope =
           Option.get (Runtime.quota_scope_of_runtime_id "shared_a.test_model")
         in
         let now = Unix.gettimeofday () in
         Alcotest.(check bool)
           "response remains attributed to attempted credential"
           true
           (Option.is_some
              (Runtime_quota_window.active_until ~scope:attempted_scope ~now));
         Alcotest.(check (option (float 0.0)))
           "replacement credential is not charged for old response"
           None
           (Runtime_quota_window.active_until ~scope:rebound_scope ~now)))

let test_deferred_quota_order_is_frozen_before_predispatch () =
  with_runtime_config runtime_toml_quota_lane (fun () ->
    Runtime_quota_window.reset_for_testing ();
    Fun.protect
      ~finally:Runtime_quota_window.reset_for_testing
      (fun () ->
         let shared_scope =
           Option.get (Runtime.quota_scope_of_runtime_id "shared_a.test_model")
         in
         Runtime_quota_window.note_exhausted ~source:Runtime_quota_window.Provider_quota_refused
           ~scope:shared_scope
           ~resets_at:500.0;
         let hint =
           Keeper_turn_driver.For_testing.make_deferred_runtime_lane
             ~assignment_id:"quota_lane"
             ~failed_runtime_id:"previous.test_model"
             ~next_runtime_id:"shared_a.test_model"
             ~later_runtime_ids:
               [ "shared_b.test_model"; "other.test_model" ]
             ~failure:(retryable_network_error "previous cycle failed")
         in
         let ordered =
           Keeper_walk_order.resumed_runtime_lane ~spill:Runtime.Own_assignment_only ~now:100.0 hint
         in
         Alcotest.(check (list string))
           "pre-dispatch and driver share the same reordered suffix"
           [ "other.test_model"
           ; "shared_a.test_model"
           ; "shared_b.test_model"
           ]
           (Keeper_walk_order.resumed_walk_ids ordered)))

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

(* An undated observation is a rest MASC chose. Noted after the suffix was
   frozen, it does not move the walk off the runtime the request was shaped
   for. *)
let test_deferred_dispatch_preserves_predispatch_quota_order () =
  Alcotest.(check (list string))
    "dispatch keeps the runtime frozen before pre-dispatch"
    [ "http://127.0.0.1:1" ]
    (dispatches_of_a_frozen_suffix ~note_after_freeze:(fun ~scope ->
       Runtime_quota_window.note_observed_exhausted
         ~source:Runtime_quota_window.Provider_quota_refused ~scope))

(* RFC-provider-path-rest 6.1, K1: a reset the provider stated after the
   suffix was frozen is read when the walk calls. Both candidates of the
   resting account stay uncalled and the first call goes to the candidate
   that can be called, as it would after the head's refusal. *)
let test_deferred_dispatch_leaves_a_stated_reset_uncalled () =
  Alcotest.(check (list string))
    "the first call goes past the candidates inside the stated reset"
    [ "http://127.0.0.1:3" ]
    (dispatches_of_a_frozen_suffix ~note_after_freeze:(fun ~scope ->
       Runtime_quota_window.note_exhausted
         ~source:Runtime_quota_window.Provider_quota_refused ~scope
         ~resets_at:(Unix.gettimeofday () +. 300.0)))

(* Three accounts, each its own quota scope, declared [A; C; B]. *)
let runtime_toml_three_account_lane =
  {|
[runtime]
default = "main"

[providers.acct_a]
display-name = "Account A"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1"

[providers.acct_b]
display-name = "Account B"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:2"

[providers.acct_c]
display-name = "Account C"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:3"

[runtime.orders.main]
steps = [{ service = "acct_a", model = "test_model" }]

[runtime.orders.three_accounts]
steps = [
  { service = "acct_a", model = "test_model" },
  { service = "acct_c", model = "test_model" },
  { service = "acct_b", model = "test_model" },
]

[runtime.services.acct_a.models.test_model]
max-context = 200000
tools-support = true
streaming = true

[runtime.services.acct_b.models.test_model]
max-context = 200000
tools-support = true
streaming = true

[runtime.services.acct_c.models.test_model]
max-context = 200000
tools-support = true
streaming = true
|}

(* A failed after its walk could no longer retry, and the walk left B alone:
   the 2026-11-03 code-reviewer-mother hint, which a restart restored while
   the quota window that demoted B lived only in memory. *)
let three_account_hint () =
  Keeper_turn_driver.For_testing.make_deferred_runtime_lane
    ~assignment_id:"three_accounts"
    ~failed_runtime_id:"acct_a.test_model"
    ~next_runtime_id:"acct_b.test_model"
    ~later_runtime_ids:[]
    ~failure:(retryable_network_error "A failed after a checkpoint")
;;

let three_account_of_url = function
  | "http://127.0.0.1:1" -> "A"
  | "http://127.0.0.1:2" -> "B"
  | "http://127.0.0.1:3" -> "C"
  | other -> other
;;

(* Runs the turn [run_named] dispatches for a resumed lane. [answer] gives each
   account's transform result; the returned list is the accounts in the order
   the walk reached them. *)
let walk_three_accounts ~trace_id ~answer lane =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  Masc_test_deps.init_eio_clock ~sw env;
  let reached = ref [] in
  let result =
    Keeper_turn_driver.run_named ~input_source:(Masc.Keeper_request_source.Keeper_history { trace_id }) ~raw_trace:None ~walk_owner:Masc.Keeper_walk_owner.One_shot_walk
      ~system_prompt:"You are the runtime failover test Keeper."
      ~runtime_id:"three_accounts"
      ~keeper_name:trace_id
      ~base_path:(Filename.get_temp_dir_name ()) ~media_store:(Tool_blob_media_store.of_base_path ~base_path:(Filename.get_temp_dir_name ()))
      ~agent_core_tools:[]
      ~goal:"walk the resumed lane"
      ~deferred_runtime_lane:lane
      ~provider_config_transform:(fun provider_config ->
        let account = three_account_of_url provider_config.base_url in
        reached := account :: !reached;
        Error (answer account))
      ~sw
      ~net:env#net
      ()
  in
  (match result with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "every account answers with an error in this walk");
  List.rev !reached
;;

let stop_the_walk =
  Agent_core.Error.Config
    (Agent_core.Error.InvalidConfig
       { field = "provider-config-transform"; detail = "stop the walk here" })
;;

(* The restored hint named B alone, so the resumed walk was [B]: B's 429 came
   at index 0, which was also the last index, and the turn ended with C
   serving and untried. The resumed walk is the hint, then the rest of the
   lane, the runtime that failed last; a quota error on B rotates on. *)
let test_a_resumed_walk_goes_on_past_the_hint_and_reaches_the_failed_runtime_last () =
  with_runtime_config runtime_toml_three_account_lane (fun () ->
    Runtime_quota_window.reset_for_testing ();
    Fun.protect ~finally:Runtime_quota_window.reset_for_testing (fun () ->
      let lane = Keeper_walk_order.resumed_runtime_lane ~spill:Runtime.Own_assignment_only ~now:(Unix.gettimeofday ()) (three_account_hint ()) in
      Alcotest.(check (list string)) "the hint, the rest of the lane, then the failed runtime"
        [ "acct_b.test_model"; "acct_c.test_model"; "acct_a.test_model" ]
        (Keeper_walk_order.resumed_walk_ids lane);
      let reached =
        walk_three_accounts ~trace_id:"resumed-walk-past-the-hint" lane
          ~answer:(function
            | "B" ->
              Agent_core.Error.Provider
                (Llm_provider.Error.HardQuota
                   { provider = "acct_b"
                   ; refusal = Llm_provider.Retry.Limit_spent
                   ; retry_after = Some 88441.0
                   ; detail = "weekly limit reached"
                   })
            | "C" -> retryable_network_error "C dropped the connection"
            | _ -> stop_the_walk)
      in
      Alcotest.(check (list string)) "B's quota error does not end the turn: C next, A last"
        [ "B"; "C"; "A" ] reached))
;;

(* At 10:25:59Z the failed cycle waited 88441 s for B, the hint's only path,
   while C kept serving. The wait reads the same resumed walk the dispatch
   does, so a resting hint path does not hold a lane candidate that serves. *)
let test_a_resting_hint_path_does_not_hold_a_serving_lane_candidate () =
  with_runtime_config runtime_toml_three_account_lane (fun () ->
    Runtime_quota_window.reset_for_testing ();
    Fun.protect ~finally:Runtime_quota_window.reset_for_testing (fun () ->
      let now = Unix.gettimeofday () in
      Runtime_quota_window.note_exhausted ~source:Runtime_quota_window.Provider_quota_refused
        ~scope:(Option.get (Runtime.quota_scope_of_runtime_id "acct_b.test_model"))
        ~resets_at:(now +. 88441.0);
      let hint = three_account_hint () in
      let hard_quota =
        Keeper_runtime_failure_route.Retry_after_observed
          { retry_class = (Keeper_runtime_failure_route.Hard_quota Keeper_runtime_failure_route.Provider_quota_refused); retry_after = Some 88441.0 }
      in
      Alcotest.(check string) "the failed cycle does not wait for the resting hint path"
        "dispatch acct_c.test_model"
        (describe_dispatch ~now
           (Keeper_walk_rest.next_dispatch_after_failure ~spill:Runtime.Own_assignment_only ~now ~route:hard_quota
              ~assignment_id:"three_accounts" (Some hint)));
      let lane = Keeper_walk_order.resumed_runtime_lane ~spill:Runtime.Own_assignment_only ~now hint in
      Alcotest.(check (list string)) "the resting hint path moves behind the serving ones"
        [ "acct_c.test_model"; "acct_a.test_model"; "acct_b.test_model" ]
        (Keeper_walk_order.resumed_walk_ids lane);
      Alcotest.(check (list string)) "the next turn dispatches C first"
        [ "C" ]
        (walk_three_accounts ~trace_id:"resting-hint-path" lane ~answer:(fun _ -> stop_the_walk))))
;;

(* A resumed walk covers the whole lane. If each walk that stopped after a
   checkpoint deferred everything after it, a lane whose every candidate
   fails that way (DNS down) would defer forever and the heartbeat would run
   cycle after cycle without sleeping. Each walk defers only the candidates
   its hint left untried that it did not reach, so the chain ends after at
   most one cycle per candidate the first hint named, plus one. *)
let test_a_chain_of_resumed_walks_ends_when_its_untried_candidates_run_out () =
  with_runtime_config runtime_toml_three_account_lane (fun () ->
    Runtime_quota_window.reset_for_testing ();
    Fun.protect ~finally:Runtime_quota_window.reset_for_testing (fun () ->
      (* One immediate cycle: the walk that resumes [hint]. Every candidate
         fails after its checkpoint, so the walk stops on the first candidate
         it dispatches. *)
      let cycle hint =
        let lane = Keeper_walk_order.resumed_runtime_lane ~spill:Runtime.Own_assignment_only ~now:(Unix.gettimeofday ()) hint in
        let attempted = ref [] and deferred = ref [] in
        let (_ : (unit, Agent_core.Error.t) result) =
          Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:Keeper_walk_owner.One_shot_walk
            ~allow_retry:(fun ~runtime_id:_ ~attempt:_ _ -> false)
            ~retry_deferral:(collecting_deferral Keeper_lane_walk.Restart_cycle deferred)
            ~member_of:(Keeper_turn_driver.For_testing.resumed_member hint)
            ~runtime_id:"three_accounts"
            ~runtime_id_of:Fun.id
            ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
            ~run_attempt:(fun ~idx:_ ~runtime_id _ ->
              attempted := !attempted @ [ runtime_id ];
              attempt_without_effect (Error (retryable_network_error "DNS lookup failed")) None)
            (Keeper_walk_order.resumed_walk_ids lane)
        in
        !attempted, !deferred
      in
      let first =
        Keeper_turn_driver.For_testing.make_deferred_runtime_lane
          ~assignment_id:"three_accounts"
          ~failed_runtime_id:"acct_a.test_model"
          ~next_runtime_id:"acct_b.test_model"
          ~later_runtime_ids:[ "acct_c.test_model" ]
          ~failure:(retryable_network_error "A failed after a checkpoint")
      in
      let bound = List.length (Keeper_walk_order.deferred_runtime_ids first) + 1 in
      let rec chain trace hint =
        if List.length trace >= bound
        then Alcotest.failf "the chain still deferred after %d cycles" (List.length trace)
        else
          match cycle hint with
          | attempted, [] -> List.rev ((attempted, []) :: trace)
          | attempted, [ next ] ->
            chain ((attempted, Keeper_walk_order.deferred_runtime_ids next) :: trace) next
          | _, hints -> Alcotest.failf "one walk deferred %d suffixes" (List.length hints)
      in
      Alcotest.(check (list (pair (list string) (list string))))
        "each cycle defers fewer untried candidates, and the last one defers none"
        [ [ "acct_b.test_model" ], [ "acct_c.test_model" ]; [ "acct_c.test_model" ], [] ]
        (chain [] first)))
;;

(* The hint left b and d untried; c is a lane candidate an earlier turn tried,
   and a failed. d rests, so demotion put it behind c and a. b fails before a
   checkpoint and the walk rotates; c fails after one and the walk stops. It
   defers d alone, not the a and d that follow c. A walk that stops on c
   without reaching b or d defers nothing. *)
let test_a_resumed_walk_that_stops_on_a_tried_candidate_defers_only_its_untried_rest () =
  let hint =
    Keeper_turn_driver.For_testing.make_deferred_runtime_lane
      ~assignment_id:"lane.resumed"
      ~failed_runtime_id:"runtime.a"
      ~next_runtime_id:"runtime.b"
      ~later_runtime_ids:[ "runtime.d" ]
      ~failure:(retryable_network_error "a failed after a checkpoint")
  in
  let walk ~retries candidates =
    let attempted = ref [] and deferred = ref [] in
    let (_ : (unit, Agent_core.Error.t) result) =
      Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:Keeper_walk_owner.One_shot_walk
        ~allow_retry:(fun ~runtime_id ~attempt:_ _ -> List.mem runtime_id retries)
        ~retry_deferral:(collecting_deferral Keeper_lane_walk.Restart_cycle deferred)
        ~member_of:(Keeper_turn_driver.For_testing.resumed_member hint)
        ~runtime_id:"lane.resumed"
        ~runtime_id_of:Fun.id
        ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
        ~run_attempt:(fun ~idx:_ ~runtime_id _ ->
          attempted := !attempted @ [ runtime_id ];
          attempt_without_effect (Error (retryable_network_error "DNS lookup failed")) None)
        candidates
    in
    !attempted, List.map (fun (h : Keeper_walk_order.deferred_runtime_lane) ->
      h.Keeper_walk_order.failed_runtime_id, Keeper_walk_order.deferred_runtime_ids h) !deferred
  in
  Alcotest.(check (pair (list string) (list (pair string (list string)))))
    "the walk stopped on c defers only the untried d"
    ([ "runtime.b"; "runtime.c" ], [ "runtime.c", [ "runtime.d" ] ])
    (walk ~retries:[ "runtime.b" ] [ "runtime.b"; "runtime.c"; "runtime.a"; "runtime.d" ]);
  Alcotest.(check (pair (list string) (list (pair string (list string)))))
    "a walk that reached no untried candidate defers nothing"
    ([ "runtime.c" ], [])
    (walk ~retries:[] [ "runtime.c"; "runtime.a"; "runtime.b"; "runtime.d" ])
;;

let test_official_client_does_not_inherit_registry_api_key_scope () =
  with_runtime_config runtime_toml_official_provider_named_like_registry (fun () ->
    Runtime_quota_window.reset_for_testing ();
    Fun.protect
      ~finally:Runtime_quota_window.reset_for_testing
      (fun () ->
         let official_scope =
           Option.get (Runtime.quota_scope_of_runtime_id "openai.official_model")
         in
         let registry_api_key_scope =
           Runtime_quota_window.scope_of_credential
             ~provider_id:"openai"
             (Some (Runtime_schema.Env "OPENAI_API_KEY"))
         in
         Runtime_quota_window.note_exhausted ~source:Runtime_quota_window.Provider_quota_refused
           ~scope:official_scope
           ~resets_at:500.0;
         Alcotest.(check (option (float 0.0)))
           "subscription quota does not demote an API-key account"
           None
           (Runtime_quota_window.active_until
              ~scope:registry_api_key_scope
              ~now:100.0)))

(* A success leaves no trace on the walk: the next assignment_walk_order is
   the declared order whichever candidate served the previous turn. *)
let test_a_success_leaves_the_next_walk_declared () =
  with_runtime_config runtime_toml_with_lane (fun () ->
    let events = ref [] in
    let result =
      Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
        ~runtime_id:"resilient"
        ~runtime_id_of:(fun runtime_id -> runtime_id)
        ~emit_runtime_manifest:(emit_manifest_collector events)
        ~run_attempt:(fun ~idx:_ ~runtime_id _candidate ->
          attempt_without_effect (Ok runtime_id) None)
        [ "fallback.test_model" ]
    in
    (match result with
     | Ok runtime_id ->
       Alcotest.(check string) "the fallback served the turn"
         "fallback.test_model" runtime_id
     | Error e ->
       Alcotest.failf "expected candidate success, got %s"
         (Agent_core.Error.to_string e));
    match Keeper_walk_order.assignment_walk_order ~spill:Runtime.Own_assignment_only ~walk:(Keeper_walk_owner.Fresh_walk_by test_recorder) ~now:(Unix.gettimeofday ()) "resilient" with
    | Error _ -> Alcotest.fail "the lane resolves"
    | Ok walk ->
      Alcotest.(check (list string)) "the next walk starts from the declared head"
        [ "primary.test_model"; "fallback.test_model" ] walk.Keeper_walk_order.order)

(* #38174, RFC-0458 §3.4 (2026-09-23). A head that timed out once was held
   behind the fallback until it answered, and while the fallback answered it
   was never dispatched to answer. The Keeper that recorded the failure walks
   the declared order on its next fresh walk; every other walk keeps the head
   behind. *)
let keeper_a = Runtime_candidate_backpressure.keeper_recorder ~keeper_name:"keeper-a"
let keeper_b = Runtime_candidate_backpressure.keeper_recorder ~keeper_name:"keeper-b"
let turn_a = { Keeper_walk_owner.keeper_name = "keeper-a" }
let turn_b = { Keeper_walk_owner.keeper_name = "keeper-b" }
let lane_head = "primary.test_model"
let lane_fallback = "fallback.test_model"

let fresh_order_for recorder =
  match
    Keeper_walk_order.assignment_walk_order ~spill:Runtime.Own_assignment_only ~now:(Unix.gettimeofday ())
      ~walk:(Keeper_walk_owner.Fresh_walk_by recorder) "resilient"
  with
  | Ok walk -> walk.Keeper_walk_order.order
  | Error _ -> Alcotest.fail "the lane resolves"
;;

let head_timeout () =
  Error
    (Agent_core.Error.Api
       (Agent_core.Retry.Timeout { message = "no first token"; phase = None }))
;;

(* One turn of [recorder] over [order]; answers the ids it dispatched, in order. *)
let walk_resilient ~turn ~head_answers order =
  let attempts = ref [] in
  let result =
    Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn turn)
      ~runtime_id:"resilient" ~runtime_id_of:Fun.id
      ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
      ~run_attempt:(fun ~idx:_ ~runtime_id _ ->
        attempts := !attempts @ [ runtime_id ];
        attempt_without_effect
          (if String.equal runtime_id lane_head && not head_answers
           then head_timeout ()
           else Ok runtime_id)
          None)
      order
  in
  (match result with
   | Ok _ -> ()
   | Error e -> Alcotest.failf "the lane failed: %s" (Agent_core.Error.to_string e));
  !attempts
;;

let head_recorder () =
  match observed_candidate lane_head with
  | Some
      { Runtime_candidate_backpressure.failed_attempt =
          Some (Runtime_candidate_backpressure.Failed_attempt { recorded_by; _ })
      ; rate_limit = _
      } -> Some recorded_by
  | Some { Runtime_candidate_backpressure.failed_attempt = None; rate_limit = _ } | None -> None
;;

let head_recorded_by recorder =
  match head_recorder () with
  | Some recorded_by -> Runtime_candidate_backpressure.same_recorder recorded_by recorder
  | None -> false
;;

let test_the_recorder_walks_the_head_again_on_its_next_cycle () =
  with_runtime_config runtime_toml_with_lane (fun () ->
    let (_ : string list) =
      walk_resilient ~turn:turn_a ~head_answers:false [ lane_head; lane_fallback ]
    in
    Alcotest.(check bool) "keeper-a recorded the head's failure" true
      (head_recorded_by keeper_a);
    Alcotest.(check (list string)) "keeper-a's next cycle starts from the declared head"
      [ lane_head; lane_fallback ] (fresh_order_for keeper_a);
    let retry =
      Keeper_turn_driver.For_testing.make_deferred_runtime_lane
        ~assignment_id:"resilient" ~failed_runtime_id:"previous.test_model"
        ~next_runtime_id:lane_head ~later_runtime_ids:[ lane_fallback ]
        ~failure:(head_timeout () |> Result.get_error)
      |> Keeper_walk_order.resumed_runtime_lane ~spill:Runtime.Own_assignment_only ~now:(Unix.gettimeofday ())
      |> Keeper_walk_order.resumed_walk_ids
    in
    Alcotest.(check (list string)) "the retry of a failed turn still keeps the head behind"
      [ lane_fallback; lane_head ] retry)
;;

let test_another_keeper_still_walks_behind_the_failed_head () =
  with_runtime_config runtime_toml_with_lane (fun () ->
    let (_ : string list) =
      walk_resilient ~turn:turn_a ~head_answers:false [ lane_head; lane_fallback ]
    in
    let order_b = fresh_order_for keeper_b in
    Alcotest.(check (list string)) "keeper-b walks the fallback first"
      [ lane_fallback; lane_head ] order_b;
    Alcotest.(check (list string)) "and the fallback serves keeper-b alone"
      [ lane_fallback ] (walk_resilient ~turn:turn_b ~head_answers:false order_b);
    Alcotest.(check bool) "keeper-b's success leaves keeper-a's mark" true
      (head_recorded_by keeper_a);
    Alcotest.(check (list string)) "so keeper-a still retries the head"
      [ lane_head; lane_fallback ] (fresh_order_for keeper_a))
;;

let test_the_recorders_retry_renews_then_clears_the_mark () =
  with_runtime_config runtime_toml_with_lane (fun () ->
    (* Tick 1: the head times out, the fallback answers. *)
    Alcotest.(check (list string)) "tick 1 rotates to the fallback"
      [ lane_head; lane_fallback ]
      (walk_resilient ~turn:turn_a ~head_answers:false (fresh_order_for keeper_a));
    (* Tick 2: keeper-a tries the head once more; it fails again. *)
    Alcotest.(check (list string)) "tick 2 tries the head again, then the fallback"
      [ lane_head; lane_fallback ]
      (walk_resilient ~turn:turn_a ~head_answers:false (fresh_order_for keeper_a));
    Alcotest.(check bool) "the second failure renews keeper-a's mark" true
      (head_recorded_by keeper_a);
    Alcotest.(check (list string)) "keeper-b still walks behind the renewed mark"
      [ lane_fallback; lane_head ] (fresh_order_for keeper_b);
    (* Tick 3: the head answers keeper-a; the mark is gone for everyone. *)
    Alcotest.(check (list string)) "tick 3 is served by the head"
      [ lane_head ]
      (walk_resilient ~turn:turn_a ~head_answers:true (fresh_order_for keeper_a));
    Alcotest.(check bool) "the answer clears the mark" true
      (Option.is_none (head_recorder ()));
    Alcotest.(check (list string)) "keeper-b walks the declared order again"
      [ lane_head; lane_fallback ] (fresh_order_for keeper_b))
;;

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

let test_run_named_dispatches_the_recorders_marked_head_first () =
  with_runtime_config runtime_toml_with_lane (fun () ->
    let head = Option.get (Runtime.get_runtime_by_id lane_head) in
    Runtime_candidate_backpressure.note_failed_attempt
      ~candidate:head.Runtime_instance.candidate_backpressure
      ~failure:Runtime_candidate_backpressure.Provider_timeout
      ~recorded_by:keeper_a;
    Alcotest.(check string) "keeper-a's turn dispatches the head it saw fail"
      lane_head
      (first_dispatch ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn turn_a) "resilient");
    Alcotest.(check string) "keeper-b's turn dispatches the fallback"
      lane_fallback
      (first_dispatch ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn turn_b) "resilient");
    Alcotest.(check string) "a one-shot walk dispatches the fallback"
      lane_fallback
      (first_dispatch ~walk_owner:Keeper_walk_owner.One_shot_walk "resilient"))
;;

let test_run_named_reroutes_an_image_to_the_recorders_marked_candidate () =
  with_runtime_config runtime_toml_media_lane_with_two_vision_candidates (fun () ->
    let marked = Option.get (Runtime.get_runtime_by_id "lanevision.vision_model") in
    Runtime_candidate_backpressure.note_failed_attempt
      ~candidate:marked.Runtime_instance.candidate_backpressure
      ~failure:Runtime_candidate_backpressure.Provider_timeout
      ~recorded_by:keeper_a;
    let goal_blocks =
      [ Agent_core.Types.Text "describe the image"
      ; Agent_core.Types.Image
          { media_type = "image/png"
          ; source = (stored_source ~media_type:"image/png" "image")
          }
      ]
    in
    Alcotest.(check string) "keeper-a's image turn starts on the vision candidate it saw fail"
      "lanevision.vision_model"
      (first_dispatch ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn turn_a) ~goal_blocks "resilient");
    Alcotest.(check string) "keeper-b's image turn starts on the other vision candidate"
      "backupvision.vision_model"
      (first_dispatch ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn turn_b) ~goal_blocks "resilient"))
;;

(* A completion review runs once under a disposable name. A failure it saw
   must not become a mark only that name could retry: it leaves the head's
   evidence as it was. *)
let test_a_one_shot_walk_records_no_failure () =
  with_runtime_config runtime_toml_with_lane (fun () ->
    let one_shot_walk ids =
      Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:Keeper_walk_owner.One_shot_walk
        ~runtime_id:"resilient" ~runtime_id_of:Fun.id
        ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
        ~run_attempt:(fun ~idx:_ ~runtime_id _ ->
          attempt_without_effect
            (if String.equal runtime_id lane_head then head_timeout () else Ok runtime_id)
            None)
        ids
    in
    let (_ : (string, Agent_core.Error.t) result) = one_shot_walk [ lane_head; lane_fallback ] in
    Alcotest.(check bool) "the head holds no mark" true (Option.is_none (head_recorder ()));
    let (_ : string list) =
      walk_resilient ~turn:turn_a ~head_answers:false [ lane_head; lane_fallback ]
    in
    let (_ : (string, Agent_core.Error.t) result) = one_shot_walk [ lane_head; lane_fallback ] in
    Alcotest.(check bool) "keeper-a's mark keeps keeper-a as its recorder" true
      (head_recorded_by keeper_a))
;;

(* A one-shot walk records no failed attempt, but an answer it receives is
   still evidence about the candidate: it clears a mark another Keeper
   recorded, so every Keeper walks the declared order again. *)
let test_a_one_shot_walks_answer_clears_another_keepers_mark () =
  with_runtime_config runtime_toml_with_lane (fun () ->
    let (_ : string list) =
      walk_resilient ~turn:turn_a ~head_answers:false [ lane_head; lane_fallback ]
    in
    Alcotest.(check bool) "keeper-a recorded the head's failure" true
      (head_recorded_by keeper_a);
    let one_shot_attempts = ref [] in
    let result =
      Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:Keeper_walk_owner.One_shot_walk
        ~runtime_id:"resilient" ~runtime_id_of:Fun.id
        ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
        ~run_attempt:(fun ~idx:_ ~runtime_id _ ->
          one_shot_attempts := !one_shot_attempts @ [ runtime_id ];
          attempt_without_effect (Ok runtime_id) None)
        [ lane_head; lane_fallback ]
    in
    Alcotest.(check (result string reject)) "the head answers the one-shot walk"
      (Ok lane_head) (Result.map_error (fun _ -> ()) result);
    Alcotest.(check (list string)) "the one-shot walk dispatched only the head"
      [ lane_head ] !one_shot_attempts;
    Alcotest.(check bool) "the answer clears keeper-a's mark" true
      (Option.is_none (head_recorder ()));
    Alcotest.(check (list string)) "keeper-b walks the declared order again"
      [ lane_head; lane_fallback ] (fresh_order_for keeper_b))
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

let test_typed_checkpoint_is_the_same_run_retry_authority () =
  let progress = Progress.create () in
  let primary_error = retryable_network_error "response-stage failure" in
  let events = ref [] in
  let result =
    Keeper_turn_driver.For_testing.attempt_runtime_candidates
      ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
      ~runtime_id:"resilient" ~runtime_id_of:Fun.id
      ~emit_runtime_manifest:(emit_manifest_collector events)
      ~allow_retry:(fun ~runtime_id:_ ~attempt:_ _ -> Progress.same_run_retry_allowed progress)
      ~run_attempt:(fun ~idx:_ ~runtime_id:_ candidate ->
        if candidate <> "primary.test_model" then
          Alcotest.fail "checkpoint stage must block same-run fallback";
        let snapshot = progress_snapshot Agent_core.Agent.After_tool_results_appended in
        Alcotest.(check (result unit string)) "stage without an owner" (Ok ())
          (Progress.observe_sink progress None snapshot);
        attempt_without_effect (Error primary_error) None)
      [ "primary.test_model"; "fallback.test_model" ]
  in
  Alcotest.(check (result string string)) "original error returned"
    (Error (Agent_core.Error.to_string primary_error))
    (Result.map_error Agent_core.Error.to_string result);
  Alcotest.(check int) "only routed and failed manifests emitted" 2 (List.length !events)
;;

let test_attempt_loop_preserves_last_core_error () =
  let events = ref [] in
  let observed_errors = ref [] in
  let result =
    Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
      ~runtime_id:"resilient"
      ~runtime_id_of:(fun runtime_id -> runtime_id)
      ~emit_runtime_manifest:(emit_manifest_collector events)
      ~on_attempt_error:(fun ~runtime_id ~attempt ~dispatch:_ error ->
        observed_errors := (runtime_id, attempt, error) :: !observed_errors)
      ~run_attempt:(fun ~idx:_ ~runtime_id _candidate ->
        attempt_without_effect
          (Error (retryable_network_error (runtime_id ^ " failed")))
          None)
      [ "primary.test_model"; "fallback.test_model" ]
  in
  (match result with
   | Ok _ -> Alcotest.fail "expected final candidate error"
   | Error (Agent_core.Error.Api (Agent_core.Retry.NetworkError { message; _ })) ->
     Alcotest.(check string)
       "last candidate error preserved"
       "fallback.test_model failed"
       message
   | Error e ->
     Alcotest.failf
       "expected final network error, got %s"
       (Agent_core.Error.to_string e));
  let events = List.rev !events in
  Alcotest.(check (list string))
    "failed runtime ids"
    [ "primary.test_model"; "fallback.test_model" ]
    (events
     |> List.filter (fun (event, _, _) ->
       match event with
       | Runtime_manifest.Runtime_failed -> true
       | _ -> false)
     |> List.map decision_runtime_id)
  ;
  let observed_errors = List.rev !observed_errors in
  Alcotest.(check (list (pair string int)))
    "typed attempt observer sees every candidate without changing the terminal error"
    [ "primary.test_model", 0; "fallback.test_model", 1 ]
    (List.map (fun (runtime_id, attempt, _) -> runtime_id, attempt) observed_errors);
  Alcotest.(check bool)
    "attempt observer preserves typed retryability"
    true
    (List.exists
       (fun (_, _, error) -> Agent_core.Error.is_retryable error)
       observed_errors)

let context_overflow_error message =
  Agent_core.Error.Api
    (Agent_core.Retry.ContextOverflow { message; limit = Some 32768 })

let is_provider_context_overflow error =
  let module E = Masc.Keeper_unified_turn_execution.For_testing in
  match E.declared_lane_failure_of_error error with
  | E.Provider_context_overflow -> true
  | E.Declared_runtime_lane_exhausted -> false

(* RFC-provider-path-rest 6.1. A time the provider stated -- a quota reset or
   a usable Retry-After -- is a time the walk does not call the candidate
   before (K1). The candidate stays in the walk and is treated as one that
   was called and refused, without the call (K2). A walk left with only such
   candidates ends on the candidate that just failed (K5). *)
let with_quota_lane_rests_reset f =
  with_runtime_config runtime_toml_quota_lane (fun () ->
    reset_quota_lane_rests ();
    Fun.protect ~finally:reset_quota_lane_rests f)
;;

let shared_quota_scope () =
  Option.get (Runtime.quota_scope_of_runtime_id "shared_a.test_model")
;;

(* [shared_a] and [shared_b] share the credential, so one stated reset holds
   both. *)
let note_shared_reset_ahead () =
  Runtime_quota_window.note_exhausted
    ~source:Runtime_quota_window.Provider_quota_refused
    ~scope:(shared_quota_scope ())
    ~resets_at:(Unix.gettimeofday () +. 300.0)
;;

let shared_account_refusal provider =
  Agent_core.Error.Provider
    (Llm_provider.Error.HardQuota
       { provider
       ; refusal = Llm_provider.Retry.Limit_spent
       ; retry_after = Some 300.0
       ; detail = "account quota exhausted"
       })
;;

let unexpected_candidate id = Alcotest.failf "unexpected candidate %s" id

(* The candidates the walk called, in order, and what the walk returned. *)
let recorded_walk ?allow_retry ?retry_deferral ?on_lane_terminal_error outcomes ids =
  let attempts = ref [] in
  let result =
    Keeper_turn_driver.For_testing.attempt_runtime_candidates
      ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
      ?allow_retry
      ?retry_deferral
      ?on_lane_terminal_error
      ~runtime_id:"quota_lane"
      ~runtime_id_of:Fun.id
      ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
      ~run_attempt:(fun ~idx:_ ~runtime_id _ ->
        attempts := !attempts @ [ runtime_id ];
        attempt_without_effect (outcomes runtime_id) None)
      ids
  in
  !attempts, result
;;

let test_wait_during_probe_resumes_on_the_first_available_path () =
  let primary = "shared_a.test_model" and other = "other.test_model" in
  let check_wait candidates expected tail delay =
    with_quota_lane_rests_reset (fun () ->
      let now = Unix.gettimeofday () in
      let operation_id = Keeper_operation_id.of_string "kmsg-probe-wait" |> Result.get_ok in
      let deferred = ref [] in
      let retry_deferral =
        collecting_deferral
          (Keeper_lane_walk.Resume_operation_checkpoint { operation_id; start = Keeper_lane_walk.From_runtime_retry })
          deferred
      in
      let checked runtime_id =
        let release_at = now +. 600. in
        Runtime_quota_window.note_exhausted ~scope:(shared_quota_scope ())
          ~source:Payment_refused ~resets_at:release_at;
        Runtime_quota_window.note_exhausted
          ~scope:(Option.get (Runtime.quota_scope_of_runtime_id other))
          ~source:Provider_quota_refused ~resets_at:(now +. 60.);
        Error (Keeper_internal_error.core_error_of_masc_internal_error
                 (Provider_paths_waiting { runtime_id; release_at }))
      in
      let attempts = ref [] in
      let result =
        Keeper_turn_driver.For_testing.attempt_runtime_candidates
          ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
          ~runtime_id:"quota_lane" ~runtime_id_of:Fun.id ~retry_deferral
          ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
          ~composed_request_of:(fun ~attempt:_ -> Keeper_lane_walk.Scope_probe_only)
          ~on_attempt_error:(fun ~runtime_id ~attempt:_ ~dispatch _ ->
            attempts := (runtime_id, dispatch) :: !attempts)
          ~attempt_continuation:(fun ~dispatch _ ->
            match dispatch with
            | Masc.Keeper_attempt_dispatch.Rejected_before_dispatch ->
              Runtime_attempt_dispatch.Next_may_dispatch
            | Dispatched -> Runtime_attempt_dispatch.Original_must_resolve)
          ~run_attempt:(fun ~idx:_ ~runtime_id _ ->
            attempt_without_effect (checked runtime_id) None)
          candidates in
      Alcotest.(check bool) "the learned wait stopped the turn before dispatch" true
        (!attempts = [primary, Masc.Keeper_attempt_dispatch.Rejected_before_dispatch]);
      (match result with
       | Error e ->
         (match Keeper_internal_error.classify_masc_internal_error e with
          | Some (Keeper_internal_error.Provider_paths_waiting { runtime_id; release_at }) ->
            Alcotest.(check string) "earliest runtime" expected runtime_id;
            Alcotest.(check (float 0.001)) "earliest release" (now +. delay) release_at
          | _ -> Alcotest.fail "lost the provider wait")
       | Ok _ -> Alcotest.fail "no path was ready");
      match !deferred with
      | [lane] ->
        Alcotest.(check string) "resume the saved operation" expected lane.Keeper_walk_order.next_runtime_id;
        Alcotest.(check (list string)) "keep remaining paths" tail lane.later_runtime_ids;
        (match Masc.Keeper_direct_runtime_continuation.For_testing.retry_start ~now lane with
         | After_path_rest at ->
           Alcotest.(check (float 0.001)) "retry follows earliest release" (now +. delay) at
         | _ -> Alcotest.fail "expected a deferred restart")
      | _ -> Alcotest.fail "resume the checkpoint exactly once")
  in
  check_wait [primary] primary [] 600.;
  check_wait [primary; other] other [primary] 60.
;;

let test_probe_retry_after ?(during_attempt = ignore) ~refusal ~expect_wait () =
  let primary = "shared_a.test_model" and other = "other.test_model" in
  let run composition later expect_resume =
    let ids = primary :: later in
    with_quota_lane_rests_reset (fun () ->
      let now = Unix.gettimeofday () in
      let operation_id = Keeper_operation_id.of_string "kmsg-probe-retry" |> Result.get_ok in
      let deferred = ref [] and reported = ref [] in
      let retry_deferral =
        collecting_deferral
          (Keeper_lane_walk.Resume_operation_checkpoint { operation_id; start = Keeper_lane_walk.From_runtime_retry })
          deferred in
      let result =
        Keeper_turn_driver.For_testing.attempt_runtime_candidates
          ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
          ~runtime_id:"quota_lane" ~runtime_id_of:Fun.id ~retry_deferral
          ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
          ~on_attempt_error:(fun ~runtime_id ~attempt:_ ~dispatch error ->
            reported := (runtime_id, dispatch, error) :: !reported)
          ~composed_request_of:(fun ~attempt ->
            if attempt = 0 then composition else Keeper_lane_walk.Scope_probe_only)
          ~run_attempt:(fun ~idx:_ ~runtime_id _ ->
            during_attempt runtime_id;
            attempt_without_effect (Error refusal) None)
          ids in
      Alcotest.(check bool) "keep the provider refusal on the lane" true
        (result = Error refusal);
      Alcotest.(check bool) "record dispatched failures before scheduling" true
        (List.rev !reported =
          List.map (fun id -> id, Masc.Keeper_attempt_dispatch.Dispatched, refusal) ids);
      match expect_resume, !deferred with
      | false, [] -> ()
      | true, [lane] ->
        Alcotest.(check string) "first release" primary lane.Keeper_walk_order.next_runtime_id;
        Alcotest.(check (list string)) "all other waiting bindings remain"
          later lane.later_runtime_ids;
        (match Masc.Keeper_direct_runtime_continuation.For_testing.retry_start ~now lane with
         | After_path_rest at ->
           Alcotest.(check bool) "provider's 60 second wait"
             true (at >= now +. 60. && at <= Unix.gettimeofday () +. 60.)
         | _ -> Alcotest.fail "expected the stated wait")
      | _ -> Alcotest.fail "only an unsent turn should resume, and only once")
  in
  run Keeper_lane_walk.Scope_probe_only [] expect_wait;
  run Keeper_lane_walk.Scope_probe_only [other] expect_wait;
  run (Keeper_lane_walk.Composed { transmitted_bytes = 20 }) [] false;
  run Keeper_lane_walk.Not_composed [] false;
  run (Keeper_lane_walk.Composed { transmitted_bytes = 20 }) [other] false;
  run Keeper_lane_walk.Not_composed [other] false
;;

(* The second path became unavailable after selection. A check without
   a dispatch cannot make the earlier, transmitted turn a zero-call wait. *)
let test_wait_after_dispatch () =
  let sent = "shared_a.test_model" and waiting = "other.test_model" in
  let exercise ~probe ~restarts failure =
    with_quota_lane_rests_reset (fun () ->
      let before = Unix.gettimeofday () in
      let release_at = before +. 600. in
      let deferred = ref [] and terminal = ref None in
      let restarted = ref 0 in
      let on_input_restart () = incr restarted; true in
      let operation_id = Keeper_operation_id.of_string "kmsg-later-wait" |> Result.get_ok in
      let retry_deferral = collecting_deferral
        (Keeper_lane_walk.Resume_operation_checkpoint
           { operation_id; start = From_admitted_input { on_input_restart } })
        deferred
      in
      let result =
        Keeper_turn_driver.For_testing.attempt_runtime_candidates
          ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
          ~runtime_id:"quota_lane" ~runtime_id_of:Fun.id ~retry_deferral
          ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
          ~on_lane_terminal_error:(fun record -> terminal := Some record)
          ~composed_request_of:(fun ~attempt ->
            if attempt = 0 then Keeper_lane_walk.Composed { transmitted_bytes = 20 }
            else match probe with
              | `Preflight -> Keeper_lane_walk.Not_composed
              | `During_check | `Probe_429 -> Keeper_lane_walk.Scope_probe_only)
          ~run_attempt:(fun ~idx:_ ~runtime_id _ ->
            if String.equal runtime_id sent then attempt_without_effect (Error failure) None
            else
              let waiting =
                Keeper_internal_error.core_error_of_masc_internal_error
                  (Provider_paths_waiting { runtime_id; release_at })
              in
              match probe with
              | `Preflight -> attempt_rejected_before_dispatch waiting
              | `During_check -> attempt_without_effect (Error waiting) None
              | `Probe_429 ->
                attempt_without_effect (Error (Agent_core.Error.Api
                  (Agent_core.Retry.RateLimited { retry_after = Some 600.; message = "probe" })))
                  None)
          [sent; waiting]
      in
      Alcotest.(check bool) "the sent attempt owns the failure" true (result = Error failure);
      Alcotest.(check int) "do not replay a sent turn" 0 (List.length !deferred);
      Alcotest.(check int) "only a stalled turn restarts its admitted input" restarts !restarted;
      match !terminal with
      | Some { origin_runtime_id; origin_attempt; held = []; last_composed_request;
               checked_waits = [{runtime_id; until}]; _ } ->
        Alcotest.(check string) "transmitting owner" sent origin_runtime_id;
        Alcotest.(check int) "first attempt" 0 origin_attempt;
        Alcotest.(check bool) "transmission kept" true
          (last_composed_request = Keeper_lane_walk.Composed { transmitted_bytes = 20 });
        Alcotest.(check string) "later check stays visible" waiting runtime_id;
        (match probe with
         | `Preflight | `During_check ->
           Alcotest.(check (float 0.)) "only this path waits" release_at until
         | `Probe_429 ->
           Alcotest.(check bool) "only the probe waited"
             true (until >= release_at && until <= Unix.gettimeofday () +. 600.))
      | _ -> Alcotest.fail "missing or unattributed terminal evidence")
  in
  List.iter (fun probe ->
    exercise ~probe ~restarts:0 (Agent_core.Error.Api
      (Agent_core.Retry.RateLimited { retry_after = Some 5.; message = "rate" }));
    exercise ~probe ~restarts:0 (Agent_core.Error.Api
      (Agent_core.Retry.ServerError { status = 503; message = "busy" }));
    exercise ~probe ~restarts:1 (retryable_network_error "stream went silent"))
    [`Preflight; `During_check; `Probe_429]
;;

let test_connection_failure_then_check () =
  let sent = "shared_a.test_model" and dns = "other.test_model"
  and waiting = "shared_b.test_model" in
  let network = Agent_core.Error.Api
    (Agent_core.Retry.Connect_failed
       { message = "could not resolve"; kind = Llm_provider.Http_error.Dns_failure }) in
  let busy = Agent_core.Error.Api
    (Agent_core.Retry.ServerError { status = 503; message = "busy" }) in
  let exercise start ids =
    with_quota_lane_rests_reset (fun () ->
      let operation_id = Keeper_operation_id.of_string "kmsg-dns-check" |> Result.get_ok in
      let deferred = ref [] in
      let retry_deferral =
        collecting_deferral (Keeper_lane_walk.Resume_operation_checkpoint { operation_id; start }) deferred
      in
      let result =
        Keeper_turn_driver.For_testing.attempt_runtime_candidates
          ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
          ~runtime_id:"quota_lane" ~runtime_id_of:Fun.id ~retry_deferral
          ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
          ~run_attempt:(fun ~idx:_ ~runtime_id _ ->
            if String.equal runtime_id waiting then
              attempt_rejected_before_dispatch
                (Keeper_internal_error.core_error_of_masc_internal_error
                   (Provider_paths_waiting { runtime_id; release_at = Unix.gettimeofday () +. 600. }))
            else if String.equal runtime_id dns then attempt_without_effect (Error network) None
            else attempt_without_effect (Error busy) None)
          ids
      in
      result, List.map (fun lane -> lane.Keeper_walk_order.next_runtime_id) !deferred)
  in
  let restarts = ref 0 in
  let initial = Keeper_lane_walk.From_admitted_input { on_input_restart = (fun () -> incr restarts; true) } in
  let answer, resumed = exercise initial [dns; waiting] in
  Alcotest.(check bool) "DNS failure survives the check" true (answer = Error network);
  Alcotest.(check int) "input restart exactly once" 1 !restarts;
  Alcotest.(check (list string)) "no checkpoint on first attempt" [] resumed;
  let answer, resumed = exercise Keeper_lane_walk.From_runtime_retry [dns; waiting] in
  Alcotest.(check bool) "retry keeps DNS error" true (answer = Error network);
  Alcotest.(check (list string)) "only the unsent path resumes" [dns] resumed;
  List.iter (fun ids ->
    let _, resumed = exercise Keeper_lane_walk.From_runtime_retry ids in
    Alcotest.(check (list string)) "an earlier send prevents unsent retry" [] resumed)
    [[sent; dns]; [sent; dns; waiting]]
;;

let test_preflight_limit_keeps_runtime_retry () =
  let primary = "shared_a.test_model" and other = "other.test_model" in
  let check_wait later =
    with_quota_lane_rests_reset (fun () ->
      let now = Unix.gettimeofday () in
      let operation_id = Keeper_operation_id.of_string "kmsg-model-preflight" |> Result.get_ok in
      let deferred = ref [] and attempted = ref [] in
      let retry_deferral =
        collecting_deferral
          (Keeper_lane_walk.Resume_operation_checkpoint { operation_id; start = Keeper_lane_walk.From_runtime_retry })
          deferred
      in
      List.iter (fun id ->
        Runtime_quota_window.note_exhausted
          ~scope:(Option.get (Runtime.quota_scope_of_runtime_id id))
          ~source:Payment_refused ~resets_at:(now +. 300.)) later;
      let refusal = Agent_core.Error.Provider (Llm_provider.Error.RateLimit
        { provider = "acp"; retry_after = Some 60.; detail = "model group spent" }) in
      let result =
        Keeper_turn_driver.For_testing.attempt_runtime_candidates
          ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
          ~runtime_id:"quota_lane" ~runtime_id_of:Fun.id ~retry_deferral
          ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
          ~composed_request_of:(fun ~attempt:_ -> Keeper_lane_walk.Not_composed)
          ~run_attempt:(fun ~idx:_ ~runtime_id _ ->
            attempted := runtime_id :: !attempted;
            attempt_rejected_before_dispatch refusal)
          (primary :: later)
      in
      Alcotest.(check bool) "the preflight did not answer the turn" true (result = Error refusal);
      Alcotest.(check (list string)) "only the callable candidate" [primary] !attempted;
      match !deferred with
      | [lane] ->
        Alcotest.(check string) "earliest release" primary lane.Keeper_walk_order.next_runtime_id;
        Alcotest.(check (list string)) "retain the resting sibling" later lane.later_runtime_ids;
        (match Masc.Keeper_direct_runtime_continuation.For_testing.retry_start ~now lane with
         | After_path_rest at ->
           Alcotest.(check bool) "keep the preflight's release" true
             (at >= now +. 60. && at <= Unix.gettimeofday () +. 60.)
         | _ -> Alcotest.fail "expected a dated retry")
      | _ -> Alcotest.fail "resume the checkpoint exactly once")
  in
  check_wait [];
  check_wait [other]
;;

let test_probe_concurrent_release ~refusal () =
  (* A sibling learns the provider's reset after admission, while the
     probe is in flight. The refusal itself gives no retry time. *)
  let during_attempt runtime_id =
    let scope = Option.get (Runtime.quota_scope_of_runtime_id runtime_id) in
    Runtime_quota_window.note_exhausted ~scope ~source:Payment_refused
      ~resets_at:(Unix.gettimeofday () +. 60.)
  in
  test_probe_retry_after ~during_attempt ~refusal ~expect_wait:true ()
;;

let test_probe_wait_expires_while_reporting () =
  with_quota_lane_rests_reset (fun () ->
    let runtime_id = "shared_a.test_model" in
    let operation_id = Keeper_operation_id.of_string "kmsg-probe-done" |> Result.get_ok in
    let deferred = ref [] in
    let retry_deferral =
      collecting_deferral
        (Keeper_lane_walk.Resume_operation_checkpoint { operation_id; start = Keeper_lane_walk.From_runtime_retry })
        deferred in
    let refusal = Agent_core.Error.Api (Agent_core.Retry.RateLimited
      { retry_after = Some 0.001; message = "short wait" }) in
    let result =
      Keeper_turn_driver.For_testing.attempt_runtime_candidates
        ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
        ~runtime_id:"quota_lane" ~runtime_id_of:Fun.id ~retry_deferral
        ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
        ~on_attempt_error:(fun ~runtime_id:_ ~attempt:_ ~dispatch:_ _ -> Unix.sleepf 0.005)
        ~composed_request_of:(fun ~attempt:_ -> Keeper_lane_walk.Scope_probe_only)
        ~run_attempt:(fun ~idx:_ ~runtime_id:_ _ -> attempt_without_effect (Error refusal) None)
        [runtime_id] in
    Alcotest.(check bool) "keep the original response" true (result = Error refusal);
    match !deferred with
    | [lane] ->
      (match Masc.Keeper_direct_runtime_continuation.For_testing.retry_start
               ~now:(Unix.gettimeofday ()) lane with
       | Claimable_now -> ()
       | _ -> Alcotest.fail "the wait ended during reporting")
    | _ -> Alcotest.fail "an elapsed wait must still leave the checkpoint claimable")
;;

let test_client_refusal_after_dated_probe () =
  let module EC = Masc.Keeper_error_classify in
  let primary = "other.test_model" and sent = "shared_a.test_model"
  and other = "shared_b.test_model" in
  let busy = Agent_core.Error.Api
    (Agent_core.Retry.ServerError { status = 503; message = "down" }) in
  let dns = Agent_core.Error.Api
    (Agent_core.Retry.Connect_failed
       { message = "could not resolve"; kind = Llm_provider.Http_error.Dns_failure }) in
  let exercise ?(failure = busy) candidates continuation ~rescheduled =
    with_quota_lane_rests_reset (fun () ->
      let attempted = ref [] in
      let quota = Agent_core.Error.Api
          (Agent_core.Retry.RateLimited { retry_after = Some 60.; message = "limit" }) in
      let refusal = Keeper_account_refusal.core_error Client_needs_native_tools in
      let deferred = ref [] and terminal = ref None in
      let retry_deferral = collecting_deferral continuation deferred in
      let before = Unix.gettimeofday () in
      let result =
        Keeper_turn_driver.For_testing.attempt_runtime_candidates
          ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
          ~runtime_id:"quota_lane" ~runtime_id_of:Fun.id ~retry_deferral
          ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
          ~on_lane_terminal_error:(fun record -> terminal := Some record)
          ~composed_request_of:(fun ~attempt ->
            let id = List.nth candidates attempt in
            if String.equal id sent then Keeper_lane_walk.Composed { transmitted_bytes = 20 }
            else if String.equal id primary then Keeper_lane_walk.Scope_probe_only
            else Keeper_lane_walk.Not_composed)
          ~run_attempt:(fun ~idx:_ ~runtime_id _ ->
            attempted := runtime_id :: !attempted;
            if String.equal runtime_id primary then attempt_without_effect (Error quota) None
            else if String.equal runtime_id sent then attempt_without_effect (Error failure) None
            else if String.equal runtime_id other then attempt_rejected_before_dispatch refusal
            else unexpected_candidate runtime_id)
          candidates
      in
      Alcotest.(check (list string)) "the walk attempted each path in order" candidates (List.rev !attempted);
      Alcotest.(check bool) "keep the final client refusal" true (result = Error refusal);
      (match !terminal with
       | Some { origin_runtime_id; held = []; checked_waits = [{runtime_id; until}]; _ } ->
         Alcotest.(check string) "the terminal client differs from the wait" other origin_runtime_id;
         Alcotest.(check string) "keep the attempted path" primary runtime_id;
         Alcotest.(check bool) "the release is exactly the provider's wait after the probe" true
           (until >= before +. 60. && until <= Unix.gettimeofday () +. 60.)
       | _ -> Alcotest.fail "a checked path must not be reported as uncalled");
      match !deferred with
      | [lane] when rescheduled ->
        let retry = EC.degraded_retry_of_deferred_lane lane in
        Alcotest.(check string) "resume on the candidate already probed" primary retry.next_runtime;
        Alcotest.(check string) "the receipt preserves the wait" Keeper_internal_error.provider_paths_waiting_kind
          (EC.degraded_retry_reason_to_string retry.fallback_reason)
      | [] when not rescheduled -> ()
      | _ -> Alcotest.fail "the wait must not change the input's continuation policy")
  in
  let operation_id = Keeper_operation_id.of_string "kmsg-probe-client" |> Result.get_ok in
  let resume = Keeper_lane_walk.Resume_operation_checkpoint { operation_id; start = Keeper_lane_walk.From_runtime_retry } in
  exercise [primary; other] resume ~rescheduled:true;
  exercise [sent; primary; other] resume ~rescheduled:false;
  exercise [primary; sent; other] resume ~rescheduled:false;
  exercise ~failure:dns [primary; sent; other] resume ~rescheduled:true;
  exercise ~failure:dns [sent; primary; other] resume ~rescheduled:true;
  exercise [primary; other] resume_chat_operation ~rescheduled:false;
  exercise [primary; other] Keeper_lane_walk.Restart_cycle ~rescheduled:false
;;

let test_unsent_final_candidate_keeps_earlier_and_waiting_rest_waits () =
  let primary = "shared_a.test_model" and sibling = "shared_b.test_model"
  and other = "other.test_model" in
  let dated_429 =
    Agent_core.Error.Api
      (Agent_core.Retry.RateLimited { retry_after = Some 60.; message = "limit" })
  in
  let dated_402 =
    Agent_core.Error.Api
      (Agent_core.Retry.PaymentRequired { status = 402; retry_after = Some 60.; message = "pay" })
  in
  let server_503 =
    Agent_core.Error.Api (Agent_core.Retry.ServerError { status = 503; message = "down" })
  in
  let dns_failure =
    Agent_core.Error.Api
      (Agent_core.Retry.Connect_failed
         { message = "failed to resolve hostname"
         ; kind = Llm_provider.Http_error.Dns_failure
         })
  in
  (* 1. Earlier candidate learned a dated wait during its probe; last candidate
        ends on an undated probe refusal (check_wait = None). Keep the earlier
        wait (and any sibling waiting on the same scope) so the resumed
        checkpoint is not dropped. *)
  List.iter (fun (ids, first_err, expected_tail) ->
    with_quota_lane_rests_reset (fun () ->
      let now = Unix.gettimeofday () in
      let operation_id = Keeper_operation_id.of_string "kmsg-probe-tail-undated" |> Result.get_ok in
      let deferred = ref [] in
      let retry_deferral =
        collecting_deferral
          (Keeper_lane_walk.Resume_operation_checkpoint { operation_id; start = Keeper_lane_walk.From_runtime_retry })
          deferred
      in
      let result =
        Keeper_turn_driver.For_testing.attempt_runtime_candidates
          ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
          ~runtime_id:"quota_lane" ~runtime_id_of:Fun.id ~retry_deferral
          ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
          ~composed_request_of:(fun ~attempt:_ -> Keeper_lane_walk.Scope_probe_only)
          ~run_attempt:(fun ~idx:_ ~runtime_id _ ->
            let err =
              if String.equal runtime_id primary then first_err
              else if String.equal runtime_id other then payment_error
              else unexpected_candidate runtime_id
            in
            attempt_without_effect (Error err) None)
          ids
      in
      Alcotest.(check bool) "keep the final candidate refusal on the lane" true
        (result = Error payment_error);
      match !deferred with
      | [ lane ] ->
        Alcotest.(check string) "resume on the earlier waiting candidate" primary
          lane.Keeper_walk_order.next_runtime_id;
        Alcotest.(check (list string)) "keep all waiting bindings" expected_tail
          lane.later_runtime_ids;
        (match Masc.Keeper_direct_runtime_continuation.For_testing.retry_start ~now lane with
         | After_path_rest at ->
           Alcotest.(check bool) "preserve earlier candidate's 60 second wait" true
             (at >= now +. 60. && at <= Unix.gettimeofday () +. 60.)
         | _ -> Alcotest.fail "expected the earlier stated wait")
      | _ -> Alcotest.fail "earlier probe wait must preserve the resumed checkpoint"))
    [ [ primary; other ], dated_429, []
    ; [ primary; other; sibling ], dated_402, [ sibling ]
    ];
  (* 2. K5: callable candidate ends on an undated probe refusal while a sibling
        in waiting_rest is inside a provider-stated wait. *)
  with_quota_lane_rests_reset (fun () ->
    let now = Unix.gettimeofday () in
    Runtime_quota_window.note_exhausted ~scope:(shared_quota_scope ())
      ~source:Payment_refused ~resets_at:(now +. 60.);
    let operation_id = Keeper_operation_id.of_string "kmsg-probe-k5-undated" |> Result.get_ok in
    let deferred = ref [] and terminal = ref None in
    let retry_deferral =
      collecting_deferral
        (Keeper_lane_walk.Resume_operation_checkpoint { operation_id; start = Keeper_lane_walk.From_runtime_retry })
        deferred
    in
    let result =
      Keeper_turn_driver.For_testing.attempt_runtime_candidates
        ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
        ~runtime_id:"quota_lane" ~runtime_id_of:Fun.id ~retry_deferral
        ~on_lane_terminal_error:(fun lane_terminal -> terminal := Some lane_terminal)
        ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
        ~composed_request_of:(fun ~attempt:_ -> Keeper_lane_walk.Scope_probe_only)
        ~run_attempt:(fun ~idx:_ ~runtime_id _ ->
          if String.equal runtime_id other
          then attempt_without_effect (Error payment_error) None
          else unexpected_candidate runtime_id)
        [ other; primary ]
    in
    Alcotest.(check bool) "keep the callable candidate refusal under K5" true
      (result = Error payment_error);
    (match !terminal with
     | Some lane_terminal ->
       Alcotest.(check (list string)) "held names the waiting sibling" [ primary ]
         (List.map (fun (h : Keeper_runtime_walk_evidence.held) -> h.runtime_id) lane_terminal.held)
     | None -> Alcotest.fail "expected lane terminal error");
    match !deferred with
    | [ lane ] ->
      Alcotest.(check string) "resume on the waiting sibling" primary lane.Keeper_walk_order.next_runtime_id;
      Alcotest.(check (list string)) "no extra waiting bindings" [] lane.later_runtime_ids;
      (match Masc.Keeper_direct_runtime_continuation.For_testing.retry_start ~now lane with
       | After_path_rest at ->
         Alcotest.(check (float 0.001)) "preserve waiting sibling release time" (now +. 60.) at
       | _ -> Alcotest.fail "expected the waiting sibling's stated wait")
    | _ -> Alcotest.fail "K5 waiting sibling must preserve the resumed checkpoint");
  (* 3. Negative guard: if the final candidate actually sent the turn, do not
        defer the pre-turn checkpoint using an earlier candidate's probe wait. *)
  with_quota_lane_rests_reset (fun () ->
    let operation_id = Keeper_operation_id.of_string "kmsg-probe-tail-sent" |> Result.get_ok in
    let deferred = ref [] in
    let retry_deferral =
      collecting_deferral
        (Keeper_lane_walk.Resume_operation_checkpoint { operation_id; start = Keeper_lane_walk.From_runtime_retry })
        deferred
    in
    let result =
      Keeper_turn_driver.For_testing.attempt_runtime_candidates
        ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
        ~runtime_id:"quota_lane" ~runtime_id_of:Fun.id ~retry_deferral
        ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
        ~composed_request_of:(fun ~attempt ->
          if attempt = 0 then Keeper_lane_walk.Scope_probe_only
          else Keeper_lane_walk.Composed { transmitted_bytes = 20 })
        ~run_attempt:(fun ~idx:_ ~runtime_id _ ->
          let err = if String.equal runtime_id primary then dated_429 else server_503 in
          attempt_without_effect (Error err) None)
        [ primary; other ]
    in
    Alcotest.(check bool) "keep the sent turn's failure" true (result = Error server_503);
    Alcotest.(check int) "do not defer checkpoint once a later candidate sent the turn" 0
      (List.length !deferred));
  (* 4. Connection_not_opened guard: a plain DNS/connect failure on the only
        callable candidate keeps its own stall restart (From_admitted_input)
        and same-path retry (From_runtime_retry) instead of waiting on another
        account's 300s stated reset. *)
  with_quota_lane_rests_reset (fun () ->
    note_shared_reset_ahead ();
    let operation_id = Keeper_operation_id.of_string "kmsg-dns-admitted" |> Result.get_ok in
    let deferred = ref [] and restarts = ref 0 in
    let retry_deferral =
      collecting_deferral
        (Keeper_lane_walk.Resume_operation_checkpoint
           { operation_id
           ; start = Keeper_lane_walk.From_admitted_input { on_input_restart = (fun () -> incr restarts; true) }
           })
        deferred
    in
    let result =
      Keeper_turn_driver.For_testing.attempt_runtime_candidates
        ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
        ~runtime_id:"quota_lane" ~runtime_id_of:Fun.id ~retry_deferral
        ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
        ~run_attempt:(fun ~idx:_ ~runtime_id _ ->
          if String.equal runtime_id other
          then attempt_without_effect (Error dns_failure) None
          else unexpected_candidate runtime_id)
        [ other; primary ]
    in
    Alcotest.(check bool) "DNS failure remains visible" true (result = Error dns_failure);
    Alcotest.(check int) "From_admitted_input still restarts after DNS failure" 1 !restarts;
    Alcotest.(check int) "From_admitted_input does not defer onto waiting sibling" 0
      (List.length !deferred));
  with_quota_lane_rests_reset (fun () ->
    note_shared_reset_ahead ();
    let operation_id = Keeper_operation_id.of_string "kmsg-dns-retry" |> Result.get_ok in
    let deferred = ref [] in
    let retry_deferral =
      collecting_deferral
        (Keeper_lane_walk.Resume_operation_checkpoint { operation_id; start = Keeper_lane_walk.From_runtime_retry })
        deferred
    in
    let result =
      Keeper_turn_driver.For_testing.attempt_runtime_candidates
        ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
        ~runtime_id:"quota_lane" ~runtime_id_of:Fun.id ~retry_deferral
        ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
        ~run_attempt:(fun ~idx:_ ~runtime_id _ ->
          if String.equal runtime_id other
          then attempt_without_effect (Error dns_failure) None
          else unexpected_candidate runtime_id)
        [ other; primary ]
    in
    Alcotest.(check bool) "DNS failure remains visible on retry" true (result = Error dns_failure);
    match !deferred with
    | [ lane ] ->
      Alcotest.(check string) "From_runtime_retry resumes on the connect-failed path, not the 300s waiting sibling"
        other lane.Keeper_walk_order.next_runtime_id;
      Alcotest.(check (list string)) "no forced waiting sibling tail" [] lane.later_runtime_ids
    | _ -> Alcotest.fail "expected same-path deferral on connect-failed candidate")
;;

let test_a_walk_leaves_a_candidate_uncalled_before_its_stated_reset () =
  with_quota_lane_rests_reset (fun () ->
    note_shared_reset_ahead ();
    let attempts, result =
      recorded_walk
        (function
          | "other.test_model" -> Ok ()
          | id -> unexpected_candidate id)
        [ "shared_a.test_model"; "shared_b.test_model"; "other.test_model" ]
    in
    (match result with
     | Ok () -> ()
     | Error error ->
       Alcotest.failf "the candidate that can be called did not serve: %s"
         (Agent_core.Error.to_string error));
    Alcotest.(check (list string)) "neither candidate of the resting account is called"
      [ "other.test_model" ] attempts;
    Alcotest.(check bool) "an answer elsewhere leaves the stated reset in place" true
      (Option.is_some
         (Runtime_quota_window.active_until ~scope:(shared_quota_scope ())
            ~now:(Unix.gettimeofday ()))))
;;

let test_a_walk_calls_a_candidate_once_its_stated_reset_has_passed () =
  with_quota_lane_rests_reset (fun () ->
    Runtime_quota_window.note_exhausted
      ~source:Runtime_quota_window.Provider_quota_refused
      ~scope:(shared_quota_scope ())
      ~resets_at:(Unix.gettimeofday () -. 1.0);
    let attempts, result =
      recorded_walk
        (function
          | "shared_a.test_model" -> Ok ()
          | id -> unexpected_candidate id)
        [ "shared_a.test_model"; "other.test_model" ]
    in
    (match result with
     | Ok () -> ()
     | Error error ->
       Alcotest.failf "the head did not serve: %s" (Agent_core.Error.to_string error));
    Alcotest.(check (list string)) "the head is called after its reset"
      [ "shared_a.test_model" ] attempts)
;;

(* The same rule for a Retry-After a 429 carried, which rests the candidate
   alone. The walk calls the other candidate first, and when that one fails
   nothing is left to call. *)
let test_a_walk_leaves_a_candidate_uncalled_inside_its_stated_retry_after () =
  with_quota_lane_rests_reset (fun () ->
    Runtime_candidate_backpressure.note_rate_limit
      ~candidate:(quota_lane_candidate "shared_a.test_model") ~retry_after:(Some 300.);
    let attempts, result =
      recorded_walk
        (function
          | "shared_b.test_model" ->
            Error (retryable_network_error "shared_b dropped the connection")
          | id -> unexpected_candidate id)
        [ "shared_a.test_model"; "shared_b.test_model" ]
    in
    Alcotest.(check (list string)) "only the candidate outside a stated wait is called"
      [ "shared_b.test_model" ] attempts;
    match result with
    | Error (Agent_core.Error.Api (Agent_core.Retry.NetworkError _)) -> ()
    | Error error ->
      Alcotest.failf "the walk ended on another error: %s" (Agent_core.Error.to_string error)
    | Ok () -> Alcotest.fail "no candidate answered")
;;

(* shared_a's refusal dates the account shared_b also uses, while the walk
   runs. When other then fails, the walk has no candidate it can call and
   ends on that failure. Before, it called shared_b into the same refusal. *)
let test_a_walk_ends_on_the_last_candidate_it_can_call () =
  with_quota_lane_rests_reset (fun () ->
    let attempts, result =
      recorded_walk
        (function
          | "shared_a.test_model" -> Error (shared_account_refusal "shared_a")
          | "other.test_model" -> Error (retryable_network_error "other dropped the connection")
          | id -> unexpected_candidate id)
        [ "shared_a.test_model"; "shared_b.test_model"; "other.test_model" ]
    in
    Alcotest.(check (list string)) "the sibling the refusal dated is not called"
      [ "shared_a.test_model"; "other.test_model" ] attempts;
    match result with
    | Error (Agent_core.Error.Api (Agent_core.Retry.NetworkError _)) -> ()
    | Error error ->
      Alcotest.failf "the walk ended on another error: %s" (Agent_core.Error.to_string error)
    | Ok () -> Alcotest.fail "no candidate answered")
;;

let held_runtime_ids (terminal : Keeper_lane_walk.lane_terminal_error) =
  List.map (fun (held : Keeper_runtime_walk_evidence.held) -> held.runtime_id) terminal.held
;;

(* #57730: the lane's terminal names the candidates K5 left uncalled and the
   time each waits for, so the turn's receipt says why the walk stopped
   before them. Before, only a log line without the Keeper's name said so. *)
let test_a_walk_that_ends_with_candidates_waiting_names_them_and_their_times () =
  with_quota_lane_rests_reset (fun () ->
    let terminal = ref None in
    let before = Unix.gettimeofday () in
    let attempts, (_ : (unit, Agent_core.Error.t) result) =
      recorded_walk
        ~on_lane_terminal_error:(fun lane_terminal -> terminal := Some lane_terminal)
        (function
          | "shared_a.test_model" -> Error (shared_account_refusal "shared_a")
          | "other.test_model" -> Error (retryable_network_error "other dropped the connection")
          | id -> unexpected_candidate id)
        [ "shared_a.test_model"; "shared_b.test_model"; "other.test_model" ]
    in
    Alcotest.(check (list string)) "the sibling the refusal dated is not called"
      [ "shared_a.test_model"; "other.test_model" ] attempts;
    match !terminal with
    | None -> Alcotest.fail "the walk reported no terminal"
    | Some (terminal : Keeper_lane_walk.lane_terminal_error) ->
      Alcotest.(check string) "the walk ends on the candidate that just failed"
        "other.test_model" terminal.origin_runtime_id;
      Alcotest.(check (list string)) "the uncalled sibling is named"
        [ "shared_b.test_model" ] (held_runtime_ids terminal);
      Alcotest.(check bool) "with the reset the refusal stated, 300 s on" true
        (List.for_all
           (fun (held : Keeper_runtime_walk_evidence.held) -> held.until >= before +. 300.)
           terminal.held))
;;

let test_a_walk_that_ends_on_its_last_candidate_names_none_waiting () =
  with_quota_lane_rests_reset (fun () ->
    let terminal = ref None in
    let (_ : string list), (_ : (unit, Agent_core.Error.t) result) =
      recorded_walk
        ~on_lane_terminal_error:(fun lane_terminal -> terminal := Some lane_terminal)
        (function
          | "shared_a.test_model" | "other.test_model" ->
            Error (retryable_network_error "dropped the connection")
          | id -> unexpected_candidate id)
        [ "shared_a.test_model"; "other.test_model" ]
    in
    match !terminal with
    | None -> Alcotest.fail "the walk reported no terminal"
    | Some (terminal : Keeper_lane_walk.lane_terminal_error) ->
      Alcotest.(check (list string)) "no candidate is left waiting" []
        (held_runtime_ids terminal))
;;

(* The turn's outcome follows the candidate the walk called. Before, the walk
   went on to the sibling inside its stated reset, heard the dated refusal
   again, and the turn ended as a rest that waited on the rate-limited
   candidate: 157 of the 157 rested cycles in the 2026-11-21..27 log. The walk
   now ends on the rate limit, and a rate limit is a failure, not a rest
   (RFC-provider-path-rest 6.1, K5). *)
let test_a_walk_that_ends_on_a_rate_limit_is_a_failure_though_a_sibling_waits () =
  with_quota_lane_rests_reset (fun () ->
    note_shared_reset_ahead ();
    let attempts, result =
      recorded_walk
        (function
          | "other.test_model" ->
            Error
              (Agent_core.Error.Api
                 (Agent_core.Retry.RateLimited { retry_after = None; message = "rate limited" }))
          | id -> unexpected_candidate id)
        [ "other.test_model"; "shared_a.test_model"; "shared_b.test_model" ]
    in
    Alcotest.(check (list string)) "the candidates inside the stated reset are not called"
      [ "other.test_model" ] attempts;
    match result with
    | Error (Agent_core.Error.Api (Agent_core.Retry.RateLimited _) as error) ->
      let route =
        Keeper_runtime_failure_route.route_of_error
          ~boundary:Keeper_runtime_failure_route.Agent_core_execution
          error
      in
      Alcotest.(check bool) "the turn that ends on the rate limit does not rest" true
        (Option.is_none
           (Keeper_walk_rest.provider_rest_of_failure ~spill:Runtime.Own_assignment_only
              ~now:(Unix.gettimeofday ()) ~route ~assignment_id:"quota_lane" None))
    | Error error ->
      Alcotest.failf "the walk ended on another error: %s" (Agent_core.Error.to_string error)
    | Ok () -> Alcotest.fail "no candidate answered")
;;

let test_an_overflow_outranks_the_failure_a_shortened_walk_ends_on () =
  with_quota_lane_rests_reset (fun () ->
    let attempts, result =
      recorded_walk
        (function
          | "other.test_model" -> Error (context_overflow_error "prompt exceeds context window")
          | "shared_a.test_model" -> Error (shared_account_refusal "shared_a")
          | id -> unexpected_candidate id)
        [ "other.test_model"; "shared_a.test_model"; "shared_b.test_model" ]
    in
    Alcotest.(check (list string)) "the walk ends where nothing is left to call"
      [ "other.test_model"; "shared_a.test_model" ] attempts;
    match result with
    | Error error ->
      Alcotest.(check bool) "the overflow represents the lane" true
        (is_provider_context_overflow error)
    | Ok () -> Alcotest.fail "no candidate answered")
;;

(* A failure the walk may not retry in this turn is not K5's: the input is
   handed to the candidates the walk did not reach, though they wait. *)
let test_a_walk_that_cannot_retry_still_hands_its_suffix_to_waiting_candidates () =
  with_quota_lane_rests_reset (fun () ->
    note_shared_reset_ahead ();
    let deferred = ref [] in
    let attempts, (_ : (unit, Agent_core.Error.t) result) =
      recorded_walk
        ~allow_retry:(fun ~runtime_id:_ ~attempt:_ _ -> false)
        ~retry_deferral:(collecting_deferral Keeper_lane_walk.Restart_cycle deferred)
        (function
          | "other.test_model" ->
            Error (retryable_network_error "other failed after a checkpoint")
          | id -> unexpected_candidate id)
        [ "other.test_model"; "shared_a.test_model"; "shared_b.test_model" ]
    in
    Alcotest.(check (list string)) "only the candidate that can be called is called"
      [ "other.test_model" ] attempts;
    Alcotest.(check (list (list string))) "the candidates not reached receive the input"
      [ [ "shared_a.test_model"; "shared_b.test_model" ] ]
      (List.map Keeper_walk_order.deferred_runtime_ids !deferred))
;;

(* RFC-provider-path-rest §6.1 (K3): a walk whose every candidate is inside
   a provider-stated wait ends without calling any candidate, returns
   [Provider_paths_waiting] dated to the earliest stated release, carries
   every waiting candidate in [held], expires cleanly at [now >= release_at],
   and preserves a direct chat [From_runtime_retry] checkpoint without
   busy-looping when a wider assignment sibling is serving. *)
let test_k3_walk_whose_every_candidate_waits_calls_nothing () =
  let module Keeper_owner_error = Masc.Keeper_owner_error in
  let module Keeper_operation_runner = Masc.Keeper_operation_runner in
  let module Keeper_owner = Masc.Keeper_owner in
  let module Semantic = Keeper_semantic_execution in
  let keeper_name = "k3-wait-keeper" in
  let config route =
    runtime_toml_quota_lane
    ^ Printf.sprintf "\n[runtime.assignments]\n%S = %S\n" keeper_name route
  in
  with_runtime_config (config "quota_lane") (fun () ->
    reset_quota_lane_rests ();
    Fun.protect ~finally:reset_quota_lane_rests (fun () ->
      let now = Unix.gettimeofday () in
      let other_reset = now +. 300.0 in
      Runtime_candidate_backpressure.note_rate_limit_at
        ~candidate:(quota_lane_candidate "shared_a.test_model")
        ~noted_at:now
        ~retry_after:(Some 900.0);
      Runtime_quota_window.note_exhausted
        ~source:Runtime_quota_window.Provider_quota_refused
        ~scope:(Option.get (Runtime.quota_scope_of_runtime_id "other.test_model"))
        ~resets_at:other_reset;
      let attempts = ref [] in
      let attempt_errors = ref [] in
      let terminal_err = ref None in
      let result =
        Keeper_turn_driver.For_testing.attempt_runtime_candidates
          ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
          ~on_attempt_error:(fun ~runtime_id ~attempt:_ ~dispatch:_ _ ->
            attempt_errors := runtime_id :: !attempt_errors)
          ~on_lane_terminal_error:(fun terminal -> terminal_err := Some terminal)
          ~runtime_id:"quota_lane"
          ~runtime_id_of:Fun.id
          ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
          ~run_attempt:(fun ~idx:_ ~runtime_id _ ->
            attempts := runtime_id :: !attempts;
            attempt_without_effect (Ok ()) None)
          [ "shared_a.test_model"; "other.test_model" ]
      in
      Alcotest.(check (list string)) "no provider candidate is called" [] !attempts;
      Alcotest.(check (list string)) "no attempt error is emitted" [] !attempt_errors;
      let err =
        match result with
        | Error err -> err
        | Ok () -> Alcotest.fail "expected K3 Provider_paths_waiting error"
      in
      let release_at =
        match Keeper_internal_error.classify_masc_internal_error err with
        | Some (Keeper_internal_error.Provider_paths_waiting { runtime_id; release_at }) ->
          Alcotest.(check string) "earliest waiting candidate is named"
            "other.test_model" runtime_id;
          Alcotest.(check (float 0.01)) "earliest stated release is carried"
            other_reset release_at;
          release_at
        | Some other ->
          Alcotest.failf "expected Provider_paths_waiting, got %s"
            (Keeper_internal_error.kind_of_masc_internal_error other)
        | None ->
          Alcotest.failf "expected typed Provider_paths_waiting, got %s"
            (Agent_core.Error.to_string err)
      in
      (match !terminal_err with
       | Some
           { Keeper_lane_walk.origin_runtime_id
           ; origin_attempt
           ; failure_release_at
           ; last_composed_request
           ; held
           ; checked_waits
           ; lane_error = _
           ; checkpoint_after = _
           } ->
         Alcotest.(check bool) "no checks in an all-held walk" true (checked_waits = []);
         Alcotest.(check string) "terminal origin is earliest candidate"
           "other.test_model" origin_runtime_id;
         Alcotest.(check int) "zero attempts were opened" 0 origin_attempt;
         Alcotest.(check (option (float 0.))) "no failed response deadline"
           None failure_release_at;
         Alcotest.(check bool) "no request was composed" true
           (last_composed_request = Keeper_lane_walk.Not_composed);
         Alcotest.(check (list string)) "every waiting candidate is recorded in held"
           [ "shared_a.test_model"; "other.test_model" ]
           (List.map (fun (h : Keeper_runtime_walk_evidence.held) -> h.runtime_id) held)
       | None -> Alcotest.fail "on_lane_terminal_error was not notified");
      (* One_shot_walk follows the same K3 zero-call rule with 0 on_attempt_error. *)
      let oneshot_attempts = ref [] in
      let oneshot_errors = ref [] in
      let oneshot_result =
        Keeper_turn_driver.For_testing.attempt_runtime_candidates
          ~walk_owner:Keeper_walk_owner.One_shot_walk
          ~on_attempt_error:(fun ~runtime_id ~attempt:_ ~dispatch:_ _ ->
            oneshot_errors := runtime_id :: !oneshot_errors)
          ~runtime_id:"quota_lane"
          ~runtime_id_of:Fun.id
          ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
          ~run_attempt:(fun ~idx:_ ~runtime_id _ ->
            oneshot_attempts := runtime_id :: !oneshot_attempts;
            attempt_without_effect (Ok ()) None)
          [ "shared_a.test_model"; "other.test_model" ]
      in
      Alcotest.(check (list string)) "One_shot_walk calls nothing under K3" [] !oneshot_attempts;
      Alcotest.(check (list string)) "One_shot_walk emits no attempt error under K3" [] !oneshot_errors;
      (match oneshot_result with
       | Error e ->
         (match Keeper_internal_error.classify_masc_internal_error e with
          | Some (Keeper_internal_error.Provider_paths_waiting { runtime_id = "other.test_model"; _ }) -> ()
          | Some other ->
            Alcotest.failf "One_shot_walk expected Provider_paths_waiting, got %s"
              (Keeper_internal_error.kind_of_masc_internal_error other)
          | None ->
            Alcotest.failf "One_shot_walk expected typed Provider_paths_waiting, got %s"
              (Agent_core.Error.to_string e))
       | Ok () -> Alcotest.fail "One_shot_walk must fail with Provider_paths_waiting");
      let route =
        Keeper_runtime_failure_route.route_of_error
          ~boundary:Keeper_runtime_failure_route.Agent_core_execution
          err
      in
      Alcotest.(check string) "route kind is wait_for_stated_release"
        "wait_for_stated_release"
        (Keeper_runtime_failure_route.route_kind_label route);
      (* Even though shared_b.test_model is serving in the wider quota_lane,
         K3's Wait_for_stated_release carries its own Stated_walk_wait rest
         while [now < release_at], and expires cleanly at [now >= release_at]. *)
      (match Keeper_walk_rest.provider_rest_of_failure ~spill:Runtime.Own_assignment_only ~now ~route ~assignment_id:"quota_lane" None with
       | Some { Keeper_walk_rest.release_at = r; waiting_on; basis = Keeper_walk_rest.Stated_walk_wait _ } ->
         Alcotest.(check (float 0.01)) "rest release matches K3" release_at r;
         Alcotest.(check string) "rest names earliest candidate" "other.test_model" waiting_on
       | Some { Keeper_walk_rest.basis = Keeper_walk_rest.Failure_response | Keeper_walk_rest.Retry_floor _ | Keeper_walk_rest.Observed_path_rest; _ }
       | None -> Alcotest.fail "K3 route must yield Stated_walk_wait provider rest");
      Alcotest.(check bool) "expired Wait_for_stated_release yields no rest" true
        (Option.is_none
           (Keeper_walk_rest.provider_rest_of_failure ~spill:Runtime.Own_assignment_only ~now:release_at ~route ~assignment_id:"quota_lane" None));
      Alcotest.(check bool) "expired Wait_for_stated_release yields no wait without suffix" true
        (Option.is_none
           (Keeper_walk_rest.next_dispatch_after_failure ~spill:Runtime.Own_assignment_only ~now:release_at ~route ~assignment_id:"quota_lane" None));
      let narrowed_lane =
        Keeper_walk_order.restore_deferred_runtime_lane
          ~assignment_id:"quota_lane"
          ~failed_runtime_id:"other.test_model"
          ~next_runtime_id:"other.test_model"
          ~later_runtime_ids:[ "shared_a.test_model" ]
          ~failure:err
      in
      (match
         Keeper_walk_rest.next_dispatch_after_failure ~spill:Runtime.Own_assignment_only ~now:release_at ~route
           ~assignment_id:"quota_lane" (Some narrowed_lane)
       with
       | Some (Keeper_walk_rest.Dispatch_now { runtime_id }) ->
         Alcotest.(check string) "expired Wait_for_stated_release with suffix dispatches now"
           "other.test_model" runtime_id
       | Some (Keeper_walk_rest.Wait_until _) | None ->
         Alcotest.fail "expired Wait_for_stated_release with suffix must dispatch immediately");
      Alcotest.(check bool) "expired K3 direct retry is Claimable_now" true
        (match Masc.Keeper_direct_runtime_continuation.For_testing.retry_start
                 ~now:release_at narrowed_lane with
         | Masc.Keeper_direct_runtime_continuation.For_testing.Claimable_now -> true
         | After_path_rest _ | After_stall_interval _ -> false);
      (* Narrowed-walk direct-chat retry_wait: must hold Keep_retry_wait before
         release_at even while wider sibling shared_b is serving, clear once
         release_at elapses, and rebase immediately on reassignment. *)
      let snapshot = Runtime.keeper_dispatch_snapshot ~keeper_name in
      let checkpoint =
        Keeper_checkpoint_ref.of_persisted
          ~trace_id:(Keeper_id.Trace_id.of_string "k3-narrowed-retry-trace" |> Result.get_ok)
          ~turn_count:1
          ~sha256:(Keeper_checkpoint_ref.sha256_of_canonical_bytes "k3 narrowed effects")
        |> Result.get_ok
      in
      let observed =
        Semantic.runtime_retry
          ~not_before:(Some release_at)
          ~checkpoint
          ~assignment_id:"quota_lane"
          ~failed_runtime_id:"other.test_model"
          ~next_runtime_id:"other.test_model"
          ~later_runtime_ids:[ "shared_a.test_model" ]
        |> Result.get_ok
      in
      let retry_wait =
        Masc.Keeper_direct_runtime_continuation.For_testing.retry_wait
          ~keeper_name ~dispatch_snapshot:snapshot ~lane:narrowed_lane
      in
      (match retry_wait ~now:(now +. 10.0) ~observed with
       | Ok Keeper_owner.Keep_retry_wait -> ()
       | Ok (Keeper_owner.Update_retry_wait _) | Error _ ->
         Alcotest.fail "K3 retry_wait must keep deadline before release_at despite serving wider sibling");
      (match retry_wait ~now:release_at ~observed with
       | Ok (Keeper_owner.Update_retry_wait { replacement; next_wait = _ }) ->
         Alcotest.(check (option (float 0.01)))
           "K3 retry_wait becomes claimable once release_at elapses"
           None replacement.not_before
       | Ok Keeper_owner.Keep_retry_wait | Error _ ->
         Alcotest.fail "K3 retry_wait must clear not_before at release_at");
      let interrupt =
        Masc.Keeper_heartbeat_loop.For_testing.provider_wait_interrupt
          ~keeper_name
          ~dispatch_snapshot:snapshot
          ~assignment_id:"quota_lane"
          ~deferred_runtime_lane:None
          ~basis:(Keeper_walk_rest.Stated_walk_wait [])
      in
      Alcotest.(check bool) "Stated_walk_wait ignores serving wider sibling while dispatch unchanged"
        false (interrupt ~now);
      reload_runtime_config (config "other");
      Alcotest.(check bool) "reassignment interrupts Stated_walk_wait immediately"
        true (interrupt ~now);
      (match retry_wait ~now:(now +. 10.0) ~observed with
       | Ok (Keeper_owner.Update_retry_wait { replacement; next_wait = _ }) ->
         Alcotest.(check string) "reassignment rebases K3 retry_wait to new assignment"
           "other" replacement.assignment_id
       | Ok Keeper_owner.Keep_retry_wait | Error _ ->
         Alcotest.fail "reassignment must rebase K3 retry_wait immediately")));
  (* Direct chat retry preservation under K3: From_runtime_retry keeps its
     checkpoint and defers to After_path_rest; From_admitted_input does not. *)
  with_quota_lane_rests_reset (fun () ->
    let now = Unix.gettimeofday () in
    note_shared_reset_ahead ();
    let op_id =
      match Keeper_operation_id.of_string "kmsg-k3-direct-retry" with
      | Ok id -> id
      | Error detail -> failwith detail
    in
    let deferred_retry = ref [] in
    let attempts_retry, _ =
      recorded_walk
        ~retry_deferral:
          (collecting_deferral
             (Keeper_lane_walk.Resume_operation_checkpoint
                { operation_id = op_id; start = Keeper_lane_walk.From_runtime_retry })
             deferred_retry)
        unexpected_candidate
        [ "shared_a.test_model"; "shared_b.test_model" ]
    in
    Alcotest.(check (list string)) "From_runtime_retry calls nothing under K3" [] attempts_retry;
    (match !deferred_retry with
     | [ lane ] ->
       Alcotest.(check string) "deferred head is earliest waiting candidate"
         "shared_a.test_model" lane.Keeper_walk_order.next_runtime_id;
       Alcotest.(check (list string)) "deferred tail keeps remaining waiting candidates"
         [ "shared_b.test_model" ] lane.Keeper_walk_order.later_runtime_ids;
       (match Masc.Keeper_direct_runtime_continuation.For_testing.retry_start ~now lane with
        | Masc.Keeper_direct_runtime_continuation.For_testing.After_path_rest at ->
          Alcotest.(check bool) "direct retry waits until stated release" true
            (Float.compare at (now +. 250.0) > 0)
        | Claimable_now | After_stall_interval _ ->
          Alcotest.fail "K3 deferred retry must wait for After_path_rest")
     | [] | _ :: _ :: _ ->
       Alcotest.fail "From_runtime_retry must defer exactly once under K3");
    let deferred_admitted = ref [] in
    let restarts = ref 0 in
    let attempts_admitted, _ =
      recorded_walk
        ~retry_deferral:
          (collecting_deferral
             (Keeper_lane_walk.Resume_operation_checkpoint
                { operation_id = op_id
                ; start =
                    Keeper_lane_walk.From_admitted_input
                      { on_input_restart = (fun () -> incr restarts; true) }
                })
             deferred_admitted)
        unexpected_candidate
        [ "shared_a.test_model"; "shared_b.test_model" ]
    in
    Alcotest.(check (list string)) "From_admitted_input calls nothing under K3"
      [] attempts_admitted;
    Alcotest.(check int) "From_admitted_input does not defer under K3"
      0 (List.length !deferred_admitted);
    Alcotest.(check int) "From_admitted_input does not restart under K3" 0 !restarts)
;;

(* Issue #58306 + RFC-provider-path-rest §6.1 K3/K4:
   - Provider-stated waits (429 Retry-After, dated usage limit): K3 ends the
     walk with 0 provider calls and sleeps via Serve_wakeup_after_duration
     (Board/schedule wakeups cannot cut the wait short; operator reassignment
     releases it immediately).
   - MASC-bounded undated rests (K4 / RFC-0433, e.g. undated budget exhaustion
     / Payment_refused or undated 429): remain an ordering preference, never a
     silent admission gate on a single-candidate lane — Turn 1 records the
     failure visibly and sleeps until cap ignoring Board/schedule wakes, while
     a multi-candidate lane promotes any healthy fallback ahead of the
     budget-exhausted primary so the exhausted primary is never called first. *)
let test_issue_58306_k3_stated_wait_and_k4_undated_budget_fallback () =
  let keeper_name = "keeper-58306" in
  let config route =
    runtime_toml_quota_lane
    ^ Printf.sprintf "\n[runtime.assignments]\n%S = %S\n" keeper_name route
  in
  (* (a) Single-runtime lane with a provider-stated reset (429 Retry-After or
     dated usage limit): K3 makes 0 provider calls and sleeps via
     Serve_wakeup_after_duration ignoring Board/schedule wakeups. *)
  with_runtime_config (config "other") (fun () ->
    reset_quota_lane_rests ();
    Fun.protect ~finally:reset_quota_lane_rests (fun () ->
      let now = Unix.gettimeofday () in
      let other_scope = Option.get (Runtime.quota_scope_of_runtime_id "other.test_model") in
      Runtime_quota_window.note_exhausted
        ~source:Runtime_quota_window.Provider_quota_refused
        ~scope:other_scope
        ~resets_at:(now +. 1800.0);
      let attempts, result = recorded_walk unexpected_candidate [ "other.test_model" ] in
      Alcotest.(check (list string)) "dated usage limit makes 0 provider calls (K3)" [] attempts;
      let err =
        match result with
        | Error err -> err
        | Ok () -> Alcotest.fail "expected K3 Provider_paths_waiting"
      in
      let route =
        Keeper_runtime_failure_route.route_of_error
          ~boundary:Keeper_runtime_failure_route.Agent_core_execution
          err
      in
      let rest_release_at, rest_basis =
        match Keeper_walk_rest.provider_rest_of_failure ~spill:Runtime.Own_assignment_only ~now ~route ~assignment_id:"other" None with
        | Some { Keeper_walk_rest.release_at; waiting_on; basis = Keeper_walk_rest.Stated_walk_wait _ } ->
          Alcotest.(check string) "K3 rest names waiting runtime" "other.test_model" waiting_on;
          Alcotest.(check (float 0.5)) "K3 rest matches stated reset" (now +. 1800.0) release_at;
          release_at, Keeper_walk_rest.Stated_walk_wait []
        | Some { Keeper_walk_rest.basis = Keeper_walk_rest.Failure_response | Keeper_walk_rest.Retry_floor _ | Keeper_walk_rest.Observed_path_rest; _ } | None ->
          Alcotest.fail "K3 route must produce Stated_walk_wait rest"
      in
      let interrupt =
        Masc.Keeper_heartbeat_loop.For_testing.provider_wait_interrupt
          ~keeper_name
          ~dispatch_snapshot:(Runtime.keeper_dispatch_snapshot ~keeper_name)
          ~assignment_id:"other"
          ~deferred_runtime_lane:None
          ~basis:rest_basis
      in
      Eio_main.run (fun env ->
        let module Signal = Masc.Keeper_keepalive_signal in
        let clock = Eio.Stdenv.clock env in
        let sleeping, enter_sleep = Eio.Promise.create () in
        let wakeup = wake_flag true in
        Eio.Time.with_timeout_exn clock 10.0 (fun () ->
          Eio.Fiber.both
            (fun () ->
              let outcome =
                Signal.interruptible_sleep
                  ~wake_policy:Signal.Serve_wakeup_after_duration
                  ~interrupt_when:(fun () -> interrupt ~now:(Unix.gettimeofday ()))
                  ~clock ~stop:(Atomic.make false) ~wakeup
                  (fun () ->
                    ignore (Eio.Promise.try_resolve enter_sleep ());
                    Float.max 1.0 (rest_release_at -. Unix.gettimeofday ()))
              in
              Alcotest.(check bool) "operator reassignment releases stated wait" true
                (match outcome with Signal.Woken -> true | Signal.Stopped | Signal.Timeout -> false))
            (fun () ->
              Eio.Promise.await sleeping;
              Alcotest.(check bool) "Board/schedule wake alone does not cut K3 rest short" true
                (Masc.Keeper_wake_flag.get wakeup);
              reload_runtime_config (config "shared_a"))))));
  (* (b) K4 preservation on single-candidate lane with undated budget
     exhaustion: attempt_runtime_candidates does not silently exclude it;
     the refusal stays visible and next_dispatch_after_failure waits until cap. *)
  with_runtime_config (config "other") (fun () ->
    reset_quota_lane_rests ();
    Fun.protect ~finally:reset_quota_lane_rests (fun () ->
      let now = Unix.gettimeofday () in
      let other_scope = Option.get (Runtime.quota_scope_of_runtime_id "other.test_model") in
      Runtime_quota_window.note_observed_exhausted
        ~source:Runtime_quota_window.Payment_refused
        ~scope:other_scope;
      let payment_err =
        Agent_core.Error.Api
          (Agent_core.Retry.PaymentRequired
              { status = 402; retry_after = None; message = "billing_api_budget_exhausted" })
      in
      let attempts, result =
        recorded_walk
          (function
            | "other.test_model" -> Error payment_err
            | id -> unexpected_candidate id)
          [ "other.test_model" ]
      in
      Alcotest.(check (list string)) "K4: undated exhaustion does not silently exclude only candidate"
        [ "other.test_model" ] attempts;
      let err =
        match result with
        | Error err -> err
        | Ok () -> Alcotest.fail "expected PaymentRequired error"
      in
      let route =
        Keeper_runtime_failure_route.route_of_error
          ~boundary:Keeper_runtime_failure_route.Agent_core_execution
          err
      in
      Alcotest.(check bool) "undated PaymentRequired is a visible failure, not silent rest (#31958)"
        true
        (Option.is_none
           (Keeper_walk_rest.provider_rest_of_failure ~spill:Runtime.Own_assignment_only ~now ~route ~assignment_id:"other" None));
      match Keeper_walk_rest.next_dispatch_after_failure ~spill:Runtime.Own_assignment_only ~now ~route ~assignment_id:"other" None with
      | Some (Keeper_walk_rest.Wait_until { release_at; waiting_on = _; basis = Keeper_walk_rest.Observed_path_rest }) ->
        Alcotest.(check bool) "after refusal, heartbeat sleeps until fallback cap" true
          (Float.compare release_at (now +. 59.0) > 0)
      | Some (Keeper_walk_rest.Wait_until { basis = Keeper_walk_rest.Failure_response | Keeper_walk_rest.Retry_floor _ | Keeper_walk_rest.Stated_walk_wait _; _ })
      | Some (Keeper_walk_rest.Dispatch_now _) | None ->
        Alcotest.fail "undated PaymentRequired must schedule Observed_path_rest wait"));
  (* (c) Multi-candidate lane: budget-exhausted primary skips straight to
     healthy fallback without hitting the exhausted primary first. *)
  with_runtime_config (config "quota_lane") (fun () ->
    reset_quota_lane_rests ();
    Fun.protect ~finally:reset_quota_lane_rests (fun () ->
      let now = Unix.gettimeofday () in
      Runtime_quota_window.note_observed_exhausted
        ~source:Runtime_quota_window.Payment_refused
        ~scope:(shared_quota_scope ());
      let walk_order =
        match
          Keeper_walk_order.assignment_walk_order ~spill:Runtime.Own_assignment_only
            ~walk:(Keeper_walk_owner.Fresh_walk_by test_recorder) ~now "quota_lane"
        with
        | Ok walk -> walk.Keeper_walk_order.order
        | Error _ -> Alcotest.fail "quota_lane must resolve"
      in
      Alcotest.(check (list string)) "healthy fallback is promoted ahead of budget-exhausted primary"
        [ "other.test_model"; "shared_a.test_model"; "shared_b.test_model" ]
        walk_order;
      let attempts, result =
        recorded_walk
          (function
            | "other.test_model" -> Ok ()
            | id -> unexpected_candidate id)
          walk_order
      in
      Alcotest.(check (list string)) "exhausted primary is never called when fallback serves"
        [ "other.test_model" ] attempts;
      Alcotest.(check bool) "fallback turn completes" true (Result.is_ok result)))
;;

(* The account slot waits its turn when the walk has nowhere else to go, and
   gives up at once when it has. A sibling inside a stated wait is nowhere to
   go. *)
let test_a_waiting_candidate_is_not_a_remaining_candidate () =
  with_quota_lane_rests_reset (fun () ->
    let seen_by_the_head () =
      let observed = ref [] in
      let (_ : (unit, Agent_core.Error.t) result) =
        Keeper_turn_driver.For_testing.attempt_runtime_candidates
          ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
          ~runtime_id:"quota_lane"
          ~runtime_id_of:Fun.id
          ~on_attempt_context:(fun ~has_remaining_candidates ->
            observed := has_remaining_candidates :: !observed)
          ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
          ~run_attempt:(fun ~idx:_ ~runtime_id:_ _ -> attempt_without_effect (Ok ()) None)
          [ "other.test_model"; "shared_a.test_model" ]
      in
      List.rev !observed
    in
    Alcotest.(check (list bool)) "a sibling the walk can go on to is a remaining candidate"
      [ true ] (seen_by_the_head ());
    note_shared_reset_ahead ();
    Alcotest.(check (list bool)) "a sibling inside its stated wait is not"
      [ false ] (seen_by_the_head ()))
;;

let serving_constraint () =
  Llm_provider.Serving_constraint.make
    ~source_kind:Llm_provider.Serving_constraint.Probe
    ~source_ref:"probe://incident/2793"
    ~checked_at_unix_s:0
    ~confidence:Llm_provider.Serving_constraint.High
    ~expires_at_unix_s:200
    ~accepted_through:524298
    ~rejected_from:524299
    ()
  |> Result.get_ok

let input_capacity_error reason =
  Agent_core.Error.Api
    (Agent_core.Retry.InputCapacity
       { message = "typed input-capacity admission"
       ; constraint_ = serving_constraint ()
       ; reason
       })

(* A typed InputCapacity is this binding's [Admission]
   (RFC-one-slot-fault-judgment-for-every-walk.md §3.2): the
   declared input capacity was exceeded, or the input could not be measured,
   before dispatch — a fact about this candidate's binding, not the request.
   Another declared candidate may accept the same semantic input, so the walk
   advances, matching what the exact walk already does for [Binding Admission].
   The typed error stays on the failing candidate's receipt; the lane moves on. *)
let test_attempt_loop_input_capacity_advances_to_measurable_candidate () =
  let attempts = ref [] in
  let result =
    Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
      ~runtime_id:"resilient"
      ~runtime_id_of:(fun runtime_id -> runtime_id)
      ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
      ~run_attempt:(fun ~idx:_ ~runtime_id candidate ->
        attempts := !attempts @ [ runtime_id ];
        match candidate with
        | "unmeasurable.test_model" ->
          attempt_without_effect
            (Error
               (input_capacity_error
                  (Agent_core.Retry.Token_measurement_unavailable
                     Llm_provider.Input_token_count.Anthropic_messages_count_tokens)))
            None
        | "measurable.test_model" ->
          (* The measurable candidate serves the same input. *)
          attempt_without_effect (Ok runtime_id) None
        | other ->
          Alcotest.failf
            "MASC advanced to unexpected candidate %s"
            other)
      [ "unmeasurable.test_model"; "measurable.test_model" ]
  in
  (match result with
   | Ok _ -> ()
   | Error error ->
     Alcotest.failf
       "InputCapacity (Admission) should rotate to the measurable candidate: %s"
       (Agent_core.Error.to_string error));
  Alcotest.(check (list string))
    "InputCapacity rotates past the unmeasurable candidate"
    [ "unmeasurable.test_model"; "measurable.test_model" ]
    !attempts

(* A typed ContextOverflow is a per-candidate capacity bound: a later lane
   candidate with a larger context window can still serve the same turn, so
   the walk must continue instead of treating the 400 mapping as terminal. *)
let test_attempt_loop_overflow_tries_next_candidate () =
  let attempts = ref [] in
  let events = ref [] in
  let result =
    Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
      ~runtime_id:"resilient"
      ~runtime_id_of:(fun runtime_id -> runtime_id)
      ~emit_runtime_manifest:(emit_manifest_collector events)
      ~run_attempt:(fun ~idx:_ ~runtime_id candidate ->
        attempts := !attempts @ [ runtime_id ];
        match candidate with
        | "small.test_model" ->
          attempt_without_effect
            (Error (context_overflow_error "prompt exceeds context window"))
            None
        | "large.test_model" -> attempt_without_effect (Ok runtime_id) None
        | other -> Alcotest.failf "unexpected candidate %s" other)
      [ "small.test_model"; "large.test_model" ]
  in
  (match result with
   | Ok runtime_id ->
     Alcotest.(check string)
       "larger-context candidate serves the turn"
       "large.test_model"
       runtime_id
   | Error e ->
     Alcotest.failf
       "expected larger-context fallback success, got %s"
       (Agent_core.Error.to_string e));
  Alcotest.(check (list string))
    "overflow continues the lane walk"
    [ "small.test_model"; "large.test_model" ]
    !attempts

(* When every candidate overflows, the last typed ContextOverflow must be
   preserved so the lane classifier
   ([Keeper_unified_turn_execution.declared_lane_failure_of_error]) still
   reports the capacity bound. *)
let test_attempt_loop_overflow_on_last_candidate_is_terminal () =
  let attempts = ref [] in
  let events = ref [] in
  let result =
    Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
      ~runtime_id:"resilient"
      ~runtime_id_of:(fun runtime_id -> runtime_id)
      ~emit_runtime_manifest:(emit_manifest_collector events)
      ~run_attempt:(fun ~idx:_ ~runtime_id _candidate ->
        attempts := !attempts @ [ runtime_id ];
        attempt_without_effect
          (Error (context_overflow_error (runtime_id ^ " overflow")))
          None)
      [ "small.test_model"; "smaller.test_model" ]
  in
  (match result with
   | Ok _ -> Alcotest.fail "expected terminal overflow"
   | Error err ->
     Alcotest.(check bool)
       "typed overflow preserved through lane exhaustion"
       true
       (is_provider_context_overflow err));
  Alcotest.(check (list string))
    "every candidate attempted before terminal overflow"
    [ "small.test_model"; "smaller.test_model" ]
    !attempts

(* #26530: an overflow on an earlier candidate must survive lane exhaustion.
   Live incident 2026-07-31: glm overflowed, the ollama fallback then failed
   with a rate limit, and the lane returned that rate limit — hiding the
   deterministic capacity bound from the failure route while every cycle
   replayed the same oversized checkpoint. *)
let test_attempt_loop_exhaustion_preserves_earlier_overflow () =
  let attempts = ref [] in
  let attempt_errors = ref [] in
  let lane_terminal = ref None in
  let result =
    Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
      ~runtime_id:"resilient"
      ~runtime_id_of:(fun runtime_id -> runtime_id)
      ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
      ~on_attempt_error:(fun ~runtime_id ~attempt ~dispatch _error ->
        attempt_errors := !attempt_errors @ [ runtime_id, attempt, dispatch ])
      ~on_lane_terminal_error:(fun terminal -> lane_terminal := Some terminal)
      ~composed_request_of:(fun ~attempt ->
        (* The overflowed request was large; the fallback's was small. *)
        match attempt with
        | 0 -> Keeper_lane_walk.Composed { transmitted_bytes = 300_000 }
        | _ -> Keeper_lane_walk.Composed { transmitted_bytes = 1_200 })
      ~run_attempt:(fun ~idx:_ ~runtime_id candidate ->
        attempts := !attempts @ [ runtime_id ];
        match candidate with
        | "small.test_model" ->
          attempt_without_effect
            (Error (context_overflow_error "prompt exceeds context window"))
            (Some (checkpoint_with_session_id runtime_id))
        | "fallback.test_model" ->
          attempt_without_effect
            (Error
               (Agent_core.Error.Api
                  (Agent_core.Retry.RateLimited
                     { retry_after = None; message = "weekly usage limit" })))
            (Some (checkpoint_with_session_id runtime_id))
        | other -> Alcotest.failf "unexpected candidate %s" other)
      [ "small.test_model"; "fallback.test_model" ]
  in
  (match result with
   | Ok _ -> Alcotest.fail "expected exhausted lane"
   | Error err ->
     Alcotest.(check bool)
       "typed overflow outranks the fallback rate limit"
       true
       (is_provider_context_overflow err));
  Alcotest.(check (list string))
    "both candidates attempted"
    [ "small.test_model"; "fallback.test_model" ]
    !attempts;
  (* The last candidate the walk dispatched and the candidate whose error the
     lane returned are two facts: the fallback was dispatched last, the
     overflow came from the first candidate. *)
  Alcotest.(check (list (triple string int dispatch_disposition)))
    "every candidate's own error is observed with its dispatch disposition"
    [ "small.test_model", 0, Masc.Keeper_attempt_dispatch.Dispatched
    ; "fallback.test_model", 1, Masc.Keeper_attempt_dispatch.Dispatched
    ]
    !attempt_errors;
  match !lane_terminal with
  | None -> Alcotest.fail "exhausted lane must report which candidate's error it returned"
  | Some (terminal : Keeper_lane_walk.lane_terminal_error) ->
    Alcotest.(check string)
      "the lane error originates from the overflowed first candidate, not \
       the last dispatched fallback"
      "small.test_model"
      terminal.origin_runtime_id;
    Alcotest.(check string) "checkpoint belongs to earlier terminal-error origin, not last candidate"
      "small.test_model" (Option.get terminal.checkpoint_after).session_id;
    Alcotest.(check int) "origin attempt index is the first walk index" 0 terminal.origin_attempt;
    (* RFC-0521 §4.3: the failed-cycle line sizes the request of the
       candidate whose error it reports, not the last dispatched one. *)
    Alcotest.(check string)
      "the composed request belongs to the overflow's attempt"
      "300000"
      (Keeper_lane_walk.composed_request_to_string terminal.last_composed_request);
    Alcotest.(check bool)
      "the reported lane error is the overflow itself"
      true
      (is_provider_context_overflow terminal.lane_error)

(* Overflow precedence applies only to an exhausted lane: a walk stopped
   mid-lane by a non-retryable error keeps that stopping error, which is the
   immediate operator signal. *)
let test_attempt_loop_midwalk_terminal_outranks_observed_overflow () =
  let attempts = ref [] in
  let lane_terminal = ref None in
  let result =
    Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
      ~runtime_id:"resilient"
      ~runtime_id_of:(fun runtime_id -> runtime_id)
      ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
      ~on_lane_terminal_error:(fun terminal -> lane_terminal := Some terminal)
      ~run_attempt:(fun ~idx:_ ~runtime_id candidate ->
        attempts := !attempts @ [ runtime_id ];
        match candidate with
        | "small.test_model" ->
          attempt_without_effect
            (Error (context_overflow_error "prompt exceeds context window"))
            None
        | "broken.test_model" ->
          attempt_without_effect
            (Error (Agent_core.Error.Internal "hard mid-lane failure"))
            None
        | other ->
          Alcotest.failf "walk must stop before candidate %s" other)
      [ "small.test_model"; "broken.test_model"; "fallback.test_model" ]
  in
  (match result with
   | Ok _ -> Alcotest.fail "expected mid-lane stop"
   | Error (Agent_core.Error.Internal msg) ->
     Alcotest.(check string)
       "stopping error preserved"
       "hard mid-lane failure"
       msg
   | Error e ->
     Alcotest.failf
       "expected stopping Internal error, got %s"
       (Agent_core.Error.to_string e));
  Alcotest.(check (list string))
    "walk stopped at the terminal candidate"
    [ "small.test_model"; "broken.test_model" ]
    !attempts;
  match !lane_terminal with
  | None -> Alcotest.fail "a mid-lane stop must report which candidate's error it returned"
  | Some (terminal : Keeper_lane_walk.lane_terminal_error) ->
    Alcotest.(check (pair string int))
      "the lane error originates from the candidate the walk stopped on"
      ("broken.test_model", 1)
      (terminal.origin_runtime_id, terminal.origin_attempt)

(* A candidate the walk refuses before dispatch is still an attempt error,
   but it reaches the observer as [Rejected_before_dispatch] so a consumer
   can keep it as evidence without naming it as the runtime that answered. *)
let test_attempt_loop_reports_pre_dispatch_refusal_disposition () =
  let attempt_errors = ref [] in
  let lane_terminal = ref None in
  let result =
    Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
      ~runtime_id:"resilient"
      ~runtime_id_of:(fun runtime_id -> runtime_id)
      ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
      ~on_attempt_error:(fun ~runtime_id ~attempt ~dispatch _error ->
        attempt_errors := !attempt_errors @ [ runtime_id, attempt, dispatch ])
      ~on_lane_terminal_error:(fun terminal -> lane_terminal := Some terminal)
      ~run_attempt:(fun ~idx:_ ~runtime_id:_ candidate ->
        match candidate with
        | "resolved.test_model" ->
          attempt_without_effect
            (Error (retryable_network_error "resolved candidate failed"))
            None
        | "missing.test_model" ->
          attempt_rejected_before_dispatch
            (Agent_core.Error.Internal "runtime candidate missing")
        | other -> Alcotest.failf "unexpected candidate %s" other)
      [ "resolved.test_model"; "missing.test_model" ]
  in
  (match result with
   | Ok _ -> Alcotest.fail "expected the refused tail to end the lane"
   | Error (Agent_core.Error.Internal msg) ->
     Alcotest.(check string) "refusal error preserved" "runtime candidate missing" msg
   | Error e ->
     Alcotest.failf "expected the refusal error, got %s" (Agent_core.Error.to_string e));
  Alcotest.(check (list (triple string int dispatch_disposition)))
    "the dispatched candidate and the refused tail carry distinct dispositions"
    [ "resolved.test_model", 0, Masc.Keeper_attempt_dispatch.Dispatched
    ; "missing.test_model", 1, Masc.Keeper_attempt_dispatch.Rejected_before_dispatch
    ]
    !attempt_errors;
  match !lane_terminal with
  | None -> Alcotest.fail "the lane must report which candidate's error it returned"
  | Some (terminal : Keeper_lane_walk.lane_terminal_error) ->
    Alcotest.(check (pair string int))
      "the lane error originates from the refused tail"
      ("missing.test_model", 1)
      (terminal.origin_runtime_id, terminal.origin_attempt)

let test_checkpoint_denial_defers_exact_frozen_suffix_once () =
  let attempts = ref [] in
  let deferred = ref [] in
  let err =
    Agent_core.Error.Api
      (Agent_core.Retry.ServerError
         { status = 500; message = "checkpoint-observed failure" })
  in
  let result =
    Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
      ~allow_retry:(fun ~runtime_id:_ ~attempt:_ _ -> false)
      ~retry_deferral:(collecting_deferral Keeper_lane_walk.Restart_cycle deferred)
      ~runtime_id:"lane.frozen"
      ~runtime_id_of:Fun.id
      ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
      ~run_attempt:(fun ~idx:_ ~runtime_id _candidate ->
        attempts := runtime_id :: !attempts;
        attempt_without_effect (Error err) None)
      [ "runtime.a"; "runtime.b"; "runtime.c"; "runtime.d" ]
  in
  (match result with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "checkpoint denial must end the current run");
  Alcotest.(check (list string))
    "no same-run second POST"
    [ "runtime.a" ]
    (List.rev !attempts);
  match List.rev !deferred with
  | [ hint ] ->
    Alcotest.(check string)
      "failed runtime"
      "runtime.a"
      hint.Keeper_walk_order.failed_runtime_id;
    Alcotest.(check (list string))
      "frozen suffix preserved"
      [ "runtime.b"; "runtime.c"; "runtime.d" ]
      (Keeper_walk_order.deferred_runtime_ids hint);
    Alcotest.(check bool)
      "nothing can happen twice, so the suffix opens the next turn"
      true
      (Keeper_walk_order.deferred_lane_opens_a_turn hint)
  | hints ->
    Alcotest.failf "expected one deferred suffix, got %d" (List.length hints)

let test_deferred_cycle_starts_at_supplied_successor_and_keeps_tail () =
  let attempts = ref [] in
  let result =
    Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
      ~runtime_id:"runtime.b"
      ~runtime_id_of:Fun.id
      ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
      ~run_attempt:(fun ~idx:_ ~runtime_id _candidate ->
        attempts := runtime_id :: !attempts;
        match runtime_id with
        | "runtime.b" ->
          attempt_without_effect (Error (retryable_network_error "b failed")) None
        | "runtime.c" -> attempt_without_effect (Ok runtime_id) None
        | "runtime.a" ->
          Alcotest.fail "failed lane prefix must not replay on the next cycle"
        | other -> Alcotest.failf "unexpected runtime %s" other)
      [ "runtime.b"; "runtime.c"; "runtime.d" ]
  in
  (match result with
   | Ok runtime_id ->
     Alcotest.(check string) "same-run tail succeeds" "runtime.c" runtime_id
   | Error error ->
     Alcotest.failf "expected suffix success: %s" (Agent_core.Error.to_string error));
  Alcotest.(check (list string))
    "next cycle starts at B then advances to C"
    [ "runtime.b"; "runtime.c" ]
    (List.rev !attempts)

let test_deferred_cycle_post_checkpoint_replaces_hint_with_tail () =
  let deferred = ref [] in
  let result =
    Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
      ~allow_retry:(fun ~runtime_id:_ ~attempt:_ _ -> false)
      ~retry_deferral:(collecting_deferral Keeper_lane_walk.Restart_cycle deferred)
      ~runtime_id:"runtime.b"
      ~runtime_id_of:Fun.id
      ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
      ~run_attempt:(fun ~idx:_ ~runtime_id _candidate ->
        Alcotest.(check string) "only B attempted" "runtime.b" runtime_id;
        attempt_without_effect
          (Error (retryable_network_error "b checkpoint failure"))
          None)
      [ "runtime.b"; "runtime.c"; "runtime.d" ]
  in
  (match result with Error _ -> () | Ok _ -> Alcotest.fail "expected B failure");
  match List.rev !deferred with
  | [ hint ] ->
    Alcotest.(check (list string))
      "replacement hint is C,D"
      [ "runtime.c"; "runtime.d" ]
      (Keeper_walk_order.deferred_runtime_ids hint)
  | hints ->
    Alcotest.failf "expected one replacement hint, got %d" (List.length hints)

let test_single_candidate_checkpoint_failure_has_no_hint () =
  let deferred = ref [] in
  let result =
    Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
      ~allow_retry:(fun ~runtime_id:_ ~attempt:_ _ -> false)
      ~retry_deferral:(collecting_deferral Keeper_lane_walk.Restart_cycle deferred)
      ~runtime_id:"runtime.only"
      ~runtime_id_of:Fun.id
      ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
      ~run_attempt:(fun ~idx:_ ~runtime_id:_ _candidate ->
        attempt_without_effect
          (Error (retryable_network_error "only failed"))
          None)
      [ "runtime.only" ]
  in
  (match result with Error _ -> () | Ok _ -> Alcotest.fail "expected failure");
  Alcotest.(check int) "no successor means no hint" 0 (List.length !deferred)


let test_checkpoint_saves_drive_retry_and_completion () =
  let progress = Progress.create () in
  let write (snapshot : Agent_core.Agent.checkpoint_snapshot) =
    Alcotest.(check bool) "same-run retry closed before writing" false
      (Progress.same_run_retry_allowed progress);
    Progress.record_saved progress snapshot.stage;
    Ok ()
  in
  let open Agent_core.Agent in
  let failed = Error "disk full" in
  let steps =
    [ After_input_wait_changed, Some write, Ok (), false, 0, 0
    ; After_assistant_collected, None, Ok (), false, 0, 0
    ; After_tool_results_appended, Some (fun _ -> Ok ()), Ok (), false, 0, 0
    ; After_tool_results_appended, Some (fun _ -> failed), failed, false, 0, 0
    ; After_rejected_response_dropped, Some write, Ok (), false, 0, 0
    ; After_assistant_collected, Some write, Ok (), false, 0, 1
    ; After_context_injection, Some write, Ok (), true, 0, 1
    ; After_tool_results_appended, Some write, Ok (), true, 1, 1
    ; After_assistant_collected, Some write, Ok (), true, 1, 2
    ; After_context_injection, Some write, Ok (), true, 1, 2
    ; After_tool_results_appended, Some write, Ok (), true, 2, 2
    ]
  in
  List.iter (fun (stage, sink, answer, resumable, tools, assistants) ->
    let label = checkpoint_stage_to_string stage in
    Alcotest.(check (result unit string)) label answer
      (Progress.observe_sink progress sink (progress_snapshot stage));
    Alcotest.(check bool) label false (Progress.same_run_retry_allowed progress);
    Alcotest.(check (triple bool int int)) label (resumable, tools, assistants)
      (Progress.can_resume_after_tools progress, Progress.tool_result_saves progress,
       Progress.assistant_saves progress))
    steps
;;

let bad_gateway =
  Agent_core.Error.Api
    (Agent_core.Retry.ServerError { status = 502; message = "bad gateway" })
;;

let attributed_empty_completion stop_reason =
  Agent_core.Error.Provider
    (Llm_provider.Error.EmptyCompletion
       { provider = "openrouter"
       ; stop_reason
       ; detail = "empty assistant turn"
       })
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

let describe_hint (hint : Keeper_walk_order.deferred_runtime_lane) =
  Printf.sprintf "%s: %s -> [%s]" hint.Keeper_walk_order.assignment_id hint.Keeper_walk_order.failed_runtime_id
    (String.concat "; " (Keeper_walk_order.deferred_runtime_ids hint))
;;

(* The last candidate of a chat
   operation saved tool results and then failed on a server error, so the
   operation continues on that candidate. The hint keeps the assignment and
   names nothing but the failed candidate, alone or at the end of a lane. *)
let test_a_chat_operation_resumes_its_last_candidate_after_saved_tool_results () =
  let tools_then_bad_gateway ~save _candidate =
    save Agent_core.Agent.After_tool_results_appended Wrote;
    bad_gateway
  in
  let result, hints, rows =
    same_path_walk ~continuation:resume_chat_operation [ "only" ]
      tools_then_bad_gateway
  in
  Alcotest.(check (list string)) "a lone candidate defers to itself"
    [ "lane.chat: only -> [only]" ] (List.map describe_hint hints);
  Alcotest.(check (list string)) "and the walk records that decision"
    [ "only" ] rows;
  Alcotest.(check (result string string)) "the turn still fails with its own error"
    (Error (Agent_core.Error.to_string bad_gateway))
    (Result.map_error Agent_core.Error.to_string result);
  let _result, hints, _rows =
    same_path_walk ~continuation:resume_chat_operation [ "first"; "last" ]
      (fun ~save candidate ->
         match candidate with
         | "first" -> retryable_network_error "first dropped before any stage"
         | _ -> tools_then_bad_gateway ~save candidate)
  in
  Alcotest.(check (list string)) "the end of a lane defers to that candidate only"
    [ "lane.chat: last -> [last]" ] (List.map describe_hint hints)
;;

(* An attributed empty answer still proves that the provider saw the request,
   but a direct operation must not discard tool results it already saved. The
   next attempt can resume once; without another saved tool result the progress
   guard withholds a second hint. *)
let test_a_chat_operation_resumes_after_attributed_empty_completion () =
  List.iter
    (fun stop_reason ->
       let result, hints, rows =
         same_path_walk ~continuation:resume_chat_operation [ "only" ]
           (fun ~save _candidate ->
              save Agent_core.Agent.After_tool_results_appended Wrote;
              attributed_empty_completion stop_reason)
       in
       Alcotest.(check (list string))
         (Llm_provider.Types.stop_reason_to_metric_label stop_reason)
         [ "lane.chat: only -> [only]" ]
         (List.map describe_hint hints);
       Alcotest.(check (list string)) "the decision is recorded" [ "only" ] rows;
       match result with
       | Error _ -> ()
       | Ok _ -> Alcotest.fail "an empty completion unexpectedly succeeded")
    [ Llm_provider.Types.EndTurn
    ; Llm_provider.Types.MaxTokens
    ; Llm_provider.Types.StopSequence
    ]
;;

let test_cooperative_yield_retains_checkpoint () =
  List.iter (fun stop_reason ->
    let stopped = { (completed_run_result ()) with Runtime_agent.stop_reason } in
    match Keeper_turn_driver_try_provider.apply_accept ~runtime_id:"only" ~accept:(fun _ -> false) stopped with
    | Ok observed -> Alcotest.(check bool) "cooperative yield retains its checkpoint"
        true (observed = stopped)
    | Error _ -> Alcotest.fail "cooperative yield became a failure")
    [Runtime_agent.Yielded_to_durable_stimulus {turns_used=2; provider_turn_ordinal = 17 }]
;;

let guarded_accept_rejection ?(content = []) stop_reason =
  let result = completed_run_result () in
  let response = { result.response with content; stop_reason } in
  match Llm_provider.Complete_common.ensure_nonempty_completion (Ok response) with
  | Error _ -> Alcotest.fail "SDK guard erased the typed terminal"
  | Ok response ->
    (match Keeper_turn_driver_try_provider.apply_accept ~runtime_id:"only"
        ~accept:Keeper_tooling.Response.accepts_response
        { result with response } with
     | Error error -> error
     | Ok _ -> Alcotest.fail "the rejected terminal became a successful answer")
;;

let test_guarded_empty_max_tokens_resumes_saved_operation () =
  let error = guarded_accept_rejection Llm_provider.Types.MaxTokens in
  (match Keeper_internal_error.classify_masc_internal_error error with
   | Some internal ->
     let json = Keeper_internal_error.masc_internal_error_to_json internal in
     Alcotest.(check string) "original no-progress reason"
       "no_usable_progress" (string_member "reason_kind" json);
     Alcotest.(check string) "original empty response shape"
       "empty" (string_member "response_shape" json);
     Alcotest.(check string) "original authoritative terminal"
       "max_tokens" (string_member "stop_reason" json)
   | None -> Alcotest.fail "accept rejection lost its typed evidence");
  List.iter
    (fun boundary ->
       let route = Keeper_runtime_failure_route.route_of_error ~boundary error in
       Alcotest.(check bool) "empty truncation retains its attributed retry policy"
         true
         (route = Keeper_runtime_failure_route.Retry_after_observed
            { retry_class = Keeper_runtime_failure_route.Empty_completion
                { stop_reason = Llm_provider.Types.MaxTokens }
            ; retry_after = None
            }))
    [ Keeper_runtime_failure_route.Masc_execution
    ; Keeper_runtime_failure_route.Agent_core_execution
    ];
  let attempts = ref 0 in
  let result, hints, rows =
    same_path_walk ~continuation:resume_chat_operation [ "only" ]
      (fun ~save _candidate ->
         incr attempts;
         save Agent_core.Agent.After_tool_results_appended Wrote;
         error)
  in
  Alcotest.(check int) "saved tools are not replayed in the current walk" 1 !attempts;
  Alcotest.(check (list string)) "the operation retains only its original path"
    [ "lane.chat: only -> [only]" ] (List.map describe_hint hints);
  Alcotest.(check (list string)) "the resume decision is recorded" [ "only" ] rows;
  Alcotest.(check (result string string)) "truncation is not promoted to success"
    (Error (Agent_core.Error.to_string error))
    (Result.map_error Agent_core.Error.to_string result)
;;

let test_guarded_empty_max_tokens_still_requires_saved_operation_progress () =
  let error = guarded_accept_rejection Llm_provider.Types.MaxTokens in
  List.iter
    (fun (label, continuation, stage, outcome) ->
       let attempts = ref 0 in
       let _result, hints, rows =
         same_path_walk ~continuation [ "only" ]
           (fun ~save _candidate ->
              incr attempts;
              save stage outcome;
              error)
       in
       Alcotest.(check int) (label ^ ": no immediate replay") 1 !attempts;
       Alcotest.(check (list string)) (label ^ ": no continuation") []
         (List.map describe_hint hints);
       Alcotest.(check (list string)) (label ^ ": no decision") [] rows)
    [ "only an answer was saved", resume_chat_operation,
        Agent_core.Agent.After_assistant_collected, Wrote
    ; "tool-results write was stale", resume_chat_operation,
        Agent_core.Agent.After_tool_results_appended, Wrote_nothing
    ; "tool-results write failed", resume_chat_operation,
        Agent_core.Agent.After_tool_results_appended, Write_failed
    ; "a heartbeat cycle restarts", Keeper_lane_walk.Restart_cycle,
        Agent_core.Agent.After_tool_results_appended, Wrote
    ]
;;

let test_guarded_terminal_and_nonempty_truncation_controls_do_not_resume () =
  List.iter
    (fun (label, content, stop_reason) ->
       let error = guarded_accept_rejection ~content stop_reason in
       let route = Keeper_runtime_failure_route.route_of_error
           ~boundary:Keeper_runtime_failure_route.Masc_execution error in
       Alcotest.(check bool) (label ^ ": no same-path retry") false
         (Keeper_runtime_failure_route.route_resumes_on_same_path route);
       let core_route = Keeper_runtime_failure_route.route_of_error
           ~boundary:Keeper_runtime_failure_route.Agent_core_execution error in
       Alcotest.(check bool) (label ^ ": other accept errors keep their core boundary")
         true
         (core_route = Keeper_runtime_failure_route.Exhausted_visible_alive
            { terminal = Keeper_runtime_failure_route.Internal_opaque });
       let result, hints, rows =
         same_path_walk ~continuation:resume_chat_operation [ "only" ]
           (fun ~save _candidate ->
              save Agent_core.Agent.After_tool_results_appended Wrote;
              error)
       in
       Alcotest.(check (list string)) (label ^ ": no continuation") []
         (List.map describe_hint hints);
       Alcotest.(check (list string)) (label ^ ": no decision") [] rows;
       Alcotest.(check (result string string)) (label ^ ": error retained")
         (Error (Agent_core.Error.to_string error))
         (Result.map_error Agent_core.Error.to_string result))
    [ "refusal", [], Llm_provider.Types.Refusal
    ; "content filter", [], Llm_provider.Types.ContentFilter
    ; "repetition truncation", [], Llm_provider.Types.RepetitionTruncation
    ; "blank-only truncation", [ Llm_provider.Types.Text " \n" ], Llm_provider.Types.MaxTokens
    ; "thinking-only truncation",
        [ Llm_provider.Types.Thinking { signature = None; content = "private" } ],
        Llm_provider.Types.MaxTokens
    ; "partial-content truncation", [ Llm_provider.Types.Text "partial" ],
        Llm_provider.Types.MaxTokens
    ]
;;

let test_guarded_empty_truncation_requires_owner_carrier_at_core_boundary () =
  let module Foreign = struct
    type Agent_core.Error.carrier += Value
  end in
  let typed = guarded_accept_rejection Llm_provider.Types.MaxTokens in
  let message = Agent_core.Error.to_string typed in
  let plain = Agent_core.Error.Internal message in
  let foreign = Agent_core.Error.Internal_carried { message; carrier = Foreign.Value } in
  let altered_message =
    match typed with
    | Agent_core.Error.Internal_carried value ->
      Agent_core.Error.Internal_carried { value with message = "not an encoded envelope" }
    | Agent_core.Error.Api _ | Agent_core.Error.Provider _
    | Agent_core.Error.Agent _ | Agent_core.Error.Mcp _
    | Agent_core.Error.Config _ | Agent_core.Error.Serialization _
    | Agent_core.Error.Io _ | Agent_core.Error.Orchestration _
    | Agent_core.Error.Internal _ | Agent_core.Error.Media _ ->
      Alcotest.fail "producer lost its own typed carrier"
  in
  List.iter
    (fun (label, error, expected) ->
       let route = Keeper_runtime_failure_route.route_of_error
           ~boundary:Keeper_runtime_failure_route.Agent_core_execution error in
       Alcotest.(check bool) label expected
         (Keeper_runtime_failure_route.route_resumes_on_same_path route))
    [ "actual owner carrier", typed, true
    ; "plain serialized text", plain, false
    ; "foreign carrier message", foreign, false
    ; "owner value ignores altered message", altered_message, true
    ];
  let persisted_route = Keeper_runtime_failure_route.route_of_error
      ~boundary:Keeper_runtime_failure_route.Masc_execution plain in
  Alcotest.(check bool) "existing explicit MASC persisted boundary is retained"
    true (Keeper_runtime_failure_route.route_resumes_on_same_path persisted_route)
;;

let test_unmodeled_empty_response_does_not_replay_candidates () =
  let error = Agent_core.Provider_failure_attribution.core_error_of_http_error ~provider:"fixture"
    (Llm_provider.Http_error.ProviderFailure
      {kind=Llm_provider.Http_error.Empty_completion {stop_reason=Llm_provider.Types.Unknown "future_stop"};
       message="original diagnostic"}) in
  let attempts = ref [] in
  let result, hints, rows = same_path_walk ~continuation:resume_chat_operation ["first";"next"]
    (fun ~save candidate ->
      attempts := candidate :: !attempts;
      save Agent_core.Agent.After_tool_results_appended Wrote;
      error) in
  Alcotest.(check (list string)) "one provider attempt" ["first"] (List.rev !attempts);
  Alcotest.(check int) "no deferred whole-runtime retry" 0 (List.length hints);
  Alcotest.(check (list string)) "no same-path resume decision" [] rows;
  Alcotest.(check (result string string)) "original failure is retained"
    (Error (Agent_core.Error.to_string error)) (Result.map_error Agent_core.Error.to_string result)
;;

let test_deterministic_empty_stops_do_not_resume_after_saved_tool_results () =
  List.iter
    (fun stop_reason ->
       let error = attributed_empty_completion stop_reason in
       let result, hints, rows =
         same_path_walk ~continuation:resume_chat_operation [ "only" ]
           (fun ~save _candidate ->
              save Agent_core.Agent.After_tool_results_appended Wrote;
              error)
       in
       Alcotest.(check (list string))
         (Llm_provider.Types.stop_reason_to_metric_label stop_reason)
         [] (List.map describe_hint hints);
       Alcotest.(check (list string)) "no resume decision is recorded" [] rows;
       Alcotest.(check (result string string)) "the terminal error is preserved"
         (Error (Agent_core.Error.to_string error))
         (Result.map_error Agent_core.Error.to_string result))
    [ Llm_provider.Types.Refusal
    ; Llm_provider.Types.ContentFilter
    ; Llm_provider.Types.RepetitionTruncation
    ]
;;

(* §3.1–§3.5: each condition alone withholds the same-path hint. *)
let test_no_same_path_hint_unless_every_condition_holds () =
  let overflow =
    Agent_core.Error.Api
      (Agent_core.Retry.ContextOverflow { message = "too long"; limit = Some 32768 })
  in
  let cases =
    [ ( "no stage saved"
      , resume_chat_operation
      , [ "only" ]
      , fun ~save:_ _ -> bad_gateway )
    ; ( "only the answer saved"
      , resume_chat_operation
      , [ "only" ]
      , fun ~save _ ->
          save Agent_core.Agent.After_assistant_collected Wrote;
          bad_gateway )
    ; ( "the tool-results save failed"
      , resume_chat_operation
      , [ "only" ]
      , fun ~save _ ->
          save Agent_core.Agent.After_tool_results_appended Write_failed;
          bad_gateway )
    (* The store's stale no-op: the sink answered [Ok ()] and the canonical
       checkpoint the operation would resume from was left as it was. *)
    ; ( "the tool-results write was skipped as stale"
      , resume_chat_operation
      , [ "only" ]
      , fun ~save _ ->
          save Agent_core.Agent.After_tool_results_appended Wrote_nothing;
          bad_gateway )
    ; ( "a heartbeat cycle restarts"
      , Keeper_lane_walk.Restart_cycle
      , [ "only" ]
      , fun ~save _ ->
          save Agent_core.Agent.After_tool_results_appended Wrote;
          bad_gateway )
    ; ( "a failure that waiting does not change"
      , resume_chat_operation
      , [ "only" ]
      , fun ~save _ ->
          save Agent_core.Agent.After_context_injection Wrote;
          Agent_core.Error.Api (Agent_core.Retry.NotFound { message = "no such model" }) )
    ; ( "an earlier candidate overflowed"
      , resume_chat_operation
      , [ "wide"; "narrow" ]
      , fun ~save candidate ->
          match candidate with
          | "wide" -> overflow
          | _ ->
            save Agent_core.Agent.After_tool_results_appended Wrote;
            bad_gateway )
    ]
  in
  List.iter
    (fun (label, continuation, candidates, attempt) ->
       let _result, hints, rows = same_path_walk ~continuation candidates attempt in
       Alcotest.(check (list string)) label [] (List.map describe_hint hints);
       Alcotest.(check (list string)) (label ^ ": and no decision is recorded") [] rows)
    cases
;;

(* The heartbeat lane must never ask to resume an operation: its hint replaces
   the next cycle's candidates, so a hint naming the path this cycle failed on
   would leave that cycle one candidate and no failover. Its only caller is
   production, so the value it passes is read here instead. *)
let test_the_heartbeat_lane_restarts_its_cycle () =
  Alcotest.(check bool) "the autonomous lane restarts instead of resuming" true
    (match Masc.Keeper_unified_turn_execution.lane_retry_continuation with
     | Keeper_lane_walk.Restart_cycle -> true
     | Keeper_lane_walk.Resume_operation_checkpoint _ -> false)
;;

(* §3.4: in a lane of that one path, the wait of a same-path suffix is the
   rest recorded on the path. A server error records none, so the retry
   dispatches at once; a 429 that stated its wait holds the path until then.
   A lane with another candidate walks on to it instead of waiting.

   This pins a branch the resume relies on and does not change: a walk of one
   path reads that path's rest. It is here as the record of what the resume
   inherits -- in particular that a server error, a dropped stream and a
   timeout resume with no wait at all, which is the case RFC §1.1 was written
   about (RFC §7 measures how often a resume with no wait fails again before
   running a tool). *)
let test_a_same_path_suffix_waits_only_for_a_recorded_rest () =
  with_runtime_config (runtime_toml_quota_lane_of [ "other.test_model" ]) (fun () ->
    reset_quota_lane_rests ();
    Fun.protect ~finally:reset_quota_lane_rests (fun () ->
      let path = "other.test_model" in
      let same_path failure =
        Keeper_turn_driver.For_testing.make_deferred_runtime_lane
          ~assignment_id:"quota_lane" ~failed_runtime_id:path ~next_runtime_id:path
          ~later_runtime_ids:[] ~failure
      in
      let next ~route failure =
        let now = Unix.gettimeofday () in
        describe_dispatch ~now
          (Keeper_walk_rest.next_dispatch_after_failure ~spill:Runtime.Own_assignment_only ~now ~route ~assignment_id:"quota_lane"
             (Some (same_path failure)))
      in
      let server_route =
        Keeper_runtime_failure_route.route_of_error
          ~boundary:Keeper_runtime_failure_route.Agent_core_execution bad_gateway
      in
      Alcotest.(check string) "a server error dispatches the same path at once"
        ("dispatch " ^ path) (next ~route:server_route bad_gateway);
      Runtime_candidate_backpressure.note_rate_limit
        ~candidate:(quota_lane_candidate path) ~retry_after:(Some 120.);
      Alcotest.(check string) "a stated 429 rest holds the same path until it ends"
        ("wait 120s for " ^ path)
        (next ~route:rate_limited_route bad_gateway)))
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

(* The heartbeat loop's own restart path: one loop records the suffix a failed
   cycle left, a fresh loop on the same base path starts from it, and the
   settlement or an assignment change removes the file. *)
let test_heartbeat_restart_resumes_deferred_suffix () =
  with_deferred_store (fun base_path ->
    let module Loop = Masc.Keeper_heartbeat_loop.For_testing in
    let hint =
      Keeper_turn_driver.For_testing.make_deferred_runtime_lane
        ~assignment_id:"lane.restart"
        ~failed_runtime_id:"runtime.a"
        ~next_runtime_id:"runtime.b"
        ~later_runtime_ids:[ "runtime.c" ]
        ~failure:(accept_empty_no_progress_error "runtime.a")
    in
    let before = Loop.restore_deferred_lane_slot ~lane_now:unchanged_lane ~base_path ~keepers_dir:(workspace_keepers_dir base_path) ~keeper_name:"backend" in
    Loop.record_deferred_lane before hint;
    let after = Loop.restore_deferred_lane_slot ~lane_now:unchanged_lane ~base_path ~keepers_dir:(workspace_keepers_dir base_path) ~keeper_name:"backend" in
    (match Loop.deferred_lane_for_assignment after ~assignment_id:"lane.restart" with
     | Some restored ->
       Alcotest.(check (list string))
         "restarted loop starts from the frozen successor"
         [ "runtime.b"; "runtime.c" ]
         (Keeper_walk_order.deferred_runtime_ids restored);
       Alcotest.(check bool)
         "typed accept rejection survives the restart"
         true
         (match Keeper_internal_error.classify_masc_internal_error restored.failure with
          | Some (Keeper_internal_error.Accept_rejected { reason_kind; _ }) ->
            reason_kind = Some Keeper_internal_error.Accept_no_usable_progress
          | _ -> false);
       Loop.consume_deferred_lane after restored
     | None -> Alcotest.fail "restarted heartbeat lost the deferred suffix");
    (* Dispatch consumed the suffix and runtime.b is running; a restart now,
       before the cycle settles, must still start from runtime.b. *)
    (match
       Loop.deferred_lane_for_assignment ~assignment_id:"lane.restart"
         (Loop.restore_deferred_lane_slot ~lane_now:unchanged_lane ~base_path ~keepers_dir:(workspace_keepers_dir base_path) ~keeper_name:"backend")
     with
     | Some mid_run ->
       Alcotest.(check (list string))
         "restart while the successor runs resumes on it"
         [ "runtime.b"; "runtime.c" ]
         (Keeper_walk_order.deferred_runtime_ids mid_run)
     | None -> Alcotest.fail "restart during the successor's run walked back to runtime.a");
    Loop.settle_deferred_lane after None;
    Alcotest.(check bool)
      "settled suffix is not restored again"
      true
      (Option.is_none
         (Loop.deferred_lane_for_assignment ~assignment_id:"lane.restart"
            (Loop.restore_deferred_lane_slot ~lane_now:unchanged_lane ~base_path ~keepers_dir:(workspace_keepers_dir base_path) ~keeper_name:"backend")));
    Loop.record_deferred_lane after hint;
    let reassigned = Loop.restore_deferred_lane_slot ~lane_now:unchanged_lane ~base_path ~keepers_dir:(workspace_keepers_dir base_path) ~keeper_name:"backend" in
    Alcotest.(check bool)
      "changed assignment gets no suffix"
      true
      (Option.is_none
         (Loop.deferred_lane_for_assignment reassigned ~assignment_id:"lane.other"));
    Alcotest.(check bool)
      "dropped suffix is not restored again"
      true
      (Option.is_none
         (Loop.deferred_lane_for_assignment ~assignment_id:"lane.restart"
            (Loop.restore_deferred_lane_slot ~lane_now:unchanged_lane ~base_path ~keepers_dir:(workspace_keepers_dir base_path) ~keeper_name:"backend"))))
;;

(* The stored suffix keeps the fence, so a restart does not make the suffix a
   reason for a turn. *)
let test_a_restart_keeps_the_fence_of_a_suffix () =
  with_deferred_store (fun base_path ->
    let module Loop = Masc.Keeper_heartbeat_loop.For_testing in
    let restore () =
      Loop.restore_deferred_lane_slot ~lane_now:unchanged_lane ~base_path
        ~keepers_dir:(workspace_keepers_dir base_path) ~keeper_name:"backend"
    in
    Loop.record_deferred_lane (restore ())
      (Keeper_turn_driver.For_testing.make_deferred_runtime_lane
         ~assignment_id:"lane.restart"
         ~failed_runtime_id:"runtime.a"
         ~next_runtime_id:"runtime.b"
         ~later_runtime_ids:[ "runtime.c" ]
         ~failure:(effect_fence "runtime.a"));
    match Loop.deferred_lane_for_assignment (restore ()) ~assignment_id:"lane.restart" with
    | None -> Alcotest.fail "the restart lost the suffix"
    | Some restored ->
      Alcotest.(check (list string)) "the next turn still starts with the untried runtimes"
        [ "runtime.b"; "runtime.c" ]
        (Keeper_walk_order.deferred_runtime_ids restored);
      Alcotest.(check bool) "and still needs a reason of its own" false
        (Keeper_walk_order.deferred_lane_opens_a_turn restored))
;;

(* A cycle that raises after its dispatch consumed the suffix leaves no
   outcome to settle from. The lane settles empty: a restart then walks from
   the head like the in-process next cycle does, instead of resurrecting a
   suffix the live loop never sees. *)
let test_crashing_cycle_settles_no_suffix () =
  with_deferred_store (fun base_path ->
    let module Loop = Masc.Keeper_heartbeat_loop.For_testing in
    let keepers_dir = workspace_keepers_dir base_path in
    let hint =
      Keeper_turn_driver.For_testing.make_deferred_runtime_lane
        ~assignment_id:"lane.restart"
        ~failed_runtime_id:"runtime.a"
        ~next_runtime_id:"runtime.b"
        ~later_runtime_ids:[ "runtime.c" ]
        ~failure:(accept_empty_no_progress_error "runtime.a")
    in
    let slot =
      Loop.restore_deferred_lane_slot
        ~lane_now:unchanged_lane ~base_path ~keepers_dir ~keeper_name:"backend"
    in
    Loop.record_deferred_lane slot hint;
    Loop.consume_deferred_lane slot hint;
    (match
       Loop.run_cycle_and_settle_lane
         ~run:(fun () -> raise (Failure "cycle crashed"))
         ~settle:(Loop.settle_deferred_lane slot)
         ~lane_of_outcome:(fun () -> Alcotest.fail "no outcome on raise")
     with
     | _ -> Alcotest.fail "the crash did not propagate"
     | exception (Failure msg) when String.equal msg "cycle crashed" -> ()
     | exception _ -> Alcotest.fail "the crash propagated as another exception");
    Alcotest.(check bool)
      "a restart after the crash walks from the head"
      true
      (Option.is_none
         (Loop.deferred_lane_for_assignment ~assignment_id:"lane.restart"
            (Loop.restore_deferred_lane_slot
               ~lane_now:unchanged_lane ~base_path ~keepers_dir ~keeper_name:"backend"))))
;;

(* The success path settles the outcome's own hint and returns the outcome. *)
let test_completed_cycle_settles_its_hint () =
  let module Loop = Masc.Keeper_heartbeat_loop.For_testing in
  let settled = ref [] in
  let outcome =
    Loop.run_cycle_and_settle_lane
      ~run:(fun () -> `Done)
      ~settle:(fun lane -> settled := lane :: !settled)
      ~lane_of_outcome:(function `Done -> Some "hint-b")
  in
  Alcotest.(check bool) "outcome is returned" true (outcome = `Done);
  Alcotest.(check (list (option string)))
    "outcome hint is settled"
    [ Some "hint-b" ]
    !settled
;;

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

(* A suffix an operator Keeper's walk recorded may name spare candidates; the
   restart check reads the same walk, so it keeps them. *)
let test_a_restored_suffix_keeps_its_spare_candidates () =
  with_spare_lane (fun () ->
    with_deferred_store (fun base_path ->
      let module Loop = Masc.Keeper_heartbeat_loop.For_testing in
      let keepers_dir = workspace_keepers_dir base_path in
      let restore () =
        Loop.restore_deferred_lane_slot
          ~lane_now:(Loop.current_deferred_lane ~keeper_name:"backend")
          ~base_path ~keepers_dir ~keeper_name:"backend"
      in
      let hint =
        Keeper_turn_driver.For_testing.make_deferred_runtime_lane ~assignment_id:"mine"
          ~failed_runtime_id:"own_b.wide_model" ~next_runtime_id:"spare_c.wide_model"
          ~later_runtime_ids:[] ~failure:(retryable_network_error "own_b failed")
      in
      Loop.record_deferred_lane (restore ()) hint;
      Alcotest.(check (option string)) "the suffix naming a spare candidate survives the restart"
        (Some "spare_c.wide_model")
        (Option.map
           (fun (restored : Keeper_walk_order.deferred_runtime_lane) -> restored.next_runtime_id)
           (Loop.deferred_lane_for_assignment ~assignment_id:"mine" (restore ())))))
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

let access_error_from_http code =
  Agent_core.Provider_failure_attribution.core_error_of_http_error
    ~provider:"candidate-access-fixture"
    (Llm_provider.Http_error.HttpError
       { code; body = Llm_provider.Http_error.Received "candidate access denied"; retry_after_header = None })
;;

(* Exercise the lane with both API and official-client error carriage. Codex
   uses its real boundary projection so a configuration-error regression cannot
   be hidden by constructing the expected core error in the fixture. *)
let candidate_access_errors =
  [ "HTTP 401", access_error_from_http 401
  ; "HTTP 403", access_error_from_http 403
  ; "Claude authentication",
    Agent_core.Error.Provider
      (Llm_provider.Error.AuthError
         { provider = "claude_code"; detail = "login required" })
  ; "Claude authorization",
    Agent_core.Error.Provider
      (Llm_provider.Error.AuthorizationError
         { provider = "claude_code"; detail = "access denied" })
  ; "Codex subscription",
    Masc.Keeper_codex_runtime.For_testing.codex_error_to_core_error ~runtime_id:"first"
      (Runtime_codex_error.Subscription_required "login required")
  ]
;;

let test_candidate_access_denial_reaches_the_next_declared_runtime () =
  List.iter (fun (label, denied) ->
    let attempts = ref [] in
    let result = Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
      ~runtime_id:"access-lane" ~runtime_id_of:Fun.id
      ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
      ~run_attempt:(fun ~idx:_ ~runtime_id _ ->
        attempts := runtime_id :: !attempts;
        attempt_without_effect
          (if runtime_id = "denied" then Error denied else Ok runtime_id) None)
      ["denied"; "available"] in
    (match result with
     | Ok selected -> Alcotest.(check string) "available candidate finishes" "available" selected
     | Error error -> Alcotest.failf "%s stopped the lane: %s" label (Agent_core.Error.to_string error));
    Alcotest.(check (list string)) "walk stays inside declared candidates"
      ["denied"; "available"] (List.rev !attempts)) candidate_access_errors
;;

let test_access_failover_preserves_effect_and_caller_authority () =
  List.iter (fun (_label, denied) ->
    List.iter (fun disposition ->
      let attempts = ref 0 in
      let result = Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
        ~runtime_id:"access-lane" ~runtime_id_of:Fun.id
        ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
        ~run_attempt:(fun ~idx:_ ~runtime_id _ ->
          incr attempts;
          if runtime_id <> "denied" then Alcotest.fail "possible effect was replayed";
          ( Error denied
          , None
          , disposition
          , Masc.Keeper_attempt_dispatch.Dispatched ))
        ["denied"; "available"] in
      Alcotest.(check int) "effect owner attempted once" 1 !attempts;
      match result with
      | Error error ->
        (match Keeper_internal_error.classify_masc_internal_error error with
         | Some (Keeper_internal_error.Provider_attempt_effect_fenced { effect_disposition; _ }) ->
           Alcotest.(check bool) "exact effect disposition preserved" true
             (effect_disposition = disposition)
         | _ -> Alcotest.fail "access error lost the effect fence")
      | Ok _ -> Alcotest.fail "effectful access denial unexpectedly succeeded")
      [Masc.Keeper_provider_attempt_effect.Effect_attempted;
       Masc.Keeper_provider_attempt_effect.Observation_unavailable];
    let attempts = ref 0 in
    let deferred = ref [] in
    let result = Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
      ~allow_retry:(fun ~runtime_id:_ ~attempt:_ _ -> false)
      ~retry_deferral:(collecting_deferral Keeper_lane_walk.Restart_cycle deferred)
      ~runtime_id:"access-lane" ~runtime_id_of:Fun.id
      ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
      ~run_attempt:(fun ~idx:_ ~runtime_id:_ _ ->
        incr attempts; attempt_without_effect (Error denied) None)
      ["denied"; "available"] in
    Alcotest.(check bool) "caller denial remains an error" true (Result.is_error result);
    Alcotest.(check int) "caller denies immediate second attempt" 1 !attempts;
    Alcotest.(check int) "existing deferred retry path retains the successor" 1 (List.length !deferred))
    candidate_access_errors
;;

let test_exhausted_access_errors_rotate_and_deterministic_requests_remain_terminal () =
  (* A request body that is not valid JSON is this binding's [Admission]
     (RFC-one-slot-fault-judgment-for-every-walk.md §3.2 absorbs
     [Json_parse_error] into [Admission]): the refusal
     happened before dispatch, so another declared candidate may accept the
     same input. The walk rotates, matching the exact walk's [Binding
     Admission] advance. The superseded contract that kept Json_parse_error
     terminal (#37631) is retired by the one-closed-judgment RFC. *)
  let unparsed_request =
    Agent_core.Error.Api
      (Agent_core.Retry.InvalidRequest
         { message = "request body is not valid JSON"
         ; reason = Agent_core.Retry.Json_parse_error
         })
  in
  let cases =
    (* Json_parse_error is now Admission: rotates to the next candidate. *)
    (unparsed_request, ["first"; "last"])
    (* HTTP 400 carries no machine-readable reason, so the lane walk advances to
       the next declared candidate (attempt_rejected_should_try_next). *)
    :: (access_error_from_http 400, ["first"; "last"])
    :: (Masc.Keeper_codex_runtime.For_testing.codex_error_to_core_error ~runtime_id:"first"
          (Runtime_codex_error.Invalid_config "bad path"), ["first"])
    :: List.map (fun (_, error) -> error, ["first"; "last"])
         candidate_access_errors
  in
  List.iter (fun (denied, expected) ->
    let attempts = ref [] in
    let result = Keeper_turn_driver.For_testing.attempt_runtime_candidates ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
      ~runtime_id:"access-lane" ~runtime_id_of:Fun.id
      ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
      ~run_attempt:(fun ~idx:_ ~runtime_id _ ->
        attempts := runtime_id :: !attempts; attempt_without_effect (Error denied) None)
      ["first"; "last"] in
    Alcotest.(check (list string)) "no candidate beyond the declared suffix"
      expected (List.rev !attempts);
    match result with
    | Error error -> Alcotest.(check string) "original terminal diagnostic retained"
        (Agent_core.Error.to_string denied) (Agent_core.Error.to_string error)
    | Ok _ -> Alcotest.fail "exhausted lane unexpectedly succeeded") cases
;;


(* The pipeline answers a request it refused to send with [Attempt_rejected].
   Only when no request of the attempt was serialized for sending did no
   provider see it; a refusal after an earlier request went out, and every
   provider answer, stay dispatched. *)
let test_a_pipeline_refusal_is_not_a_dispatched_attempt () =
  let dispatch = Keeper_turn_driver.For_testing.provider_attempt_dispatch in
  let pipeline_refusal =
    Agent_core.Error.Api
      (Llm_provider.Retry.InvalidRequest
         { message = "output reservation unknown"
         ; reason = Llm_provider.Retry.Attempt_rejected
         })
  in
  let provider_refusal =
    Agent_core.Error.Api
      (Llm_provider.Retry.InvalidRequest
         { message = "bad parameter"
         ; reason = Llm_provider.Retry.Unknown_invalid_request
         })
  in
  Alcotest.check dispatch_disposition "refused before any request went out"
    Masc.Keeper_attempt_dispatch.Rejected_before_dispatch
    (dispatch ~request_serialized:false (Error pipeline_refusal));
  Alcotest.check dispatch_disposition "refused after an earlier request went out"
    Masc.Keeper_attempt_dispatch.Dispatched
    (dispatch ~request_serialized:true (Error pipeline_refusal));
  Alcotest.check dispatch_disposition "a provider's refusal"
    Masc.Keeper_attempt_dispatch.Dispatched
    (dispatch ~request_serialized:true (Error provider_refusal));
  Alcotest.check dispatch_disposition "a network failure after sending"
    Masc.Keeper_attempt_dispatch.Dispatched
    (dispatch ~request_serialized:true (Error (retryable_network_error "reset")));
  let window_counted_locally =
    Agent_core.Error.Api
      (Llm_provider.Retry.ContextOverflow { message = "window"; limit = None })
  in
  Alcotest.check dispatch_disposition "a window the pipeline counted before sending"
    Masc.Keeper_attempt_dispatch.Rejected_before_dispatch
    (dispatch ~request_serialized:false (Error window_counted_locally));
  Alcotest.check dispatch_disposition "the same window refused by the provider"
    Masc.Keeper_attempt_dispatch.Dispatched
    (dispatch ~request_serialized:true (Error window_counted_locally));
  Alcotest.check dispatch_disposition "no declared context limit"
    Masc.Keeper_attempt_dispatch.Rejected_before_dispatch
    (dispatch ~request_serialized:false
       (Error
          (Agent_core.Error.Config
             (Agent_core.Error.InvalidConfig { field = "max_context"; detail = "none" }))));
  Alcotest.check dispatch_disposition "a transport failure with no request serialized"
    Masc.Keeper_attempt_dispatch.Dispatched
    (dispatch ~request_serialized:false (Error (retryable_network_error "count")));
  let unreadable_media =
    Agent_core.Error.Media
      (Agent_core.History.Missing_bytes (Agent_core.History.stored_of_raw "absent"))
  in
  Alcotest.check dispatch_disposition "history media the store could not read"
    Masc.Keeper_attempt_dispatch.Rejected_before_dispatch
    (dispatch ~request_serialized:false (Error unreadable_media));
  Alcotest.check dispatch_disposition "a media failure after a request went out"
    Masc.Keeper_attempt_dispatch.Dispatched
    (dispatch ~request_serialized:true (Error unreadable_media))
;;

let test_model_retry_requires_same_endpoint () =
  let module Config = Llm_provider.Provider_config in
  let current =
    Config.make ~kind:OpenAI_compat ~provider_id:"primary"
      ~api_key:"" ~base_url:"http://127.0.0.1:1"
      ~request_path:"/v1/chat/completions" ~model_id:"first" ()
  in
  let matches = Keeper_turn_driver.For_testing.model_retry_same_endpoint ~current in
  Alcotest.(check bool) "next model at the same endpoint" true
    (matches { current with model_id = "next" });
  Alcotest.(check bool) "different protocol" false
    (matches { current with kind = Config.Anthropic });
  Alcotest.(check bool) "different base URL" false
    (matches { current with base_url = "http://127.0.0.1:2" });
  Alcotest.(check bool) "different request path" false
    (matches { current with request_path = "/v1/responses" })

let test_model_retry_uses_eligible_runtime ~refuse_retry () =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  Masc_test_deps.init_eio_clock ~sw env;
  let module Core = Agent_core in
  let module Checkpoints = Masc.Keeper_turn_checkpoint in
  let module Journal = Runtime_agent_execution_runtime in
  Fs_compat.set_fs env#fs;
  (match Journal.initialize ~sw ~domain_mgr:env#domain_mgr ~domain_count:1 with
   | Ok () -> ()
   | Error error -> Alcotest.fail (Journal.initialization_error_to_string error));
  let root = Filename.temp_file "keeper-model-retry-" "" in
  Sys.remove root;
  Unix.mkdir root 0o700;
  Eio.Switch.on_release sw (fun () -> Eio.Path.rmtree Eio.Path.(env#fs / root));
  let requests = ref [] in
  let sse = Cohttp.Header.of_list [ "content-type", "text/event-stream" ] in
  let tool_round index =
    Printf.sprintf {|data: {"id":"tool-round","model":"test","choices":[{"index":0,"delta":{"role":"assistant","tool_calls":[{"index":0,"id":"call_%d","type":"function","function":{"name":"lookup","arguments":"{}"}}]},"finish_reason":null}]}

data: {"id":"tool-round","model":"test","choices":[{"index":0,"delta":{},"finish_reason":"tool_calls"}]}

data: [DONE]

|} index
  in
  let handler _connection _request body =
    let body = Eio.Buf_read.(of_flow ~max_size:1_000_000 body |> take_all) in
    requests := body :: !requests;
    if refuse_retry && List.length !requests = 4 then
      Cohttp_eio.Server.respond_string ~status:`Too_many_requests
        ~headers:(Cohttp.Header.of_list ["content-type", "application/json"; "retry-after", "137"])
        ~body:{|{"error":{"type":"rate_limit_error","message":"throttled"}}|} ()
    else
    let response =
      match List.length !requests with
      | (1 | 4) as index -> tool_round index
      | 2 | 3 ->
        Eio.Time.sleep env#clock 1.;
        ""
      | _ ->
        {|data: {"id":"completed","model":"test-next","choices":[{"index":0,"delta":{"role":"assistant","content":"recovered"},"finish_reason":null}]}

data: {"id":"completed","model":"test-next","choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}

data: [DONE]

|}
    in
    Cohttp_eio.Server.respond_string ~status:`OK ~headers:sse ~body:response ()
  in
  let listener = Eio.Net.listen env#net ~sw ~backlog:8 ~reuse_addr:true
      (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0)) in
  let port = match Eio.Net.listening_addr listener with
    | `Tcp (_, port) -> port
    | `Unix _ -> Alcotest.fail "expected TCP listener"
  in
  Eio.Fiber.fork_daemon ~sw (fun () ->
    Cohttp_eio.Server.run listener (Cohttp_eio.Server.make ~callback:handler ())
      ~on_error:(fun _ -> ()));
  let toml = Printf.sprintf {|
[runtime]
default = "main"

[providers.primary]
display-name = "Loopback Provider"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:%d"
max-concurrent = 1

[providers.other]
display-name = "Other Loopback Provider"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:%d"
request-path = "/other/chat/completions"
max-concurrent = 1

[runtime.orders.main]
steps = [{ service = "primary", model = "test-model" }]

[runtime.orders.retry_lane]
steps = [
  { service = "primary", model = "test-model" },
  { service = "other", model = "test-other" },
  { service = "primary", model = "test-without-tools" },
  { service = "primary", model = "test-next" },
]

[runtime.services.primary.models.test-model]
max-context = 200000
tools-support = true
streaming = true

[runtime.services.primary.models.test-without-tools]
max-context = 200000
tools-support = false
streaming = true

[runtime.services.primary.models.test-next]
max-context = 200000
tools-support = true
streaming = true

[runtime.services.other.models.test-other]
max-context = 200000
tools-support = true
streaming = true
|} port port in
  let catalog = {|
[[providers]]
id = "primary"
kind = "openai_compat"
base_url = "http://127.0.0.1:9"
request_path = "/v1/chat/completions"
auth = "none"
capabilities_base = "openai_chat"

[[models]]
model_id = "test-model"
provider_name = "primary"
base = "openai_chat"
max_context_tokens = 200000
max_output_tokens = 4096
supports_native_streaming = true
supports_tools = true

[[models]]
model_id = "test-without-tools"
provider_name = "primary"
base = "openai_chat"
max_context_tokens = 200000
max_output_tokens = 4096
supports_native_streaming = true
supports_tools = false

[[models]]
model_id = "test-other"
provider_name = "other"
base = "openai_chat"
max_context_tokens = 200000
max_output_tokens = 4096
supports_native_streaming = true
supports_tools = true

[[models]]
model_id = "test-next"
provider_name = "primary"
base = "openai_chat"
max_context_tokens = 200000
max_output_tokens = 4096
supports_native_streaming = true
supports_tools = true
recommended_temperature = 1.0
|} in
  let reset_timeouts = Masc.Keeper_runtime_resolved.reset_for_tests in
  with_model_catalog_content catalog (fun () ->
  Fun.protect ~finally:reset_timeouts (fun () ->
  with_env "MASC_KEEPER_FIRST_EVENT_TIMEOUT_SEC" "0.25" (fun () ->
  with_runtime_config toml (fun () ->
    reset_timeouts ();
    Alcotest.(check bool) "other provider is installed in the runtime registry" true
      (Option.is_some (Runtime.get_runtime_by_id "other.test-other"));
    let primary = Option.get (Runtime.get_runtime_by_id "primary.test-model") in
    let next = Option.get (Runtime.get_runtime_by_id "primary.test-next") in
    Alcotest.(check bool) "same provider and quota scope" true
      (Keeper_turn_driver.For_testing.model_retry_same_account primary next);
    let distinct_quota =
      { next with quota_scope = Runtime_quota_window.scope_of_credential ~provider_id:"other" None }
    in
    Alcotest.(check bool) "same provider with a different quota scope" false
      (Keeper_turn_driver.For_testing.model_retry_same_account primary distinct_quota);
    let next_config = match next.execution with
      | Runtime_execution.Agent_core sealed -> Masc_test_deps.api_config sealed
      | _ -> Alcotest.fail "expected a direct HTTP runtime"
    in
    let account = Authz_types.Provider_account_id.of_string "retry-other-account" |> Result.get_ok in
    let distinct_account =
      { next with execution = Runtime_execution.Agent_core
          (Runtime_account_access.seal_person_api ~provider_account_id:account next_config) }
    in
    Alcotest.(check bool) "same provider and quota scope with a different account ID" false
      (Keeper_turn_driver.For_testing.model_retry_same_account primary distinct_account);
    let admitted = Keeper_turn_driver.For_testing.model_retry_candidate_admitted
        ~tool_requirement:Masc.Keeper_required_tools.Required in
    Alcotest.(check bool) "eligible candidate passes credential and tool admission" true
      (admitted next next_config);
    Alcotest.(check bool) "credential admission unavailable" false
      (admitted { next with credential_admission = None } next_config);
    let session_id = "keeper-model-retry" in
    let wire_owners = ref [] in
    let failed_owners = ref [] in
    let journal_owners = ref [] in
    let response_owners = ref [] in
    let trace_id = Keeper_id.Trace_id.of_string session_id |> Result.get_ok in
    let turn_ref = Ids.Turn_ref.make ~trace_id:session_id ~absolute_turn:1 in
    let place : Masc.Keeper_turn_log_recorder.place =
      { keepers_dir = root; base_path = root; keeper_name = session_id
      ; session_dir = Filename.concat root "session"; session_id }
    in
    let tool_calls = ref 0 in
    let tool = Core.Tool.create ~name:"lookup" ~description:"Read a value" ~parameters:[]
        (fun _ ->
          incr tool_calls;
          Ok { Core.Types.content = "saved-tool-value"; content_blocks = None; _meta = None })
    in
    let result = Masc.Keeper_turn_log_turn.around ~place ~turn_ref ~runtime:primary.id
        ~task:Masc.Keeper_turn_log.No_task ~stimuli:[] ~succeeded:Result.is_ok
        (fun turn_log ->
          let checkpoints =
            Checkpoints.create ~base_path:root ~keeper_name:session_id ~session_dir:place.session_dir
              ~trace_id ~turn_id:1 ~turn_log ~source:Checkpoints.Native_continuation
              ~history:(Masc.Keeper_turn_history.Full (checkpoint_with_session_id session_id))
              ~working_context:None ()
          in
          Keeper_turn_driver.run_named ~input_source:(Masc.Keeper_request_source.Keeper_history { trace_id = session_id })
            ~raw_trace:None ~walk_owner:Keeper_walk_owner.One_shot_walk
            ~keeper_name:session_id ~keeper_turn_ref:turn_ref ~runtime_id:"retry_lane"
            ~base_path:root ~media_store:(Core.History.Memory_store.create ())
            ~goal:"Read a value" ~system_prompt:"Use lookup to read values."
            ~agent_core_tools:[tool] ~on_event:(fun _ -> ())
            ~on_runtime_attempt_error:(fun ~runtime_id ~attempt:_ ~dispatch:_ _ ->
              failed_owners := runtime_id :: !failed_owners)
            ~on_request_wire_observation:(fun ~runtime_id ~body_bytes:_ ~serialized:_ ~projected_messages:_ ->
              wire_owners := runtime_id :: !wire_owners)
            ~on_request_observation:(fun (observation : Request_observation.t) ->
              journal_owners := observation.runtime_profile :: !journal_owners)
            ~on_response_observed_model_input:(fun (observation : Turn_record.response_observed_model_input) ->
              response_owners := observation.runtime_profile :: !response_owners)
            ~checkpoint_sink:(Checkpoints.sink checkpoints)
            ~checkpoint_progress:(Checkpoints.progress checkpoints)
            ~saved_tool_boundary_is_current:(Checkpoints.saved_tool_boundary_is_current checkpoints)
            ~sw ~net:env#net ())
    in
    let models = List.rev_map (fun body ->
      Yojson.Safe.from_string body |> Yojson.Safe.Util.member "model" |> Yojson.Safe.Util.to_string)
        !requests in
    List.iter (fun body ->
      let json = Yojson.Safe.from_string body in
      let field name = Yojson.Safe.Util.member name json in
      Alcotest.(check (option (float 1e-9))) "each model is sent its own temperature"
        (if field "model" = `String "test-next" then Some 1.0 else None)
        (Yojson.Safe.Util.to_number_option (field "temperature")))
      !requests;
    let sent = ["test-model"; "test-model"; "test-model"; "test-next"] in
    let owners = [primary.id; primary.id; primary.id; next.id] in
    Alcotest.(check (list string)) "invocation journal retains the original owner"
      [primary.id] !journal_owners;
    if refuse_retry then (
      Alcotest.(check bool) "the final model refused the request" true (Result.is_error result);
      Alcotest.(check (list string)) "no other replay after the saved tool" sent models;
      Alcotest.(check int) "saved tool ran once" 1 !tool_calls;
      Alcotest.(check (list string)) "wire owners" owners (List.rev !wire_owners);
      Alcotest.(check (list string)) "refusal owner" [next.id] !failed_owners;
      let wait runtime_id =
        Option.bind (observed_candidate runtime_id) (fun observation ->
          Option.bind observation.Runtime_candidate_backpressure.rate_limit
            (fun (Runtime_candidate_backpressure.Unknown_scope_rate_limit { retry_after; _ }) ->
              retry_after))
      in
      Alcotest.(check (option (float 0.))) "primary did not issue the 429" None (wait primary.id);
      Alcotest.(check (option (float 0.))) "retry owns its stated wait" (Some 137.) (wait next.id))
    else (
      (match result with
       | Error error -> Alcotest.fail (Core.Error.to_string error)
       | Ok selected ->
         Alcotest.(check string) "response attributed to the eligible runtime"
           next.id selected.selected_runtime_id);
      Alcotest.(check int) "only the two distinct tool calls ran" 2 !tool_calls;
      Alcotest.(check (option string)) "last response belongs to the alternate"
        (Some next.id) (List.nth_opt !response_owners 0);
      Alcotest.(check (list string)) "retry, eligible candidate, and next round"
        (sent @ ["test-next"]) models;
      Alcotest.(check (list string)) "subsequent round stays on the selected model"
        (owners @ [next.id]) (List.rev !wire_owners))))))
;;

(* #58097: both lanes with a continuation (heartbeat [Restart_cycle] and
   message operations [Resume_operation_checkpoint]) roll over once a
   provider-reported request count exceeds the active binding's declared input
   limit; only a run with no lane continuation ([None]) runs to size refusal. *)
let test_past_input_limit_of_deferral () =
  let operation_id =
    match Keeper_operation_id.of_string "kmsg-rollover-policy" with
    | Ok id -> id
    | Error detail -> Alcotest.fail detail
  in
  let check_policy label expected deferral =
    let actual = Keeper_turn_driver.For_testing.past_input_limit_of_deferral deferral in
    match expected, actual with
    | Keeper_turn_input_limit.Rolls_over, Keeper_turn_input_limit.Rolls_over
    | Keeper_turn_input_limit.Runs_to_size_refusal, Keeper_turn_input_limit.Runs_to_size_refusal -> ()
    | Keeper_turn_input_limit.Rolls_over, Keeper_turn_input_limit.Runs_to_size_refusal ->
      Alcotest.failf "%s: expected Rolls_over, got Runs_to_size_refusal" label
    | Keeper_turn_input_limit.Runs_to_size_refusal, Keeper_turn_input_limit.Rolls_over ->
      Alcotest.failf "%s: expected Runs_to_size_refusal, got Rolls_over" label
  in
  check_policy "heartbeat lane rolls over" Keeper_turn_input_limit.Rolls_over
    (Some { Keeper_lane_walk.continuation = Keeper_lane_walk.Restart_cycle; on_deferred = ignore });
  check_policy "message op (admitted input) rolls over" Keeper_turn_input_limit.Rolls_over
    (Some { Keeper_lane_walk.continuation = resume_chat_operation; on_deferred = ignore });
  check_policy "message op (runtime retry) rolls over" Keeper_turn_input_limit.Rolls_over
    (Some
       { Keeper_lane_walk.continuation =
           Keeper_lane_walk.Resume_operation_checkpoint
             { operation_id; start = Keeper_lane_walk.From_runtime_retry }
       ; on_deferred = ignore
       });
  check_policy "message op (other continuation) rolls over" Keeper_turn_input_limit.Rolls_over
    (Some
       { Keeper_lane_walk.continuation =
           Keeper_lane_walk.Resume_operation_checkpoint
             { operation_id; start = Keeper_lane_walk.From_other_continuation }
       ; on_deferred = ignore
       });
  check_policy "run without lane continuation runs to size refusal"
    Keeper_turn_input_limit.Runs_to_size_refusal None
;;

type non_rejecting_step =
  | Non_rejecting_tool_call of int option
  | Non_rejecting_final of int option * string

let turn_context_hooks () =
  let injected = ref false in
  { Agent_core.Hooks.empty with
    before_turn_params =
      Some
        (function
          | Agent_core.Hooks.BeforeTurnParams { current_params; _ } ->
            if !injected
            then Agent_core.Hooks.Continue
            else (
              injected := true;
              Agent_core.Hooks.AdjustParams
                { current_params with extra_system_context = Some "turn context" })
          | Agent_core.Hooks.BeforeTurn _
          | Agent_core.Hooks.AfterTurn _
          | Agent_core.Hooks.AfterRestoredTurn _
          | Agent_core.Hooks.PreToolUse _
          | Agent_core.Hooks.PostToolUse _
          | Agent_core.Hooks.PostToolUseFailure _
          | Agent_core.Hooks.OnStop _
          | Agent_core.Hooks.OnError _
          | Agent_core.Hooks.OnToolError _ -> Agent_core.Hooks.Continue)
  }
;;

let make_rollover_lookup_tool tool_calls =
  Agent_core.Tool.create ~name:"lookup" ~description:"Read a value" ~parameters:[]
    (fun _ ->
       incr tool_calls;
       Ok { Agent_core.Types.content = "saved-tool-value"; content_blocks = None; _meta = None })
;;

let with_non_rejecting_400k_provider f =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  Masc_test_deps.init_eio_clock ~sw env;
  Eio_context.with_test_env ~sw ~net:env#net ~clock:env#clock
    ~mono_clock:env#mono_clock @@ fun () ->
  Fs_compat.set_fs env#fs;
  Eio.Switch.on_release sw Fs_compat.clear_fs;
  Masc.Keeper_model_input_ledger.Table.For_testing.reset ();
  Eio.Switch.on_release sw (fun () ->
    Masc.Keeper_model_input_ledger.Table.For_testing.reset ());
  let root = Filename.temp_file "keeper-msg-limit-rollover-" "" in
  Sys.remove root;
  Unix.mkdir root 0o700;
  Eio.Switch.on_release sw (fun () -> Eio.Path.rmtree Eio.Path.(env#fs / root));
  let requests = ref [] in
  let steps : non_rejecting_step list ref = ref [] in
  let call_seq = ref 0 in
  let json_headers = Cohttp.Header.of_list [ "content-type", "application/json" ] in
  let usage = function
    | None -> []
    | Some count ->
      [ ( "usage"
        , `Assoc
            [ "prompt_tokens", `Int count
            ; "completion_tokens", `Int 1
            ; "total_tokens", `Int (count + 1)
            ] )
      ]
  in
  let response_body ~index ~message ~finish_reason count =
    `Assoc
      ([ "id", `String (Printf.sprintf "glm-400k-resp-%d" index)
       ; "object", `String "chat.completion"
       ; "created", `Int 0
       ; "model", `String "glm-400k"
       ; ( "choices"
         , `List
             [ `Assoc
                 [ "index", `Int 0
                 ; "message", message
                 ; "finish_reason", `String finish_reason
                 ] ] )
       ]
       @ usage count)
    |> Yojson.Safe.to_string
  in
  let tool_call_message index =
    `Assoc
      [ "role", `String "assistant"
      ; "content", `Null
      ; ( "tool_calls"
        , `List
            [ `Assoc
                [ "id", `String (Printf.sprintf "glm-call-%d" index)
                ; "type", `String "function"
                ; ( "function"
                  , `Assoc [ "name", `String "lookup"; "arguments", `String "{}" ] )
                ] ] )
      ]
  in
  let handler _connection _request body =
    let body = Eio.Buf_read.(of_flow ~max_size:1_000_000 body |> take_all) in
    requests := body :: !requests;
    let index = !call_seq in
    incr call_seq;
    let step =
      match !steps with
      | head :: tail ->
        steps := tail;
        head
      | [] -> Non_rejecting_final (Some 1, "unexpected extra call")
    in
    let payload =
      match step with
      | Non_rejecting_tool_call count ->
        response_body ~index ~message:(tool_call_message index)
          ~finish_reason:"tool_calls" count
      | Non_rejecting_final (count, text) ->
        response_body ~index
          ~message:(`Assoc [ "role", `String "assistant"; "content", `String text ])
          ~finish_reason:"stop" count
    in
    Cohttp_eio.Server.respond_string ~status:`OK ~headers:json_headers ~body:payload ()
  in
  let listener =
    Eio.Net.listen env#net ~sw ~backlog:8 ~reuse_addr:true
      (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0))
  in
  let port =
    match Eio.Net.listening_addr listener with
    | `Tcp (_, port) -> port
    | `Unix _ -> Alcotest.fail "expected TCP listener"
  in
  Eio.Fiber.fork_daemon ~sw (fun () ->
    Cohttp_eio.Server.run listener (Cohttp_eio.Server.make ~callback:handler ())
      ~on_error:(fun _ -> ()));
  let toml =
    Printf.sprintf
      {|
[runtime]
default = "main"

[providers.glm]
display-name = "Loopback Non-Rejecting Provider"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:%d"
max-concurrent = 1

[runtime.orders.main]
steps = [{ service = "glm", model = "glm-400k" }]

[runtime.orders.glm_lane]
steps = [{ service = "glm", model = "glm-400k" }]

[runtime.services.glm.models.glm-400k]
max-context = 400000
tools-support = true
streaming = false
|}
      port
  in
  let catalog =
    {|
[[models]]
model_id = "glm-400k"
provider_name = "glm"
base = "openai_chat"
max_context_tokens = 400000
max_output_tokens = 4096
supports_native_streaming = false
supports_tools = true
|}
  in
  let reset_timeouts = Masc.Keeper_runtime_resolved.reset_for_tests in
  with_model_catalog_content catalog (fun () ->
    Fun.protect ~finally:reset_timeouts (fun () ->
      with_runtime_config toml (fun () ->
        reset_timeouts ();
        f ~sw ~net:env#net ~root ~requests ~steps)))
;;

(* #58097: a message operation hitting a provider that accepts >400k tokens
   without rejecting by size (442,312 > 400,000) must stop at the tool
   boundary with zero subsequent over-limit requests in the same turn, close
   its checkpoint leaving the unread last round open, and shrink its carried
   window on the continuation turn to deliver the final answer intact. *)
let test_message_op_rolls_over_and_continues_on_non_rejecting_provider () =
  with_non_rejecting_400k_provider (fun ~sw ~net ~root ~requests ~steps ->
    let module Checkpoints = Masc.Keeper_turn_checkpoint in
    let session_id = "keeper-msg-limit-rollover" in
    let workspace = Masc.Workspace.default_config root in
    let keepers_dir = Masc.Workspace.keepers_runtime_dir workspace in
    Fs_compat.mkdir_p keepers_dir;
    let trace_id =
      match Keeper_id.Trace_id.of_string session_id with
      | Ok id -> id
      | Error detail -> Alcotest.fail detail
    in
    let place : Masc.Keeper_turn_log_recorder.place =
      { keepers_dir
      ; base_path = root
      ; keeper_name = session_id
      ; session_dir = Filename.concat root "session"
      ; session_id
      }
    in
    let prior_checkpoint =
      { (checkpoint_with_session_id session_id) with
        messages =
          [ message ~role:Agent_core.Types.User [ Agent_core.Types.Text "earlier turn" ]
          ; message ~role:Agent_core.Types.Assistant [ Agent_core.Types.Text "earlier answer" ]
          ]
      }
    in
    let tool_calls = ref 0 in
    let tool = make_rollover_lookup_tool tool_calls in
    let turn1_window : Runtime_model_input_tail_window.window_observation option ref =
      ref None
    in
    steps :=
      [ Non_rejecting_tool_call (Some 442_312)
      ; Non_rejecting_tool_call (Some 455_000)
      ; Non_rejecting_final (Some 460_000, "should never be sent in turn 1")
      ];
    let ckpt1 =
      let turn1_ref = Ids.Turn_ref.make ~trace_id:session_id ~absolute_turn:1 in
      Masc.Keeper_turn_log_turn.around ~place ~turn_ref:turn1_ref ~runtime:"glm.glm-400k"
        ~task:Masc.Keeper_turn_log.No_task ~stimuli:[] ~succeeded:(fun _ -> true)
        (fun turn_log ->
           let checkpoints =
             Checkpoints.create ~base_path:root ~keeper_name:session_id
               ~session_dir:place.session_dir ~trace_id ~turn_id:1 ~turn_log
               ~source:Checkpoints.Native_continuation
               ~history:(Masc.Keeper_turn_history.Full prior_checkpoint)
               ~working_context:None ()
           in
           let result =
             Keeper_turn_driver.run_named
               ~input_source:(Masc.Keeper_request_source.Keeper_history { trace_id = session_id })
               ~raw_trace:None
               ~walk_owner:Keeper_walk_owner.One_shot_walk
               ~keeper_name:session_id
               ~keeper_turn_ref:turn1_ref
               ~runtime_id:"glm_lane"
               ~base_path:root
               ~media_store:(Agent_core.History.Memory_store.create ())
               ~goal:"please run lookup"
               ~system_prompt:"Use lookup to read values."
               ~agent_core_tools:[ tool ]
               ~initial_messages:prior_checkpoint.messages
               ~agent_core_checkpoint:prior_checkpoint
               ~hooks:(turn_context_hooks ())
               ~checkpoint_sink:(Checkpoints.sink checkpoints)
               ~checkpoint_progress:(Checkpoints.progress checkpoints)
               ~cooperative_yield_probe:(fun _ -> Ok Runtime_agent.Continue)
               ~runtime_retry_deferral:
                 { Keeper_lane_walk.continuation = resume_chat_operation; on_deferred = ignore }
               ~on_model_input_window_observation:(fun ~measurement:_ obs ->
                 turn1_window := Some obs)
               ~sw ~net ()
           in
           match result with
           | Error error -> Alcotest.fail (Agent_core.Error.to_string error)
           | Ok selected ->
             (match selected.Keeper_turn_driver.run_result.stop_reason with
              | Runtime_agent.Rolled_over { peak_tokens; input_limit; _ } ->
                Alcotest.(check int) "turn 1 peak tokens" 442_312 peak_tokens;
                Alcotest.(check int) "turn 1 declared input limit" 400_000 input_limit
              | Runtime_agent.Completed _
              | Runtime_agent.Yielded_to_durable_stimulus _
              | Runtime_agent.InputRequired _ ->
                Alcotest.failf "expected Rolled_over, got %s"
                  (Masc.Keeper_execution_receipt_types.stop_reason_to_string
                     selected.Keeper_turn_driver.run_result.stop_reason));
             Alcotest.(check bool) "Rolled_over classifies as Continuation_checkpoint" true
               (Masc.Keeper_turn_outcome.equal
                  (Masc.Keeper_turn_outcome.of_result_surface ~response_text:""
                     selected.Keeper_turn_driver.run_result.stop_reason)
                  Masc.Keeper_turn_outcome.Continuation_checkpoint);
             Alcotest.(check int) "zero subsequent over-limit requests in turn 1" 1
               (List.length !requests);
             Alcotest.(check int) "tool ran once before rollover" 1 !tool_calls;
             (match !turn1_window with
              | Some
                  { Runtime_model_input_tail_window.transmitted_atoms = 3
                  ; model_input_front = Model_input_front.Stored.From_first_atom _
                  } -> ()
              | Some _ | None ->
                Alcotest.fail "turn 1 expected full 3-atom history from first atom");
             let ckpt =
               match selected.Keeper_turn_driver.run_result.checkpoint with
               | Some ckpt -> ckpt
               | None -> Alcotest.fail "turn 1 rollover must retain checkpoint"
             in
             (match
                Checkpoints.save_closing checkpoints
                  (Checkpoints.closing_of_stop_reason selected.Keeper_turn_driver.run_result.stop_reason)
                  ckpt
              with
              | Ok (Masc.Keeper_checkpoint_store.Saved _) ->
                Masc.Keeper_turn_log_turn.note_closing_save turn_log
                  Masc.Keeper_turn_log_turn.Saved_leaving_last_round_open
              | Ok (Masc.Keeper_checkpoint_store.Stale_noop _) ->
                Alcotest.fail "closing rollover checkpoint unexpectedly stale"
              | Error detail -> Alcotest.fail detail);
             ckpt)
    in
    requests := [];
    steps := [ Non_rejecting_final (Some 120_000, "completed after rollover") ];
    let turn2_window : Runtime_model_input_tail_window.window_observation option ref =
      ref None
    in
    let turn2_ref = Ids.Turn_ref.make ~trace_id:session_id ~absolute_turn:2 in
    let result2 =
      Keeper_turn_driver.run_named
        ~input_source:(Masc.Keeper_request_source.Keeper_history { trace_id = session_id })
        ~raw_trace:None
        ~walk_owner:Keeper_walk_owner.One_shot_walk
        ~keeper_name:session_id
        ~keeper_turn_ref:turn2_ref
        ~runtime_id:"glm_lane"
        ~base_path:root
        ~media_store:(Agent_core.History.Memory_store.create ())
        ~goal:"please run lookup"
        ~system_prompt:"Use lookup to read values."
        ~agent_core_tools:[ tool ]
        ~initial_messages:ckpt1.messages
        ~agent_core_checkpoint:ckpt1
        ~continue_from_checkpoint:true
        ~hooks:(turn_context_hooks ())
        ~cooperative_yield_probe:(fun _ -> Ok Runtime_agent.Continue)
        ~runtime_retry_deferral:
          { Keeper_lane_walk.continuation = resume_chat_operation; on_deferred = ignore }
        ~on_model_input_window_observation:(fun ~measurement:_ obs ->
          turn2_window := Some obs)
        ~sw ~net ()
    in
    match result2 with
    | Error error -> Alcotest.fail (Agent_core.Error.to_string error)
    | Ok selected2 ->
      (match selected2.Keeper_turn_driver.run_result.stop_reason with
       | Runtime_agent.Completed _ -> ()
       | Runtime_agent.Rolled_over _
       | Runtime_agent.Yielded_to_durable_stimulus _
       | Runtime_agent.InputRequired _ ->
         Alcotest.failf "expected Completed on turn 2, got %s"
           (Masc.Keeper_execution_receipt_types.stop_reason_to_string
              selected2.Keeper_turn_driver.run_result.stop_reason));
      Alcotest.(check string) "turn 2 final answer" "completed after rollover"
        (Llm_provider.Types.text_of_content selected2.Keeper_turn_driver.run_result.response.content);
      Alcotest.(check int) "turn 2 sent one shrunk request" 1 (List.length !requests);
      (match !turn2_window with
       | Some
           { Runtime_model_input_tail_window.transmitted_atoms = 1
           ; model_input_front = Model_input_front.Stored.At_atom { message = 3; digest = _ }
           } -> ()
       | Some _ | None ->
         Alcotest.fail "turn 2 must shrink carried window to the single unread round at msg 3");
      Alcotest.(check bool) "turn 2 keeps the unread tool result verbatim" true
        (contains ~needle:"saved-tool-value" (List.hd !requests)))
;;

(* #58097: message op crossing 400k mid-turn (380k -> 401,120) sends zero
   subsequent over-limit requests; heartbeat rollover is preserved; runs with
   no lane continuation still run to size refusal; unreported usage invents no
   counts. *)
let test_message_op_mid_turn_crossing_and_lane_policies () =
  with_non_rejecting_400k_provider (fun ~sw ~net ~root ~requests ~steps ->
    let run_case ~keeper_name ?runtime_retry_deferral case_steps =
      requests := [];
      steps := case_steps;
      let tool_calls = ref 0 in
      let tool = make_rollover_lookup_tool tool_calls in
      let result =
        Keeper_turn_driver.run_named
          ~input_source:(Masc.Keeper_request_source.Keeper_history { trace_id = keeper_name })
          ~raw_trace:None
          ~walk_owner:Keeper_walk_owner.One_shot_walk
          ~keeper_name
          ~runtime_id:"glm_lane"
          ~base_path:root
          ~media_store:(Agent_core.History.Memory_store.create ())
          ~goal:"run lookup"
          ~system_prompt:"Use lookup to read values."
          ~agent_core_tools:[ tool ]
          ~hooks:(turn_context_hooks ())
          ~cooperative_yield_probe:(fun _ -> Ok Runtime_agent.Continue)
          ?runtime_retry_deferral
          ~sw ~net ()
      in
      result, List.length !requests, !tool_calls
    in
    let msg_deferral =
      { Keeper_lane_walk.continuation = resume_chat_operation; on_deferred = ignore }
    in
    let hb_deferral =
      { Keeper_lane_walk.continuation = Keeper_lane_walk.Restart_cycle; on_deferred = ignore }
    in
    (match
       run_case ~keeper_name:"msg-op-mid-turn" ~runtime_retry_deferral:msg_deferral
         [ Non_rejecting_tool_call (Some 380_000)
         ; Non_rejecting_tool_call (Some 401_120)
         ; Non_rejecting_tool_call (Some 415_000)
         ]
     with
     | Ok { Keeper_turn_driver.run_result = { stop_reason = Runtime_agent.Rolled_over { peak_tokens; input_limit; _ }; _ }; _ }
     , call_count
     , tools_ran ->
       Alcotest.(check int) "mid-turn crossing stops with zero extra calls" 2 call_count;
       Alcotest.(check int) "mid-turn crossing keeps both tool results" 2 tools_ran;
       Alcotest.(check int) "mid-turn crossing peak" 401_120 peak_tokens;
       Alcotest.(check int) "mid-turn crossing limit" 400_000 input_limit
     | Ok _, _, _ | Error _, _, _ ->
       Alcotest.fail "mid-turn crossing inside message operation must roll over");
    (match
       run_case ~keeper_name:"hb-rollover-preserved" ~runtime_retry_deferral:hb_deferral
         [ Non_rejecting_tool_call (Some 442_312)
         ; Non_rejecting_tool_call (Some 450_000)
         ]
     with
     | Ok { Keeper_turn_driver.run_result = { stop_reason = Runtime_agent.Rolled_over { peak_tokens = 442_312; input_limit = 400_000; _ }; _ }; _ }
     , call_count
     , _ ->
       Alcotest.(check int) "heartbeat rollover preserved" 1 call_count
     | Ok _, _, _ | Error _, _, _ ->
       Alcotest.fail "heartbeat rollover must remain preserved");
    (match
       run_case ~keeper_name:"no-lane-continuation"
         [ Non_rejecting_tool_call (Some 442_312)
         ; Non_rejecting_final (Some 450_000, "no-lane completed")
         ]
     with
     | Ok { Keeper_turn_driver.run_result = { stop_reason = Runtime_agent.Completed _; response; _ }; _ }
     , call_count
     , _ ->
       Alcotest.(check int) "no-lane run does not roll over" 2 call_count;
       Alcotest.(check string) "no-lane final text" "no-lane completed"
         (Llm_provider.Types.text_of_content response.content)
     | Ok _, _, _ | Error _, _, _ ->
       Alcotest.fail "run without lane continuation should complete without rollover");
    (match
       run_case ~keeper_name:"msg-op-uncounted-usage" ~runtime_retry_deferral:msg_deferral
         [ Non_rejecting_tool_call None
         ; Non_rejecting_final (None, "uncounted completed")
         ]
     with
     | Ok { Keeper_turn_driver.run_result = { stop_reason = Runtime_agent.Completed _; response; _ }; _ }
     , call_count
     , _ ->
       Alcotest.(check int) "unreported usage does not fabricate counts" 2 call_count;
       Alcotest.(check string) "unreported usage final text" "uncounted completed"
         (Llm_provider.Types.text_of_content response.content)
     | Ok _, _, _ | Error _, _, _ ->
       Alcotest.fail "unreported usage must continue without synthetic token counts"))
;;

let () =
  Alcotest.run
    "keeper_turn_driver_failover"
    [
      ( "spare_lane"
      , [ Alcotest.test_case "an operator walk goes on into the spare lane" `Quick
            test_an_operator_walk_goes_on_into_the_spare_lane
        ; Alcotest.test_case "a short 429 on a lone candidate sends an operator turn to the spare"
            `Quick test_a_short_429_on_a_lone_candidate_sends_an_operator_turn_to_the_spare
        ; Alcotest.test_case "without a spare an operator walk keeps its lane" `Quick
            test_without_a_spare_an_operator_walk_keeps_its_lane
        ; Alcotest.test_case "an effect fence holds the walk before the spare" `Quick
            test_an_effect_fence_holds_the_walk_before_the_spare
        ; Alcotest.test_case "only an operator turn spills" `Quick test_only_an_operator_turn_spills
        ; Alcotest.test_case "run_named spills only for an operator turn" `Quick
            test_run_named_spills_only_for_an_operator_turn
        ; Alcotest.test_case "native isolation permits only an authorized alternative" `Quick
            test_native_isolation_in_run_named
        ; Alcotest.test_case "a spare candidate serves while every own candidate rests" `Quick
            test_a_spare_candidate_serves_while_every_own_candidate_rests
        ; Alcotest.test_case "a Gate retry cannot restore a removed spare"
            `Quick test_a_gate_retry_cannot_restore_a_removed_spare
        ; Alcotest.test_case "a Gate retry follows its Keeper's current assignment"
            `Quick test_a_gate_retry_follows_the_keepers_current_assignment
        ; Alcotest.test_case "a marked own candidate stays ahead of the spare" `Quick
            test_a_marked_own_candidate_stays_ahead_of_the_spare
        ; Alcotest.test_case "a resumed operator walk reaches the failed runtime after the spare"
            `Quick test_a_resumed_operator_walk_reaches_the_failed_runtime_after_the_spare
        ; Alcotest.test_case "an image turn does not lead with a spare behind an own candidate"
            `Quick test_an_image_turn_does_not_lead_with_a_spare_behind_an_own_candidate
        ; Alcotest.test_case "the dispatch snapshot holds the spare candidates" `Quick
            test_the_dispatch_snapshot_holds_the_spare_candidates
        ; Alcotest.test_case "a restored direct retry keeps its spare candidate" `Quick
            test_a_restored_direct_retry_keeps_its_spare_candidate
        ; Alcotest.test_case "a restored suffix keeps its spare candidates" `Quick
            test_a_restored_suffix_keeps_its_spare_candidates
        ] );
      ( "message_operation_input_limit_rollover"
      , [ Alcotest.test_case "past_input_limit_of_deferral enables rollover for heartbeat and message ops" `Quick
            test_past_input_limit_of_deferral
        ; Alcotest.test_case "message op rolls over at declared input limit and shrinks on turn 2" `Quick
            test_message_op_rolls_over_and_continues_on_non_rejecting_provider
        ; Alcotest.test_case "message op mid-turn crossing, heartbeat preservation, and unreported usage" `Quick
            test_message_op_mid_turn_crossing_and_lane_policies
        ] );
      ( "model_retry"
      , [ Alcotest.test_case "eligible runtime serves the replay and next round" `Quick
            (test_model_retry_uses_eligible_runtime ~refuse_retry:false)
        ; Alcotest.test_case "refusing model retry owns the wait without replaying the tool" `Quick
            (test_model_retry_uses_eligible_runtime ~refuse_retry:true)
        ; Alcotest.test_case "requires the same endpoint and protocol" `Quick
            test_model_retry_requires_same_endpoint ] );
      ( "runtime_lane_resolution"
      , [
          Alcotest.test_case
            "lane loads ordered candidate ids"
            `Quick
            test_lane_loads_ordered_candidates;
          Alcotest.test_case
            "an explicit first model is the context basis of one request"
            `Quick
            test_one_question_changes_the_first_request_basis;
          Alcotest.test_case
            "lanes accessor returns declared lanes"
            `Quick
            test_lanes_accessor_returns_declared_lanes;
          Alcotest.test_case
            "resolve_assignment prefers lane over runtime"
            `Quick
            test_resolve_assignment_prefers_lane_over_runtime;
          Alcotest.test_case
            "assignment_walk_order is the declared order"
            `Quick
            test_assignment_walk_order_is_the_declared_order;
          Alcotest.test_case
            "assignment_walk_order demotes a resting head"
            `Quick
            test_assignment_walk_order_demotes_a_resting_head;
          Alcotest.test_case
            "assignment_walk_order refuses a missing assignment"
            `Quick
            test_assignment_walk_order_refuses_a_missing_assignment;
          Alcotest.test_case
            "entry_runtime_id_of_route resolves a route to the binding it opens"
            `Quick
            test_entry_runtime_id_resolves_a_route_to_the_binding_it_opens;
          Alcotest.test_case
            "spread_by_keeper lane rotates per keeper and composes with backpressure"
            `Quick
            test_lane_spread_by_keeper_rotates_and_composes_with_backpressure;
          Alcotest.test_case
            "keeper_dispatch_snapshot detects lane order changes"
            `Quick
            test_keeper_dispatch_snapshot_detects_lane_order_change;
          Alcotest.test_case
            "a bare runtime assignment walks only itself"
            `Quick
            test_bare_runtime_assignment_walks_only_itself;
          Alcotest.test_case
            "resolve_assignment reports missing id"
            `Quick
            test_resolve_assignment_missing;
          Alcotest.test_case
            "assignment to lane id loads"
            `Quick
            test_assignment_to_lane_id_loads;
          Alcotest.test_case
            "text-only lane has no image candidate"
            `Quick
            test_text_only_lane_has_no_image_candidate;
          Alcotest.test_case
            "run_named media degrade emits typed manifest"
            `Quick
            test_run_named_media_degrade_emits_typed_manifest;
          Alcotest.test_case
            "attempt input is projected per runtime"
            `Quick
            test_attempt_input_is_projected_per_runtime;
          Alcotest.test_case
            "H5-S1 audio fact reaches text-only fallback"
            `Quick
            test_h5_s1_audio_fact_reaches_text_only_fallback;
          Alcotest.test_case
            "H5 document declarations control all input surfaces" `Quick
            test_h5_document_declaration_controls_every_input_surface;
          Alcotest.test_case
            "H5 mixed bundles become text and restore canonical media" `Quick
            test_h5_mixed_bundle_projects_all_media_and_restores_canonical_input;
          Alcotest.test_case
            "H5 request reads selected and new tool media without changing canonical history" `Quick
            test_h5_request_selected_and_new_tool_media_preserve_canonical_history;
          Alcotest.test_case
            "H5 request recomputes mixed bundles across repeated requests and runtime reload" `Quick
            test_h5_request_recomputes_mixed_bundle_and_reuses_reading;
          Alcotest.test_case
            "H5 request preserves typed projection and media-store failures" `Quick
            test_h5_request_preserves_typed_projection_and_store_failures;
          Alcotest.test_case
            "H5 request marks missing bytes unavailable without invoking the reader" `Quick
            test_h5_request_missing_bytes_remain_explicit_without_a_reader_call;
          Alcotest.test_case
            "H5 request keeps typed reasoning provenance refusal" `Quick
            test_h5_request_keeps_reasoning_provenance_refusal;
          Alcotest.test_case
            "H5 selected owned readings are prepared at each request boundary" `Quick
            test_h5_selected_owned_readings_are_prepared_at_each_request_boundary;
          Alcotest.test_case
            "H5 request freezes image references before prefix comparison" `Quick
            test_h5_request_freezes_image_references_before_prefix_comparison;
          Alcotest.test_case
            "H5 selected projection counts are observed once" `Quick
            test_h5_selected_projection_counts_are_observed_once;
          Alcotest.test_case
            "H5 selected goal image shares one captured reading" `Quick
            test_h5_selected_goal_image_shares_one_captured_reading;
          Alcotest.test_case
            "H5 non-PDF documents are read on a document runtime" `Quick
            test_h5_non_pdf_documents_are_read_on_a_document_runtime;
          Alcotest.test_case
            "H5 request reads non-PDF documents on a document runtime" `Quick
            test_h5_request_reads_non_pdf_documents_on_a_document_runtime;
          Alcotest.test_case
            "H5-S2 document fact reaches text-only fallback"
            `Quick
            test_h5_s2_document_fact_reaches_text_only_fallback;
          Alcotest.test_case
            "H5-S3 unreadable attachment is marked unavailable"
            `Quick
            test_h5_s3_unreadable_attachment_is_marked_unavailable;
          Alcotest.test_case
            "H5 reader failure does not suppress another attachment"
            `Quick
            test_h5_reader_failure_does_not_suppress_another_attachment;
          Alcotest.test_case
            "H5 stored reading needs no reader"
            `Quick
            test_h5_stored_reading_needs_no_reader;
          Alcotest.test_case
            "H5 later projection reads a new attachment"
            `Quick
            test_h5_later_projection_reads_new_attachment;
          Alcotest.test_case
            "H5 same bytes under another media type is not a memo hit"
            `Quick
            test_h5_same_bytes_other_type_is_not_a_memo_hit;
          Alcotest.test_case
            "H5 same bytes under another media type, reverse order"
            `Quick
            test_h5_same_bytes_other_type_reverse_order;
          Alcotest.test_case
            "H5 durable reading is keyed by media type"
            `Quick
            test_h5_durable_reading_is_keyed_by_media_type;
          Alcotest.test_case
            "H5 store lives under the .masc directory"
            `Quick
            test_h5_store_lives_under_masc_dir;
          Alcotest.test_case
            "H5 one walk reads a failing attachment once"
            `Quick
            test_h5_walk_reads_a_failing_attachment_once;
          Alcotest.test_case
            "H5 native projection keeps later reading available"
            `Quick
            test_h5_native_projection_keeps_later_reading_available;
          Alcotest.test_case
            "H5 stored record is named by the attachment digest"
            `Quick
            test_h5_stored_record_is_named_by_the_attachment_digest;
          Alcotest.test_case
            "media rows keep their fields in the public view"
            `Quick
            test_media_rows_keep_their_fields_in_the_public_view;
          Alcotest.test_case
            "image fallback restores canonical checkpoint and later vision input"
            `Quick
            test_image_fallback_checkpoint_keeps_canonical_prefix;
          Alcotest.test_case
            "text fallback preserves the current input at both checkpoint boundaries"
            `Quick
            test_current_image_checkpoint_survives_text_fallback;
          Alcotest.test_case
            "deferred lane vision then text projects per candidate"
            `Quick
            test_deferred_lane_vision_then_text_projects_per_candidate;
          Alcotest.test_case
            "deferred lane text then vision projects per candidate"
            `Quick
            test_deferred_lane_text_then_vision_projects_per_candidate;
          Alcotest.test_case
            "AGENT_CORE checkpoint preserves official-client history"
            `Quick
            test_agent_core_checkpoint_preserves_official_client_history;
          Alcotest.test_case
            "text official-client history stays admissible"
            `Quick
            test_text_official_client_history_stays_admissible;
          Alcotest.test_case
            "lane media reroute prefers a lane candidate"
            `Quick
            test_lane_media_reroute_prefers_lane_candidate;
          Alcotest.test_case
            "lane media reroute stays in the lane"
            `Quick
            test_lane_media_reroute_stays_in_lane;
          Alcotest.test_case
            "lane media reroute walks past an exhausted candidate"
            `Quick
            test_lane_media_reroute_walks_past_exhausted_candidate;
          Alcotest.test_case
            "a media turn starts from the live walk head"
            `Quick
            test_media_turn_starts_from_the_live_walk_head;
          Alcotest.test_case
            "an image turn degrades while its capable candidate rests"
            `Quick
            test_image_turn_degrades_while_its_capable_candidate_rests;
          Alcotest.test_case
            "attempt loop moves past a 402"
            `Quick
            test_attempt_loop_moves_past_payment_required;
          Alcotest.test_case
            "attempt loop moves past a missing candidate"
            `Quick
            test_attempt_loop_moves_past_missing_candidate;
          Alcotest.test_case "continuation walk reaches its original runtime" `Quick
            test_continuation_walk_reaches_its_original_runtime;
          Alcotest.test_case "continuation admission names another runtime" `Quick
            test_continuation_admission_names_other_runtime;
          Alcotest.test_case "session refusal every candidate meets stops the walk" `Quick
            test_session_refusal_every_candidate_meets_stops_walk;
          Alcotest.test_case
            "runtime dedupe preserves first occurrence"
            `Quick
            test_runtime_dedupe_preserves_first_occurrence;
          Alcotest.test_case
            "attempt inference policy uses attempt runtime"
            `Quick
            test_attempt_inference_policy_uses_attempt_runtime;
          Alcotest.test_case
            "a silent step is sent what its model recommends"
            `Quick
            test_a_silent_step_is_sent_what_its_model_recommends;
          Alcotest.test_case
            "prior checkpoint appends current goal once"
            `Quick
            test_prior_checkpoint_appends_current_goal_once;
          Alcotest.test_case
            "attempt loop stops on nonretryable failure"
            `Quick
            test_attempt_loop_stops_on_nonretryable_failure;
          Alcotest.test_case
            "failed lane receipt counts missing tail"
            `Quick
            test_failed_lane_receipt_counts_missing_tail;
          Alcotest.test_case
            "transport failure before checkpoint safely falls back"
            `Quick
            test_attempt_loop_retries_transport_failure_before_checkpoint;
          Alcotest.test_case
            "cross-owner fallback returns winning runtime authority"
            `Quick
            test_cross_owner_fallback_returns_winning_runtime_authority;
          Alcotest.test_case
            "first-candidate success keeps lane_attempt_index at 0"
            `Quick
            test_first_candidate_success_keeps_lane_attempt_index_zero;
          Alcotest.test_case "protocol time belongs to the selected return" `Quick
            test_official_protocol_time;
          Alcotest.test_case "preparation retry requires all attempts undispatched" `Quick
            test_preparation_marker_requires_no_prior_dispatch;
          Alcotest.test_case
            "provider-wire failure rotates in the same turn"
            `Quick
            test_attempt_loop_retries_provider_wire_failure_same_turn;
          Alcotest.test_case
            "effect attempt blocks same-turn fallback"
            `Quick
            test_attempt_loop_stops_after_effect_attempt;
          Alcotest.test_case
            "missing effect observation fails closed"
            `Quick
            test_attempt_loop_fails_closed_without_effect_observation;
          Alcotest.test_case
            "a tool's own failure hands nothing to the next cycle"
            `Quick
            test_a_tools_own_failure_hands_nothing_to_the_next_cycle;
          Alcotest.test_case
            "fence on an unobserved effect resumes the chat operation"
            `Quick
            test_fence_on_unobserved_effect_resumes_the_chat_operation;
          Alcotest.test_case
            "fence on an attempted effect does not resume"
            `Quick
            test_fence_on_attempted_effect_does_not_resume;
          Alcotest.test_case
            "a stall with nothing saved restarts from the input"
            `Quick
            test_a_stall_with_nothing_saved_restarts_from_the_input;
          Alcotest.test_case
            "a fenced stall with nothing saved restarts from the input"
            `Quick
            test_a_fenced_stall_with_nothing_saved_restarts_from_the_input;
          Alcotest.test_case
            "a stall with tool results saved resumes and does not restart"
            `Quick
            test_a_stall_with_tool_results_saved_resumes_and_does_not_restart;
          Alcotest.test_case
            "a resumed retry whose request was not sent waits on its checkpoint"
            `Quick
            test_a_resumed_retry_whose_request_was_not_sent_waits_on_its_checkpoint;
          Alcotest.test_case
            "a resumed retry whose sent request stalled does not wait again"
            `Quick
            test_a_resumed_retry_whose_sent_request_stalled_does_not_wait_again;
          Alcotest.test_case
            "another continuation whose request was not sent does not wait"
            `Quick
            test_another_continuation_whose_request_was_not_sent_does_not_wait;
          Alcotest.test_case
            "an attempted effect neither resumes nor restarts"
            `Quick
            test_an_attempted_effect_neither_resumes_nor_restarts;
          Alcotest.test_case
            "a failure the clock does not heal does not restart"
            `Quick
            test_a_failure_the_clock_does_not_heal_does_not_restart;
          Alcotest.test_case
            "No_effect_observed and Account_busy rotate cleanly to backup"
            `Quick
            test_no_effect_observed_and_account_busy_rotate_to_backup;
          Alcotest.test_case
            "effect fence outranks an earlier overflow"
            `Quick
            test_effect_fence_outranks_an_earlier_overflow;
          Alcotest.test_case
            "attempt loop blocks no-progress when gate denies"
            `Quick
            test_attempt_loop_blocks_no_progress_when_gate_denies;
          Alcotest.test_case
            "attempt loop moves past no-progress by default"
            `Quick
            test_attempt_loop_moves_past_no_progress_by_default;
          Alcotest.test_case
            "attempt loop does not gate network retry"
            `Quick
            test_attempt_loop_does_not_gate_network_retry;
          Alcotest.test_case
            "hard quota reorders shared sibling in same turn"
            `Quick
            test_attempt_loop_reorders_shared_quota_sibling_same_turn;
          Alcotest.test_case
            "actual HTTP 429 preserves unknown scope and disjoint fallback"
            `Quick
            test_http_429_preserves_unknown_scope_and_fallback;
          Alcotest.test_case "a rate limit without a stated wait never excludes and success clears"
            `Quick test_rate_limit_order_never_excludes_and_success_clears;
          Alcotest.test_case "a walk leaves a candidate uncalled before its stated reset" `Quick
            test_a_walk_leaves_a_candidate_uncalled_before_its_stated_reset;
          Alcotest.test_case "a walk calls a candidate once its stated reset has passed" `Quick
            test_a_walk_calls_a_candidate_once_its_stated_reset_has_passed;
          Alcotest.test_case "a walk leaves a candidate uncalled inside its stated Retry-After"
            `Quick test_a_walk_leaves_a_candidate_uncalled_inside_its_stated_retry_after;
          Alcotest.test_case "a walk ends on the last candidate it can call" `Quick
            test_a_walk_ends_on_the_last_candidate_it_can_call;
          Alcotest.test_case "a walk that ends with candidates waiting names them and their times"
            `Quick test_a_walk_that_ends_with_candidates_waiting_names_them_and_their_times;
          Alcotest.test_case "a walk that ends on its last candidate names none waiting" `Quick
            test_a_walk_that_ends_on_its_last_candidate_names_none_waiting;
          Alcotest.test_case "a walk that ends on a rate limit is a failure though a sibling waits"
            `Quick test_a_walk_that_ends_on_a_rate_limit_is_a_failure_though_a_sibling_waits;
          Alcotest.test_case "an overflow outranks the failure a shortened walk ends on" `Quick
            test_an_overflow_outranks_the_failure_a_shortened_walk_ends_on;
          Alcotest.test_case "a walk that cannot retry still hands its suffix to waiting candidates"
            `Quick test_a_walk_that_cannot_retry_still_hands_its_suffix_to_waiting_candidates;
          Alcotest.test_case "a walk whose every candidate waits calls nothing (K3)" `Quick
            test_k3_walk_whose_every_candidate_waits_calls_nothing;
          Alcotest.test_case "a wait during a probe preserves the earliest checkpoint retry" `Quick
            test_wait_during_probe_resumes_on_the_first_available_path;
          Alcotest.test_case "an undated 402 alone cannot schedule a probe retry" `Quick
            (test_probe_retry_after ~refusal:payment_error ~expect_wait:false);
          Alcotest.test_case "a reset learned during an undated 402 probe keeps the checkpoint"
            `Quick (test_probe_concurrent_release ~refusal:payment_error);
          Alcotest.test_case "a reset learned during an unexplained refusal keeps the checkpoint"
            `Quick (test_probe_concurrent_release ~refusal:refused_without_reason_error);
          Alcotest.test_case "an unexplained refusal alone cannot schedule a probe retry"
            `Quick (test_probe_retry_after ~refusal:refused_without_reason_error ~expect_wait:false);
          Alcotest.test_case "a probe's dated 402 preserves the pending checkpoint" `Quick
            (test_probe_retry_after ~expect_wait:true ~refusal:(Agent_core.Error.Api
               (Agent_core.Retry.PaymentRequired
                  { status = 402; retry_after = Some 60.; message = "payment" })));
          Alcotest.test_case "a probe's dated 429 preserves the pending checkpoint" `Quick
            (test_probe_retry_after ~expect_wait:true ~refusal:(Agent_core.Error.Api
               (Agent_core.Retry.RateLimited { retry_after = Some 60.; message = "limit" })));
          Alcotest.test_case "a dated preflight refusal keeps an unsent retry" `Quick
            test_preflight_limit_keeps_runtime_retry;
          Alcotest.test_case "a preflight wait cannot erase a sent turn" `Quick
            test_wait_after_dispatch;
          Alcotest.test_case "a closed connection retains its own recovery" `Quick
            test_connection_failure_then_check;
          Alcotest.test_case "a probe wait can elapse while its failure is reported" `Quick
            test_probe_wait_expires_while_reporting;
          Alcotest.test_case "client admission preserves an earlier scope probe wait" `Quick
            test_client_refusal_after_dated_probe;
          Alcotest.test_case "an unsent final candidate keeps earlier and waiting-rest waits" `Quick
            test_unsent_final_candidate_keeps_earlier_and_waiting_rest_waits;
          Alcotest.test_case "K3 stated wait and K4 undated budget fallback (#58306)" `Quick
            test_issue_58306_k3_stated_wait_and_k4_undated_budget_fallback;
          Alcotest.test_case "a waiting candidate is not a remaining candidate" `Quick
            test_a_waiting_candidate_is_not_a_remaining_candidate;
          Alcotest.test_case "a result keeps its time across manifest I/O" `Quick
            test_result_time_precedes_manifest_io;
          Alcotest.test_case "failed attempts demote until the candidate answers" `Quick
            test_failed_attempts_demote_until_the_candidate_answers;
          Alcotest.test_case "a 529 head is demoted and the walk moves on (#38061)" `Quick
            test_a_529_head_is_demoted_and_the_walk_moves_on;
          Alcotest.test_case
            "an empty completion clears stale unavailability evidence"
            `Quick
            test_an_empty_completion_clears_stale_unavailability_evidence;
          Alcotest.test_case
            "access refusal rotates this turn and the next turn tries the head"
            `Quick
            test_access_refusal_rotates_this_turn_and_the_next_turn_tries_the_head;
          Alcotest.test_case "a 403 with a spent window rests until its reset" `Quick
            test_a_403_with_a_spent_window_rests_until_its_reset;
          Alcotest.test_case
            "a 403 with spent window promotes to HardQuota before report and same-path deferral"
            `Quick
            test_a_403_with_spent_window_promotes_before_report_and_deferral;
          Alcotest.test_case "a 403 with headroom rests nothing" `Quick
            test_a_403_with_headroom_rests_nothing;
          Alcotest.test_case "a 403 without usage-read rests nothing" `Quick
            test_a_403_without_usage_read_rests_nothing;
          Alcotest.test_case "a 429 without a wait and a spent window rests until its reset"
            `Quick
            test_a_429_without_a_wait_and_a_spent_window_rests_until_its_reset;
          Alcotest.test_case "a 429 without a wait and headroom rests only the floor" `Quick
            test_a_429_without_a_wait_and_headroom_rests_only_the_floor;
          Alcotest.test_case "the rest that ends last names who set the release" `Quick
            test_the_rest_that_ends_last_names_who_set_the_release;
          Alcotest.test_case "a 429 that states its wait reads nothing" `Quick
            test_a_429_that_states_its_wait_reads_nothing;
          Alcotest.test_case "a hard quota without a reset waits for the dated usage window"
            `Quick
            test_a_hard_quota_without_a_reset_waits_for_the_dated_usage_window;
          Alcotest.test_case "a 429 without a wait before the 1308 still waits for the dated window"
            `Quick
            test_a_429_without_a_wait_before_the_1308_still_waits_for_the_dated_window;
          Alcotest.test_case "an undated rest from a failed read is dated by the next refusal"
            `Quick
            test_an_undated_rest_from_a_failed_read_is_dated_by_the_next_refusal;
          Alcotest.test_case "a read that found no reset is not asked again" `Quick
            test_a_read_that_found_no_reset_is_not_asked_again;
          Alcotest.test_case "a payment refusal reads no usage" `Quick
            test_a_payment_refusal_reads_no_usage;
          Alcotest.test_case "a turn cancelled during the read still records the refusal"
            `Quick
            test_a_turn_cancelled_during_the_read_still_records_the_refusal;
          Alcotest.test_case "a stated date dates every refusal of the account" `Quick
            test_a_stated_date_dates_every_refusal_of_the_account;
          Alcotest.test_case "a usage observer cannot move the response clock" `Quick
            test_usage_observer_preserves_the_response_clock;
          Alcotest.test_case "the read after a 403 skips and contains its failures" `Quick
            test_the_read_after_a_403_skips_and_contains_its_failures;
          Alcotest.test_case "the read after a 403 does not refresh a credential" `Quick
            test_the_read_after_a_403_does_not_refresh_a_credential;
          Alcotest.test_case "only the candidate's own failures are evidence" `Quick
            test_only_the_candidates_own_failures_are_evidence;
          Alcotest.test_case "a connection that did not open keeps the order" `Quick
            test_a_connection_that_did_not_open_keeps_the_order;
          Alcotest.test_case "a yield before the first token clears no evidence" `Quick
            test_a_yield_before_the_first_token_clears_no_evidence;
          Alcotest.test_case "the production answer test reads provider turns" `Quick
            test_the_production_answer_test_reads_provider_turns;
          Alcotest.test_case "a path that only failed walks before one told to rest" `Quick
            test_a_path_that_only_failed_walks_before_one_told_to_rest;
          Alcotest.test_case "402 still exhausts the quota scope" `Quick
            test_payment_required_still_exhausts_the_quota_scope;
          Alcotest.test_case "a refused credential is shown until the scope answers" `Quick
            test_a_refused_credential_is_shown_until_the_scope_answers;
          Alcotest.test_case "the runtime test snapshot carries credential refusals" `Quick
            test_the_runtime_test_snapshot_carries_credential_refusals;
          Alcotest.test_case "a refusal without a reason is told apart by type" `Quick
            test_a_refusal_without_a_reason_is_told_apart_by_type;
          Alcotest.test_case "the smallest request carries one sentence and the binding's bounds" `Quick
            test_the_smallest_request_carries_one_sentence_and_the_bindings_bounds;
          Alcotest.test_case "a refusal without a reason is noted and sends nothing more" `Quick
            test_a_refusal_without_a_reason_is_noted_and_sends_nothing_more;
          Alcotest.test_case "a noted scope whose smallest request is refused is not sent the turn" `Quick
            test_a_noted_scope_whose_smallest_request_is_refused_is_not_sent_the_turn;
          Alcotest.test_case "an answered smallest request clears the note and sends the turn" `Quick
            test_an_answered_smallest_request_clears_the_note_and_sends_the_turn;
          Alcotest.test_case "an inconclusive smallest request sends the turn and keeps the account fact" `Quick
            test_an_inconclusive_smallest_request_sends_the_turn_and_keeps_the_account_fact;
          Alcotest.test_case "other outcomes send no smallest request and note nothing" `Quick
            test_other_outcomes_send_no_smallest_request_and_note_nothing;
          Alcotest.test_case "a quota hint that names no time is recorded as observed" `Quick
            test_a_quota_hint_that_names_no_time_is_recorded_as_observed;
          Alcotest.test_case "a wait learned during a check leaves another account callable" `Quick
            test_a_wait_learned_during_check_leaves_another_account_callable;
          Alcotest.test_case "a deferred suffix waits only while its walk head rests" `Quick
            test_a_deferred_suffix_waits_only_while_its_walk_head_rests;
          Alcotest.test_case "a stated reset wins a tied local floor" `Quick
            test_provider_reset_tied_with_a_local_floor;
          Alcotest.test_case "short provider wait keeps a later throttle" `Quick
            test_short_provider_wait_does_not_hide_a_later_throttle;
          Alcotest.test_case "provider resets outlive the fallback cap" `Quick
            test_provider_resets_outlive_the_fallback_cap;
          Alcotest.test_case "a release basis reads back from its own spelling" `Quick
            test_a_release_basis_reads_back_from_its_own_spelling;
          Alcotest.test_case "the list row says serving when no path rests" `Quick
            test_the_list_row_says_serving_when_no_path_rests;
          Alcotest.test_case "the list row says resting when every path is out of quota" `Quick
            test_the_list_row_says_resting_when_every_path_is_out_of_quota;
          Alcotest.test_case "an undated quota row does not move between reads" `Quick
            test_an_undated_quota_row_does_not_move_between_reads;
          Alcotest.test_case "a failure without a suffix waits until a fresh walk head serves"
            `Quick test_a_failure_without_a_suffix_waits_until_a_fresh_walk_head_serves;
          Alcotest.test_case "a fenced failure waits for the rest its attempt recorded" `Quick
            test_a_fenced_failure_waits_for_the_rest_its_attempt_recorded;
          Alcotest.test_case "a suffix after a possible effect waits for the cadence" `Quick
            test_a_suffix_after_a_possible_effect_waits_for_the_cadence;
          Alcotest.test_case "reporting cannot restart an expired refusal" `Quick
            test_delayed_failure_release;
          Alcotest.test_case "a dated quota refusal is a rest" `Quick
            test_a_dated_quota_refusal_is_a_rest;
          Alcotest.test_case "a chat retry follows the shared next dispatch" `Quick
            test_a_chat_retry_follows_the_shared_next_dispatch;
          Alcotest.test_case "a same-path suffix waits only for a recorded rest" `Quick
            test_a_same_path_suffix_waits_only_for_a_recorded_rest;
          Alcotest.test_case "rate limit survives only unchanged binding reload" `Quick
            test_rate_limit_candidate_survives_unchanged_reload_only;
          Alcotest.test_case "direct retry retains in-flight dispatch witness" `Quick
            test_direct_retry_retains_turn_entry_dispatch_witness;
          Alcotest.test_case "direct retry preserves another operation's newer history" `Quick
            (test_direct_retry_resumes_after_another_operation ~remove_candidate:false);
          Alcotest.test_case "removed retry candidate leaves the newer checkpoint alone" `Quick
            (test_direct_retry_resumes_after_another_operation ~remove_candidate:true);
          Alcotest.test_case "direct retry owner follows recovery and reassignment" `Quick
            test_direct_retry_owner_revalidates_recovery_and_reassignment;
          Alcotest.test_case "a short hint can expire before the retry minimum" `Quick
            test_retry_floor_distinguishes_expiry_from_recovery;
          Alcotest.test_case "provider wait follows dispatch changes and recovery" `Quick
            test_provider_wait_follows_dispatch_changes_and_path_recovery;
          Alcotest.test_case "reassignment releases an actual provider sleep" `Quick
            test_reassignment_releases_an_actual_provider_sleep;
          Alcotest.test_case "official client rate limit survives unchanged reload" `Quick
            test_official_client_rate_limit_survives_unchanged_reload;
          Alcotest.test_case "rate limit identity detects same-reference credential rotation" `Quick
            test_rate_limit_credential_rotation_under_same_reference;
          Alcotest.test_case
            "hard quota keeps attempted scope across runtime reload"
            `Quick
            test_attempt_quota_scope_survives_runtime_reload;
          Alcotest.test_case
            "deferred quota order is frozen before pre-dispatch"
            `Quick
            test_deferred_quota_order_is_frozen_before_predispatch;
          Alcotest.test_case
            "deferred dispatch preserves pre-dispatch quota order"
            `Quick
            test_deferred_dispatch_preserves_predispatch_quota_order;
          Alcotest.test_case
            "deferred dispatch leaves a stated reset uncalled"
            `Quick
            test_deferred_dispatch_leaves_a_stated_reset_uncalled;
          Alcotest.test_case
            "a resumed walk goes on past the hint to the failed runtime last"
            `Quick
            test_a_resumed_walk_goes_on_past_the_hint_and_reaches_the_failed_runtime_last;
          Alcotest.test_case
            "a resting hint path does not hold a serving lane candidate"
            `Quick
            test_a_resting_hint_path_does_not_hold_a_serving_lane_candidate;
          Alcotest.test_case
            "a chain of resumed walks ends when its untried candidates run out"
            `Quick
            test_a_chain_of_resumed_walks_ends_when_its_untried_candidates_run_out;
          Alcotest.test_case
            "a resumed walk stopping on a tried candidate defers only its untried rest"
            `Quick
            test_a_resumed_walk_that_stops_on_a_tried_candidate_defers_only_its_untried_rest;
          Alcotest.test_case
            "official client quota excludes registry API-key scope"
            `Quick
            test_official_client_does_not_inherit_registry_api_key_scope;
          Alcotest.test_case
            "a success leaves the next walk declared"
            `Quick
            test_a_success_leaves_the_next_walk_declared;
          Alcotest.test_case
            "the recorder walks the head again on its next cycle"
            `Quick
            test_the_recorder_walks_the_head_again_on_its_next_cycle;
          Alcotest.test_case
            "another keeper still walks behind the failed head"
            `Quick
            test_another_keeper_still_walks_behind_the_failed_head;
          Alcotest.test_case
            "the recorder's retry renews then clears the mark"
            `Quick
            test_the_recorders_retry_renews_then_clears_the_mark;
          Alcotest.test_case
            "run_named dispatches the recorder's marked head first"
            `Quick
            test_run_named_dispatches_the_recorders_marked_head_first;
          Alcotest.test_case
            "run_named reroutes an image to the recorder's marked candidate"
            `Quick
            test_run_named_reroutes_an_image_to_the_recorders_marked_candidate;
          Alcotest.test_case
            "a one-shot walk records no failure"
            `Quick
            test_a_one_shot_walk_records_no_failure;
          Alcotest.test_case
            "a one-shot walk's answer clears another keeper's mark"
            `Quick
            test_a_one_shot_walks_answer_clears_another_keepers_mark;
          Alcotest.test_case
            "typed checkpoint is same-run retry authority"
            `Quick
            test_typed_checkpoint_is_the_same_run_retry_authority;
          Alcotest.test_case
            "attempt loop preserves last Agent Core error"
            `Quick
            test_attempt_loop_preserves_last_core_error;
          Alcotest.test_case
            "context overflow tries next lane candidate"
            `Quick
            test_attempt_loop_overflow_tries_next_candidate;
          Alcotest.test_case
            "input capacity does not advance MASC lane"
            `Quick
            test_attempt_loop_input_capacity_advances_to_measurable_candidate;
          Alcotest.test_case
            "context overflow on last candidate stays terminal"
            `Quick
            test_attempt_loop_overflow_on_last_candidate_is_terminal;
          Alcotest.test_case
            "lane exhaustion preserves earlier overflow"
            `Quick
            test_attempt_loop_exhaustion_preserves_earlier_overflow;
          Alcotest.test_case
            "mid-lane terminal outranks observed overflow"
            `Quick
            test_attempt_loop_midwalk_terminal_outranks_observed_overflow;
          Alcotest.test_case
            "pre-dispatch refusal reaches the observer as rejected_before_dispatch"
            `Quick
            test_attempt_loop_reports_pre_dispatch_refusal_disposition;
          Alcotest.test_case
            "checkpoint denial defers exact frozen suffix once"
            `Quick
            test_checkpoint_denial_defers_exact_frozen_suffix_once;
          Alcotest.test_case
            "deferred cycle starts at supplied successor and keeps tail"
            `Quick
            test_deferred_cycle_starts_at_supplied_successor_and_keeps_tail;
          Alcotest.test_case
            "deferred post-checkpoint failure replaces hint with tail"
            `Quick
            test_deferred_cycle_post_checkpoint_replaces_hint_with_tail;
          Alcotest.test_case
            "single candidate checkpoint failure has no hint"
            `Quick
            test_single_candidate_checkpoint_failure_has_no_hint;
          Alcotest.test_case
            "only classified checkpoint writes authorize resume and completion"
            `Quick test_checkpoint_saves_drive_retry_and_completion;
          Alcotest.test_case
            "a chat operation resumes its last candidate after saved tool results"
            `Quick
            test_a_chat_operation_resumes_its_last_candidate_after_saved_tool_results;
          Alcotest.test_case
            "a chat operation resumes after an attributed empty completion"
            `Quick
            test_a_chat_operation_resumes_after_attributed_empty_completion;
          Alcotest.test_case "unmodeled response does not replay candidates" `Quick
            test_unmodeled_empty_response_does_not_replay_candidates;
          Alcotest.test_case
            "a cooperative yield keeps its checkpoint"
            `Quick test_cooperative_yield_retains_checkpoint;
          Alcotest.test_case
            "guarded empty MaxTokens resumes the saved operation"
            `Quick
            test_guarded_empty_max_tokens_resumes_saved_operation;
          Alcotest.test_case
            "guarded empty MaxTokens still requires saved operation progress"
            `Quick
            test_guarded_empty_max_tokens_still_requires_saved_operation_progress;
          Alcotest.test_case
            "guarded terminal and nonempty truncation controls do not resume"
            `Quick
            test_guarded_terminal_and_nonempty_truncation_controls_do_not_resume;
          Alcotest.test_case
            "guarded empty truncation requires its owner carrier at the core boundary"
            `Quick
            test_guarded_empty_truncation_requires_owner_carrier_at_core_boundary;
          Alcotest.test_case
            "deterministic empty stops do not resume after saved tool results"
            `Quick
            test_deterministic_empty_stops_do_not_resume_after_saved_tool_results;
          Alcotest.test_case
            "no same-path hint unless every condition holds"
            `Quick
            test_no_same_path_hint_unless_every_condition_holds;
          Alcotest.test_case
            "the heartbeat lane restarts its cycle"
            `Quick
            test_the_heartbeat_lane_restarts_its_cycle;
          Alcotest.test_case
            "heartbeat restart resumes the deferred suffix"
            `Quick
            test_heartbeat_restart_resumes_deferred_suffix;
          Alcotest.test_case
            "a restart keeps the fence of a suffix"
            `Quick
            test_a_restart_keeps_the_fence_of_a_suffix;
          Alcotest.test_case
            "crashing cycle settles no suffix"
            `Quick
            test_crashing_cycle_settles_no_suffix;
          Alcotest.test_case
            "completed cycle settles its hint"
            `Quick
            test_completed_cycle_settles_its_hint;
          Alcotest.test_case
            "deferred suffix is isolated between workspaces"
            `Quick
            test_deferred_suffix_is_isolated_between_workspaces;
          Alcotest.test_case
            "restored suffix yields to an edited lane"
            `Quick
            test_restored_suffix_yields_to_edited_lane;
          Alcotest.test_case
            "deferred store rejects unknown schema"
            `Quick
            test_deferred_store_rejects_unknown_schema_without_fallback;
          Alcotest.test_case
            "missing deferred successor is typed error"
            `Quick
            test_missing_deferred_successor_is_typed_error;
          Alcotest.test_case
            "missing deferred head is consumed once"
            `Quick
            test_missing_deferred_head_is_consumed_once;
          Alcotest.test_case
            "deferred head removed by reload rotates"
            `Quick
            test_deferred_head_removed_by_reload_rotates;
          Alcotest.test_case "candidate access denial tries the next runtime" `Quick
            test_candidate_access_denial_reaches_the_next_declared_runtime;
          Alcotest.test_case "access failover preserves effect and caller authority" `Quick
            test_access_failover_preserves_effect_and_caller_authority;
          Alcotest.test_case "access exhaustion rotates and deterministic requests remain terminal" `Quick
            test_exhausted_access_errors_rotate_and_deterministic_requests_remain_terminal;
          Alcotest.test_case
            "initial lane exhaustion cannot escape declared candidates"
            `Quick
            test_initial_lane_exhaustion_cannot_escape_declared_candidates;
          Alcotest.test_case
            "a pipeline refusal is not a dispatched attempt"
            `Quick
            test_a_pipeline_refusal_is_not_a_dispatched_attempt;
          Alcotest.test_case
            "P1-2 attempt context tracks remaining untried candidates"
            `Quick
            test_attempt_context_tracks_remaining_untried_candidates;
          Alcotest.test_case
            "P1-2 Account_busy seat contention yields non-fault contention backoff"
            `Quick
            test_seat_contention_rest_of_failure_is_non_fault_backoff;
        ] );
    ]
