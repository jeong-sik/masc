type kind = Keeper_chat_public_error.kind =
  | Invalid_input | Unknown_operation | Not_queued | Idempotency_conflict
  | Native_call_unsettled | Store_fenced | Store_commit_unknown | Store_unreadable
  | Owner_unavailable | Owner_stopping
  | Interrupt_failed | Operation_forbidden | Keeper_paused | Keeper_not_started | Unknown_keeper
  | Keeper_no_runtime | Turn_not_allowed | Access_unreadable
  | Journal_unreadable | Journal_corrupt | Journal_unsupported_version | Journal_missing | Journal_pruned
  | Cursor_refusal of Keeper_chat_event_log.cursor_refusal

type t =
  { status : Httpun.Status.t
  ; code : string
  ; message : string
  ; incident_id : string
  }

let status : kind -> Httpun.Status.t = function
  | Invalid_input -> `Bad_request
  | Unknown_operation -> `Not_found
  | Not_queued -> `Conflict
  | Idempotency_conflict -> `Conflict
  | Native_call_unsettled -> `Conflict
  | Store_fenced -> `Service_unavailable
  | Store_commit_unknown -> `Service_unavailable
  | Store_unreadable -> `Service_unavailable
  | Owner_unavailable -> `Service_unavailable
  | Owner_stopping -> `Service_unavailable
  | Interrupt_failed -> `Service_unavailable
  | Operation_forbidden -> `Forbidden
  | Keeper_paused -> `Conflict
  | Keeper_not_started -> `Conflict
  | Unknown_keeper -> `Not_found
  | Keeper_no_runtime -> `Conflict
  | Turn_not_allowed -> `Forbidden
  | Access_unreadable -> `Service_unavailable
  | Journal_unreadable -> `Service_unavailable
  | Journal_corrupt -> `Service_unavailable
  | Journal_unsupported_version -> `Conflict
  | Journal_missing -> `Not_found
  | Journal_pruned -> `Gone
  | Cursor_refusal (_ : Keeper_chat_event_log.cursor_refusal) -> `Bad_request
;;

let make ~incident_id kind =
  { status = status kind
  ; code = Keeper_chat_public_error.code kind
  ; message = Keeper_chat_public_error.message kind
  ; incident_id
  }
;;

let to_json ?absence error =
  Keeper_chat_operation_read.public_error_json ?absence ~code:error.code ~message:error.message
    ~incident_id:error.incident_id ()
;;

let failure_fields error =
  [ "detail", `String error.message
  ; "error_code", `String error.code
  ; "incident_id", `String error.incident_id
  ]
;;

let prioritized_operation_json ~keeper_name ~request_id ~signalled ~interrupt_error =
  let detail, error_fields = match interrupt_error with
    | Some error -> error.message,
        [ "error_code", `String error.code
        ; "incident_id", `String error.incident_id ]
    | None ->
      (if signalled then
         "queued with priority; interrupt received; waiting for the turn to settle"
       else "queued with priority; no matching observed turn was interrupted"), []
  in
  `Assoc
    ([ "keeper_name", `String keeper_name; "request_id", `String request_id; "prioritized", `Bool true
     ; "signalled", `Bool signalled; "detail", `String detail ] @ error_fields)
;;
