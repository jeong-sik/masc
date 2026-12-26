type kind =
  | Invalid_input | Unknown_operation | Not_queued | Idempotency_conflict
  | Native_call_unsettled | Store_fenced | Store_commit_unknown | Store_unreadable
  | Owner_unavailable | Owner_stopping
  | Interrupt_failed | Operation_forbidden | Keeper_paused | Keeper_not_started | Unknown_keeper
  | Keeper_no_runtime | Turn_not_allowed | Access_unreadable
  | Journal_unreadable | Journal_corrupt | Journal_unsupported_version | Journal_missing | Journal_pruned
  | Cursor_refusal of Keeper_chat_event_log.cursor_refusal
[@@deriving enumerate]

let all = all_of_kind

let code = function
  | Invalid_input -> "invalid_input"
  | Unknown_operation -> Keeper_chat_operation_read.unknown_operation_code
  | Not_queued -> "not_queued"
  | Idempotency_conflict -> "idempotency_conflict"
  | Native_call_unsettled -> "native_call_unsettled"
  | Store_fenced -> "store_fenced"
  | Store_commit_unknown -> "store_commit_unknown"
  | Store_unreadable -> "store_unreadable"
  | Owner_unavailable -> "owner_unavailable"
  | Owner_stopping -> "owner_stopping"
  | Interrupt_failed -> "interrupt_failed"
  | Operation_forbidden -> "operation_forbidden"
  | Keeper_paused -> "keeper_paused"
  | Keeper_not_started -> "keeper_not_started"
  | Unknown_keeper -> "unknown_keeper"
  | Keeper_no_runtime -> "keeper_no_runtime"
  | Turn_not_allowed -> "turn_not_allowed"
  | Access_unreadable -> "access_unreadable"
  | Journal_unreadable -> "journal_unreadable"
  | Journal_corrupt -> "journal_corrupt"
  | Journal_unsupported_version -> "journal_unsupported_version"
  | Journal_missing -> "journal_missing"
  | Journal_pruned -> "journal_pruned"
  | Cursor_refusal refusal -> Keeper_chat_event_log.cursor_refusal_to_wire refusal
;;

let message = function
  | Invalid_input -> "The request is invalid."
  | Unknown_operation -> "The operation was not found."
  | Not_queued -> "The operation is no longer queued."
  | Idempotency_conflict -> "This operation identity already belongs to another request."
  | Native_call_unsettled -> "The operation has an unsettled native call."
  | Store_fenced -> "The operation store is fenced; the request was not accepted."
  | Store_commit_unknown -> "The operation store failed during the request; whether it was recorded is unknown."
  | Store_unreadable -> "The operation store could not be read; the request was not applied."
  | Owner_unavailable -> "The Keeper owner is unavailable; the request was not accepted."
  | Owner_stopping -> "The Keeper owner is stopping."
  | Interrupt_failed -> "The active turn could not be interrupted."
  | Operation_forbidden -> "The operation belongs to another actor."
  | Keeper_paused -> "Resume the Keeper before prioritizing this operation."
  | Keeper_not_started ->
    "The Keeper is off and does not start by itself; the message was not accepted. Start the Keeper, then send the message again."
  | Unknown_keeper -> "The Keeper was not found."
  | Keeper_no_runtime ->
    "The Keeper has no Runtime; the message was not accepted. Give the Keeper a Runtime, then send the message again."
  | Turn_not_allowed ->
    "Your access does not let this Keeper run a turn now; the message was not accepted."
  | Access_unreadable ->
    "Account access could not be read; the message was not accepted. Send it again later."
  | Journal_unreadable -> "The event journal is unavailable."
  | Journal_corrupt -> "The event journal requires operator attention."
  | Journal_unsupported_version -> "This server does not support the stored event journal version."
  | Journal_missing -> "No event journal exists for this turn."
  | Journal_pruned -> "No event journal is available for the settled operation."
  | Cursor_refusal (_ : Keeper_chat_event_log.cursor_refusal) ->
    "The event cursor cannot be used for this journal."
;;

let of_code wire = List.find_opt (fun kind -> String.equal (code kind) wire) all

type pre_acceptance =
  | Not_accepted
  | Acceptance_unknown

(* The kinds that say this attempt wrote nothing are [Not_accepted]: refused
   before any Owner, or by an Owner whose store was fenced before the attempt
   touched it, or by a read that failed before any write. Every other kind
   keeps the client's operation held until it reads the operation back. *)
let pre_acceptance = function
  | Invalid_input | Unknown_operation | Not_queued | Owner_stopping | Owner_unavailable
  | Store_fenced | Store_unreadable | Keeper_not_started
  | Keeper_no_runtime | Turn_not_allowed | Access_unreadable ->
    Not_accepted
  | Idempotency_conflict | Native_call_unsettled | Store_commit_unknown | Interrupt_failed
  | Operation_forbidden | Keeper_paused | Unknown_keeper
  | Journal_unreadable | Journal_corrupt | Journal_unsupported_version | Journal_missing | Journal_pruned
  | Cursor_refusal (_ : Keeper_chat_event_log.cursor_refusal) ->
    Acceptance_unknown
;;

let of_command_error : Keeper_owner_registry.command_error -> kind = function
  | Keeper_owner_registry.Command_lifecycle_reserved _ -> Owner_stopping
  | Command_lookup_failed Keeper_owner_registry.Inventory_stopping -> Owner_stopping
  (* The command never reached an Owner, so this attempt admitted nothing. *)
  | Command_lookup_failed
      ( Keeper_owner_registry.Inventory_not_installed _
      | Keeper_owner_registry.Owner_not_found _
      | Keeper_owner_registry.Owner_unavailable _
      | Keeper_owner_registry.Owner_initialization_failed _
      | Keeper_owner_registry.Own_process_refused _ ) ->
    Owner_unavailable
  | Command_rejected (Keeper_owner_error.Owner_stopping | Keeper_owner_error.Owner_closed) -> Owner_stopping
  | Command_rejected (Keeper_owner_error.Operation_rejected error) ->
    (match Keeper_owner_error.operation_error_kind error with
     | Keeper_owner_error.Invalid_operation_input -> Invalid_input
     | Keeper_owner_error.Unknown_operation -> Unknown_operation
     | Keeper_owner_error.Operation_not_queued -> Not_queued
     | Keeper_owner_error.Operation_idempotency_conflict -> Idempotency_conflict
     | Keeper_owner_error.Operation_native_call_unsettled -> Native_call_unsettled
     | Keeper_owner_error.Operation_store_unavailable -> Store_commit_unknown)
  | Command_rejected (Keeper_owner_error.Store_fenced _) -> Store_fenced
  | Command_rejected (Keeper_owner_error.Store_unavailable _ | Keeper_owner_error.Reducer_rejected _) ->
    Store_commit_unknown
;;
