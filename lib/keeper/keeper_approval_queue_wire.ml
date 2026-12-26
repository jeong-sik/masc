open Keeper_approval_queue_result
module Types = Keeper_approval_queue_rules_types
module Codec = Keeper_approval_queue_codec
module Grant = Keeper_approval_queue_grant

(* {1 Values that have a codec of their own} *)

module Channel = struct
  type t = Keeper_continuation_channel.t

  let to_yojson = Keeper_continuation_channel.to_yojson
  let of_yojson = Keeper_continuation_channel.of_yojson
end

module Origin = struct
  type t = Keeper_approval_origin.t

  let to_yojson = Keeper_approval_origin.to_yojson
  let of_yojson = Keeper_approval_origin.of_yojson
end

module Refusal_seen = struct
  type t = Types.observed_refusal

  let to_yojson = Types.observed_refusal_to_yojson
  let of_yojson = Types.observed_refusal_of_yojson
end

module Handover = struct
  type t = Types.cable_handover

  let to_yojson = Types.cable_handover_to_yojson
  let of_yojson = Types.cable_handover_of_yojson
end

module Outcome = struct
  type t = resolution_replay_outcome

  let to_yojson = Codec.resolution_replay_outcome_to_yojson
  let of_yojson = Codec.resolution_replay_outcome_of_yojson ~surface:"approval replay outcome"
end

module Turn_ref = struct
  type t = Ids.Turn_ref.t

  let to_yojson turn = `String (Ids.Turn_ref.to_string turn)

  let of_yojson = function
    | `String text ->
      Ids.Turn_ref.of_string text
      |> Option.to_result ~none:(Printf.sprintf "%S names no turn" text)
    | _ -> Error "a turn reference is a string"
  ;;
end

module Entry = struct
  type t = Types.pending_approval

  type stored =
    { base_path : string
    ; row : Yojson.Safe.t
    }
  [@@deriving yojson]

  let to_yojson (entry : t) =
    stored_to_yojson
      { base_path = entry.audit_base_path; row = Codec.pending_entry_to_yojson entry }
  ;;

  let of_yojson json =
    Result.bind (stored_of_yojson json) (fun { base_path; row } ->
      Codec.pending_entry_of_yojson ~base_path row)
  ;;
end

module Audit_event = struct
  type t = Keeper_approval.Audit.event

  let to_yojson event = `String (Keeper_approval.Audit.event_to_string event)

  let of_yojson = function
    | `String text ->
      Keeper_approval.Audit.event_of_string text
      |> Option.to_result ~none:(Printf.sprintf "%S is no audit event" text)
    | _ -> Error "an audit event is a string"
  ;;
end

(* {1 The queue's own types, as they are} *)

type write_stage = Keeper_approval.Audit.write_stage =
  | Store_create
  | Presence_read
  | Append
  | Append_cleanup
[@@deriving yojson]

type write_failure = Keeper_approval.Audit.write_failure =
  { stage : write_stage
  ; detail : string
  }
[@@deriving yojson]

type written = (unit, write_failure) Result.t

let written_to_yojson : written -> Yojson.Safe.t = function
  | Ok () -> `Null
  | Error failure -> write_failure_to_yojson failure
;;

let written_of_yojson : Yojson.Safe.t -> (written, string) result = function
  | `Null -> Ok (Ok ())
  | failure -> Result.map Result.error (write_failure_of_yojson failure)
;;

type receipt = Keeper_approval.Audit.receipt =
  { event_type : Audit_event.t
  ; write_result : written
  ; cleanup_failure : write_failure option
  }
[@@deriving yojson]

type storage_error = Keeper_approval_queue_result.storage_error =
  { path : string
  ; reason : string
  }
[@@deriving yojson]

type grant_error = Keeper_approval_queue_result.grant_error =
  | Grant_store_unavailable of storage_error
  | Grant_replay_projection_unavailable of storage_error
  | Grant_workspace_mismatch of
      { approval_id : string
      ; requested_base_path : string
      ; stored_base_path : string
      }
  | Grant_still_pending of string
  | Grant_resolution_not_approved of string
  | Grant_resolution_missing of string
  | Grant_request_mismatch of string
  | Grant_replay_not_consumed of string
  | Grant_replay_outcome_conflict of string
[@@deriving yojson]

type 'result progress = 'result Approved_effect_laws.progress =
  | Unspent
  | Spent of 'result option
[@@deriving yojson]

type approved_request = Keeper_approval_queue_result.approved_resolution_request =
  { keeper_name : string
  ; tool_name : string
  ; input : Yojson.Safe.t
  }
[@@deriving yojson]

type approved_delivery = Keeper_approval_queue_result.approved_resolution_delivery =
  { request : approved_request
  ; progress : Outcome.t progress
  }
[@@deriving yojson]

type consumption = Keeper_approval_queue_result.grant_consumption =
  | Consumption_committed of receipt
  | Consumption_already_committed
  | Consumption_not_matching
[@@deriving yojson]

type disposition = Keeper_approval_queue_result.pending_submission_disposition =
  | Pending_created of receipt
  | Pending_deduplicated
  | Folded_onto_unconsumed_grant
[@@deriving yojson]

type pending_submission = Keeper_approval_queue_result.pending_submission =
  { approval_id : string
  ; disposition : disposition
  }
[@@deriving yojson]

type replay_recording = Keeper_approval_queue_result.replay_recording =
  | Replay_recorded
  | Replay_already_recorded
[@@deriving yojson]

type continuation_result = Keeper_approval_queue_result.continuation_projection_result =
  | Continuation_projection_recorded
  | Continuation_projection_not_ready
  | Continuation_projection_left_for_next_turn
[@@deriving yojson]

type decision = Types.Decision.t =
  | Approve
  | Reject of string
[@@deriving yojson]

type resolved = Keeper_event_queue.hitl_resolution_decision =
  | Hitl_approved
  | Hitl_rejected of string
[@@deriving yojson]

type resolution = Keeper_event_queue.hitl_resolution =
  { approval_id : string
  ; decision : resolved
  ; channel : Channel.t
  }
[@@deriving yojson]

type deferred_reason = Keeper_gate_types.deferred_reason =
  | Human_requested
  | Judge_requested
  | Auto_judge_unavailable of string
  | Mode_state_invalid of string
  | Already_asked
  | Cable_handover of Handover.t
[@@deriving yojson]

type 'person review_answer = 'person Scoped_review_laws.answer =
  | Answered_by_person of 'person
  | Answered_by_judge
[@@deriving yojson]

module Review = struct
  type t = Grant.review

  type shown =
    { entry : Entry.t
    ; answer : string review_answer
    ; sequence : int
    }
  [@@deriving yojson]

  let to_yojson ({ reviewed_entry; answer; reviewed_sequence } : t) =
    shown_to_yojson { entry = reviewed_entry; answer; sequence = reviewed_sequence }
  ;;

  let of_yojson json =
    Result.map
      (fun { entry; answer; sequence } -> Grant.review_read_elsewhere entry answer ~sequence)
      (shown_of_yojson json)
  ;;
end

(* {1 The questions}

   They are those of one Keeper, whom the process that answers knows. *)

type call =
  { tool_name : string
  ; input : Yojson.Safe.t
  }
[@@deriving yojson]

type asked =
  { call : call
  ; origin : Origin.t
  ; task_id : string option
  ; goal_id : string option
  ; continuation_channel : Channel.t option
  }
[@@deriving yojson]

type submission =
  { asked : asked
  ; call_summary : string option
  ; turn_id : int option
  ; request_context : Yojson.Safe.t option
  ; observation : Refusal_seen.t option
  ; cable_handover : Handover.t option
  }
[@@deriving yojson]

type settlement =
  { keep_unused : bool
  ; resolution : resolution
  }
[@@deriving yojson]

type failed_route = Keeper_approval_queue_projection.failed_route =
  { kind : string
  ; class_ : string
  }
[@@deriving yojson]

type question =
  | Open_request of asked
  | Submit of submission
  | Start_judge of
      { tool_name : string
      ; approval_id : string
      ; reason : deferred_reason
      }
  | Person_refusal of call
  | Approved_request of string
  | Approved_delivery of string
  | Consume of
      { approval_id : string
      ; call : call
      }
  | Record_replay of
      { approval_id : string
      ; outcome : Outcome.t
      }
  | Consumed_origin of
      { approval_id : string
      ; call : call
      }
  | Asked_in of string
  | Approved_review of
      { approval_id : string
      ; channel : Channel.t
      }
  | Review_wait of Review.t
  | Consume_review of Review.t
  | Waiting_request of string
  | Pending_entry of string
  | Entries
  | Resolution_row of
      { approval_id : string
      ; tool_name : string option
      ; decision : decision
      }
  | Replay_row of
      { approval_id : string
      ; tool_name : string option
      ; outcome : Outcome.t
      }
  | Settled_continuation of settlement
  | Failed_continuation of
      { settlement : settlement
      ; route : failed_route
      }
  | Called_off of resolution
[@@deriving yojson]

let spends = function
  | Consume _ | Consume_review _ -> true
  | Open_request _ | Submit _ | Start_judge _ | Person_refusal _ | Approved_request _
  | Approved_delivery _ | Record_replay _ | Consumed_origin _ | Asked_in _ | Approved_review _
  | Review_wait _ | Waiting_request _ | Pending_entry _ | Entries
  | Resolution_row _ | Replay_row _ | Settled_continuation _ | Failed_continuation _
  | Called_off _ -> false
;;

(* {1 The answers} *)

type 'answer codec =
  { encode : 'answer -> Yojson.Safe.t
  ; decode : Yojson.Safe.t -> ('answer, string) result
  }

let codec encode decode = { encode; decode }

(* [Result.t] has no codec in the ppx's runtime under the name [result]. *)
type ('value, 'error) answered =
  | Value of 'value
  | Refused of 'error
[@@deriving yojson]

let result value error =
  { encode =
      (fun answer ->
        answered_to_yojson value.encode error.encode
          (match answer with
           | Ok value -> Value value
           | Error error -> Refused error))
  ; decode =
      (fun json ->
        answered_of_yojson value.decode error.decode json
        |> Result.map (function
          | Value value -> Ok value
          | Refused error -> Error error))
  }
;;

let optional value =
  { encode = Option.fold ~none:`Null ~some:value.encode
  ; decode =
      (function
        | `Null -> Ok None
        | json -> Result.map Option.some (value.decode json))
  }
;;

type unit_ = unit [@@deriving yojson]
type text = string [@@deriving yojson]

let nothing = codec unit__to_yojson unit__of_yojson
let text = codec text_to_yojson text_of_yojson
let storage_error = codec storage_error_to_yojson storage_error_of_yojson
let grant_error = codec grant_error_to_yojson grant_error_of_yojson
let submission = codec pending_submission_to_yojson pending_submission_of_yojson
let consumption = codec consumption_to_yojson consumption_of_yojson
let continuation = codec continuation_result_to_yojson continuation_result_of_yojson
let entry = codec Entry.to_yojson Entry.of_yojson
let review = codec Review.to_yojson Review.of_yojson

type origin_and_reviewer = Channel.t * string option [@@deriving yojson]
type waiting = Entry.t * decision option [@@deriving yojson]
type entries = Entry.t list * storage_error list [@@deriving yojson]

let open_request = result (optional submission) storage_error
let submitted = result submission storage_error
let judge_started = result (codec deferred_reason_to_yojson deferred_reason_of_yojson) storage_error
let person_refusal = optional text

let approved_request =
  result (optional (codec approved_request_to_yojson approved_request_of_yojson)) grant_error
;;

let approved_delivery =
  result (codec approved_delivery_to_yojson approved_delivery_of_yojson) grant_error
;;

let consumed = result consumption grant_error

let replay_recorded =
  result (codec replay_recording_to_yojson replay_recording_of_yojson) grant_error
;;

let consumed_origin =
  optional (codec origin_and_reviewer_to_yojson origin_and_reviewer_of_yojson)
;;

let asked_in = optional (codec Turn_ref.to_yojson Turn_ref.of_yojson)
let approved_review = result (optional review) grant_error
let review_wait = result (optional text) grant_error
let waiting_request = result (optional (codec waiting_to_yojson waiting_of_yojson)) storage_error
let pending_entry = result (optional entry) storage_error

type entries_of_keeper =
  { revision : int
  ; entries : (Types.pending_approval list * storage_error list, storage_error) Result.t
  }

let entries_of_keeper =
  let entries = result (codec entries_to_yojson entries_of_yojson) storage_error in
  { encode =
      (fun (read : entries_of_keeper) ->
        `Assoc [ "revision", `Int read.revision; "entries", entries.encode read.entries ])
  ; decode =
      (function
        | `Assoc [ ("revision", `Int revision); ("entries", json) ] ->
          Result.map (fun entries -> { revision; entries }) (entries.decode json)
        | _ -> Error "a Keeper's approvals are a revision and entries")
  }
;;

let row_written = result nothing text
let continuation_settled = result continuation text
