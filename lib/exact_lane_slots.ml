module Exact = Agent_core.Exact_output
module Oneshot = Keeper_lane_cli_oneshot
module Registry = Runtime_exact_output_registry
module Provider_admission = Llm_provider.Provider_admission

type t =
  | Http_slot of Registry.selected_slot
  | Cli_slot of
      { runtime_id : string
      ; runtime : Runtime_instance.t option
      }

let of_resolved_lane (resolved : Registry.resolved_lane) =
  List.map
    (function
      | Registry.Http slot -> Http_slot slot
      | Registry.Cli { runtime_id } ->
        Cli_slot { runtime_id; runtime = Runtime.get_runtime_by_id runtime_id })
    resolved.slots
;;

let id = function
  | Http_slot (slot : Registry.selected_slot) -> slot.slot_id
  | Cli_slot { runtime_id; runtime = _ } -> runtime_id
;;

(* The input window a request to the slot is admitted against: the window
   the registry froze with an HTTP slot's target, and a CLI runtime's
   resolved max-context. [None] when the slot declares none. *)
let window = function
  | Http_slot (slot : Registry.selected_slot) ->
    Option.bind slot.runtime_observation (fun (observation : Registry.runtime_observation) ->
      observation.window)
  | Cli_slot { runtime = Some runtime; runtime_id = _ } ->
    Option.map fst (Runtime_instance.resolve_max_context_of_runtime runtime)
  | Cli_slot { runtime = None; runtime_id = _ } -> None
;;

let kind = function
  | Http_slot (_ : Registry.selected_slot) -> Exact_lane_walk.Http
  | Cli_slot { runtime_id = _; runtime = _ } -> Exact_lane_walk.Cli
;;

let quota_scope_of = function
  | Http_slot (slot : Registry.selected_slot) ->
    Option.map
      (fun (observation : Registry.runtime_observation) -> observation.quota_scope)
      slot.runtime_observation
  | Cli_slot { runtime; runtime_id = _ } ->
    Option.map Runtime_instance.quota_scope_of_runtime runtime
;;

(* HTTP visits publish through Runtime_exact_lane_backpressure. The
   official client owns its own typed result, including the distinction
   between an account quota and a candidate rate limit. *)
let candidate_backpressure_of = function
  | Http_slot (slot : Registry.selected_slot) ->
    Option.map
      (fun (observation : Registry.runtime_observation) -> observation.candidate)
      slot.runtime_observation
  | Cli_slot { runtime; runtime_id = _ } ->
    Option.map (fun (runtime : Runtime_instance.t) -> runtime.candidate_backpressure) runtime
;;

let is_official_client (runtime : Runtime_instance.t) =
  match Runtime_execution.checkpoint_owner runtime.execution with
  | Runtime_execution.Official_client -> true
  | Runtime_execution.Masc_agent_core -> false
;;

let provider_id (runtime : Runtime_instance.t) = runtime.provider.Runtime_schema.id

let account_scheduler runtime =
  if is_official_client runtime
  then Runtime_official_client_seats.scheduler ~provider_id:(provider_id runtime)
  else None
;;

let limiting_scheduler runtime =
  if is_official_client runtime
  then Runtime_official_client_seats.limiting ~provider_id:(provider_id runtime)
  else None
;;

let seats ~admission_class = function
  | Http_slot (slot : Registry.selected_slot) ->
    (match Exact.target_seats ~admission_class slot.admitted_target with
     | Ok source -> Exact_lane_walk.Seats_of source
     | Error (_ : Exact.target_selection_error) -> Exact_lane_walk.Refused_before_seat)
  | Cli_slot { runtime = None; runtime_id = _ } -> Exact_lane_walk.Refused_before_seat
  | Cli_slot { runtime = Some runtime; runtime_id = _ } ->
    (match account_scheduler runtime with
     | Some scheduler ->
       Exact_lane_walk.Seats_of (Provider_admission.Scheduler_seats { scheduler; admission_class })
     | None -> Exact_lane_walk.Refused_before_seat)
;;

type cli_request =
  { system_prompt : string
  ; prompt : string
  }

type ('accepted, 'rejection) answer =
  | Http_answered of
      { slot_id : string
      ; success : ('accepted, 'rejection) Exact.validated_flow_success
      }
  | Cli_answered of
      { runtime_id : string
      ; accepted : 'accepted
      }

type ('rejection, 'record_error) failure =
  | Http_failed of
      { slot_id : string
      ; error : ('record_error, 'rejection) Exact.validated_flow_error
      }
  | Cli_failed of
      { runtime_id : string
      ; failure : Oneshot.failure
      }
  | Cli_rejected of
      { runtime_id : string
      ; rejection : 'rejection
      }
  | Cli_unfit of { runtime_id : string }
  | Cli_seats_unpublished of
      { runtime_id : string
      ; provider_id : string
      }
  | Http_unfit of
      { slot_id : string
      ; reason : string
      }

type ('rejection, 'record_error, 'wait_end) stop =
  | Cli_rerouted of { runtime_id : string; failure : Oneshot.failure }
  | Http_unstartable of
      { slot_id : string
      ; reason : string
      }
  | Http_stopped of
      { slot_id : string
      ; error : ('record_error, 'rejection) Exact.validated_flow_error
      }
  | Record_failed of 'record_error
  | Wait_ended of 'wait_end

type no_wait_end = |

let rests = function
  | Http_failed { slot_id = _; error = Exact.Flow_execution_terminal { cause; prior_rejections = _ } }
    ->
    (match Exact.flow_execution_binding_standing cause with
     | Exact.Every_binding_resting -> true
     | Exact.Not_every_binding_resting -> false)
  | Http_failed { slot_id = _; error = Exact.Flow_semantic_candidates_exhausted _ } -> false
  | Cli_failed { runtime_id = _; failure } -> Oneshot.refused_for_binding_rest failure
  | Cli_rejected _ | Cli_unfit _ | Cli_seats_unpublished _ -> false
  | Http_unfit _ -> false
;;

type ('accepted, 'rejection, 'record_error, 'wait_end) walk_result =
  ( t
    , ('accepted, 'rejection) answer
    , ('rejection, 'record_error) failure
    , ('rejection, 'record_error, 'wait_end) stop )
    Exact_lane_walk.walk_result

(* Why one candidate could not become a flow: the slot's own declaration, or
   masc failing to give the flow an identity. The first settles only this slot
   (RFC section 3.3 Q1); the second is masc's own failure and ends the walk. *)
type start_refusal =
  | Slot_unfit of string
  | Identity_unavailable of string
;;

let start_one_candidate_flow ~admission_class ~messages ~requirement (slot : Registry.selected_slot)
  =
  match Exact.make_flow_candidate ~id:slot.slot_id ~admitted_target:slot.admitted_target with
  | Error Exact.Blank_flow_candidate_id -> Error (Slot_unfit "the slot has a blank id")
  | Ok first ->
    (match Exact.snapshot_flow ~first ~rest:[] ~messages requirement with
     | Error
         (Exact.Duplicate_flow_candidate_id
           { candidate_id; first_position = _; duplicate_position = _ }) ->
       Error (Slot_unfit ("the slot is named twice: " ^ candidate_id))
     | Ok snapshot ->
       (match Exact.start_flow ~admission_class snapshot with
        | Ok attempt -> Ok attempt
        | Error (Exact.Flow_id_generation_failed detail) -> Error (Identity_unavailable detail)))
;;

let visit_http
      ~net
      ~clock
      ~admission_class
      ~messages
      ~requirement
      ~before_measurement_dispatch
      ~on_measurement_terminal
      ~before_dispatch
      ~validate
      (slot : Registry.selected_slot)
      seat
  =
  match start_one_candidate_flow ~admission_class ~messages ~requirement slot with
  | Error (Slot_unfit reason) -> Exact_lane_walk.Advance (Http_unfit { slot_id = slot.slot_id; reason })
  | Error (Identity_unavailable reason) ->
    Exact_lane_walk.Stop (Http_unstartable { slot_id = slot.slot_id; reason })
  | Ok attempt ->
    let result =
      Exact_lane_slot_capture.flow attempt (fun () ->
        Runtime_exact_lane_backpressure.execute_flow_once
          ~resolved:{ Registry.slots = [ Registry.Http slot ] }
          ?seat
          ~net
          ~clock
          ~before_measurement_dispatch
          ~on_measurement_terminal
          ~before_dispatch
          (* The flow has no next candidate to move to, so it never calls
             this. The walk records the move to the next slot with its own
             [on_advance]. *)
          ~before_advance:(fun ~failed:_ ~next:_ -> Ok ())
          ~validate
          attempt)
    in
    (match result with
     | Ok success -> Exact_lane_walk.Answer (Http_answered { slot_id = slot.slot_id; success })
     | Error (Exact.Flow_semantic_candidates_exhausted _ as error) ->
       Exact_lane_walk.Advance (Http_failed { slot_id = slot.slot_id; error })
     | Error (Exact.Flow_execution_terminal { cause; prior_rejections = _ } as error) ->
       (match Exact.flow_execution_terminal_kind cause with
        | Exact.Advanceable_candidates_exhausted ->
          Exact_lane_walk.Advance (Http_failed { slot_id = slot.slot_id; error })
        | Exact.Non_advanceable_terminal ->
          Exact_lane_walk.Stop (Http_stopped { slot_id = slot.slot_id; error })))
;;

(* Why a CLI slot the walk reached without a seat runs no client. A slot
   the one-shot would refuse by itself is recorded as that refusal. *)
let unservable ~runtime_id runtime =
  let refused failure =
    Exact_lane_slot_capture.cli_not_run failure;
    Cli_failed { runtime_id; failure }
  in
  match runtime with
  | None -> refused (Oneshot.Unknown_runtime { runtime_id })
  | Some runtime ->
    if is_official_client runtime
    then Cli_seats_unpublished { runtime_id; provider_id = provider_id runtime }
    else refused (Oneshot.Not_an_official_client { runtime_id })
;;

type cli_model_guard =
  { model : string
  ; mutable unavailable : string list
  ; mutable rerouted : string option
  }

let guard_cli_model model = { model; unavailable = []; rerouted = None }

let note_model_refusal guard id = function
  | Fusion_official_client.Selection_unavailable -> guard.unavailable <- id :: guard.unavailable
  | Turn_rerouted -> guard.rerouted <- Some id
;;

let selection_unavailable guard id = List.mem id guard.unavailable

let visit_cli
      ?runner
      ~cli_model_guard
      ~cli_images
      ~base_dir
      ~requirement
      ~cli_request
      ~validate
      ~before_cli_visit
      ~runtime_id
      ~runtime
      seat
  =
  match seat, runtime with
  (* No seat: [seats] found no runtime, a runtime that is not an official
     client, or an account that published no seats. A seat with no runtime
     does not occur, because [seats] gives a slot without a runtime no seat
     source; it is matched so that every pair is written. *)
  | None, (Some (_ : Runtime_instance.t) | None) | Some (_ : Provider_admission.seat), None ->
    Exact_lane_walk.Advance (unservable ~runtime_id runtime)
  | Some (_ : Provider_admission.seat), Some (runtime : Runtime_instance.t)
    when not (String.equal runtime.id runtime_id) ->
    Exact_lane_walk.Advance (unservable ~runtime_id None)
  | Some (_ : Provider_admission.seat), Some (runtime : Runtime_instance.t) ->
    (match cli_request with
     | None -> Exact_lane_walk.Advance (Cli_unfit { runtime_id })
     | Some { system_prompt; prompt } ->
       (match before_cli_visit ~runtime_id with
        | Error record_error -> Exact_lane_walk.Stop (Record_failed record_error)
        | Ok () ->
          let started_at = Runtime_candidate_backpressure.mark_attempt_started () in
          let rerouted () =
            match cli_model_guard with
            | None -> false
            | Some guard -> guard.rerouted = Some runtime_id
          in
          let selected = match runner, cli_model_guard with
            | Some run, _ -> run
            | None, None -> Oneshot.default_runner ~base_dir ~images:cli_images
            | None, Some guard ->
              Oneshot.guarded_runner ~base_dir ~images:cli_images ~model:guard.model
                ~on_refusal:(note_model_refusal guard)
          in
          let checked ~runtime ~system_prompt ~output_schema ~prompt =
            match selected ~runtime ~system_prompt ~output_schema ~prompt with
            | Ok _ when rerouted () ->
              Error (Fusion_official_client.Setup_failure "a rerouted turn cannot supply a vote")
            | (Ok _ | Error _) as reply -> reply
          in
          let result =
             Exact_lane_slot_capture.run_selected_cli
               ~runner:checked
               ~base_dir
               ~runtime
               ~system_prompt
               ~requirement
               ~prompt
               ()
          in
          (* The default runner already owns the result and its time.
             Only an injected runner needs a
             writer here. It does not own the shared usage window. *)
          Option.iter (fun _ ->
            let candidate = runtime.candidate_backpressure in
            let at = Time_compat.now () in
            match result with
            | Error failure ->
              if Oneshot.refused_for_binding_rest failure then
                Runtime_candidate_backpressure.note_rate_limit_at
                  ~noted_at:at ~candidate ~retry_after:None
            | Ok _ ->
              Runtime_candidate_backpressure.note_candidate_success_at
                ~answered_at:at ~candidate ~started_at;
              Runtime_credential_refusal.note_answered_at ~answered_at:at
                ~scope:(Runtime_instance.quota_scope_of_runtime runtime))
            runner;
          (match result with
           | Error failure when rerouted () ->
             (* Stopping in this visit avoids queuing on a busy fallback.
                The first seat has already received the input. *)
             Exact_lane_walk.Stop (Cli_rerouted { runtime_id; failure })
           | Error failure ->
             Exact_lane_walk.Advance (Cli_failed { runtime_id; failure })
           | Ok json ->
             (match validate json with
              | Ok accepted ->
                Exact_lane_slot_capture.cli_outcome ~slot_id:runtime_id Exact_lane_slot_observation.Accepted;
                Exact_lane_walk.Answer (Cli_answered { runtime_id; accepted })
              | Error rejection ->
                Exact_lane_slot_capture.cli_outcome
                  ~slot_id:runtime_id
                  (Exact_lane_slot_observation.Cli_failed
                     (Keeper_exact_walk_failure.cli_invalid_domain_answer ~runtime_id));
                Exact_lane_walk.Advance (Cli_rejected { runtime_id; rejection })))))
;;

(* What the run's capture keeps of a slot passed without a visit, as the
   walks before this one kept it: a full HTTP slot as a candidate passed for
   its seats, a held CLI slot as the one-shot's held refusal. A held HTTP
   slot was left out before any flow, and a failed slot was recorded by its
   visit. *)
let record_pass = function
  | Exact_lane_walk.Seats_full (Http_slot slot) ->
    Exact_lane_slot_capture.http_not_sent ~slot_id:slot.slot_id Keeper_exact_walk_failure.Seats_full
  | Exact_lane_walk.Ruled_out (Held { slot = Cli_slot { runtime_id; runtime = _ }; until }) ->
    Exact_lane_slot_capture.cli_not_run (Oneshot.Held { runtime_id; until })
  | Exact_lane_walk.Seats_full (Cli_slot { runtime_id = _; runtime = _ })
  | Exact_lane_walk.Ruled_out
      (Held { slot = Http_slot _; until = _ } | Failed { slot = _; failure = _ }) -> ()
;;

let walk
      ?runner
      ?cli_model_guard
      ?(cli_images = [])
      ?await_stop
      ~net
      ~clock
      ~base_dir
      ~admission_class
      ~messages
      ~requirement
      ~cli_request
      ~before_measurement_dispatch
      ~on_measurement_terminal
      ~before_dispatch
      ~validate_http
      ~validate_cli
      ~before_cli_visit
      ~on_failed
      ~on_advance
      slots
  =
  (* Ineligible clients cannot compete for a seat. A free text-only client
     would otherwise be called ahead of a busy image target only to find that
     it cannot serve the prompt. Retain each unfit slot on exhaustion. *)
  let walked, unfit =
    match cli_request, cli_images with
    | Some _, [] -> slots, []
    | None, _ | Some _, _ :: _ ->
      List.partition_map
        (function
          | Http_slot (_ : Registry.selected_slot) as slot -> Either.Left slot
          | Cli_slot { runtime = Some runtime; _ } as slot
            when Option.is_some cli_request && Runtime_agent.runtime_accepts_image_input ~runtime ->
            Either.Left slot
          | Cli_slot { runtime_id; runtime = _ } as slot ->
            Either.Right (Exact_lane_walk.Failed { slot; failure = Cli_unfit { runtime_id } }))
        slots
  in
  let result =
    Exact_lane_walk.walk
      ?await_stop:(Option.map (fun await () -> Wait_ended (await ())) await_stop)
      ~now:(fun () -> Eio.Time.now clock)
      ~quota_scope_of
      ~candidate_backpressure_of
      ~seats:(seats ~admission_class)
      ~visit:(fun slot seat ->
        match slot with
        | Http_slot http ->
          visit_http
            ~net
            ~clock
            ~admission_class
            ~messages
            ~requirement
            ~before_measurement_dispatch
            ~on_measurement_terminal
            ~before_dispatch
            ~validate:validate_http
            http
            seat
        | Cli_slot { runtime_id; runtime } ->
          visit_cli
            ?runner
            ~cli_model_guard
            ~cli_images
            ~base_dir
            ~requirement
            ~cli_request
            ~validate:validate_cli
            ~before_cli_visit
            ~runtime_id
            ~runtime
            seat)
      ~on_failed:(fun ~failed ->
        Result.map_error (fun record_error -> Record_failed record_error) (on_failed ~failed))
      ~on_advance:(fun ~failed ~next ->
        Result.map_error (fun record_error -> Record_failed record_error) (on_advance ~failed ~next))
      ~on_pass:record_pass
      ~rests
      walked
  in
  match unfit, result with
  | [], (Exact_lane_walk.Answered _ | Exhausted _ | Stopped _)
  | _ :: _, (Answered _ | Stopped _) -> result
  | _ :: _, Exhausted { passed; standing = _ } ->
    (* An unfit slot was asked nothing, so it does not rest ([rests]), and a
       walk that passed one does not end with every slot resting. *)
    Exhausted { passed = passed @ unfit; standing = Not_every_slot_resting }
;;
