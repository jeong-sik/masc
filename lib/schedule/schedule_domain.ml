type actor_kind = Schedule_contract_values.actor_kind =
  | Human_operator
  | Automated_actor
  | System

type actor =
  { id : string
  ; kind : actor_kind
  ; display_name : string option
  }

type schedule_status = Schedule_contract_values.schedule_status =
  | Scheduled
  | Due
  | Running
  | Succeeded
  | Failed
  | Cancelled
  | Expired

let all_schedule_statuses = Schedule_contract_values.schedule_statuses

type schedule_source = Schedule_contract_values.schedule_source =
  | Operator_request
  | Automated_request
  | System_request

include Schedule_recurrence

type payload =
  { kind : string
  ; body : Yojson.Safe.t
  ; digest : string
    (* [payload_digest], taken once when the payload is decoded: a decoded
       payload is never changed, and every schedule runner tick reads the
       digest of each stored schedule's payload. *)
  }

type cancellation =
  { cancelled_by : actor
  ; reason : string
  }

type keeper_turn =
  { keeper_name : string
  ; turn_ref : Shared_types.Turn_ref.t option
  }

type schedule_request =
  { schedule_instance_id : string
  ; schedule_id : string
  ; requested_by : actor
  ; scheduled_by : actor
  ; requested_at : float
  ; created_at : float option
  ; edited_at : float option
  ; written_in : keeper_turn option
  ; prior_instance_ids : string list
  ; due_at : float
  ; expires_at : float option
  ; payload : payload
  ; status : schedule_status
  ; source : schedule_source
  ; recurrence : recurrence
  ; cancellation : cancellation option
  ; cancelled_at : float option
  }

type wake_status = Schedule_contract_values.wake_status =
  | Wake_running
  | Wake_succeeded
  | Wake_failed

type wake_attempt_id = string

let fresh_wake_attempt_id = Random_id.uuid_v7
let wake_attempt_id_of_string raw =
  Result.bind (Random_id.parse_uuid_v7 raw) (fun canonical ->
    if String.equal raw canonical then Ok canonical
    else Error "attempt_id must use canonical UUIDv7 text")
let wake_attempt_id_to_string id = id

type wake_attempt_identity = Unidentified | Identified of wake_attempt_id

type wake_settlement_kind =
  | Accepted | Schedule_rejected | Occurrence_rejected | Retryable_failure
  | Process_interrupted | Unsupported_payload | Cancelled_schedule | Orphaned_attempt
[@@deriving enumerate]

type wake_record =
  { schedule_instance_id : string
  ; schedule_id : string
  ; attempt_identity : wake_attempt_identity
  ; settlement_kind : wake_settlement_kind option
  ; started_at : float
  ; finished_at : float option
  ; due_at : float
  ; payload_digest : string
  ; status : wake_status
  ; detail : Yojson.Safe.t option
  ; error : string option
  }

open Result.Syntax


(* Judged and returned as the ledger keeps it. The encoder turns control
   characters into spaces, so a text of nothing else is blank to the reader,
   and one such row stops the load of every schedule. *)
let nonempty field value =
  let value = Safe_ops.sanitize_text_utf8 value in
  if String.trim value = "" then Error (field ^ " must be non-empty") else Ok value
;;

(* The ledger is written as compact JSON, which has no spelling for NaN or an
   infinity, and timestamps are formatted through [Unix.gmtime] / RFC 3339
   4-digit years. Bound Unix seconds to [0.0, 253_402_300_799.0]
   (1970-01-01T00:00:00Z..9999-12-31T23:59:59Z) so millisecond/nanosecond
   inputs and [EOVERFLOW]-triggering values fail cleanly before entering state. *)
let max_unix_seconds = Schedule_calendar.max_unix_seconds

let valid_unix_seconds field value =
  if not (Float.is_finite value) then
    Error (field ^ " must be a finite Unix timestamp in seconds")
  else if value < 0.0 || value > max_unix_seconds then
    Error
      (Printf.sprintf
         "%s must be a Unix timestamp in seconds between 0 and %.0f \
          (1970-01-01T00:00:00Z..9999-12-31T23:59:59Z, not milliseconds or nanoseconds)"
         field max_unix_seconds)
  else
    Ok value
;;

let decode_error_to_string = Schedule_contract_values.decode_error_to_string
let actor_kind_to_string = Schedule_contract_values.actor_kind_to_string

let actor_kind_of_string value =
  Schedule_contract_values.actor_kind_of_string value
  |> Result.map_error decode_error_to_string
;;

(* Notes (task-381) live at schedule_id granularity, not instance granularity:
   an update issues a fresh schedule_instance_id and drops the old definition,
   so instance-scoped prose would not survive the replacement it explains.
   Appended only -- there is no edit or removal, because a note is evidence
   about intent and history, not state. *)
type schedule_note =
  { note_id : string
  ; schedule_id : string
  ; author_id : string
  ; author_kind : actor_kind
  ; created_at : float
  ; body : string
  }

(* The dashboard reads an entire page of notes with String.prototype.trim.
   ECMAScript includes BOM and excludes NEXT LINE from Unicode White_Space.
   Do not trim a nonblank body here. Indentation and line breaks are evidence. *)
let blank_note_text text =
  let rec scan offset =
    if offset >= String.length text then true
    else
      let decoded = String.get_utf_8_uchar text offset in
      let scalar = Uchar.utf_decode_uchar decoded in
      let blank =
        match Uchar.to_int scalar with
        | 0xfeff -> true
        | 0x85 -> false
        | _ -> Uucp.White.is_white_space scalar
      in
      blank && scan (offset + Uchar.utf_decode_length decoded)
  in
  scan 0
;;

let note_body_for_publication ~author_id ~body =
  let author = Safe_ops.sanitize_text_utf8 author_id in
  if not (String.equal author author_id) || blank_note_text author then
    Error "schedule note requires a nonblank author that can be recorded unchanged"
  else
    let stored = Safe_ops.sanitize_text_utf8 body in
    if blank_note_text stored then Error "schedule note body cannot be blank"
    else Ok stored
;;

let schedule_note_to_yojson (note : schedule_note) : Yojson.Safe.t =
  `Assoc
    [ "note_id", `String note.note_id
    ; "schedule_id", `String note.schedule_id
    ; "author_id", `String note.author_id
    ; "author_kind", `String (actor_kind_to_string note.author_kind)
    ; "created_at", `Float note.created_at
    ; "body", `String note.body
    ]

let schedule_note_of_yojson (json : Yojson.Safe.t) : (schedule_note, string) result =
  (* Local option binder: the module-level [let*] is the Result one, and the
     field lookups here are [option]s until the shape match. *)
  let open Option.Syntax in
  match json with
  | `Assoc fields ->
    let field name = List.assoc_opt name fields in
    let shape =
      let* note_id = field "note_id" in
      let* schedule_id = field "schedule_id" in
      let* author_id = field "author_id" in
      let* author_kind = field "author_kind" in
      let* created_at = field "created_at" in
      let* body = field "body" in
      Some (note_id, schedule_id, author_id, author_kind, created_at, body)
    in
    (match shape with
     | Some (`String note_id, `String schedule_id, `String author_id, `String kind, created_at_json, `String body) ->
       let created_at_result =
         match created_at_json with
         | `Float ts when Float.is_finite ts -> Ok ts
         | `Int ts -> Ok (float_of_int ts)
         | `Float _ -> Error "schedule_note: created_at must be finite"
         | `Assoc _ | `Bool _ | `Intlit _ | `List _ | `Null | `String _ ->
           Error "schedule_note: field type mismatch"
       in
       (match created_at_result, actor_kind_of_string kind with
        | Ok created_at, Ok author_kind ->
          Ok { note_id; schedule_id; author_id; author_kind; created_at; body }
        | Error msg, (Ok _ | Error _) | Ok _, Error msg -> Error msg)
     | _ ->
       Error "schedule_note: field type mismatch")
  | _ -> Error "schedule_note: expected an object"
;;

let schedule_status_to_string = Schedule_contract_values.schedule_status_to_string

let schedule_status_of_string value =
  Schedule_contract_values.schedule_status_of_string value
  |> Result.map_error decode_error_to_string
;;

let schedule_source_to_string = Schedule_contract_values.schedule_source_to_string

let schedule_source_of_string value =
  Schedule_contract_values.schedule_source_of_string value
  |> Result.map_error decode_error_to_string
;;

let recurrence_summary = function
  | One_shot as recurrence -> recurrence_kind_to_string recurrence
  | Interval { interval_sec } -> Printf.sprintf "every %ds" interval_sec
  | Daily { hour; minute; second; timezone } ->
    Printf.sprintf "daily %02d:%02d:%02d %s" hour minute second timezone
  | Cron { expression; timezone } -> Printf.sprintf "cron %s %s" expression timezone
;;

let wake_status_to_string = Schedule_contract_values.wake_status_to_string

let wake_status_of_string value =
  Schedule_contract_values.wake_status_of_string value
  |> Result.map_error decode_error_to_string
;;

let is_terminal = function
  | Succeeded | Failed | Cancelled | Expired -> true
  | Scheduled | Due | Running -> false
;;

let modify_allowed = function
  | Scheduled | Due -> true
  | Running | Succeeded | Failed | Cancelled | Expired -> false
;;

let sha256_json json =
  json |> Yojson.Safe.sort |> Yojson.Safe.to_string
  |> Agent_core_sha256.(fun stable -> digest_string stable |> to_hex)
;;

;;

let string_option_of_yojson = function
  | `Null -> Ok None
  | `String value -> Ok (Some value)
  | _ -> Error "expected string option"
;;

let float_to_yojson value = `Float value

let float_of_yojson = function
  | `Float value -> Ok value
  | `Int value -> Ok (float_of_int value)
  | _ -> Error "expected float"
;;

let int_of_yojson = function
  | `Int value -> Ok value
  | _ -> Error "expected int"
;;

let assoc_field name fields =
  match List.assoc_opt name fields with
  | Some value -> Ok value
  | None -> Error ("missing field: " ^ name)
;;

let string_field name fields =
  let* value = assoc_field name fields in
  match value with
  | `String value -> Ok value
  | _ -> Error ("expected string field: " ^ name)
;;

let float_field name fields =
  let* value = assoc_field name fields in
  match float_of_yojson value with
  | Ok value -> Ok value
  | Error err -> Error (name ^ ": " ^ err)
;;

let int_field name fields =
  let* value = assoc_field name fields in
  match int_of_yojson value with
  | Ok value -> Ok value
  | Error err -> Error (name ^ ": " ^ err)
;;

type interval_below_runner_tick =
  { interval_sec : int
  ; runner_tick_sec : float
  ; minimum_interval_sec : float
  }

(* The schedule runner looks for due schedules once per loop pass and fires a
   due schedule at most once per look ([next_due_after] skips the passes it
   missed). A pass is the tick's work followed by a sleep of the tick, so it
   lasts at least one tick. An interval shorter than the tick therefore fires
   once per pass, not once per interval, and the stored interval would say
   something the runner never does. A run that takes more than one pass keeps
   its row due until the last of them, so its interval has to be as long as all
   of them. An interval at or above that is also seen only at pass boundaries,
   so each firing can land up to one pass late. Create and modify refuse a
   shorter interval; the refusal names the tick and the shortest interval, so
   the caller can send one that the runner can reach. *)
let interval_fires_as_declared ~runner_tick_sec ?(passes_per_run = 1) recurrence =
  match recurrence with
  | One_shot | Daily _ | Cron _ -> Ok ()
  | Interval { interval_sec } ->
    let minimum_interval_sec = runner_tick_sec *. float_of_int passes_per_run in
    if Float.compare (float_of_int interval_sec) minimum_interval_sec >= 0
    then Ok ()
    else Error { interval_sec; runner_tick_sec; minimum_interval_sec }
;;

type expiry_before_reachable_due =
  { due_at : float
  ; expires_at : float
  ; runner_tick_sec : float
  ; minimum_expires_at : float
  }

(* [mark_due] checks [expires_at <= now] before [due_at <= now], and the runner
   samples once per [runner_tick_sec] pass. A schedule whose expiry is at or
   before [due_at + runner_tick_sec] can therefore expire before any pass runs
   after [due_at]. Refuse that on create and modify so no schedule is admitted
   dead on arrival. *)
let expiry_reaches_first_due ~runner_tick_sec ~due_at ~expires_at =
  match expires_at with
  | None -> Ok ()
  | Some expires_at ->
    let tick =
      if Float.is_finite runner_tick_sec && Float.compare runner_tick_sec 0.0 > 0
      then runner_tick_sec
      else 0.0
    in
    let minimum_expires_at = due_at +. tick in
    if Float.compare expires_at minimum_expires_at > 0
    then Ok ()
    else Error { due_at; expires_at; runner_tick_sec = tick; minimum_expires_at }
;;

let recurrence_error_message = function
  | Nonpositive_interval -> "recurrence.interval_sec must be positive"
  | Hour_out_of_range -> "recurrence.hour must be in 0..23"
  | Minute_out_of_range -> "recurrence.minute must be in 0..59"
  | Second_out_of_range -> "recurrence.second must be in 0..59"
  | Unsupported_timezone ->
    "recurrence.timezone must name an available IANA region such as America/New_York or a fixed clock such as UTC, KST or +09:00"
  | Invalid_cron detail -> detail
  | Impossible_date -> "recurrence.cron has no possible calendar date"
;;

(* Use the same [nonempty] as other ledger fields before checking the calendar.
   The accepted text is what [recurrence_to_yojson] will write. *)
let checked_recurrence check recurrence =
  let* recurrence =
    match recurrence with
    | One_shot | Interval _ -> Ok recurrence
    | Daily daily ->
      let* timezone = nonempty "recurrence.timezone" daily.timezone in
      Ok (Daily { daily with timezone })
    | Cron cron ->
      let* expression = nonempty "recurrence.cron.expression" cron.expression in
      let* timezone = nonempty "recurrence.timezone" cron.timezone in
      Ok (Cron { expression; timezone })
  in
  check recurrence |> Result.map_error recurrence_error_message
;;

let validate_recurrence = checked_recurrence check_recurrence
let stored_recurrence = checked_recurrence check_recurrence_shape

let recurrence_to_yojson recurrence =
  let kind = recurrence_kind_to_string recurrence in
  match recurrence with
  | One_shot -> `Assoc [ "kind", `String kind ]
  | Interval { interval_sec } ->
    `Assoc [ "kind", `String kind; "interval_sec", `Int interval_sec ]
  | Daily { hour; minute; second; timezone } ->
    `Assoc
      [ "kind", `String kind
      ; "hour", `Int hour
      ; "minute", `Int minute
      ; "second", `Int second
      ; "timezone", `String timezone
      ]
  | Cron { expression; timezone } ->
    `Assoc
      [ "kind", `String kind
      ; "expression", `String expression
      ; "timezone", `String timezone
      ]
;;

let recurrence_of_yojson = function
  | `Assoc fields ->
    let* kind_wire_value = string_field "kind" fields in
    let* kind =
      Schedule_contract_values.recurrence_kind_of_string kind_wire_value
      |> Result.map_error decode_error_to_string
    in
    (match kind with
     | Schedule_contract_values.One_shot -> Ok One_shot
     | Schedule_contract_values.Interval ->
       let* interval_sec = int_field "interval_sec" fields in
       stored_recurrence (Interval { interval_sec })
     | Schedule_contract_values.Daily ->
       let* hour = int_field "hour" fields in
       let* minute = int_field "minute" fields in
       let* second =
         match List.assoc_opt "second" fields with
         | None -> Ok 0
         | Some value ->
           (match int_of_yojson value with
            | Ok value -> Ok value
            | Error err -> Error ("second: " ^ err))
       in
       let* timezone = string_field "timezone" fields in
       stored_recurrence (Daily { hour; minute; second; timezone })
     | Schedule_contract_values.Cron ->
       let* expression = string_field "expression" fields in
       let* timezone = string_field "timezone" fields in
       stored_recurrence (Cron { expression; timezone }))
  | _ -> Error "expected recurrence object"
;;

let actor_to_yojson (actor : actor) =
  `Assoc
    [ "id", `String actor.id
    ; "kind", `String (actor_kind_to_string actor.kind)
    ; "display_name", Json_encode.option (fun value -> `String value) actor.display_name
    ]
;;

let actor_of_yojson = function
  | `Assoc fields ->
    let* id = string_field "id" fields in
    let* kind_name = string_field "kind" fields in
    let* kind = actor_kind_of_string kind_name in
    let* display_name =
      match List.assoc_opt "display_name" fields with
      | None -> Ok None
      | Some value -> string_option_of_yojson value
    in
    Ok { id; kind; display_name }
  | _ -> Error "expected actor object"
;;

let cancellation_to_yojson (cancellation : cancellation) =
  `Assoc
    [ "cancelled_by", actor_to_yojson cancellation.cancelled_by
    ; "reason", `String cancellation.reason
    ]
;;

(* The same rule for a new cancellation and a stored one: a row that could
   be written but not read back would fail the whole ledger's next load. *)
let make_cancellation ~cancelled_by ~reason =
  let* _ = nonempty "cancelled_by.id" cancelled_by.id in
  let* reason = nonempty "reason" reason in
  Ok { cancelled_by; reason }
;;

let cancellation_of_yojson = function
  | `Assoc fields ->
    let* cancelled_by_json = assoc_field "cancelled_by" fields in
    let* cancelled_by = actor_of_yojson cancelled_by_json in
    let* reason = string_field "reason" fields in
    make_cancellation ~cancelled_by ~reason
  | _ -> Error "expected cancellation object"
;;

let keeper_turn_to_yojson { keeper_name; turn_ref } =
  `Assoc
    [ "keeper_name", `String keeper_name
    ; "turn_ref", Option.fold ~none:`Null ~some:Shared_types.Turn_ref.to_yojson turn_ref
    ]
;;

let keeper_turn_of_yojson = function
  | `Assoc fields ->
    let* keeper_name = string_field "keeper_name" fields in
    let* turn_ref =
      match List.assoc_opt "turn_ref" fields with
      | None -> Error "keeper_turn does not say whether its turn is known"
      | Some `Null -> Ok None
      | Some value -> Result.map Option.some (Shared_types.Turn_ref.of_yojson value)
    in
    Ok { keeper_name; turn_ref }
  | _ -> Error "expected keeper_turn object"
;;

let payload_json ~kind ~body = `Assoc [ "kind", `String kind; "body", body ]
let payload_to_yojson payload = payload_json ~kind:payload.kind ~body:payload.body

let payload_of_yojson = function
  | `Assoc fields ->
    let* () =
      Json_util.reject_unknown_fields
        ~surface:"schedule payload"
        ~allowed:[ "kind"; "body" ]
        fields
    in
    let* kind = string_field "kind" fields in
    let* kind = nonempty "payload.kind" kind in
    let* body = assoc_field "body" fields in
    (match body with
     | `Assoc _ -> Ok { kind; body; digest = sha256_json (payload_json ~kind ~body) }
     | _ -> Error "payload.body must be a JSON object")
  | _ -> Error "payload must be a JSON object"
;;

let payload_digest payload = payload.digest

let next_periodic_due_after ~period ~now ~anchor =
  if period <= 0.0 then
    None
  else if anchor > now then
    Some anchor
  else
    let missed = floor ((now -. anchor) /. period) +. 1.0 in
    Some (anchor +. (missed *. period))
;;

type rescheduling =
  | Unchanged
  | Rescheduled of schedule_request
  | Repetition_stopped of schedule_request * Schedule_calendar.failure

let reschedule_recurring ~now (request : schedule_request) =
  let next = function
    | Ok due_at -> Rescheduled { request with status = Scheduled; due_at }
    | Error reason -> Repetition_stopped ({ request with status = Failed }, reason)
  in
  match request.recurrence with
  | One_shot -> Unchanged
  | Interval { interval_sec } ->
    next_periodic_due_after
      ~period:(float_of_int interval_sec)
      ~now
      ~anchor:request.due_at
    |> Option.to_result ~none:Schedule_calendar.No_future_occurrence
    |> next
  | (Daily _ | Cron _) as recurrence -> next (calendar_occurrence ~now recurrence)
;;

let next_due_after ~now request =
  match reschedule_recurring ~now request with
  | Rescheduled next -> Some next.due_at
  | Unchanged | Repetition_stopped _ -> None
;;

let wake_settlement_kind_to_string = function
  | Accepted -> "accepted"
  | Schedule_rejected -> "schedule_rejected"
  | Occurrence_rejected -> "occurrence_rejected"
  | Retryable_failure -> "retryable_failure"
  | Process_interrupted -> "process_interrupted"
  | Unsupported_payload -> "unsupported_payload"
  | Cancelled_schedule -> "cancelled_schedule"
  | Orphaned_attempt -> "orphaned_attempt"
;;

let wake_settlement_kind_of_string word =
  match List.find_opt (fun v -> String.equal (wake_settlement_kind_to_string v) word) all_of_wake_settlement_kind with
  | Some v -> Ok v
  | None -> Error ("unknown wake settlement_kind: " ^ word)
;;

let wake_record_to_yojson (wake : wake_record) =
  `Assoc
    ((match wake.attempt_identity with
      | Unidentified -> []
      | Identified id -> [ "attempt_id", `String (wake_attempt_id_to_string id) ])
     @ (match wake.settlement_kind with
        | None -> []
        | Some kind -> [ "settlement_kind", `String (wake_settlement_kind_to_string kind) ])
     @ [ "schedule_instance_id", `String wake.schedule_instance_id
    ; "schedule_id", `String wake.schedule_id
    ; "started_at", float_to_yojson wake.started_at
    ; "finished_at", Json_encode.option float_to_yojson wake.finished_at
    ; "due_at", float_to_yojson wake.due_at
    ; "payload_digest", `String wake.payload_digest
    ; "status", `String (wake_status_to_string wake.status)
    ; "detail", Json_encode.option (fun value -> value) wake.detail
    ; "error", Json_encode.option (fun value -> `String value) wake.error
    ])
;;

let wake_record_of_yojson = function
  | `Assoc fields ->
    let* attempt_identity =
      match List.filter (fun (key, _) -> String.equal key "attempt_id") fields with
      | [] -> Ok Unidentified
      | [ (_, `String raw) ] ->
        wake_attempt_id_of_string raw |> Result.map (fun id -> Identified id)
      | [ (_, _) ] -> Error "attempt_id must be a canonical UUIDv7 string"
      | _ :: _ :: _ -> Error "duplicate attempt_id field"
    in
    let* settlement_kind =
      match List.filter (fun (key, _) -> String.equal key "settlement_kind") fields with
      | [] -> Ok None
      | [ (_, `String raw) ] -> wake_settlement_kind_of_string raw |> Result.map Option.some
      | [ (_, _) ] -> Error "settlement_kind must be a known string"
      | _ :: _ :: _ -> Error "duplicate settlement_kind field"
    in
    let* schedule_instance_id = string_field "schedule_instance_id" fields in
    let* schedule_id = string_field "schedule_id" fields in
    let* started_at = float_field "started_at" fields in
    let* finished_at =
      match List.assoc_opt "finished_at" fields with
      | None | Some `Null -> Ok None
      | Some value ->
        let* value = float_of_yojson value in
        Ok (Some value)
    in
    let* due_at = float_field "due_at" fields in
    let* payload_digest = string_field "payload_digest" fields in
    let* status_name = string_field "status" fields in
    let* status = wake_status_of_string status_name in
    let detail =
      match List.assoc_opt "detail" fields with
      | None | Some `Null -> None
      | Some value -> Some value
    in
    let* error =
      match List.assoc_opt "error" fields with
      | None -> Ok None
      | Some value -> string_option_of_yojson value
    in
    Ok
      { schedule_instance_id
      ; schedule_id
      ; attempt_identity
      ; settlement_kind
      ; started_at
      ; finished_at
      ; due_at
      ; payload_digest
      ; status
      ; detail
      ; error
      }
  | _ -> Error "expected wake_record object"
;;

let schedule_request_to_yojson (request : schedule_request) =
  `Assoc (
    [ "schedule_instance_id", `String request.schedule_instance_id
    ; "schedule_id", `String request.schedule_id
    ; "requested_by", actor_to_yojson request.requested_by
    ; "scheduled_by", actor_to_yojson request.scheduled_by
    ; "requested_at", float_to_yojson request.requested_at
    ; "created_at", Json_encode.option float_to_yojson request.created_at
    ; "edited_at", Json_encode.option float_to_yojson request.edited_at
    ; "prior_instance_ids", `List (List.map (fun id -> `String id) request.prior_instance_ids)
    ; "due_at", float_to_yojson request.due_at
    ; "expires_at", Json_encode.option float_to_yojson request.expires_at
    ; "payload", payload_to_yojson request.payload
    ; "status", `String (schedule_status_to_string request.status)
    ; "source", `String (schedule_source_to_string request.source)
    ; "recurrence", recurrence_to_yojson request.recurrence
    ; "cancellation", Json_encode.option cancellation_to_yojson request.cancellation
    ]
    @ (match request.written_in with
       | None -> []
       | Some turn -> [ "written_in", keeper_turn_to_yojson turn ])
    @ (match request.cancelled_at with
       | None -> []
       | Some at -> [ "cancelled_at", float_to_yojson at ]))
;;

let schedule_request_of_yojson = function
  | `Assoc fields ->
    let* schedule_instance_id = string_field "schedule_instance_id" fields in
    let* schedule_id = string_field "schedule_id" fields in
    let* requested_by_json = assoc_field "requested_by" fields in
    let* requested_by = actor_of_yojson requested_by_json in
    let* scheduled_by_json = assoc_field "scheduled_by" fields in
    let* scheduled_by = actor_of_yojson scheduled_by_json in
    let* requested_at = float_field "requested_at" fields in
    let observed_time key =
      match List.assoc_opt key fields with
      | None | Some `Null -> Ok None
      | Some value ->
        let* stamp = float_of_yojson value in
        Result.map Option.some (valid_unix_seconds key stamp)
    in
    let* created_at = observed_time "created_at" in
    let* edited_at = observed_time "edited_at" in
    let* written_in =
      match List.assoc_opt "written_in" fields with
      | None | Some `Null -> Ok None
      | Some value -> Result.map Option.some (keeper_turn_of_yojson value)
    in
    let* prior_instance_ids =
      match List.assoc_opt "prior_instance_ids" fields with
      | None -> Ok []
      | Some (`List ids) ->
        let rec read acc = function
          | [] -> Ok (List.rev acc)
          | `String id :: rest when id <> "" -> read (id :: acc) rest
          | _ -> Error "prior_instance_ids must contain non-empty strings"
        in
        read [] ids
      | Some _ -> Error "prior_instance_ids must be a list"
    in
    let* due_at = float_field "due_at" fields in
    let* expires_at =
      match List.assoc_opt "expires_at" fields with
      | None | Some `Null -> Ok None
      | Some value ->
        let* value = float_of_yojson value in
        Ok (Some value)
    in
    let* payload_json = assoc_field "payload" fields in
    let* payload = payload_of_yojson payload_json in
    let* status_name = string_field "status" fields in
    let* status = schedule_status_of_string status_name in
    let* source_name = string_field "source" fields in
    let* source = schedule_source_of_string source_name in
    let* recurrence_json = assoc_field "recurrence" fields in
    let* recurrence = recurrence_of_yojson recurrence_json in
    (* Absent or null is no cancellation, the same rule as [expires_at]: only
       [Schedule_store.cancel_request] writes one. *)
    let* cancellation =
      match List.assoc_opt "cancellation" fields with
      | None | Some `Null -> Ok None
      | Some value ->
        let* value = cancellation_of_yojson value in
        Ok (Some value)
    in
    let* cancelled_at =
      match List.assoc_opt "cancelled_at" fields, status with
      | (None | Some `Null), _ -> Ok None
      | Some value, Cancelled ->
        let* at = float_of_yojson value in
        let* at = valid_unix_seconds "cancelled_at" at in
        Ok (Some at)
      | Some _, (Scheduled | Due | Running | Succeeded | Failed | Expired) ->
        Error "cancelled_at requires a cancelled schedule"
    in
    Ok
      { schedule_instance_id
      ; schedule_id
      ; requested_by
      ; scheduled_by
      ; requested_at
      ; created_at
      ; edited_at
      ; written_in
      ; prior_instance_ids
      ; due_at
      ; expires_at
      ; payload
      ; status
      ; source
      ; recurrence
      ; cancellation
      ; cancelled_at
      }
  | _ -> Error "expected schedule_request object"
;;

let prepare_request
  ~schedule_id
  ~requested_by
  ~scheduled_by
  ~requested_at
  ~due_at
  ?expires_at
  ?written_in
  ~payload
  ~source
  ?(recurrence = One_shot)
  ()
  =
  let* schedule_id = nonempty "schedule_id" schedule_id in
  let* _ = nonempty "requested_by.id" requested_by.id in
  let* _ = nonempty "scheduled_by.id" scheduled_by.id in
  let* requested_at = valid_unix_seconds "requested_at" requested_at in
  let* due_at = valid_unix_seconds "due_at" due_at in
  let* expires_at =
    match expires_at with
    | None -> Ok None
    | Some expires_at -> Result.map Option.some (valid_unix_seconds "expires_at" expires_at)
  in
  let* payload = payload_of_yojson payload in
  let* recurrence = stored_recurrence recurrence in
  Ok
    { schedule_instance_id = Random_id.uuid_v7 ()
    ; schedule_id
    ; requested_by
    ; scheduled_by
    ; requested_at
    ; created_at = None
    ; edited_at = None
    ; written_in
    ; prior_instance_ids = []
    ; due_at
    ; expires_at
    ; payload
    ; status = Scheduled
    ; source
    ; recurrence
    ; cancellation = None
    ; cancelled_at = None
    }
;;

(* A proposed first instant can be independent of its calendar rule.
   Check the final pair, after a partial edit has inherited the stored
   recurrence. An unchanged pair needs no new time zone lookup. *)
let validate_new_timing (request : schedule_request) =
  let* recurrence = validate_recurrence request.recurrence in
  match recurrence with
  | One_shot | Interval _ -> Ok ()
  | Daily _ | Cron _ ->
    match first_due_after ~now:request.due_at recurrence with
    | Some _ -> Ok ()
    | None -> Error "recurrence has no occurrence after the first due time"
;;

let create_request ~schedule_id ~requested_by ~scheduled_by ~requested_at ~due_at
    ?expires_at ?written_in ~payload ~source ?recurrence () =
  let* request =
    prepare_request ~schedule_id ~requested_by ~scheduled_by ~requested_at ~due_at
      ?expires_at ?written_in ~payload ~source ?recurrence ()
  in
  let+ () = validate_new_timing request in
  request
;;

let expired_at ~now (request : schedule_request) =
  match request.expires_at with
  | Some expires_at when expires_at <= now -> true
  | None | Some _ -> false
;;

let mark_due ~now (request : schedule_request) =
  match request.status with
  | Scheduled | Due when expired_at ~now request ->
    { request with status = Expired }
  | Scheduled when request.due_at <= now -> { request with status = Due }
  (* Not yet due, or already Due and not yet expired. *)
  | Scheduled | Due -> request
  (* Running is the executor's to move; the four terminal states never
     transition again. *)
  | Running | Succeeded | Failed | Cancelled | Expired -> request
;;
