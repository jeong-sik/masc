module Exact_output = Agent_core.Exact_output
module Partition = Keeper_board_attention_partition

open Result.Syntax
let lane_id = Standalone_lane.to_id Standalone_lane.Board_attention

type setup_error =
  | Network_unavailable
  | Candidate_not_pending
  | Prompt_contract_unavailable of string
  | Registry_fenced
  | Registry_unavailable
  | Lane_unavailable
  | Lane_resolved_without_slots

type 'callback_error stop =
  | Flow_replayed
  | Flow_bookkeeping_failed
  | Record_failed of 'callback_error

type 'callback_error execution_error =
  | Lane_exhausted of
      { standing : Exact_lane_walk.standing
      ; detail : string
      }
  | Walk_stopped of
      { stop : 'callback_error stop
      ; detail : string
      }

(* Why a slot's answer was not the judgment of this candidate. The walk moves
   on to the next slot for either. *)
type rejection =
  | Provenance_mismatch of string
  | Domain_output_invalid of string

let rejection_detail = function
  | Provenance_mismatch detail -> "execution_provenance_mismatch: " ^ detail
  | Domain_output_invalid detail -> "invalid_domain_output: " ^ detail
;;

(* What a slot's answer settled before the walk names the slot that gave it:
   the verdict, and the evidence of the kind of slot that answered. *)
type accepted =
  { verdict : Keeper_board_attention_judgment.t
  ; source : Keeper_board_attention_candidate.judgment_source
  }

type prepared =
  { candidate : Keeper_board_attention_candidate.candidate
  ; net : Eio_context.eio_net
  ; base_path : string
  ; slots : Exact_lane_slots.t list
        (** The lane's slots as the registry resolved them. [prepare] refuses
            a lane without one. *)
  ; prompt : string
  ; request : Yojson.Safe.t
        (** Built from the same current candidate projection [prompt] was
            rendered from, so the run record cannot say something the judge
            did not read. *)
  ; requirement : Exact_output.output_requirement
  }

let message role text =
  Llm_provider.Types.make_message ~role [ Llm_provider.Types.Text text ]
;;

let judge_prompt candidate =
  let* request =
    Keeper_board_attention_candidate.singleton_judgment_request candidate
  in
  let* relevant = Prompt_registry.render_prompt_template Prompt_names.judge_board_policy_relevant [] in
  let* not_relevant = Prompt_registry.render_prompt_template Prompt_names.judge_board_policy_not_relevant [] in
  let* board_policy =
    Prompt_registry.render_prompt_template Prompt_names.judge_board_policy
      ["relevant_rule", relevant; "not_relevant_rule", not_relevant]
  in
  Prompt_registry.render_prompt_template
    Prompt_names.judge_board
    [ "judgment_request_json", Yojson.Safe.to_string request
    ; "board_policy", board_policy
    ]
;;

let registry_setup_error = function
  | Runtime_exact_output_registry.Publication_busy -> Registry_fenced
  | Runtime_exact_output_registry.Registry_not_published
  | Runtime_exact_output_registry.Replacement_base_changed
  | Runtime_exact_output_registry.Duplicate_lane_id _
  | Runtime_exact_output_registry.Empty_lane _
  | Runtime_exact_output_registry.Blank_lane_slot _
  | Runtime_exact_output_registry.Duplicate_lane_slot _
  | Runtime_exact_output_registry.Invalid_lane_slot _
  | Runtime_exact_output_registry.Required_lane_unavailable _
  | Runtime_exact_output_registry.Required_lane_disabled _
  | Runtime_exact_output_registry.Resolver_snapshot_rejected _
  | Runtime_exact_output_registry.Targets_refused _ ->
    Registry_unavailable
;;

let prepare ~base_path ~net candidate =
  match candidate.Keeper_board_attention_candidate.status, net with
  | ( ( Keeper_board_attention_candidate.Judged _
      | Keeper_board_attention_candidate.Judgment_failed _
      | Keeper_board_attention_candidate.Consumed _ )
    , _ ) ->
    Error Candidate_not_pending
  | Keeper_board_attention_candidate.Pending _, None -> Error Network_unavailable
  | Keeper_board_attention_candidate.Pending _, Some net ->
    let* request =
      Keeper_board_attention_candidate.judgment_request candidate
      |> Result.map_error (fun detail -> Prompt_contract_unavailable detail)
    in
    let* prompt =
      judge_prompt candidate
      |> Result.map_error (fun detail -> Prompt_contract_unavailable detail)
    in
    let* registry =
      Runtime_exact_output_registry.current ()
      |> Result.map_error registry_setup_error
    in
    let* resolved =
      Runtime_exact_output_registry.resolve_lane registry ~lane_id
      |> Result.map_error (fun _ -> Lane_unavailable)
    in
    let requirement =
      Exact_output.make_output_requirement
        ~schema:Keeper_structured_output_schema.board_attention_judgment_batch_output_schema
        ~minimum_guarantee:Exact_output.Json_syntax
    in
    (match Exact_lane_slots.of_resolved_lane resolved with
     | [] -> Error Lane_resolved_without_slots
     | (_ : Exact_lane_slots.t) :: (_ : Exact_lane_slots.t list) as slots ->
       Ok { candidate; net; base_path; slots; prompt; request; requirement })
;;

let string_of_call_id call_id = Exact_output.call_id_to_string call_id

(* The HTTP visit the walk binds before a slot's flow dispatches: the slot and
   the three fields of the one receipt its flow allocated. *)
let http_visit (attempt : Exact_output.flow_attempt_receipt) : Partition.visit =
  Partition.Http_visit
    { slot_id = attempt.visit.identity.candidate_id
    ; call_id =
        attempt.receipt
        |> Exact_output.receipt_call_id
        |> string_of_call_id
    ; plan_fingerprint =
        Exact_output.receipt_plan_fingerprint attempt.receipt
    ; request_body_sha256 =
        Exact_output.receipt_request_body_sha256 attempt.receipt
    }
;;

let partition_slot : Exact_lane_slots.t -> Partition.slot = function
  | Exact_lane_slots.Http_slot (slot : Runtime_exact_output_registry.selected_slot) ->
    Partition.Http_slot { slot_id = slot.slot_id }
  | Exact_lane_slots.Cli_slot { runtime_id; runtime = _ } -> Partition.Cli_slot { runtime_id }
;;

(* The slot a failed visit was at, read from the failure the walk hands to
   [on_advance]. *)
let failed_slot : (rejection, 'callback_error) Exact_lane_slots.failure -> Partition.slot =
  function
  | Exact_lane_slots.Http_failed { slot_id; error = _ }
  | Exact_lane_slots.Http_unfit { slot_id; reason = _ } -> Partition.Http_slot { slot_id }
  | Exact_lane_slots.Cli_failed { runtime_id; failure = _ }
  | Exact_lane_slots.Cli_rejected { runtime_id; rejection = _ }
  | Exact_lane_slots.Cli_unfit { runtime_id }
  | Exact_lane_slots.Cli_seats_unpublished { runtime_id; provider_id = _ } ->
    Partition.Cli_slot { runtime_id }
;;

let admitted_candidate candidate_id admissions =
  List.find_map
    (function
      | Exact_output.Candidate_admitted admitted
        when String.equal admitted.visit.identity.candidate_id candidate_id ->
        Some admitted
      | Exact_output.Candidate_admitted _ | Exact_output.Candidate_rejected _ ->
        None)
    admissions
;;

let require_equal ~field left right =
  if String.equal left right
  then Ok ()
  else
    Error
      (Provenance_mismatch
         (Printf.sprintf "%s mismatch left=%S right=%S" field left right))
;;

(* The batch decoder and the singleton identity check are the same question on
   both kinds of slot: did this answer judge exactly this candidate. Only the
   provenance recorded alongside differs, so the two validators share this. *)
let verdict_of_batch_output candidate output =
  let* items = Keeper_board_attention_judgment.batch_of_yojson output in
  match items with
  | [ item ]
    when String.equal
           item.candidate_id
           candidate.Keeper_board_attention_candidate.candidate_id ->
    Ok item.verdict
  | [ item ] ->
    Error (Printf.sprintf
      "singleton verdict identity mismatch expected=%S actual=%S"
      candidate.Keeper_board_attention_candidate.candidate_id item.candidate_id)
  | items ->
    Error (Printf.sprintf "singleton verdict count must be exactly one, got %d"
      (List.length items))
;;

let accepted_of_success candidate (flow_success : Exact_output.flow_success) =
  let selected = Exact_output.flow_success_candidate flow_success in
  let success = Exact_output.flow_success_output flow_success in
  let slot_id = selected.visit.identity.candidate_id in
  let* admitted =
    match
      admitted_candidate
        slot_id
        (Exact_output.flow_success_evidence flow_success).admissions
    with
    | Some admitted -> Ok admitted
    | None ->
      Error
        (Provenance_mismatch
           ("selected slot has no admitted evidence: " ^ slot_id))
  in
  let call_id = string_of_call_id success.call_id in
  let success_receipt_call_id =
    success.receipt |> Exact_output.receipt_call_id |> string_of_call_id
  in
  let selected_receipt_call_id =
    selected.receipt |> Exact_output.receipt_call_id |> string_of_call_id
  in
  let selected_plan_fingerprint =
    Exact_output.receipt_plan_fingerprint selected.receipt
  in
  let success_plan_fingerprint =
    Exact_output.receipt_plan_fingerprint success.receipt
  in
  let selected_request_body_sha256 =
    Exact_output.receipt_request_body_sha256 selected.receipt
  in
  let success_request_body_sha256 =
    Exact_output.receipt_request_body_sha256 success.receipt
  in
  let* () = require_equal ~field:"success call id" call_id success_receipt_call_id in
  let* () =
    require_equal
      ~field:"selected call id"
      call_id
      selected_receipt_call_id
  in
  let* () =
    require_equal
      ~field:"admitted plan fingerprint"
      admitted.plan_fingerprint
      selected_plan_fingerprint
  in
  let* () =
    require_equal
      ~field:"success plan fingerprint"
      selected_plan_fingerprint
      success_plan_fingerprint
  in
  let* () =
    require_equal
      ~field:"admitted request hash"
      admitted.request_body_sha256
      selected_request_body_sha256
  in
  let* () =
    require_equal
      ~field:"success request hash"
      selected_request_body_sha256
      success_request_body_sha256
  in
  let* verdict = verdict_of_batch_output candidate success.output
    |> Result.map_error (fun detail -> Domain_output_invalid detail) in
  Ok
    { verdict
    ; source =
        Keeper_board_attention_candidate.Exact_attempt
          { call_id
          ; plan_fingerprint = selected_plan_fingerprint
          ; request_body_sha256 = selected_request_body_sha256
          }
    }
;;

let validate_http candidate flow_success =
  match accepted_of_success candidate flow_success with
  | Ok accepted -> Exact_output.Accept accepted
  | Error rejection -> Exact_output.Reject_and_advance rejection
;;

(* A CLI answer owns no AGENT_CORE receipt, so none is invented: the runtime
   id the walk names is the whole provenance. *)
let validate_cli candidate json =
  match verdict_of_batch_output candidate json with
  | Ok verdict -> Ok { verdict; source = Keeper_board_attention_candidate.Cli_lane_slot }
  | Error detail -> Error (Domain_output_invalid detail)
;;

let judgment_of_answer : (accepted, rejection) Exact_lane_slots.answer -> _ = function
  | Exact_lane_slots.Http_answered { slot_id; success } ->
    let { verdict; source } = success.accepted in
    { Keeper_board_attention_candidate.verdict; slot_id; source; judged_at = Time_compat.now () }
  | Exact_lane_slots.Cli_answered { runtime_id; accepted = { verdict; source } } ->
    { Keeper_board_attention_candidate.verdict
    ; slot_id = runtime_id
    ; source
    ; judged_at = Time_compat.now ()
    }
;;

let flow_detail ~callback_error_to_string cause =
  Exact_output.flow_execution_error_to_string
    ~callback_error_to_string
    ~raw_response_to_string:Keeper_exact_flow_detail.raw_response_excerpt
    cause
;;

let last_rejection (rejections : rejection Exact_output.semantic_rejection_trace) =
  List.fold_left (fun _ (later : rejection Exact_output.semantic_rejection_receipt) -> later)
    rejections.first
    rejections.rest
;;

(* What the walk saw at one slot it passed, for the run record and the
   Blocked reason. The typed value is what the worker branches on; this
   sentence is read by the operator only. *)
let failure_detail ~callback_error_to_string = function
  | Exact_lane_slots.Http_failed
      { slot_id; error = Exact_output.Flow_execution_terminal { cause; prior_rejections = _ } }
    -> slot_id ^ ": " ^ flow_detail ~callback_error_to_string cause
  | Exact_lane_slots.Http_failed
      { slot_id; error = Exact_output.Flow_semantic_candidates_exhausted { rejections; evidence = _ } }
    -> slot_id ^ ": " ^ rejection_detail (last_rejection rejections).rejection
  | Exact_lane_slots.Cli_failed { runtime_id = _; failure } ->
    Keeper_lane_cli_oneshot.failure_to_string failure
  | Exact_lane_slots.Cli_rejected { runtime_id; rejection } ->
    runtime_id ^ ": " ^ rejection_detail rejection
  | Exact_lane_slots.Cli_unfit { runtime_id } ->
    runtime_id ^ ": the request cannot be written as one prompt"
  | Exact_lane_slots.Cli_seats_unpublished { runtime_id; provider_id } ->
    runtime_id ^ ": account " ^ provider_id ^ " published no seats"
  | Exact_lane_slots.Http_unfit { slot_id; reason } -> slot_id ^ ": " ^ reason
;;

let ruled_out_detail ~callback_error_to_string = function
  | Exact_lane_walk.Held { slot; until } ->
    Exact_lane_slots.id slot
    ^ ": waits until "
    ^ Runtime_candidate_standing.provider_hold_until_text until
  | Exact_lane_walk.Failed { slot = _; failure } ->
    failure_detail ~callback_error_to_string failure
;;

let passed_detail ~callback_error_to_string = function
  | Exact_lane_walk.Ruled_out slot -> ruled_out_detail ~callback_error_to_string slot
  | Exact_lane_walk.Seats_full slot -> Exact_lane_slots.id slot ^ ": seats full"
;;

let exhausted_detail ~callback_error_to_string = function
  | [] -> "no slot was walked"
  | passed ->
    String.concat "; " (List.map (ruled_out_detail ~callback_error_to_string) passed)
;;

(* [stop] says what ended the walk, after the slots it passed before. *)
let stopped_detail ~callback_error_to_string passed ~stop =
  String.concat "; " (List.map (passed_detail ~callback_error_to_string) passed @ [ stop ])
;;

(* How a walk reads that stopped on an HTTP slot's flow. [Exact_lane_slots]
   stops only on a flow that ended on masc's own failure
   ([Non_advanceable_terminal]) and moves on from every other one, so the
   advanceable arm below is not reached; it reads as the lane failing, as the
   flow's own terminal kind reads it. *)
let terminal_of_stopped_flow ~callback_error_to_string ~slot_id cause =
  let detail = slot_id ^ ": " ^ flow_detail ~callback_error_to_string cause in
  match cause with
  | Exact_output.Flow_attempt_already_started _ -> Walk_stopped { stop = Flow_replayed; detail }
  | Exact_output.Flow_attempt_start_failed _
  | Exact_output.Flow_measurement_start_failed _
  | Exact_output.Flow_before_measurement_dispatch_callback_failed _
  | Exact_output.Flow_measurement_terminal_callback_failed _ ->
    Walk_stopped { stop = Flow_bookkeeping_failed; detail }
  | Exact_output.Flow_before_dispatch_callback_failed { cause; candidate = _; evidence = _ }
  | Exact_output.Flow_before_advance_callback_failed
      { cause; failed = _; next = _; evidence = _ } ->
    Walk_stopped { stop = Record_failed cause; detail }
  | Exact_output.Flow_candidates_exhausted _ | Exact_output.Flow_exact_execution_failed _ ->
    Lane_exhausted { standing = Exact_lane_walk.Not_every_slot_resting; detail }
;;

(* A stopped walk, read as the worker reads it, with what the walk saw at the
   slots it passed before. A semantic exhaustion is not a stop either:
   [Exact_lane_slots] moves on from it, so the lane failing is its reading
   here as well. *)
let stopped_error
      ~callback_error_to_string
      ~passed
      ~slot
      (stop : (_, _, Exact_lane_slots.no_wait_end) Exact_lane_slots.stop)
  =
  let after_passed = function
    | Lane_exhausted { standing; detail } ->
      Lane_exhausted
        { standing; detail = stopped_detail ~callback_error_to_string passed ~stop:detail }
    | Walk_stopped { stop; detail } ->
      Walk_stopped
        { stop; detail = stopped_detail ~callback_error_to_string passed ~stop:detail }
  in
  after_passed
    (match stop with
     | Exact_lane_slots.Record_failed cause ->
       Walk_stopped
         { stop = Record_failed cause
         ; detail = Exact_lane_slots.id slot ^ ": " ^ callback_error_to_string cause
         }
     | Exact_lane_slots.Wait_ended _ -> .
     | Exact_lane_slots.Http_unstartable { slot_id; reason } ->
       Walk_stopped { stop = Flow_bookkeeping_failed; detail = slot_id ^ ": " ^ reason }
     | Exact_lane_slots.Http_stopped
         { slot_id
         ; error = Exact_output.Flow_semantic_candidates_exhausted { rejections; evidence = _ }
         } ->
       Lane_exhausted
         { standing = Exact_lane_walk.Not_every_slot_resting
         ; detail = slot_id ^ ": " ^ rejection_detail (last_rejection rejections).rejection
         }
     | Exact_lane_slots.Http_stopped
         { slot_id; error = Exact_output.Flow_execution_terminal { cause; prior_rejections = _ } }
       -> terminal_of_stopped_flow ~callback_error_to_string ~slot_id cause)
;;

type terminal_outcome =
  | Judgment_completed
  | Lane_failure
  | Flow_replay
  | Flow_bookkeeping_failure
  | Record_failure

let terminal_outcome_to_string = function
  | Judgment_completed -> "judgment_completed"
  | Lane_failure -> "exact_execution_failure"
  | Flow_replay -> "flow_replayed"
  | Flow_bookkeeping_failure -> "flow_bookkeeping_failure"
  | Record_failure -> "record_failure"
;;

let terminal_outcome = function
  | Ok _ -> Judgment_completed
  | Error (Lane_exhausted { standing = _; detail = _ }) -> Lane_failure
  | Error (Walk_stopped { stop = Flow_replayed; detail = _ }) -> Flow_replay
  | Error (Walk_stopped { stop = Flow_bookkeeping_failed; detail = _ }) ->
    Flow_bookkeeping_failure
  | Error (Walk_stopped { stop = Record_failed _; detail = _ }) -> Record_failure
;;

(* The one sentence a lane terminal leaves in a durable record: the run
   record's [detail] field and the Blocked partition reason quote the same
   words, so the operator reads the same words in both places. *)
let error_detail = function
  | Lane_exhausted { standing = _; detail } | Walk_stopped { stop = _; detail } -> detail
;;

(* What System One answered for a candidate before the walk called any
   slot. [System_one_decided] settles the candidate with System One's decision. A decision
   requiring review ([System_one_review]), an explicit uncertain answer ([System_one_uncertain]) and
   every arm where System One gave no answer go to the walk.
   The terminal log line carries this value, so what System One said and what the
   lane then decided are read from one entry. *)
type system_one_first =
  | System_one_off
      (** No key in any variable the destinations name, [\[system_one\] enabled = false], this
          gate's own [\[system_one\] board_attention = false], or the keeper
          is in [\[system_one\] excluded_keepers] (the log says which). *)
  | System_one_cli_only
      (** A decision server is not asked before a CLI-only lane.
          A named order has its own admitted slots. *)
  | System_one_not_pending
      (** System One is on, but the candidate is not pending, so it is not
          eligible for a new judgment. *)
  | System_one_decided of
      { provenance : Keeper_board_attention_candidate.system_one_provenance
      ; verdict : Keeper_board_attention_judgment.t
      ; confidence : float option
      ; judged_at : float
      }
  | System_one_review of
      { reason : System_one_board_attention.review_reason
      ; provenance : Keeper_board_attention_candidate.system_one_provenance
      ; verdict : Keeper_board_attention_judgment.t
      ; confidence : float option
      }
  | System_one_uncertain of
      { provenance : Keeper_board_attention_candidate.system_one_provenance
      ; rationale : string
      ; confidence : float option
      }
      (** System One explicitly requested full review. *)
  | System_one_failed of { reason : string }

let declares_http_slot slots =
  List.exists
    (function
      | Exact_lane_slots.Http_slot (_ : Runtime_exact_output_registry.selected_slot) -> true
      | Exact_lane_slots.Cli_slot { runtime_id = _; runtime = _ } -> false)
    slots
;;

let ask_system_one ~clock prepared =
  let policy = System_one_config.current () in
  match System_one_config.for_keeper policy Board_attention ~keeper_id:prepared.candidate.keeper_name with
  | Error (System_one_config.Order_unavailable reason) -> System_one_failed { reason }
  | Error System_one_config.Policy_changed ->
    System_one_failed { reason = "the decision settings changed before dispatch" }
  | Error System_one_config.Keeper_excluded ->
    (* The record says [off]; this line says why, by name. *)
    Log.Keeper.info
      ~keeper_name:prepared.candidate.keeper_name
      "board attention: this keeper is in [system_one].excluded_keepers; System One not asked";
    System_one_off
  | Error
      ( System_one_config.Lane_disabled | System_one_config.Access_unpublished
      | System_one_config.Host_account_not_shared | System_one_config.Route_unconfigured
      | System_one_config.No_armed_destination
      | System_one_config.Board_attention_disabled
      | System_one_config.Context_review_disabled | System_one_config.Skill_applicability_disabled
      | System_one_config.Workspace_memory_selection_disabled ) ->
    System_one_off
  | Ok { System_one_client.route = Servers _; _ } when not (declares_http_slot prepared.slots) ->
    System_one_cli_only
  | Ok ({ System_one_client.route = (Servers _ | Order _); _ } as destinations) ->
      (* [prepare] admits only a pending candidate; System One is asked for the
         same one. *)
      (match prepared.candidate.Keeper_board_attention_candidate.status with
       | Keeper_board_attention_candidate.Judged _
       | Keeper_board_attention_candidate.Judgment_failed _
       | Keeper_board_attention_candidate.Consumed _ -> System_one_not_pending
       | Keeper_board_attention_candidate.Pending _ ->
         (* A direct-style Eio request on this keeper's board-attention
            worker fiber: the wait suspends that fiber alone, as the
            [Exact_output] request does, so it delays this candidate's
            judgment and nothing else on the domain. *)
         (match
            System_one_board_attention.judge_candidate
              ~clock
              ~destinations
              ~candidate:prepared.candidate
              ()
          with
          | Error reason -> System_one_failed { reason }
          | Ok { System_one_board_attention.assessment; provenance; confidence } ->
            (match assessment with
             | System_one_board_attention.Needs_review rationale ->
               System_one_uncertain { provenance; rationale; confidence }
             | System_one_board_attention.Decided verdict ->
               match System_one_board_attention.settlement
                       ~floor:(System_one_config.board_attention_confidence_floor policy)
                       ~confidence ~signal:prepared.candidate.signal verdict with
               | Review reason -> System_one_review { reason; provenance; verdict; confidence }
               | Settle ->
                 System_one_decided
                   { provenance; verdict; confidence; judged_at = Eio.Time.now clock })))
;;

let system_one_answer_label = function
  | System_one_off -> "off"
  | System_one_cli_only -> "cli_only"
  | System_one_not_pending -> "not_pending"
  | System_one_decided { verdict; _ } ->
    Keeper_board_attention_judgment.decision_to_string
      verdict.Keeper_board_attention_judgment.decision
  | System_one_review { reason = Low_confidence; _ } -> "low_confidence"
  | System_one_review { reason = Comment_relevance; _ } -> "comment_review"
  | System_one_uncertain _ -> "uncertain"
  | System_one_failed _ -> "failed"
;;

(* [rejudged] appears when the first decision required full review. It is the
   decision the walk over the lane's slots then returned, or [null] when the
   walk returned no judgment. *)
let system_one_first_to_yojson system_one_first result =
  let answer = "answer", `String (system_one_answer_label system_one_first) in
  let confidence_json = function Some value -> `Float value | None -> `Null in
  let with_provenance provenance fields =
    `Assoc
      (fields
       @ [ ( "provenance"
           , Keeper_board_attention_candidate.system_one_provenance_to_yojson
               provenance ) ])
  in
  let rejudged =
    match result with
    | Ok (judgment : Keeper_board_attention_candidate.judgment) ->
      `String
        (Keeper_board_attention_judgment.decision_to_string
           judgment.Keeper_board_attention_candidate.verdict.Keeper_board_attention_judgment.decision)
    | Error _ -> `Null
  in
  match system_one_first with
  | System_one_off | System_one_cli_only | System_one_not_pending -> `Assoc [ answer ]
  | System_one_decided { provenance; confidence; _ } ->
    with_provenance provenance [ answer; "confidence", confidence_json confidence ]
  | System_one_failed { reason } -> `Assoc [ answer; "reason", `String reason ]
  | System_one_review { reason = _; provenance; verdict; confidence } ->
    with_provenance
      provenance
      [ answer
      ; ( "decision"
        , `String
            (Keeper_board_attention_judgment.decision_to_string
               verdict.Keeper_board_attention_judgment.decision) )
      ; "rationale", `String verdict.Keeper_board_attention_judgment.rationale
      ; "confidence", confidence_json confidence
      ; "rejudged", rejudged
      ]
  | System_one_uncertain { provenance; rationale; confidence } ->
    with_provenance
      provenance
      [ answer
      ; "rationale", `String rationale
      ; "confidence", confidence_json confidence
      ; "rejudged", rejudged
      ]
;;

let observe_terminal prepared ~system_one_first result =
  let outcome = result |> terminal_outcome |> terminal_outcome_to_string in
  Log.Keeper.emit
    Log.Info
    ~keeper_name:prepared.candidate.keeper_name
    ~details:
      (`Assoc
          [ "candidate_id", `String prepared.candidate.candidate_id
          ; "outcome", `String outcome
          ; "system_one", system_one_first_to_yojson system_one_first result
          ])
    (Printf.sprintf
       "board_attention exact_flow.execute terminal candidate_id=%s outcome=%s system_one=%s"
       prepared.candidate.candidate_id
       outcome
       (system_one_answer_label system_one_first))
;;

(* The slot a run record names: the one that answered, the one the walk
   stopped at, or the last one it called. A System One answer names none. *)
let rec last_called = function
  | [] -> None
  | Exact_lane_walk.Failed { slot; failure = _ } :: _ -> Some (Exact_lane_slots.id slot)
  | Exact_lane_walk.Held _ :: earlier -> last_called earlier
;;

let execute
      ?cli_runner
      ~clock
      ~callback_error_to_string
      ~before_visit
      ~on_advance
      prepared
  =
  let registry = Exact_lane_run_registry.global () in
  let run_id = Random_id.prefixed ~prefix:"exact-board-attention-" ~bytes:16 in
  let started_at = Time_compat.now () in
  Exact_lane_run_registry.register_running
    registry
    ~run_id
    ~lane:Exact_lane_run_registry.Board_attention
    ~actor:prepared.candidate.keeper_name
    ~started_at
    ~input:(Exact_lane_run_registry.Exact_input prepared.request);
  let slot_capture = Exact_lane_slot_capture.create ~owner:(Runtime_schema.Builtin Standalone_lane.Board_attention) () in
  let complete ?usage ~selected_slot outcome output =
    match
      Exact_lane_run_registry.mark_completed
        registry
        ~run_id
        ~outcome
        ~elapsed_s:(Time_compat.now () -. started_at)
        ~selected_slot
        ?usage
        ?slot_observations:(Exact_lane_slot_capture.observations slot_capture)
        ~output
        ()
    with
    | Ok () -> ()
    | Error error ->
      Log.Keeper.error
        ~keeper_name:prepared.candidate.keeper_name
        "board-attention exact-run observation completion failed run_id=%s: %s"
        run_id
        (Exact_lane_run_registry.completion_error_to_string error)
  in
  let prompt_sha256 = Agent_core_sha256.hex prepared.prompt in
  let walk () =
    match
      Exact_lane_slots.walk
        ?runner:cli_runner
        ~net:prepared.net
        ~clock
        ~base_dir:prepared.base_path
        ~admission_class:(Standalone_lane.admission_class Board_attention)
        ~messages:[ message Agent_core.Types.User prepared.prompt ]
        ~requirement:prepared.requirement
        ~cli_request:(Some { Exact_lane_slots.system_prompt = ""; prompt = prepared.prompt })
        ~before_measurement_dispatch:(fun _ -> Ok ())
        ~on_measurement_terminal:(fun _ -> Ok ())
        ~before_dispatch:(fun attempt -> before_visit (http_visit attempt))
        ~validate_http:(validate_http prepared.candidate)
        ~validate_cli:(validate_cli prepared.candidate)
        ~before_cli_visit:(fun ~runtime_id ->
          before_visit
            (Partition.Cli_visit
               { runtime_id
               ; call_id = Random_id.prefixed ~prefix:"cli-board-attention-" ~bytes:16
               ; prompt_sha256
               }))
        ~on_failed:(fun ~failed:_ -> Ok ())
        ~on_advance:(fun ~failed ~next ->
          on_advance ~left:(failed_slot failed) ~next:(partition_slot next))
        prepared.slots
    with
    | Exact_lane_walk.Answered { slot; value; passed = _ } ->
      let usage =
        match value with
        | Exact_lane_slots.Http_answered { slot_id = _; success } ->
          (Exact_output.flow_success_output success.transport_success).usage
        | Exact_lane_slots.Cli_answered { runtime_id = _; accepted = _ } -> None
      in
      Ok (judgment_of_answer value), Some (Exact_lane_slots.id slot), usage
    | Exact_lane_walk.Exhausted { passed; standing } ->
      ( Error
          (Lane_exhausted
             { standing; detail = exhausted_detail ~callback_error_to_string passed })
      , last_called (List.rev passed)
      , None )
    | Exact_lane_walk.Stopped { slot; stop; passed } ->
      ( Error (stopped_error ~callback_error_to_string ~passed ~slot stop)
      , Some (Exact_lane_slots.id slot)
      , None )
  in
  let system_one_first, (result, selected_slot, usage) =
    try
      let system_one_first = ask_system_one ~clock prepared in
      match system_one_first with
      | System_one_decided { provenance; verdict; judged_at; confidence = _ } ->
        ( system_one_first
        , ( Ok
              { Keeper_board_attention_candidate.verdict
              ; slot_id = provenance.answering_model_id
              ; source = Keeper_board_attention_candidate.Vendor_system_one provenance
              ; judged_at
              }
          , None
          , None ) )
      | System_one_off
      | System_one_cli_only
      | System_one_not_pending
      | System_one_review _
      | System_one_uncertain _
      | System_one_failed _ ->
        (* Visits of the first decision have their own receipt. They are
           not attempts of board_attention_exact, even on the same model. *)
        system_one_first, Exact_lane_slot_capture.with_capture slot_capture walk
    with
    | Eio.Cancel.Cancelled _ as exn ->
      complete ~selected_slot:None Exact_lane_run_registry.Cancelled `Null;
      raise exn
    | exn ->
      complete
        ~selected_slot:None
        (Exact_lane_run_registry.Failed
           { code = "board_attention_raised"; detail = Printexc.to_string exn })
        `Null;
      raise exn
  in
  (match result with
   | Ok judgment ->
     complete
       ?usage
       ~selected_slot
       Exact_lane_run_registry.Succeeded
       (Keeper_board_attention_candidate.judgment_to_yojson judgment)
   | Error error ->
     let code = result |> terminal_outcome |> terminal_outcome_to_string in
     complete
       ~selected_slot
       (Exact_lane_run_registry.Failed { code; detail = error_detail error })
       (`Assoc [ "terminal_outcome", `String code ]));
  observe_terminal prepared ~system_one_first result;
  result
;;
