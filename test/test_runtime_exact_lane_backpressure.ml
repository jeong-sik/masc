open Alcotest
open Masc
module Registry = Runtime_exact_output_registry
module Backpressure = Runtime_candidate_backpressure
module Lane = Runtime_exact_lane_backpressure

let require_ok label = function Ok x -> x | Error _ -> fail label

let primary = "openrouter.z-ai-glm-5.3-flash"
let secondary = "openrouter.deepseek-deepseek-v4-flash"

(* Two HTTP slots on one lane, each its own runtime and therefore its own
   backpressure cell. No request leaves the process. *)
let runtime_toml = {|[runtime]
default = "main"
[runtime.exact_output_lanes.board_attention_exact]
steps = [
  { service = "openrouter", model = "z-ai/glm-5.3-flash" },
  { service = "openrouter", model = "deepseek/deepseek-v4-flash" },
]
[providers.openrouter]
protocol = "openai-compatible-http"
endpoint = "https://openrouter.ai/api/v1"
connect-timeout-s = 180.0
exact-body-timeout-s = 180.0
[providers.openrouter.credentials]
type = "env"
key = "OPENROUTER_API_KEY"
[runtime.orders.main]
steps = [{ service = "openrouter", model = "z-ai/glm-5.3-flash" }]
|}

let candidate runtime_id =
  match Runtime.get_runtime_by_id runtime_id with
  | Some (runtime : Runtime_instance.t) -> runtime.candidate_backpressure
  | None -> failf "runtime %s is not in the catalog" runtime_id

let with_lane_config ?(runtime_text = runtime_toml) f =
  Adopted_workspace.with_adopted None @@ fun () ->
  Masc_test_deps.with_process_env "OPENROUTER_API_KEY" (Some "synthetic-no-network") @@ fun () ->
  let root = Filename.temp_dir "exact-lane-backpressure-" "" in
  let previous_runtime = Runtime_config_commit.For_testing.snapshot () in
  let previous_startup = Runtime_startup_state.get () in
  let previous_catalog = Llm_provider.Catalog_snapshot.current () in
  Fun.protect ~finally:(fun () ->
    Registry.unpublish () |> require_ok "unpublish fixture registry";
    Runtime_config_commit.For_testing.restore previous_runtime;
    Runtime_startup_state.set previous_startup;
    (Llm_provider.Catalog_snapshot.publish previous_catalog);
    Fs_compat.remove_tree root) @@ fun () ->
  (Llm_provider.Catalog_snapshot.reset ());
  let path = Filename.concat root "runtime.toml" in
  Fs_compat.save_file path runtime_text;
  Runtime.init_default ~config_path:path |> require_ok "runtime initialization";
  Server_runtime_bootstrap.publish_exact_output_registry ();
  let registry = Registry.current () |> require_ok "published registry" in
  let resolved =
    Registry.resolve_lane registry ~lane_id:"board_attention_exact"
    |> require_ok "resolved lane"
  in
  (* A re-initialised catalog keeps an unchanged row's backpressure cell
     (Runtime.preserve_candidate), so a rest one test left would leak into
     the next. Every test starts from empty cells. *)
  List.iter
    (fun runtime_id -> Backpressure.note_candidate_success ~started_at:Float.infinity ~candidate:(candidate runtime_id))
    [ primary; secondary ];
  f ~path resolved

let with_lane f = with_lane_config (fun ~path:_ resolved -> f resolved)

let http_slots (resolved : Registry.resolved_lane) =
  List.filter_map
    (function
      | Registry.Http slot -> Some slot
      | Registry.Cli { runtime_id = _ } -> None)
    resolved.slots

(* The order the walker reads at [now], over the lane's one slot list. *)
let order_at ~now resolved =
  Runtime_candidate_standing.order_exact ~now
    ~quota_scope_of:Exact_lane_slots.quota_scope_of
    ~candidate_backpressure_of:Exact_lane_slots.candidate_backpressure_of
    (Exact_lane_slots.of_resolved_lane resolved)

type order = Exact_lane_slots.t Runtime_candidate_standing.exact_order

(* What the lane will call, in walk order. *)
let walked (order : order) = List.map Exact_lane_slots.id order.walk

(* What the lane holds, with the time each one waits for. *)
let held (order : order) =
  List.map (fun (slot, until) -> Exact_lane_slots.id slot, until) order.held

let held_ids ordered = List.map fst (held ordered)

(* The rate limit's own stamp, so every [now] below is a distance from it. *)
let note_rate_limit runtime_id ~retry_after =
  let candidate = candidate runtime_id in
  Backpressure.note_rate_limit ~candidate ~retry_after;
  match
    Backpressure.candidate_backpressure ~now:(Unix.gettimeofday ()) ~candidate
  with
  | Some
      { Backpressure.rate_limit =
          Some (Backpressure.Unknown_scope_rate_limit { noted_at; _ })
      ; _
      } -> noted_at
  | Some { Backpressure.rate_limit = None; _ } | None ->
    failf "rate limit on %s was not recorded" runtime_id

let declared = [ primary; secondary ]
let demoted = [ secondary; primary ]

(* A Retry-After is a time the provider stated, so the lane does not call the
   slot before it. Before this rule the slot only went behind, and a lane whose
   sibling also refused called it inside the provider's own Retry-After. *)
let test_retry_after_holds_the_slot_until_its_time () =
  with_lane @@ fun resolved ->
  let fresh = order_at ~now:(Unix.gettimeofday ()) resolved in
  check (list string) "no evidence walks the declared order" declared (walked fresh);
  check (list string) "and holds nothing" [] (held_ids fresh);
  let noted_at = note_rate_limit primary ~retry_after:(Some 30.0) in
  let inside = order_at ~now:(noted_at +. 1.0) resolved in
  check (list string) "inside the provider's Retry-After the slot is not walked"
    [ secondary ] (walked inside);
  check (list (pair string (float 0.0))) "it is held until the stated time"
    [ primary, noted_at +. 30.0 ] (held inside);
  let at_time = order_at ~now:(noted_at +. 30.0) resolved in
  check (list string) "at the stated time the slot is walked in its place" declared
    (walked at_time);
  check (list string) "and no longer held" [] (held_ids at_time)

(* A 429 with no Retry-After states no time: the floor is a rest MASC chose,
   so the slot only goes behind for it. *)
let test_unhinted_rate_limit_rests_the_floor_then_returns () =
  with_lane @@ fun resolved ->
  let floor = Env_config_keeper.KeeperKeepalive.rate_limit_backoff_floor_sec in
  let noted_at = note_rate_limit primary ~retry_after:None in
  let inside = order_at ~now:(noted_at +. floor -. 1.0) resolved in
  check (list string) "inside the configured floor the slot goes behind" demoted
    (walked inside);
  check (list string) "and is not held" [] (held_ids inside);
  check (list string) "after the configured floor the slot is back in its place" declared
    (walked (order_at ~now:(noted_at +. floor +. 1.0) resolved))

let test_provider_hint_outlives_the_fallback_cap () =
  with_lane @@ fun resolved ->
  let cap = Env_config_keeper.KeeperKeepalive.rate_limit_backoff_cap_sec () in
  let retry_after = cap +. 3600.0 in
  let noted_at = note_rate_limit primary ~retry_after:(Some retry_after) in
  check (list string) "the fallback cap does not release the refused slot"
    [ primary ] (held_ids (order_at ~now:(noted_at +. cap +. 1.0) resolved));
  check (list string) "the provider release restores declared order" declared
    (walked (order_at ~now:(noted_at +. retry_after +. 1.0) resolved))

let test_answer_clears_the_rest () =
  with_lane @@ fun resolved ->
  let noted_at = note_rate_limit primary ~retry_after:(Some 30.0) in
  Backpressure.note_candidate_success ~started_at:Float.infinity ~candidate:(candidate primary);
  let ordered = order_at ~now:(noted_at +. 1.0) resolved in
  check (list string) "an answer clears the rest at once" declared (walked ordered);
  check (list string) "and holds nothing" [] (held_ids ordered)

(* A lane whose every slot waits for a stated time walks none of them,
   and still names each one with its time, in declared order. *)
let test_every_slot_held_walks_none () =
  with_lane @@ fun resolved ->
  let noted_at = note_rate_limit primary ~retry_after:(Some 30.0) in
  let secondary_noted_at = note_rate_limit secondary ~retry_after:(Some 60.0) in
  let ordered = order_at ~now:(noted_at +. 1.0) resolved in
  check (list string) "a lane of held slots walks none" [] (walked ordered);
  check (list (pair string (float 0.0))) "and names every slot with its own time"
    [ primary, noted_at +. 30.0; secondary, secondary_noted_at +. 60.0 ]
    (held ordered)

let with_quota_window f =
  Runtime_quota_window.reset_for_testing ();
  Fun.protect ~finally:Runtime_quota_window.reset_for_testing f

let runtime_scope id =
  match Runtime.get_runtime_by_id id with
  | Some runtime -> Runtime_instance.quota_scope_of_runtime runtime
  | None -> fail ("missing runtime scope " ^ id)

(* The loop measured on 2026-11-09: the lane's account had a stated
   reset, and every run called it again. A stated reset now holds every slot
   on that account until the reset; an observation without a reset still
   only moves them back. Where a slot also has its own Retry-After, the
   later time wins. A success that does not say when its call was sent does
   not lift the reset: the call can be older than the statement (Claude Code
   reports its windows mid-turn, then answers). *)
let test_stated_account_reset_holds_every_slot_on_it () =
  with_lane @@ fun resolved ->
  with_quota_window @@ fun () ->
  let scope = runtime_scope primary in
  check bool "the declared slots share one account" true
    (Runtime_quota_window.scope_equal scope (runtime_scope secondary));
  let now = Unix.gettimeofday () in
  Runtime_quota_window.note_observed_exhausted ~source:Runtime_quota_window.Provider_quota_refused ~scope;
  let observed = order_at ~now resolved in
  check (list string) "an observation without a reset walks every slot" declared
    (walked observed);
  check (list string) "and holds none" [] (held_ids observed);
  let resets_at = now +. 3600.0 in
  Runtime_quota_window.note_exhausted ~source:Runtime_quota_window.Provider_quota_refused ~scope ~resets_at;
  let noted_at = note_rate_limit primary ~retry_after:(Some 7200.0) in
  let stated = order_at ~now resolved in
  check (list string) "a stated reset walks no slot on that account" [] (walked stated);
  check (list (pair string (float 0.0)))
    "each slot waits for the later of the reset and its own Retry-After"
    [ primary, noted_at +. 7200.0; secondary, resets_at ]
    (held stated);
  Backpressure.note_candidate_success ~started_at:Float.infinity ~candidate:(candidate primary);
  Runtime_quota_window.note_succeeded ~scope;
  check (list string) "a success leaves the stated reset holding every slot" declared
    (held_ids (order_at ~now resolved));
  check (list string) "at the stated reset itself every slot is walked" declared
    (walked (order_at ~now:resets_at resolved));
  check (list string) "once the stated times pass every slot is walked again" declared
    (walked (order_at ~now:(noted_at +. 7200.0) resolved))

let test_unchanged_save_shares_pressure_cell () =
  with_lane_config @@ fun ~path _resolved ->
  let original = candidate primary in
  Runtime_config_commit.save_config_text ~runtime_config_path:path runtime_toml
    |> require_ok "save unchanged binding" |> ignore;
  let current = candidate primary in
  let registry = Registry.current () |> require_ok "replacement registry" in
  let resolved = Registry.resolve_lane registry ~lane_id:"board_attention_exact"
    |> require_ok "replacement lane" in
  let slot = List.hd (http_slots resolved) in
  let observation = match slot.runtime_observation with
    | Some observation -> observation
    | None -> fail "runtime binding must carry an observation" in
  check bool "unchanged binding keeps original pressure" true (original == current);
  check bool "replacement registry shares live Keeper pressure" true
    (observation.candidate == current);
  let admitted =
    match Runtime.get_runtime_by_id primary with
    | Some ({ execution = Runtime_execution.Agent_core sealed; _ } : Runtime_instance.t) ->
      Result.to_option
        (Llm_provider.Input_budget.resolve_context_limit
           (Runtime_account_access.api_declaration sealed))
    | Some (_ : Runtime_instance.t) | None -> fail "the primary runtime is not an HTTP one"
  in
  check (option int) "the slot's window is the one its requests are admitted against" admitted
    observation.window

(* The context is part of the id, so the order calls another runtime. The
   provider refused the same model on the same account. *)
let test_a_rest_outlives_a_change_of_the_context () =
  with_lane_config @@ fun ~path _resolved ->
  let noted_at = note_rate_limit primary ~retry_after:(Some 3600.0) in
  Runtime_config_commit.save_config_text ~runtime_config_path:path
    (runtime_toml ^ "max-context = 100000\n")
    |> require_ok "save a smaller context" |> ignore;
  let is_new (runtime : Runtime_instance.t) = not (List.mem runtime.id declared) in
  match List.filter is_new (Runtime.get_runtimes ()) with
  | [ runtime ] ->
    check (option (float 0.0)) "it waits for the time the provider stated"
      (Some (noted_at +. 3600.0))
      (Runtime_candidate_standing.stated_until ~now:(noted_at +. 1.0)
         ~quota_scope_of:(fun (runtime : Runtime_instance.t) -> Some runtime.quota_scope)
         ~candidate_backpressure_of:(fun (runtime : Runtime_instance.t) ->
           Some runtime.candidate_backpressure)
         runtime)
  | runtimes ->
    failf "one new runtime was expected, not %s"
      (String.concat ", " (List.map (fun (runtime : Runtime_instance.t) -> runtime.id) runtimes))

(* What a provider refuses, it refuses one account. *)
let forgets_the_rest_of_another_account ~runtime_id ~before ~after () =
  with_lane_config ~runtime_text:before @@ fun ~path _resolved ->
  ignore (note_rate_limit runtime_id ~retry_after:(Some 3600.0) : float);
  Runtime_config_commit.save_config_text ~runtime_config_path:path after
    |> require_ok "save another account" |> ignore;
  check bool "nothing is known of the other account" true
    (Option.is_none
       (Backpressure.candidate_backpressure ~now:(Unix.gettimeofday ())
          ~candidate:(candidate runtime_id)))

let test_a_rest_is_not_that_of_another_organisation =
  forgets_the_rest_of_another_account ~runtime_id:primary ~before:runtime_toml
    ~after:(runtime_toml ^ "[providers.openrouter.headers]\nX-Organization = \"other\"\n")

let test_a_rest_is_not_that_of_another_login_folder () =
  let with_kimi strip_env =
    Printf.sprintf
      {|%s
[providers.kimi]
protocol = "acp"
driver = "kimi_code"
command = "/definitely/missing/kimi"
strip-env = [%s]
[runtime.orders.kimi]
steps = [{ service = "kimi_code", model = "k" }]
[runtime.services.kimi_code.models.k]
max-context = 262144
|}
      runtime_toml strip_env
  in
  Masc_test_deps.with_process_env "KIMI_CODE_HOME" (Some "/fixture/kimi-folder")
    (forgets_the_rest_of_another_account ~runtime_id:"kimi.k" ~before:(with_kimi "")
       ~after:(with_kimi {|"KIMI_CODE_HOME"|}))

(* A job that gets steps in one request has them called by the lane that is
   running, whether a client or an API answers a step. *)
let test_a_saved_step_is_what_the_lane_calls () =
  let runtime_text =
    runtime_toml
    ^ "[providers.subscription]\nprotocol = \"claude-code\"\ncommand = \"claude\"\n\
       max-concurrent = 1\n"
  in
  with_lane_config ~runtime_text @@ fun ~path _resolved ->
  let step service model : Runtime_schema.order_step =
    { service = Runtime_service.of_name service; model; effort = None; thinking = None
    ; accounts = None; request = [] }
  in
  let edit =
    match
      Runtime_models_commit.edit_models ~runtime_config_path:path
        ~expected_source_revision:
          (Runtime_config_projection.config_observation ~path runtime_text).source_revision
        [ Runtime_models_edit.Set_job
            { job = Runtime_schema.Builtin Standalone_lane.Board_attention
            ; steps =
                Some
                  (Some
                     [ step "claude-code" "claude-haiku-5-5"; step "openrouter" "z-ai/glm-5.3-flash" ])
            ; enabled = None
            ; max_output_tokens = None } ]
    with
    | Ok edit -> edit
    | Error (Models_refused refusals) ->
      failf "refused: %s" (String.concat "; " (List.map Runtime_models_wire.refusal_text refusals))
    | Error (Models_source_conflict _) -> fail "the file changed under the test"
    | Error (Models_edit_failed detail) -> fail detail
  in
  check (list string) "the running registry follows the file" [] edit.unapplied;
  let registry = Registry.current () |> require_ok "registry after the save" in
  let resolved = Registry.resolve_lane registry ~lane_id:"board_attention_exact"
    |> require_ok "lane after the save" in
  check (list (pair string string)) "each step in turn, by its account and model"
    [ "subscription", "claude-haiku-5-5"; "openrouter", "z-ai/glm-5.3-flash" ]
    (List.map
       (fun runtime_id ->
          match Runtime.get_runtime_by_id runtime_id with
          | Some (runtime : Runtime_instance.t) -> runtime.provider.id, runtime.model.api_name
          | None -> failf "the lane calls %s, and no runtime has that id" runtime_id)
       (walked (order_at ~now:(Unix.gettimeofday ()) resolved)))

let test_rebound_account_observation env ~rate_limited () =
  let module Exact = Agent_core.Exact_output in
  let module Fixture = Exact_output_fixture in
  Eio.Switch.run @@ fun sw ->
  let behavior =
    if rate_limited then
      Fixture.Reply_with (fun _ _ -> `Too_many_requests, "{\"error\":{\"message\":\"rate limited\"}}")
    else Fixture.Reply (Fixture.openai_response (`Assoc ["ok", `Bool true]))
  in
  let server = Fixture.start_server ~sw ~net:env#net ~clock:env#clock behavior in
  let runtime_text =
    String.concat server.base_url
      (Str.split_delim (Str.regexp_string "https://openrouter.ai/api/v1") runtime_toml)
  in
  with_lane_config ~runtime_text @@ fun ~path resolved ->
  let old_candidate = candidate primary in
  let slot = List.hd (http_slots resolved) in
  let first = Exact.make_flow_candidate ~id:slot.slot_id ~admitted_target:slot.admitted_target
    |> require_ok "freeze old candidate" in
  let requirement = Exact.make_output_requirement
    ~schema:(`Assoc ["type", `String "object"]) ~minimum_guarantee:Exact.Json_syntax in
  let snapshot = Exact.snapshot_flow ~first ~rest:[]
    ~messages:[Llm_provider.Types.user_msg "return JSON"] requirement
    |> require_ok "freeze old flow" in
  let attempt = Exact.start_flow ~admission_class:Llm_provider.Admission_class.Standard snapshot |> require_ok "start old flow" in
  Masc_test_deps.with_process_env "OPENROUTER_API_KEY" (Some "synthetic-rebound-account")
    (fun () -> Runtime_config_commit.save_config_text ~runtime_config_path:path runtime_text
      |> require_ok "rebind same runtime ID" |> ignore);
  let new_candidate = candidate primary in
  check bool "changed account owns a different pressure cell" false
    (old_candidate == new_candidate);
  if not rate_limited then (
    Backpressure.note_rate_limit ~candidate:old_candidate ~retry_after:(Some 30.0);
    Backpressure.note_rate_limit ~candidate:new_candidate ~retry_after:(Some 30.0));
  let result = Lane.execute_flow_once ~resolved ~net:env#net ~clock:env#clock
    ~before_measurement_dispatch:(fun _ -> Ok ())
    ~on_measurement_terminal:(fun _ -> Ok ()) ~before_dispatch:(fun _ -> Ok ())
    ~before_advance:(fun ~failed:_ ~next:_ -> Ok ())
    ~validate:(fun _ -> Exact.Accept ()) attempt in
  check bool "fixture returned expected outcome" (not rate_limited) (Result.is_ok result);
  let limited candidate =
    match Backpressure.candidate_backpressure ~now:(Unix.gettimeofday ()) ~candidate with
    | Some { Backpressure.rate_limit = Some _; _ } -> true
    | Some { Backpressure.rate_limit = None; _ } | None -> false
  in
  check bool "old result updates original account" rate_limited (limited old_candidate);
  check bool "old result preserves new account" (not rate_limited) (limited new_candidate);
  check int "one real generation request" 1 (Atomic.get server.posts)

let execute_first_slot ?(before_dispatch = fun _ -> Ok ()) ?(advance = false) ?(before_advance = fun ~failed:_ ~next:_ -> Ok ())
    env (resolved : Registry.resolved_lane) ~validate =
  let module Exact = Agent_core.Exact_output in
  let freeze (slot : Registry.selected_slot) =
    Exact.make_flow_candidate ~id:slot.slot_id ~admitted_target:slot.admitted_target
    |> require_ok "freeze actual HTTP candidate" in
  let first = freeze (List.hd (http_slots resolved)) in
  let rest = if advance then List.map freeze (List.tl (http_slots resolved)) else [] in
  let requirement = Exact.make_output_requirement
    ~schema:(`Assoc ["type",`String "object"]) ~minimum_guarantee:Exact.Json_syntax in
  let snapshot = Exact.snapshot_flow ~first ~rest
    ~messages:[Llm_provider.Types.user_msg "return JSON"] requirement
    |> require_ok "freeze actual HTTP flow" in
  let attempt = Exact.start_flow ~admission_class:Llm_provider.Admission_class.Standard snapshot
    |> require_ok "start actual HTTP flow" in
  Lane.execute_flow_once ~resolved ~net:env#net ~clock:env#clock
    ~before_measurement_dispatch:(fun _ -> Ok ())
    ~on_measurement_terminal:(fun _ -> Ok ()) ~before_dispatch
    ~before_advance ~validate attempt

let with_http_observation_fixture ?(unreachable=false) env behavior f =
  Eio.Switch.run @@ fun sw ->
  let server = Exact_output_fixture.start_server ~sw ~net:env#net ~clock:env#clock behavior in
  let endpoint = if unreachable then "http://127.0.0.1:1" else server.base_url in
  let runtime_text = String.concat endpoint
    (Str.split_delim (Str.regexp_string "https://openrouter.ai/api/v1") runtime_toml) in
  with_lane_config ~runtime_text @@ fun ~path:_ resolved ->
  Runtime_quota_window.reset_for_testing ();
  Fun.protect ~finally:Runtime_quota_window.reset_for_testing @@ fun () ->
  f ~server resolved

let test_cancel_after_advance env () =
  let module Exact = Agent_core.Exact_output in
  let behavior = Exact_output_fixture.Reply_with (fun _ _ ->
    `Too_many_requests, {|{"error":{"message":"limited"}}|}) in
  with_http_observation_fixture env behavior @@ fun ~server resolved ->
  let second () =
    Backpressure.standing_evidence ~now:(Unix.gettimeofday ()) ~candidate:(candidate secondary)
  in
  let before = second () in
  let entering_second, release = Eio.Promise.create () in
  let before_dispatch (attempt : Exact.flow_attempt_receipt) =
    if String.equal attempt.visit.identity.candidate_id secondary then (
      Eio.Promise.resolve release ();
      Eio.Fiber.await_cancel ())
    else Ok () in
  Eio.Fiber.first
    (fun () ->
       ignore (execute_first_slot ~advance:true ~before_dispatch env resolved
           ~validate:(fun _ -> Exact.Accept ()));
       fail "the second visit should be cancelled before dispatch")
    (fun () -> Eio.Promise.await entering_second);
  check int "only the refused visit reached HTTP" 1 (Atomic.get server.posts);
  let now = Unix.gettimeofday () in
  check bool "the first visit's refusal survives cancellation" true
    (match Backpressure.candidate_backpressure ~now ~candidate:(candidate primary) with
     | Some { rate_limit = Some _; _ } -> true
     | _ -> false);
  check bool "cancellation leaves all evidence for the second slot unchanged" true
    (before = second ())

let test_raising_consumer env () =
  let module Fixture = Exact_output_fixture in
  let exception Consumer_stopped in
  let behavior = Fixture.Reply (Fixture.openai_response (`Assoc ["ok", `Bool true])) in
  with_http_observation_fixture env behavior @@ fun ~server resolved ->
  let candidate = candidate primary in
  Backpressure.note_rate_limit_at ~noted_at:(Unix.gettimeofday () -. 1.) ~candidate
    ~retry_after:None;
  check bool "the candidate starts marked" true
    (Option.is_some (Backpressure.candidate_backpressure ~now:(Unix.gettimeofday ()) ~candidate));
  (match execute_first_slot env resolved ~validate:(fun _ -> raise Consumer_stopped) with
   | exception Consumer_stopped -> ()
   | _ -> fail "the consumer exception must escape unchanged");
  check int "one HTTP answer" 1 (Atomic.get server.posts);
  let now = Unix.gettimeofday () in
  check bool "the transport answered before its consumer raised" true
    (Option.is_none (Backpressure.candidate_backpressure ~now ~candidate)
     && Option.is_some (snd (Backpressure.standing_evidence ~now ~candidate)))

let test_advance_cannot_republish_an_old_refusal env () =
  let module Exact = Agent_core.Exact_output in
  let module Fixture = Exact_output_fixture in
  let behavior = Fixture.Reply_with (fun index _ ->
    if index = 0 then `Too_many_requests, {|{"error":{"message":"limited"}}|}
    else `OK, Fixture.openai_response (`Assoc ["ok", `Bool true])) in
  List.iter (fun stop ->
    with_http_observation_fixture env behavior @@ fun ~server resolved ->
    let seen = ref None in
    let before_advance ~failed ~next:_ =
      let failed_at = match failed with
        | Exact.Flow_candidate_execution_failed { candidate; cause } ->
          check bool "the first HTTP result was a rate refusal" true
            (match cause.cause with
             | Exact.Provider_response_refused { refusal = Exact.Rate_limited; _ } -> true
             | _ -> false);
          Exact.generation_receipt_snapshot_execution_finished_at
            (Exact.receipt_snapshot candidate.receipt)
        | Exact.Flow_candidate_rejected _ -> None in
      let at = match failed_at with
        | None -> fail "expected a finished HTTP attempt"
        | Some at -> Float.succ at in
      check bool "the advance callback sees the refusal" true
        (Option.is_some (Backpressure.candidate_backpressure ~now:at ~candidate:(candidate primary)));
      seen := Some at;
      Backpressure.note_candidate_success_at ~candidate:(candidate primary)
        ~started_at:at ~answered_at:at;
      if stop then Error () else Ok () in
    let result = execute_first_slot ~advance:true ~before_advance env resolved
        ~validate:(fun _ -> Exact.Accept ()) in
    check bool "the callback observed the first refusal" true (Option.is_some !seen);
    check bool "callback controls the advance" (not stop) (Result.is_ok result);
    check int "each actual generation ran once" (if stop then 1 else 2) (Atomic.get server.posts);
    let now = Unix.gettimeofday () in
    check bool "the old refusal cannot reappear at flow completion" true
      (Option.is_none (Backpressure.candidate_backpressure ~now ~candidate:(candidate primary)));
    match result with
    | Error _ -> ()
    | Ok success ->
      let attempt = Exact.flow_success_candidate success.transport_success in
      let finished = Exact.generation_receipt_snapshot_execution_finished_at
          (Exact.receipt_snapshot attempt.receipt) in
      let _, answer = Backpressure.standing_evidence ~candidate:(candidate secondary) ~now in
      check (option (float 0.)) "the second answer keeps its own receipt time" finished
        (Option.map (fun (answer : Backpressure.answered) -> answer.at) answer))
    [false; true]

let test_http_payment_records_account_and_provider_reset env () =
  List.iter (fun retry_after ->
    let body = Yojson.Safe.to_string (`Assoc ["error",`Assoc
      (match retry_after with
       | None -> ["message",`String "account cannot pay"]
       | Some seconds -> ["retry_after",`Float seconds])]) in
    with_http_observation_fixture env
      (Exact_output_fixture.Reply_with (fun _ _ -> `Payment_required,body))
      (fun ~server resolved ->
        let before = Unix.gettimeofday () in
        let result = execute_first_slot env resolved
          ~validate:(fun _ -> Agent_core.Exact_output.Accept ()) in
        check bool "actual payment refusal ends the single-candidate flow" true (Result.is_error result);
        let after = Unix.gettimeofday () in
        let scope = runtime_scope primary in
        check bool "the declared slots share account quota authority" true
          (Runtime_quota_window.scope_equal scope (runtime_scope secondary));
        check bool "HTTP 402 records the shared account fact" true
          (Runtime_quota_window.is_exhausted ~scope:(runtime_scope secondary) ~now:after);
        (match Runtime_quota_window.spent ~scope ~now:after with
         | Some { cause = Refused Payment_refused; _ } -> ()
         | _ -> fail "HTTP 402 lost its payment source");
        (match retry_after,Runtime_quota_window.active_until ~scope ~now:after with
         | None,None -> ()
         | Some seconds,Some reset ->
           check bool "actual provider reset is preserved without a fallback cap" true
             (reset >= before +. seconds && reset <= after +. seconds)
         | None,Some _ | Some _,None -> fail "402 reset was invented or discarded");
        check bool "payment refusal creates no candidate rate or fake Fleet owner" true
          (Option.is_none (Backpressure.candidate_backpressure ~now:after ~candidate:(candidate primary)));
        let ordered = order_at ~now:after resolved in
        (match retry_after with
         | None ->
           check (list string) "an undated refusal walks both siblings in declared order"
             declared (walked ordered);
           check (list string) "and holds neither" [] (held_ids ordered)
         | Some _ ->
           check (list string) "a stated reset holds both siblings in declared order"
             declared (held_ids ordered);
           check (list string) "and walks neither" [] (walked ordered));
        check int "one actual HTTP generation refusal" 1 (Atomic.get server.posts)))
    [None;Some 3600.0]

let test_http_structured_403_records_quota env () =
  let body = {|{"error":{"code":"key_limit_exceeded","message":"402"}}|} in
  with_http_observation_fixture env
    (Exact_output_fixture.Reply_with (fun _ _ -> `Forbidden, body))
    (fun ~server resolved ->
      let result = execute_first_slot env resolved
        ~validate:(fun _ -> Agent_core.Exact_output.Accept ()) in
      let check_quota () =
        let scope = runtime_scope secondary in
        match Runtime_quota_window.spent ~scope ~now:(Unix.gettimeofday ()) with
        | Some { cause = Refused Provider_quota_refused; rest = Observed_until _ } -> ()
        | _ -> fail "a structured 403 should record provider quota"
      in
      check_quota ();
      (* The transport promotes structured 403 to a typed Hard_quota.
         Also exercise a direct refusal with the same dispatch evidence. *)
      Runtime_quota_window.reset_for_testing ();
      let module Exact = Agent_core.Exact_output in
      (match result with
       | Error (Exact.Flow_execution_terminal
           { cause = Exact.Flow_exact_execution_failed { candidate; _ }; _ }) ->
         Lane.For_testing.note_failure ~resolved candidate (Exact.Provider_response_refused
           { refusal = Exact.Payment_required; http_status = 403; retry_after_s = None });
         check_quota ()
       | _ -> fail "expected an HTTP failure receipt");
      check int "one HTTP refusal" 1 (Atomic.get server.posts))

let test_http_answer_ends_the_account_rest_before_semantic_validation env () =
  let refuse_until_a_reset () =
    Runtime_quota_window.note_exhausted ~source:Runtime_quota_window.Provider_quota_refused
      ~scope:(runtime_scope primary) ~resets_at:(Unix.gettimeofday () +. 3600.0) in
  List.iter (fun (reject,stated_reset,refused_under_way) ->
    with_http_observation_fixture env
      (Exact_output_fixture.Reply_with (fun _ _ ->
        (* A sibling of the account is refused after this call was sent. *)
        if refused_under_way then refuse_until_a_reset ();
        `OK, Exact_output_fixture.openai_response (`Assoc ["ok",`Bool true])))
      (fun ~server resolved ->
        let scope = runtime_scope primary in
        if stated_reset then refuse_until_a_reset ()
        else Runtime_quota_window.note_observed_exhausted ~source:Runtime_quota_window.Provider_quota_refused ~scope;
        Backpressure.note_rate_limit ~candidate:(candidate primary) ~retry_after:(Some 180.0);
        Backpressure.note_failed_attempt ~candidate:(candidate primary) ~failure:Server_error
          ~recorded_by:(Backpressure.keeper_recorder ~keeper_name:"exact-answer-fixture");
        let result = execute_first_slot env resolved ~validate:(fun _ ->
          if reject then Agent_core.Exact_output.Reject_and_advance "domain rejected the answer"
          else Agent_core.Exact_output.Accept ()) in
        check bool "actual response has the expected semantic result" (not reject) (Result.is_ok result);
        let now = Unix.gettimeofday () in
        check bool "actual answer clears candidate rate and old Fleet mark" true
          (Option.is_none (Backpressure.candidate_backpressure ~now ~candidate:(candidate primary)));
        check bool "only an answer to a call sent after the refusal ends its rest" refused_under_way
          (Runtime_quota_window.is_exhausted ~scope ~now);
        check int "semantic validation never dispatches another candidate" 1 (Atomic.get server.posts)))
    [false,false,false; true,false,false; false,true,false; false,true,true]

(* The real HTTP attempt supplies all receipt, candidate and flow evidence.
   Only its public failure cause is replaced with a typed Hard_quota port;
   the loopback provider itself did not return that typed transport result. *)
let test_typed_quota_uses_actual_generation_dispatch_receipt env () =
  List.iter (fun unreachable ->
    with_http_observation_fixture ~unreachable env
      (Exact_output_fixture.Reply_with (fun _ _ -> `Service_unavailable,"unavailable"))
      (fun ~server resolved ->
        let module Exact = Agent_core.Exact_output in
        let result = execute_first_slot env resolved ~validate:(fun _ -> Exact.Accept ()) in
        (match result with
          | Error (Exact.Flow_execution_terminal
              {cause=Exact.Flow_exact_execution_failed {candidate;cause;evidence};_}) ->
            let dispatch = Exact.flow_evidence_generation_dispatch evidence in
            check bool "actual evidence has the expected dispatch fact" (not unreachable)
              (match dispatch with Exact.Generation_dispatch_started -> true | Exact.No_generation_dispatch -> false);
            check int "the actual receipt retains its generation count" (if unreachable then 0 else 1)
              (Exact.receipt_dispatch_count cause.receipt);
            Lane.For_testing.note_failure ~resolved candidate (Exact.Completion_failed
              {error=Llm_provider.Http_error.ProviderFailure
                 {kind=Hard_quota {retry_after=None};message="typed quota fixture port"};dispatch})
          | Ok _ | Error (Exact.Flow_execution_terminal
              {cause=(Exact.Flow_attempt_already_started _ | Exact.Flow_attempt_start_failed _
                | Exact.Flow_measurement_start_failed _ | Exact.Flow_before_measurement_dispatch_callback_failed _
                | Exact.Flow_measurement_terminal_callback_failed _ | Exact.Flow_before_dispatch_callback_failed _
                | Exact.Flow_before_advance_callback_failed _ | Exact.Flow_candidates_exhausted _);_})
          | Error (Exact.Flow_semantic_candidates_exhausted _) ->
            fail "fixture did not produce an actual generation failure receipt");
        check bool "only dispatched typed quota records account authority" (not unreachable)
          (Runtime_quota_window.is_exhausted ~scope:(runtime_scope primary) ~now:(Unix.gettimeofday ()));
        check bool "typed quota creates no ownerless Fleet failure" true
          (Option.is_none (Backpressure.candidate_backpressure ~now:(Unix.gettimeofday ())
             ~candidate:(candidate primary)));
        check int "observed dispatch count agrees with actual server requests" (if unreachable then 0 else 1)
          (Atomic.get server.posts)))
    [false;true]

let test_http_credential_refusal_records_operator_observation env () =
  List.iter (fun status ->
    with_http_observation_fixture env
      (Exact_output_fixture.Reply_with (fun _ _ -> status, {|{"error":"forbidden"}|}))
      (fun ~server resolved ->
        let scope = runtime_scope primary in
        Runtime_credential_refusal.note_answered ~scope;
        check (option (float 0.0)) "scope starts without a credential refusal" None
          (Runtime_credential_refusal.refused_at ~scope);
        let before = Unix.gettimeofday () in
        let result = execute_first_slot env resolved ~validate:(fun _ -> Agent_core.Exact_output.Accept ()) in
        check bool "the provider refused generation" true (Result.is_error result);
        let after = Unix.gettimeofday () in
        (match Runtime_credential_refusal.refused_at ~scope with
         | Some at ->
           check bool "credential refusal timestamp is recorded on the scope" true
             (at >= before && at <= after)
         | None -> fail "401/403 credential refusal was dropped");
        let ordered = order_at ~now:after resolved in
        check (list string) "credential observation does not hold or reorder slots" declared
          (walked ordered);
        check int "one actual HTTP generation refusal" 1 (Atomic.get server.posts)))
    [`Unauthorized; `Forbidden]

let () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Fun.protect ~finally:Fs_compat.clear_fs @@ fun () ->
  run "Exact lane backpressure"
    [ "order", [
        test_case "a Retry-After holds the slot until its time" `Quick
          test_retry_after_holds_the_slot_until_its_time;
        test_case "an unhinted rate limit rests the configured floor, then returns" `Quick
          test_unhinted_rate_limit_rests_the_floor_then_returns;
        test_case "a provider hint outlives the fallback cap" `Quick
          test_provider_hint_outlives_the_fallback_cap;
        test_case "an answer clears the rest" `Quick test_answer_clears_the_rest;
        test_case "a lane of held slots walks none" `Quick test_every_slot_held_walks_none;
        test_case "a stated account reset holds every slot on it" `Quick
          test_stated_account_reset_holds_every_slot_on_it ];
      "model settings", [
        test_case "a saved step is what the lane calls" `Quick
          test_a_saved_step_is_what_the_lane_calls ];
      "account rebind", [
        test_case "unchanged save preserves shared registry pressure" `Quick
          test_unchanged_save_shares_pressure_cell;
        test_case "a rest outlives a change of the context" `Quick
          test_a_rest_outlives_a_change_of_the_context;
        test_case "a rest is not that of another organisation" `Quick
          test_a_rest_is_not_that_of_another_organisation;
        test_case "a rest is not that of another login folder" `Quick
          test_a_rest_is_not_that_of_another_login_folder;
        test_case "old refusal does not rate-limit new account" `Quick
          (test_rebound_account_observation env ~rate_limited:true);
        test_case "old success does not clear new account rest" `Quick
          (test_rebound_account_observation env ~rate_limited:false) ];
      "HTTP account observations", [
        test_case "a refusal survives cancellation of the next dispatch" `Quick
          (test_cancel_after_advance env);
        test_case "an answer survives a raising consumer" `Quick
          (test_raising_consumer env);
        test_case "a completed refusal cannot cross an intervening success" `Quick
          (test_advance_cannot_republish_an_old_refusal env);
        test_case "actual payment refusal records account and provider reset" `Quick
          (test_http_payment_records_account_and_provider_reset env);
        test_case "structured HTTP 403 records provider quota" `Quick
          (test_http_structured_403_records_quota env);
        test_case "actual answer ends the account rest before semantic validation" `Quick
          (test_http_answer_ends_the_account_rest_before_semantic_validation env);
        test_case "typed quota port respects actual generation dispatch receipts" `Quick
          (test_typed_quota_uses_actual_generation_dispatch_receipt env);
        test_case "HTTP 401 and 403 record credential refusal without holding slots" `Quick
          (test_http_credential_refusal_records_operator_observation env) ] ]
