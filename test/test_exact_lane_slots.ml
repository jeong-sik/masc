(* Exact lane slots as the walker walks them (RFC
   exact-lane-walks-one-slot-list sections 3.3 to 3.6). No runtime is
   configured in this process, so every CLI slot names an unknown runtime:
   these cases cover what the walk decides before any client could run. *)

open Alcotest
open Masc
module Slots = Exact_lane_slots
module Walk = Exact_lane_walk
module Exact = Agent_core.Exact_output

let requirement =
  Exact.make_output_requirement
    ~schema:(`Assoc [ "type", `String "object" ])
    ~minimum_guarantee:Exact.Json_syntax
;;

let unknown_runtime runtime_id = Slots.Cli_slot { runtime_id; runtime = None }

(* An admitted HTTP target, so a slot can carry a real target. *)
let admitted_target ?max_context () =
  let target : Exact.declared_target =
    { target_ref = "openrouter.probe"
    ; binding =
        Llm_provider.Provider_config.make
          ~kind:Llm_provider.Provider_config.OpenAI_compat
          ~provider_id:"openrouter" ~model_id:"z-ai/glm-5.3-flash" ?max_context
          ~base_url:"https://openrouter.ai/api/v1" ~request_path:"/chat/completions" ()
    ; credential = Exact.Credential_not_declared
    ; body_timeout_s = None
    ; model_declaration = Exact.No_model_declaration
    }
  in
  match Exact.load_resolver_snapshot ~catalog:(Exact.Embedded_with_targets [ target ]) () with
  | Error (_ : Exact.resolver_snapshot_error) -> fail "the fixture's resolver did not load"
  | Ok snapshot ->
    (match Exact.admit_target_ref snapshot target.target_ref with
     | Ok admitted -> admitted
     | Error (_ : Exact.target_catalog_admission_error) ->
       fail "the fixture's target was refused")
;;

let rests_on failure = Slots.rests (Slots.Cli_failed { runtime_id = "cli.a"; failure })

let test_slot_input_budget () =
  let module Budget = Llm_provider.Input_budget in
  let slot_id = "openrouter.probe" in
  let target = admitted_target ~max_context:3 () in
  let context = Result.get_ok (Budget.resolve_context_limit (Exact.projection_target target).config) in
  check int "the deployment narrows the model's window" 3 context;
  let observation : Runtime_exact_output_registry.runtime_observation =
    { candidate = Runtime_candidate_backpressure.create_candidate ~binding:(Http_binding_unavailable slot_id)
    ; quota_scope = Runtime_quota_window.scope_of_credential ~provider_id:slot_id None
    ; window = Some context }
  in
  let limit output =
    let admitted_target = Exact.admitted_target_with_max_tokens target output in
    Slots.input_budget (Http_slot { slot_id; admitted_target; runtime_observation = Some observation })
    |> Option.map Budget.to_int
  in
  check (option int) "one token left for generation" (Some (context - 1)) (limit 1);
  check (option int) "the same published runtime on a second lane" (Some (context - 2)) (limit 2);
  check (option int) "reserving the whole window leaves no input budget" None (limit context);
  check (option int) "the reservation exceeds the window" None (limit (context + 1));
  check bool "an absent client contributes no capacity" true
    (Option.is_none (Slots.input_budget (unknown_runtime "ghost.a")))
;;

let test_a_cli_refusal_rests_only_on_its_account_standing () =
  check bool "a slot its provider holds rests" true
    (rests_on (Keeper_lane_cli_oneshot.Held { runtime_id = "cli.a"; until = 0. }));
  check bool "an unreadable answer does not rest" false
    (rests_on
       (Keeper_lane_cli_oneshot.Invalid_json_output { runtime_id = "cli.a"; detail = "not json" }));
  check bool "a request that cannot be one prompt does not rest" false
    (Slots.rests (Slots.Cli_unfit { runtime_id = "cli.a" }));
  check bool "a slot that cannot be a flow candidate does not rest" false
    (Slots.rests (Slots.Http_unfit { slot_id = ""; reason = "the slot has a blank id" }))
;;

let test_the_registry_lists_cli_slots_in_declared_order () =
  let slots =
    Slots.of_resolved_lane
      { Runtime_exact_output_registry.slots =
          [ Cli { runtime_id = "ghost.a" }; Cli { runtime_id = "ghost.b" } ]
      }
  in
  check (list string) "the CLI slots in declared order" [ "ghost.a"; "ghost.b" ]
    (List.map Slots.id slots);
  check bool "a CLI slot with no runtime takes no seat" true
    (List.for_all
       (fun slot ->
          match Slots.seats ~admission_class:Llm_provider.Admission_class.Standard slot with
          | Walk.Refused_before_seat -> true
          | Walk.Seats_of _ -> false)
       slots)
;;

let failure_names passed =
  List.map
    (function
      | Walk.Failed
          { slot
          ; failure = Slots.Cli_failed { runtime_id = _; failure = Keeper_lane_cli_oneshot.Unknown_runtime _ }
          } -> "unknown " ^ Slots.id slot
      | Walk.Failed { slot = _; failure = Slots.Http_unfit { slot_id = _; reason = _ } } ->
        "unfit"
      | Walk.Failed { slot; failure = _ } -> "other failure " ^ Slots.id slot
      | Walk.Held { slot; until = _ } -> "held " ^ Slots.id slot)
    passed
;;

(* A walk over [slots] with a runner that counts its runs. *)
let walk_counting ?cli_images env slots =
  let ran = ref 0 in
  let runner ~runtime:_ ~system_prompt:_ ~output_schema:_ ~prompt:_ =
    incr ran;
    Ok "{}"
  in
  let proceed _ = Ok () in
  let result =
    Slots.walk
      ?cli_images
      ~runner
      ~net:(Eio.Stdenv.net env)
      ~clock:(Eio.Stdenv.clock env)
      ~base_dir:"."
      ~caller:Standalone_lane.Keeper_work
      ~messages:[]
      ~requirement
      ~cli_request:(Some { Slots.system_prompt = ""; prompt = "say {}" })
      ~before_measurement_dispatch:proceed
      ~on_measurement_terminal:proceed
      ~before_dispatch:proceed
      ~validate_http:(fun (_ : Exact.flow_success) -> Exact.Reject_and_advance "unused")
      ~validate_cli:(fun (_ : Yojson.Safe.t) -> Ok ())
      ~before_cli_visit:(fun ~runtime_id:_ -> Ok ())
      ~on_failed:(fun ~failed:_ -> Ok ())
      ~on_advance:(fun ~failed:_ ~next:_ -> Ok ())
      slots
  in
  result, !ran
;;

let test_picture_cannot_take_a_seat_without_media_evidence () =
  Eio_main.run
  @@ fun env ->
  let cli_images =
    [ { Official_client_oneshot.media_type = "image/png"
      ; base64_data = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGP4z8AAAAMBAQDJ/pLvAAAAAElFTkSuQmCC"
      } ]
  in
  match walk_counting ~cli_images env [ unknown_runtime "ghost.a" ] with
  | Walk.Exhausted
      { passed = [ Walk.Failed { failure = Slots.Cli_unfit { runtime_id }; _ } ]; _ }, ran ->
    check string "the missing runtime cannot accept a picture" "ghost.a" runtime_id;
    check int "no text fallback" 0 ran
  | _ -> fail "a missing runtime cannot establish image capability"
;;

(* An unknown runtime is passed as its typed failure, and no client runs. *)
let test_a_cli_slot_with_no_runtime_fails_without_running_a_client () =
  Eio_main.run
  @@ fun env ->
  match walk_counting env [ unknown_runtime "ghost.a"; unknown_runtime "ghost.b" ] with
  | Walk.Exhausted { passed; standing }, ran ->
    check (list string) "each slot failed as unknown" [ "unknown ghost.a"; "unknown ghost.b" ]
      (failure_names passed);
    check bool "an unknown runtime is not a rest" false
      (match standing with
       | Walk.Every_slot_resting -> true
       | Walk.Not_every_slot_resting -> false);
    check int "no client ran" 0 ran
  | (Walk.Answered _ | Walk.Stopped _), (_ : int) -> fail "the walk was meant to be exhausted"
;;

(* Inside a run's capture, each unknown runtime is recorded as the
   one-shot's refusal, in walk order, with nothing dispatched. *)
let test_a_run_capture_records_each_unknown_runtime_as_not_run () =
  Eio_main.run
  @@ fun env ->
  let capture = Exact_lane_slot_capture.create () in
  let (_ : (_, _, _, _) Slots.walk_result * int) =
    Exact_lane_slot_capture.with_capture capture (fun () ->
      walk_counting env [ unknown_runtime "ghost.a"; unknown_runtime "ghost.b" ])
  in
  match Exact_lane_slot_capture.observations capture with
  | None -> fail "the capture recorded nothing"
  | Some observations ->
    check (list string) "one observation per slot, in walk order" [ "ghost.a"; "ghost.b" ]
      (List.map (fun (observation : Exact_lane_slot_observation.t) -> observation.slot_id)
         observations);
    check bool "each is the client's refusal, not dispatched" true
      (List.for_all
         (fun (observation : Exact_lane_slot_observation.t) ->
            (not observation.generation_dispatched)
            &&
            match observation.outcome with
            | Exact_lane_slot_observation.Cli_failed cli ->
              not (Keeper_exact_walk_failure.cli_was_dispatched cli)
            | Exact_lane_slot_observation.Unresolved
            | Exact_lane_slot_observation.Accepted
            | Exact_lane_slot_observation.Semantic_rejected
            | Exact_lane_slot_observation.Admission_rejected _
            | Exact_lane_slot_observation.Execution_failed _ -> false)
         observations)
;;

let test_memory_capture_unwinds () =
  Eio_main.run
  @@ fun env ->
  let count outcome =
    let labels =
      [ "lane", "librarian_memory"; "operation", "make_room"; "transport", "cli"
      ; "outcome", outcome; "coverage", "not_dispatched" ]
    in
    Otel_metric_store.metric_value_or_zero Keeper_metrics.(to_string MemoryModelVisits) ~labels ()
  in
  let visits () = count "failed" in
  let tokens () = Otel_metric_store.metric_total Keeper_metrics.(to_string MemoryModelTokens) in
  let before, held, reported = visits (), count "held", tokens () in
  let visit () = walk_counting env [ unknown_runtime "ghost.a"; unknown_runtime "ghost.b" ] in
  let exception Stop in
  let stop () =
    Exact_lane_slot_capture.cli_not_run
      (Keeper_lane_cli_oneshot.Held { runtime_id = "held"; until = 500. });
    let _, ran = visit () in
    check int "no client started" 0 ran;
    raise Stop
  in
  let dispatches = ref 0 in
  check_raises "the producer's exception reaches its caller" Stop
    (fun () -> Memory_lane_usage.observe ~on_dispatch:(fun () -> incr dispatches) Make_room stop);
  check int "a held or unserved client supplies no dispatch" 0 !dispatches;
  check (float 0.) "the provider hold is separate" 1. (count "held" -. held);
  check (float 0.) "both observed skips survive" 2. (visits () -. before);
  check (float 0.) "no usage was invented" reported (tokens ());
  let _, _ = visit () in
  check (float 0.) "the next walk is outside memory" 2. (visits () -. before)
;;

(* One endpoint, one class, three simultaneous requests. Each reads the
   event of its own grant while the other two cannot take the permit. *)
let test_memory_waits_share_the_endpoint () =
  let module Admission = Llm_provider.Provider_admission in
  let module Config = Llm_provider.Provider_config in
  let module Bus = Agent_core.Event_bus in
  Eio_main.run @@ fun env ->
  Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 10. @@ fun () ->
  Eio.Switch.run @@ fun sw ->
  let bus = Bus.create () in
  let sub =
    Runtime_event_bus.subscribe ~capacity:8 ~overflow:Bus.Drop_oldest
      ~purpose:"memory wait attribution" bus
  in
  Eio.Switch.on_release sw (fun () -> Runtime_event_bus.unsubscribe bus sub);
  Provider_admission_events.install ~sw bus;
  let config =
    Config.make ~kind:Config.OpenAI_compat ~model_id:"test"
      ~base_url:"http://memory-waits.test:1" ~request_path:"/v1/chat/completions"
      ~max_concurrent_requests:1 ()
  in
  let take () = snd (Admission.take_first_seat ((), Admission.Endpoint_seats config) Seq.empty) in
  let request expected () =
    let seat = take () in
    Fun.protect ~finally:(fun () -> Admission.release_seat seat) (fun () ->
      match Runtime_event_bus.drain sub with
      | [ { payload = Bus.Custom ("masc.provider_admission.waited", `Assoc fields); _ } ] ->
        let field key = Option.map Yojson.Safe.Util.to_string (List.assoc_opt key fields) in
        check (option string) "granted" (Some "granted") (field "outcome");
        check (pair (option string) (option string)) "only this producer's labels"
          expected (field "lane", field "operation")
      | _ -> fail "expected a single queued endpoint grant")
  in
  let held = take () in
  let rec release_when_queued () =
    match Admission.snapshot_for ~config with
    | Some snapshot when snapshot.queue_length = 3 -> Admission.release_seat held
    | Some _ | None -> Eio.Fiber.yield (); release_when_queued ()
  in
  let ordinary () =
    let exception Stop in
    (try Memory_lane_usage.observe Molt (fun () -> raise Stop) with Stop -> ());
    request (None, None) ()
  in
  Fun.protect ~finally:(fun () -> Admission.release_seat held) (fun () ->
    Eio.Fiber.all
      [ (fun () -> Memory_lane_usage.observe Read_range
            (request (Some "librarian_memory", Some "read_range")))
      ; (fun () -> Memory_lane_usage.observe Classify
            (request (Some "workspace_memory_curator", Some "classify")))
      ; ordinary
      ; release_when_queued
      ])
;;

(* A slot whose own declaration cannot start a flow is a failed visit, not a
   stop: RFC section 3.3 Q1 stops the walk only for masc's own failure. *)
let test_a_slot_its_own_declaration_cannot_start_does_not_stop_the_walk () =
  Eio_main.run
  @@ fun env ->
  let ran = ref 0 in
  let runner ~runtime:_ ~system_prompt:_ ~output_schema:_ ~prompt:_ =
    incr ran;
    Ok "{}"
  in
  let proceed _ = Ok () in
  let slot : Runtime_exact_output_registry.selected_slot =
    { slot_id = ""; admitted_target = admitted_target (); runtime_observation = None }
  in
  let slots =
    Slots.of_resolved_lane
      { Runtime_exact_output_registry.slots = [ Http slot; Cli { runtime_id = "ghost.b" } ] }
  in
  match
    Slots.walk
      ~runner
      ~net:(Eio.Stdenv.net env)
      ~clock:(Eio.Stdenv.clock env)
      ~base_dir:"."
      ~caller:Standalone_lane.Keeper_work
      ~messages:[]
      ~requirement
      ~cli_request:(Some { Slots.system_prompt = ""; prompt = "say {}" })
      ~before_measurement_dispatch:proceed
      ~on_measurement_terminal:proceed
      ~before_dispatch:proceed
      ~validate_http:(fun (_ : Exact.flow_success) -> Exact.Reject_and_advance "unused")
      ~validate_cli:(fun (_ : Yojson.Safe.t) -> Ok ())
      ~before_cli_visit:(fun ~runtime_id:_ -> Ok ())
      ~on_failed:(fun ~failed:_ -> Ok ())
      ~on_advance:(fun ~failed:_ ~next:_ -> Ok ())
      slots
  with
  | Walk.Exhausted { passed; standing } ->
    check (list string) "the blank slot is a failed visit, then the cli slot fails"
      [ "unfit"; "unknown ghost.b" ] (failure_names passed);
    check bool "neither failure is a rest" false
      (match standing with
       | Walk.Every_slot_resting -> true
       | Walk.Not_every_slot_resting -> false);
    check int "no client ran" 0 !ran
  | Walk.Answered _ | Walk.Stopped _ ->
    fail "a slot's own declaration error must not stop the walk"
;;

let () =
  run
    "exact_lane_slots"
    [ ( "slots"
      , [ test_case
            "a cli refusal rests only on the account's standing"
            `Quick
            test_a_cli_refusal_rests_only_on_its_account_standing
        ; test_case
            "each HTTP lane reserves its own output from the shared runtime"
            `Quick
            test_slot_input_budget
        ; test_case
            "the registry lists slots of either kind in declared order"
            `Quick
            test_the_registry_lists_cli_slots_in_declared_order
        ; test_case
            "missing runtime carries no image admission"
            `Quick
            test_picture_cannot_take_a_seat_without_media_evidence
        ; test_case
            "a cli slot with no runtime fails without running a client"
            `Quick
            test_a_cli_slot_with_no_runtime_fails_without_running_a_client
        ; test_case
            "a slot its own declaration cannot start does not stop the walk"
            `Quick
            test_a_slot_its_own_declaration_cannot_start_does_not_stop_the_walk
        ; test_case
            "a run capture records each unknown runtime as not run"
            `Quick
            test_a_run_capture_records_each_unknown_runtime_as_not_run
        ; test_case "a memory walk records skips and preserves exceptions" `Quick
            test_memory_capture_unwinds
        ; test_case "memory and ordinary waits share a seat without sharing labels" `Quick
            test_memory_waits_share_the_endpoint
        ] )
    ]
;;
