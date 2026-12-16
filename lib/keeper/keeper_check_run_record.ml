type registration =
  { keeper : string
  ; group : string
  ; check : string
  ; definition_sha256 : string
  ; runner : string
  ; place : Keeper_check_box_run.place
  ; timeout_sec : int
  ; task : string
  ; artifacts : string list
  ; deliverable_sha256 : string
  ; channel : Keeper_continuation_channel.t
  }

type canceller =
  | By_keeper
  | By_operator

type progress =
  | First
  | Shrunk
  | Unread

type stop =
  | By_check of string
  | Not_shrinking of
      { previous : Keeper_check_verdict.failed_steps
      ; current : Keeper_check_verdict.failed_steps
      }

type verdict =
  | Passed
  | Failed of
      { steps : Keeper_check_verdict.failed_steps
      ; progress : progress
      }
  | Stopped of stop

type outcome =
  | Judged of
      { verdict : verdict
      ; status : Unix.process_status
      }
  | Not_judged of
      { reason : string
      ; status : Unix.process_status
      }
  | Timed_out
  | Box_failed of
      { step : Keeper_check_box_run.step
      ; reason : string
      }
  | Command_unreached of string
  | Cancelled of canceller
  | Interrupted
  | Run_raised of string

type cleanup =
  | Removed
  | Nothing_made
  | Left of string
  | Awaiting_sweep

type notice =
  | Owed
  | Queued

type completion =
  { ended_at : float
  ; outcome : outcome
  ; cleanup : cleanup
  ; notice : notice
  }

type status =
  | Running
  | Ended of completion

type run =
  { run_id : string
  ; started_at : float
  ; registration : registration
  ; status : status
  }

module Json = Run_registry_core.Json

let field name fields =
  match List.assoc_opt name fields with
  | Some value -> Ok value
  | None -> Error (Printf.sprintf "%S is missing" name)
;;

let int_field name fields =
  match List.assoc_opt name fields with
  | Some (`Int value) -> Ok value
  | Some _ -> Error (Printf.sprintf "%S is not an integer" name)
  | None -> Error (Printf.sprintf "%S is missing" name)
;;

let string_list_field name fields =
  match List.assoc_opt name fields with
  | Some (`List items) ->
    List.fold_right
      (fun item acc ->
         match item, acc with
         | `String value, Ok values -> Ok (value :: values)
         | _, (Error _ as error) -> error
         | _, Ok _ -> Error (Printf.sprintf "%S holds a value that is not a string" name))
      items
      (Ok [])
  | Some _ -> Error (Printf.sprintf "%S is not a list" name)
  | None -> Error (Printf.sprintf "%S is missing" name)
;;

let sha256_field name fields =
  let open Result.Syntax in
  let* value = Json.string_field name fields in
  if String_util.is_lowercase_sha256_hex value
  then Ok value
  else Error (Printf.sprintf "%S is not a lowercase SHA-256" name)
;;

let place_to_yojson (place : Keeper_check_box_run.place) =
  `Assoc
    [ "host", `String place.host
    ; "user", `String place.user
    ; "port", `Int place.port
    ; "run_root", `String place.run_root
    ]
;;

let place_of_yojson json : (Keeper_check_box_run.place, string) result =
  let open Result.Syntax in
  let* fields = Json.object_fields json in
  let* () = Json.exact_fields ~required:[ "host"; "user"; "port"; "run_root" ] fields in
  let* host = Json.string_field "host" fields in
  let* user = Json.string_field "user" fields in
  let* port = int_field "port" fields in
  let* run_root = Json.string_field "run_root" fields in
  Ok { Keeper_check_box_run.host; user; port; run_root }
;;

let registration_fields =
  [ "keeper"
  ; "group"
  ; "check"
  ; "definition_sha256"
  ; "runner"
  ; "place"
  ; "timeout_sec"
  ; "task"
  ; "artifacts"
  ; "deliverable_sha256"
  ; "channel"
  ]
;;

let registration_to_yojson (r : registration) =
  `Assoc
    [ "keeper", `String r.keeper
    ; "group", `String r.group
    ; "check", `String r.check
    ; "definition_sha256", `String r.definition_sha256
    ; "runner", `String r.runner
    ; "place", place_to_yojson r.place
    ; "timeout_sec", `Int r.timeout_sec
    ; "task", `String r.task
    ; "artifacts", `List (List.map (fun path -> `String path) r.artifacts)
    ; "deliverable_sha256", `String r.deliverable_sha256
    ; "channel", Keeper_continuation_channel.to_yojson r.channel
    ]
;;

(* A row that does not read stops the sweep, so this refuses nothing
   [Keeper_check_run_service] can write: its digests are SHA-256. *)
let registration_of_yojson json =
  let open Result.Syntax in
  let* fields = Json.object_fields json in
  let* () = Json.exact_fields ~required:registration_fields fields in
  let* keeper = Json.string_field "keeper" fields in
  let* group = Json.string_field "group" fields in
  let* check = Json.string_field "check" fields in
  let* definition_sha256 = sha256_field "definition_sha256" fields in
  let* runner = Json.string_field "runner" fields in
  let* place = Result.bind (field "place" fields) place_of_yojson in
  let* timeout_sec = int_field "timeout_sec" fields in
  let* task = Json.string_field "task" fields in
  let* artifacts = string_list_field "artifacts" fields in
  let* deliverable_sha256 = sha256_field "deliverable_sha256" fields in
  let* channel = Result.bind (field "channel" fields) Keeper_continuation_channel.of_yojson in
  Ok
    { keeper
    ; group
    ; check
    ; definition_sha256
    ; runner
    ; place
    ; timeout_sec
    ; task
    ; artifacts
    ; deliverable_sha256
    ; channel
    }
;;

let status_to_yojson = function
  | Unix.WEXITED code -> `Assoc [ "exited", `Int code ]
  | Unix.WSIGNALED signal -> `Assoc [ "signaled", `Int signal ]
  | Unix.WSTOPPED signal -> `Assoc [ "stopped", `Int signal ]
;;

let status_of_yojson = function
  | `Assoc [ ("exited", `Int code) ] -> Ok (Unix.WEXITED code)
  | `Assoc [ ("signaled", `Int signal) ] -> Ok (Unix.WSIGNALED signal)
  | `Assoc [ ("stopped", `Int signal) ] -> Ok (Unix.WSTOPPED signal)
  | _ -> Error "\"status\" is not an exit status"
;;

let step_to_string : Keeper_check_box_run.step -> string = function
  | Prepare -> "prepare"
  | Upload_harness -> "upload_harness"
  | Upload_deliverable -> "upload_deliverable"
;;

let step_of_string : string -> (Keeper_check_box_run.step, string) result = function
  | "prepare" -> Ok Prepare
  | "upload_harness" -> Ok Upload_harness
  | "upload_deliverable" -> Ok Upload_deliverable
  | other -> Error (Printf.sprintf "unknown box step %S" other)
;;

let kind_field = "kind"

let failed_steps_field name fields =
  Result.bind (field name fields) Keeper_check_verdict.failed_steps_of_yojson
;;

let progress_to_string = function
  | First -> "first"
  | Shrunk -> "shrunk"
  | Unread -> "unread"
;;

let progress_of_string = function
  | "first" -> Ok First
  | "shrunk" -> Ok Shrunk
  | "unread" -> Ok Unread
  | other -> Error (Printf.sprintf "unknown progress %S" other)
;;

let stop_to_yojson = function
  | By_check text -> `Assoc [ kind_field, `String "check"; "text", `String text ]
  | Not_shrinking { previous; current } ->
    `Assoc
      [ kind_field, `String "not_shrinking"
      ; "previous", Keeper_check_verdict.failed_steps_to_yojson previous
      ; "current", Keeper_check_verdict.failed_steps_to_yojson current
      ]
;;

let stop_of_yojson json =
  let open Result.Syntax in
  let* fields = Json.object_fields json in
  let* kind = Json.string_field kind_field fields in
  let exactly names = Json.exact_fields ~required:(kind_field :: names) fields in
  match kind with
  | "check" ->
    let* () = exactly [ "text" ] in
    let* text = Json.string_field "text" fields in
    if String_util.is_blank text then Error "\"text\" is blank" else Ok (By_check text)
  | "not_shrinking" ->
    let* () = exactly [ "previous"; "current" ] in
    let* previous = failed_steps_field "previous" fields in
    let* current = failed_steps_field "current" fields in
    Ok (Not_shrinking { previous; current })
  | other -> Error (Printf.sprintf "unknown reason to stop %S" other)
;;

let result_field = "result"

let verdict_to_yojson = function
  | Passed -> `Assoc [ result_field, `String "passed" ]
  | Failed { steps; progress } ->
    `Assoc
      [ result_field, `String "failed"
      ; "steps", Keeper_check_verdict.failed_steps_to_yojson steps
      ; "progress", `String (progress_to_string progress)
      ]
  | Stopped stop ->
    `Assoc [ result_field, `String "stopped"; "reason", stop_to_yojson stop ]
;;

let verdict_of_yojson json =
  let open Result.Syntax in
  let* fields = Json.object_fields json in
  let* result = Json.string_field result_field fields in
  let exactly names = Json.exact_fields ~required:(result_field :: names) fields in
  match result with
  | "passed" ->
    let* () = exactly [] in
    Ok Passed
  | "failed" ->
    let* () = exactly [ "steps"; "progress" ] in
    let* steps = failed_steps_field "steps" fields in
    let* progress = Result.bind (Json.string_field "progress" fields) progress_of_string in
    Ok (Failed { steps; progress })
  | "stopped" ->
    let* () = exactly [ "reason" ] in
    let* stop = Result.bind (field "reason" fields) stop_of_yojson in
    Ok (Stopped stop)
  | other -> Error (Printf.sprintf "unknown check run verdict %S" other)
;;

let outcome_to_yojson = function
  | Judged { verdict; status } ->
    `Assoc
      [ kind_field, `String "judged"
      ; "verdict", verdict_to_yojson verdict
      ; "status", status_to_yojson status
      ]
  | Not_judged { reason; status } ->
    `Assoc
      [ kind_field, `String "not_judged"
      ; "reason", `String reason
      ; "status", status_to_yojson status
      ]
  | Timed_out -> `Assoc [ kind_field, `String "timed_out" ]
  | Box_failed { step; reason } ->
    `Assoc
      [ kind_field, `String "box_failed"
      ; "step", `String (step_to_string step)
      ; "reason", `String reason
      ]
  | Command_unreached reason ->
    `Assoc [ kind_field, `String "command_unreached"; "reason", `String reason ]
  | Cancelled By_keeper -> `Assoc [ kind_field, `String "cancelled"; "by", `String "keeper" ]
  | Cancelled By_operator ->
    `Assoc [ kind_field, `String "cancelled"; "by", `String "operator" ]
  | Interrupted -> `Assoc [ kind_field, `String "interrupted" ]
  | Run_raised reason -> `Assoc [ kind_field, `String "run_raised"; "reason", `String reason ]
;;

let outcome_of_yojson json =
  let open Result.Syntax in
  let* fields = Json.object_fields json in
  let* kind = Json.string_field kind_field fields in
  let exactly names = Json.exact_fields ~required:(kind_field :: names) fields in
  match kind with
  | "judged" ->
    let* () = exactly [ "verdict"; "status" ] in
    let* verdict = Result.bind (field "verdict" fields) verdict_of_yojson in
    let* status = Result.bind (field "status" fields) status_of_yojson in
    Ok (Judged { verdict; status })
  | "not_judged" ->
    let* () = exactly [ "reason"; "status" ] in
    let* reason = Json.string_field "reason" fields in
    let* status = Result.bind (field "status" fields) status_of_yojson in
    Ok (Not_judged { reason; status })
  | "timed_out" ->
    let* () = exactly [] in
    Ok Timed_out
  | "box_failed" ->
    let* () = exactly [ "step"; "reason" ] in
    let* step = Result.bind (Json.string_field "step" fields) step_of_string in
    let* reason = Json.string_field "reason" fields in
    Ok (Box_failed { step; reason })
  | "command_unreached" ->
    let* () = exactly [ "reason" ] in
    let* reason = Json.string_field "reason" fields in
    Ok (Command_unreached reason)
  | "cancelled" ->
    let* () = exactly [ "by" ] in
    (match Json.string_field "by" fields with
     | Ok "keeper" -> Ok (Cancelled By_keeper)
     | Ok "operator" -> Ok (Cancelled By_operator)
     | Ok other -> Error (Printf.sprintf "unknown canceller %S" other)
     | Error _ as error -> error)
  | "interrupted" ->
    let* () = exactly [] in
    Ok Interrupted
  | "run_raised" ->
    let* () = exactly [ "reason" ] in
    let* reason = Json.string_field "reason" fields in
    Ok (Run_raised reason)
  | other -> Error (Printf.sprintf "unknown check run outcome %S" other)
;;

let cleanup_to_yojson = function
  | Removed -> `Assoc [ kind_field, `String "removed" ]
  | Nothing_made -> `Assoc [ kind_field, `String "nothing_made" ]
  | Left reason -> `Assoc [ kind_field, `String "left"; "reason", `String reason ]
  | Awaiting_sweep -> `Assoc [ kind_field, `String "awaiting_sweep" ]
;;

let cleanup_of_yojson json =
  let open Result.Syntax in
  let* fields = Json.object_fields json in
  let* kind = Json.string_field kind_field fields in
  let exactly names = Json.exact_fields ~required:(kind_field :: names) fields in
  match kind with
  | "removed" ->
    let* () = exactly [] in
    Ok Removed
  | "nothing_made" ->
    let* () = exactly [] in
    Ok Nothing_made
  | "left" ->
    let* () = exactly [ "reason" ] in
    let* reason = Json.string_field "reason" fields in
    Ok (Left reason)
  | "awaiting_sweep" ->
    let* () = exactly [] in
    Ok Awaiting_sweep
  | other -> Error (Printf.sprintf "unknown check run cleanup %S" other)
;;

let notice_to_yojson = function
  | Owed -> `String "owed"
  | Queued -> `String "queued"
;;

let notice_of_yojson = function
  | `String "owed" -> Ok Owed
  | `String "queued" -> Ok Queued
  | _ -> Error "\"notice\" is not \"owed\" or \"queued\""
;;

let completion_to_yojson completion =
  `Assoc
    [ "ended_at", `Float completion.ended_at
    ; "outcome", outcome_to_yojson completion.outcome
    ; "cleanup", cleanup_to_yojson completion.cleanup
    ; "notice", notice_to_yojson completion.notice
    ]
;;

let completion_of_yojson json =
  let open Result.Syntax in
  let* fields = Json.object_fields json in
  let* () = Json.exact_fields ~required:[ "ended_at"; "outcome"; "cleanup"; "notice" ] fields in
  let* ended_at = Json.float_field "ended_at" fields in
  let* () =
    if Float.is_finite ended_at && ended_at >= 0.
    then Ok ()
    else Error "\"ended_at\" is not a finite timestamp"
  in
  let* outcome = Result.bind (field "outcome" fields) outcome_of_yojson in
  let* cleanup = Result.bind (field "cleanup" fields) cleanup_of_yojson in
  let* notice = Result.bind (field "notice" fields) notice_of_yojson in
  Ok { ended_at; outcome; cleanup; notice }
;;

module Payload = struct
  type nonrec registration = registration
  type nonrec completion = completion

  let name = "keeper_check_run_record"
  let registration_to_yojson = registration_to_yojson
  let registration_of_yojson = registration_of_yojson
  let retired_registration_of_yojson _ = Ok None
  let completion_to_yojson = completion_to_yojson
  let completion_of_yojson = completion_of_yojson

  (* A list of runs reads every field, so nothing is dropped from memory. *)
  let shed_registration registration = registration
  let shed_completion completion = completion
  let running_noun = "check run(s)"
  let restart_reason = "the SSH connection that ran a check does not survive a restart"

  let replayed_running_completion =
    Some
      (fun ~started_at:_ _ ->
        { ended_at = Time_compat.now ()
        ; outcome = Interrupted
        ; cleanup = Awaiting_sweep
        ; notice = Owed
        })
  ;;

  (* A chain's progress reads its earlier verdicts, so none is dropped. *)
  let completed_retention = `All
  let retention_group = None
end

module Store = Run_registry_core.Make (Payload)

type t = Store.t

let storage_filename = "keeper-check-runs.jsonl"
let replay path = Store.replay path
let cut_replay_log = Store.cut_replay_log

let replay_reached_end t =
  match Store.replay_status t with
  | Not_replayed -> false
  | Log_absent -> true
  | Replayed { reached_end; _ } -> reached_end
;;

let unreadable_rows t =
  match Store.replay_status t with
  | Not_replayed | Log_absent -> 0
  | Replayed { malformed_lines; _ } -> malformed_lines
;;

let register t ~run_id ~started_at registration =
  match
    Store.register t ~id:(Keeper_check_box_run.run_id_to_string run_id) ~started_at
      ~registration
  with
  | () -> Ok ()
  | exception Sys_error detail -> Error detail
;;

let complete t ~run_id make_completion =
  match Store.complete_with t ~id:run_id ~make_completion with
  | `Completed -> Ok ()
  | `Persistence_failed (failure : Run_registry_core.persistence_failure) ->
    Error failure.detail
  | `Unknown -> Error (Printf.sprintf "check run %s is not in the record" run_id)
;;

let run_of_entry (entry : Store.entry) =
  { run_id = entry.id
  ; started_at = entry.started_at
  ; registration = entry.registration
  ; status =
      (match entry.status with
       | Store.Running -> Running
       | Store.Completed completion -> Ended completion)
  }
;;

let find t ~run_id = Option.map run_of_entry (Store.get t ~id:run_id)
let runs t = List.map run_of_entry (Store.list_entries t)
let runs_in_start_order t = List.map run_of_entry (Store.entries_in_registration_order t)
