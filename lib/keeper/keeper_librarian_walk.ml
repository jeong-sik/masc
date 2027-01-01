(* One walk of the working-context Librarian pass over the [librarian_exact]
   lane's slots, HTTP and CLI alike, in the order the lane gives them
   (RFC exact-lane-walks-one-slot-list). *)

module Exact_output = Agent_core.Exact_output

let lane_id = Standalone_lane.to_id Standalone_lane.Librarian

type slot_refusal =
  { slot_id : string
  ; cause : Exact_output.admission_error
  }

let slot_reason_pairs ?(sep = "; ") (refusals : slot_refusal list) : string =
  String.concat sep
    (List.map
       (fun { slot_id; cause } ->
          slot_id ^ ": " ^ Exact_output.admission_error_reason cause)
       refusals)
;;

type resolve_error =
  | Exact_registry_unavailable of Runtime_exact_output_registry.publication_error
  | Exact_lane_unavailable of Runtime_exact_output_registry.lane_resolution_error

type setup_error =
  | Lane_unresolved of resolve_error
  | Exact_request_projection_failed of slot_refusal list

type served_slot =
  | Api_slot of string
  | Cli_slot of string

let served_slot_id = function
  | Api_slot id | Cli_slot id -> id
;;

type withdrawal = Sources_departed

let withdrawal_to_string = function
  | Sources_departed -> "the captured inputs are no longer pending"
;;

(* The HTTP slots the request could not be written for. They are left out
   before the walk, so they compete for no seat. *)
type projection =
  | Projected_for_every_http_slot
  | Refused_by_some_http_slots of slot_refusal list
  | Refused_by_every_http_slot of slot_refusal list

type slot_failure = (Keeper_librarian.parse_error, withdrawal) Exact_lane_slots.failure

type slot_stop = (Keeper_librarian.parse_error, withdrawal, withdrawal) Exact_lane_slots.stop

(* How the walk ended, with the slots it passed in order. *)
type walk_end =
  | Exhausted of (Exact_lane_slots.t, slot_failure) Exact_lane_walk.ruled_out list
  | Stopped of
      { slot : Exact_lane_slots.t
      ; stop : slot_stop
      ; passed : (Exact_lane_slots.t, slot_failure) Exact_lane_walk.passed list
      }

(* A walk no slot answered: the slots left out, how it ended, and its receipt,
   which the failure evidence is read from. *)
type unanswered =
  { projection : projection
  ; ended : walk_end
  ; receipt : Keeper_exact_walk_receipt.t
  }

type error =
  | Setup_failed of setup_error
  | Unanswered of unanswered

(* A slot answered and the lane rejected the answer. *)
let domain_rejected : (Exact_lane_slots.t, slot_failure) Exact_lane_walk.ruled_out -> bool
  = function
  | Exact_lane_walk.Failed
      { slot = _
      ; failure =
          ( Exact_lane_slots.Http_failed
              { slot_id = _; error = Exact_output.Flow_semantic_candidates_exhausted _ }
          | Exact_lane_slots.Cli_rejected _ )
      } -> true
  | Exact_lane_walk.Failed
      { slot = _
      ; failure =
          ( Exact_lane_slots.Http_failed
              { slot_id = _; error = Exact_output.Flow_execution_terminal _ }
          | Exact_lane_slots.Http_unfit _
          | Exact_lane_slots.Cli_failed _
          | Exact_lane_slots.Cli_unfit _
          | Exact_lane_slots.Cli_seats_unpublished _ )
      }
  | Exact_lane_walk.Held _ -> false
;;

let passed = function
  | Setup_failed (_ : setup_error) -> []
  | Unanswered { ended = Exhausted passed; projection = _; receipt = _ } ->
    List.map (fun slot -> Exact_lane_walk.Ruled_out slot) passed
  | Unanswered { ended = Stopped { passed; slot = _; stop = _ }; projection = _; receipt = _ } ->
    passed
;;

(* An exhausted walk in which some slot's answer was rejected, whatever else
   failed beside it. A walk that stopped ended on masc's own failure. *)
let answer_rejected = function
  | { ended = Stopped _; _ } -> false
  | { ended = Exhausted passed; _ } -> List.exists domain_rejected passed
;;

let withdrawn = function
  | Setup_failed _ | Unanswered { ended = Exhausted _; _ } -> false
  | Unanswered { ended = Stopped { stop; _ }; _ } ->
    (match stop with
     | Wait_ended Sources_departed | Record_failed Sources_departed -> true
     | Http_unstartable _
     | Http_stopped { error = Exact_output.Flow_semantic_candidates_exhausted _; _ } -> false
     | Http_stopped { error = Exact_output.Flow_execution_terminal { cause; _ }; _ } ->
       (match cause with
        | Flow_before_measurement_dispatch_callback_failed { cause = Sources_departed; _ }
        | Flow_before_dispatch_callback_failed { cause = Sources_departed; _ }
        | Flow_measurement_terminal_callback_failed { cause = Sources_departed; _ }
        | Flow_before_advance_callback_failed { cause = Sources_departed; _ } -> true
        | Flow_attempt_already_started _ | Flow_attempt_start_failed _ | Flow_measurement_start_failed _
        | Flow_candidates_exhausted _ | Flow_exact_execution_failed _ -> false))
;;

let resolve_error_to_string = function
  | Exact_registry_unavailable error ->
    "exact registry unavailable: "
    ^ Runtime_exact_output_registry.publication_error_to_string error
  | Exact_lane_unavailable error ->
    Runtime_exact_output_registry.lane_resolution_error_to_string error
;;

let setup_error_to_string = function
  | Lane_unresolved error -> resolve_error_to_string error
  | Exact_request_projection_failed refusals ->
    "request projection refused by all API slots: " ^ slot_reason_pairs refusals
;;

let validated_flow_error_detail = function
  | Exact_output.Flow_execution_terminal { cause; prior_rejections = _ } ->
    Exact_output.flow_execution_error_to_string
      ~callback_error_to_string:withdrawal_to_string
      ~raw_response_to_string:Keeper_exact_flow_detail.raw_response_excerpt
      cause
  | Exact_output.Flow_semantic_candidates_exhausted { rejections; evidence = _ } ->
    let last = List.fold_left (fun _ rejection -> rejection) rejections.first rejections.rest in
    "domain output invalid: " ^ Keeper_librarian.parse_error_to_string last.rejection
;;

let failure_detail : slot_failure -> string = function
  | Exact_lane_slots.Http_failed { slot_id; error } ->
    slot_id ^ ": " ^ validated_flow_error_detail error
  | Exact_lane_slots.Http_unfit { slot_id; reason } -> slot_id ^ ": " ^ reason
  | Exact_lane_slots.Cli_failed { runtime_id = _; failure } ->
    Keeper_lane_cli_oneshot.failure_to_string failure
  | Exact_lane_slots.Cli_rejected { runtime_id; rejection } ->
    Keeper_lane_cli_oneshot.failure_to_string
      (Keeper_lane_cli_oneshot.Invalid_domain_output
         { runtime_id; detail = Keeper_librarian.parse_error_to_string rejection })
  | Exact_lane_slots.Cli_unfit { runtime_id } ->
    runtime_id ^ ": not asked: the request is not one text message"
  | Exact_lane_slots.Cli_seats_unpublished { runtime_id; provider_id } ->
    runtime_id ^ ": account " ^ provider_id ^ " published no seats"
;;

let ruled_out_detail = function
  | Exact_lane_walk.Held { slot; until } ->
    Exact_lane_slots.id slot
    ^ ": waiting for its provider until "
    ^ Runtime_candidate_standing.provider_hold_until_text until
    ^ ", not called"
  | Exact_lane_walk.Failed { slot = _; failure } -> failure_detail failure
;;

let passed_detail = function
  | Exact_lane_walk.Ruled_out slot -> ruled_out_detail slot
  | Exact_lane_walk.Seats_full slot -> Exact_lane_slots.id slot ^ ": seats full, passed"
;;

let stop_detail : slot_stop -> string = function
  | Exact_lane_slots.Http_unstartable { slot_id; reason } ->
    slot_id ^ ": stopped before its flow started: " ^ reason
  | Exact_lane_slots.Http_stopped { slot_id; error } ->
    slot_id ^ ": stopped: " ^ validated_flow_error_detail error
  | Exact_lane_slots.Record_failed why
  | Exact_lane_slots.Wait_ended why -> withdrawal_to_string why
;;

let projection_detail = function
  | Projected_for_every_http_slot -> []
  | Refused_by_some_http_slots refusals ->
    [ "request projection refused by API slots: " ^ slot_reason_pairs refusals ]
  | Refused_by_every_http_slot refusals ->
    [ setup_error_to_string (Exact_request_projection_failed refusals) ]
;;

let generation_dispatch = function
  | Unanswered { receipt; projection = _; ended = _ } ->
    Keeper_exact_walk_receipt.generation_dispatch receipt
  | Setup_failed (_ : setup_error) -> Exact_output.No_generation_dispatch
;;

let walk_failure_to_string ({ projection; ended; receipt = _ } as unanswered) =
  let outward_effect =
    match generation_dispatch (Unanswered unanswered) with
    | Exact_output.No_generation_dispatch -> "none"
    | Exact_output.Generation_dispatch_started -> "started"
  in
  let walked =
    match ended with
    | Exhausted passed -> List.map ruled_out_detail passed
    | Stopped { slot = _; stop; passed } -> List.map passed_detail passed @ [ stop_detail stop ]
  in
  Printf.sprintf
    "exact execution failed outward_effect=%s cause=%s"
    outward_effect
    (String.concat "; " (projection_detail projection @ walked))
;;

let error_to_string = function
  | Setup_failed error -> setup_error_to_string error
  | Unanswered unanswered -> walk_failure_to_string unanswered
;;

let evidence = function
  | Unanswered unanswered -> Keeper_exact_walk_receipt.failure_evidence unanswered.receipt
  | Setup_failed _ -> Keeper_exact_walk_failure.empty
;;

(* RFC exact-lane-walks-one-slot-list 3.7: a run no slot answered names the
   last slot the walk asked, of either kind. A walk that asked none names
   none. *)
let selected_slot = function
  | Unanswered { receipt; projection = _; ended = _ } ->
    Keeper_exact_walk_receipt.last_dispatched_slot receipt
  | Setup_failed (_ : setup_error) -> None
;;

type slot_projection =
  | Slot_admitted
  | Slot_unusable of Exact_output.admission_error

let project_slot ~requirement ~(slot : Runtime_exact_output_registry.selected_slot) ~messages
  : slot_projection
  =
  match Exact_output.project_request_body ~target:slot.admitted_target ~messages requirement with
  | Error error -> Slot_unusable error
  | Ok (_ : Exact_output.request_body_projection) -> Slot_admitted
;;

let preflight_slots ~requirement ~messages slots =
  let selected_slots =
    List.filter_map
      (function
        | Runtime_exact_output_registry.Http slot -> Some slot
        | Runtime_exact_output_registry.Cli { runtime_id = _ } -> None)
      slots
  in
  let refused =
    List.filter_map
      (fun (slot : Runtime_exact_output_registry.selected_slot) ->
         match project_slot ~requirement ~slot ~messages with
         | Slot_admitted -> None
         | Slot_unusable cause -> Some { slot_id = slot.slot_id; cause })
      selected_slots
  in
  match refused with
  | [] -> Projected_for_every_http_slot
  | _ :: _ when List.compare_lengths refused selected_slots = 0 ->
    Refused_by_every_http_slot refused
  | _ :: _ -> Refused_by_some_http_slots refused
;;

let projection_refusals = function
  | Projected_for_every_http_slot -> []
  | Refused_by_some_http_slots refusals | Refused_by_every_http_slot refusals -> refusals
;;

let resolve () =
  let open Result.Syntax in
  let* registry =
    Runtime_exact_output_registry.current ()
    |> Result.map_error (fun error -> Exact_registry_unavailable error)
  in
  Runtime_exact_output_registry.resolve_lane registry ~lane_id
  |> Result.map_error (fun error -> Exact_lane_unavailable error)
;;

let cli_prompt_of_messages ~keeper_id (messages : Llm_provider.Types.message list) =
  match messages with
  | [ { Llm_provider.Types.content = [ Llm_provider.Types.Text prompt ]; _ } ] -> Some prompt
  | ( []
    | _ :: _ :: _
    | [ { Llm_provider.Types.content = []; _ } ]
    | [ { Llm_provider.Types.content = _ :: _ :: _; _ } ]
    | [ { Llm_provider.Types.content =
            [ ( Llm_provider.Types.Thinking _
              | Llm_provider.Types.ReasoningDetails _
              | Llm_provider.Types.RedactedThinking _
              | Llm_provider.Types.ToolUse _
              | Llm_provider.Types.ToolReference _
              | Llm_provider.Types.ToolResult _
              | Llm_provider.Types.Image _
              | Llm_provider.Types.Document _
              | Llm_provider.Types.Audio _ ) ]
      ; _
      } ] ) as messages ->
    Log.Keeper.warn
      ~keeper_name:keeper_id
      "librarian asks no CLI slot: the fitted prompt is not one text message (%d messages)"
      (List.length messages);
    None
;;

(* One walk over the lane's slots, HTTP and CLI alike, in the order the lane
   gives them (RFC exact-lane-walks-one-slot-list). An HTTP slot the request
   cannot be written for is left out first; with no slot left, nothing is
   called. *)
let execute
      ~(resolved : Runtime_exact_output_registry.resolved_lane)
      ~requirement
      ~validate
      ?cli_runner
      ?(replacement : Keeper_memory_lane.replacement option)
      ~clock
      ~net
      ~base_path
      ~keeper_id
      ~messages
      ?usage_observer
      ()
  =
  let projection = preflight_slots ~requirement ~messages resolved.slots in
  let refusals = projection_refusals projection in
  let excluded = List.map (fun (refusal : slot_refusal) -> refusal.slot_id) refusals in
  let declared = Exact_lane_slots.of_resolved_lane resolved in
  match
    List.filter (fun slot -> not (List.mem (Exact_lane_slots.id slot) excluded)) declared
  with
  | [] -> Error (Setup_failed (Exact_request_projection_failed refusals))
  | _ :: _ as walked ->
    (match refusals with
     | [] -> ()
     | _ :: _ ->
       Log.Keeper.warn
         ~keeper_name:keeper_id
         "librarian lane=%s pre-flight excluded slot(s) from this run: %s"
         lane_id
         (slot_reason_pairs ~sep:", " refusals));
    let await_stop =
      Option.map (fun (watch : Keeper_memory_lane.replacement) () ->
        watch.await ();
        Sources_departed) replacement
    in
    (* A seat can win concurrently with the notification. Check the same
       decision again at the last boundary before each outgoing request. *)
    let check () =
      match replacement with
      | Some watch when watch.superseded () -> Error Sources_departed
      | None | Some _ -> Ok ()
    in
    let result =
      Exact_lane_slots.walk
        ?await_stop
        ?runner:cli_runner
        ~net
        ~clock
        ~base_dir:base_path
        ~caller:(Standalone_lane.Standalone Librarian)
        ~messages
        ~requirement
        ~cli_request:
          (Option.map
             (fun prompt -> { Exact_lane_slots.system_prompt = ""; prompt })
             (cli_prompt_of_messages ~keeper_id messages))
        ~before_measurement_dispatch:(fun _ -> check ())
        ~on_measurement_terminal:(fun _ -> Ok ())
        ~before_dispatch:(fun _ -> check ())
        ~validate_http:(fun flow_success ->
          let output = Exact_output.flow_success_output flow_success in
          match validate output.output with
          | Ok answer -> Exact_output.Accept (answer, output.output)
          | Error rejection -> Exact_output.Reject_and_advance rejection)
        ~validate_cli:(fun output -> Result.map (fun answer -> answer, output) (validate output))
        ~before_cli_visit:(fun ~runtime_id:_ -> check ())
        ~on_failed:(fun ~failed:_ -> Ok ())
        ~on_advance:(fun ~failed ~next ->
          Log.Keeper.warn
            ~keeper_name:keeper_id
            "librarian lane=%s moves on to slot=%s: %s"
            lane_id
            (Exact_lane_slots.id next)
            (failure_detail failed);
          Ok ())
        walked
    in
    let unanswered ended =
      match
        Keeper_exact_walk_receipt.of_walk
          ~callback_error_to_string:withdrawal_to_string
          ~rejection_to_string:Keeper_librarian.parse_error_to_string
          ~declared
          ~excluded
          result
      with
      | Ok receipt -> Error (Unanswered { projection; ended; receipt })
      | Error detail -> invalid_arg ("invalid Librarian walk: " ^ detail)
    in
    (match result with
     | Exact_lane_walk.Answered
         { slot = _; value = Exact_lane_slots.Http_answered { slot_id; success }; passed = _ } ->
       Option.iter
         (fun observe ->
            observe (Exact_output.flow_success_output success.transport_success).usage)
         usage_observer;
       Ok (success.accepted, Api_slot slot_id)
     | Exact_lane_walk.Answered
         { slot = _; value = Exact_lane_slots.Cli_answered { runtime_id; accepted }; passed = _ } ->
       Ok (accepted, Cli_slot runtime_id)
     | Exact_lane_walk.Exhausted { passed; standing = _ } -> unanswered (Exhausted passed)
     | Exact_lane_walk.Stopped { slot; stop; passed } -> unanswered (Stopped { slot; stop; passed }))
;;
