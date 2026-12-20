type lane =
  | Librarian
  | Hitl_auto_judge
  | Board_attention
  | Candle_appraiser

let run_lane = function
  | Librarian -> Lane_run_identity.Librarian
  | Hitl_auto_judge -> Lane_run_identity.Hitl_auto_judge
  | Board_attention -> Lane_run_identity.Board_attention
  | Candle_appraiser -> Lane_run_identity.Candle_appraiser
;;

let lane_of_run_lane = function
  | Lane_run_identity.Librarian -> Some Librarian
  | Lane_run_identity.Hitl_auto_judge -> Some Hitl_auto_judge
  | Lane_run_identity.Board_attention -> Some Board_attention
  | Lane_run_identity.Candle_appraiser -> Some Candle_appraiser
  (* The Librarian's Memory asks keep no per-ask record (RFC
     librarian-call-only-proposes: nothing grows per pass), and the in-process
     World Memory curator registers no run. *)
  | Lane_run_identity.Verifier
  | Lane_run_identity.Librarian_memory
  | Lane_run_identity.Workspace_memory_curator -> None
;;

let lane_of_standalone lane = lane_of_run_lane (Standalone_lane.run_identity lane)
let lane_id lane = Lane_run_identity.to_id (run_lane lane)

type outcome =
  | Succeeded
  | Cancelled
  | Failed of
      { code : string
      ; detail : string
      }

let server_restarted_code = "server_restarted"

type persistence_state =
  | Not_persisted
  | Durability_unknown

type persistence_failure =
  { detail : string
  ; state : persistence_state
  }

type usage = Agent_core.Types.api_usage =
  { input_tokens : int
  ; output_tokens : int
  ; cache_creation_input_tokens : int
  ; cache_read_input_tokens : int
  ; cost_usd : float option
  }

type completion_origin = Producer | Restart_replay

type run_status =
  | Running
  | Completed of
      { outcome : outcome
      ; origin : completion_origin
      ; elapsed_s : float option
      ; output : Yojson.Safe.t
      ; selected_slot : string option
      ; usage : usage option
      }
  | Completion_persistence_failed of
      { intended_outcome : outcome
      ; elapsed_s : float option
      ; output : Yojson.Safe.t
      ; selected_slot : string option
      ; usage : usage option
      ; failure : persistence_failure
      }

type run_input = Exact_input of Yojson.Safe.t

type payload_read_error =
  | Source_unavailable of string
  | Missing_registration
  | Missing_completion
  | Invalid_payload of string
  | Snapshot_changed

type payload_availability =
  | Available
  | Not_loaded
  | Unavailable of payload_read_error

let payload_read_error_to_string = function
  | Source_unavailable detail -> detail
  | Missing_registration -> "The retained run's registration payload is missing"
  | Missing_completion -> "The retained run's completion payload is missing"
  | Invalid_payload detail -> detail
  | Snapshot_changed -> "The selected run changed while its payload was being read"
;;

let availability_to_yojson = function
  | Available -> `Assoc [ "state", `String "available" ]
  | Not_loaded -> `Assoc [ "state", `String "not_loaded" ]
  | Unavailable error ->
    let code, extra =
      match error with
      | Source_unavailable _ -> "source_unavailable", []
      | Missing_registration -> "missing_registration", []
      | Missing_completion -> "missing_completion", []
      | Invalid_payload _ -> "invalid_payload", []
      | Snapshot_changed -> "snapshot_changed", []
    in
    `Assoc
      [ "state", `String "unavailable"
      ; "error", `Assoc
          ([ "code", `String code
           ; "message", `String (payload_read_error_to_string error) ] @ extra)
      ]
;;

let availability_of_yojson json =
  let ( let* ) = Result.bind in
  let module Json = Run_registry_core.Json in
  let* fields = Json.object_fields json in
  let* state = Json.string_field "state" fields in
  let state_only availability =
    let* () = Json.exact_fields ~required:[ "state" ] fields in
    Ok availability
  in
  match state with
  | "available" -> state_only Available
  | "not_loaded" -> state_only Not_loaded
  | "unavailable" ->
    let* () = Json.exact_fields ~required:[ "state"; "error" ] fields in
    let* error = List.assoc_opt "error" fields |> Option.to_result ~none:"missing error" in
    let* fields = Json.object_fields error in
    let* code = Json.string_field "code" fields in
    let* message = Json.string_field "message" fields in
    let message_only error =
      let* () = Json.exact_fields ~required:[ "code"; "message" ] fields in
      Ok error
    in
    let* error =
      match code with
      | "source_unavailable" -> message_only (Source_unavailable message)
      | "missing_registration" -> message_only Missing_registration
      | "missing_completion" -> message_only Missing_completion
      | "invalid_payload" -> message_only (Invalid_payload message)
      | "snapshot_changed" -> message_only Snapshot_changed
      | _ -> Error (Printf.sprintf "unknown payload error code %S" code)
    in
    Ok (Unavailable error)
  | _ -> Error (Printf.sprintf "unknown payload availability %S" state)
;;

type run =
  { run_id : string
  ; lane : lane
  ; actor : string
  ; started_at : float
  ; input : run_input
  ; status : run_status
  ; slot_observations : (Exact_lane_slot_observation.t list, string) result option
  ; input_availability : payload_availability
  ; output_availability : payload_availability option
  }

(* A completion's slot observations: the JSON its row carries and what that
   JSON reads as. They are read once, when the value enters the registry from
   a replayed row or from a completion this process writes. Every register
   and completion rebuilds the projection over every retained run, and a
   rebuild that read them again cost one [Exact_lane_slot_observation.of_yojson]
   per retained observation: on 2026-11-15 the live server held 3,809 of them
   and allocated about 72 MB on its main domain per rebuild, about 24 times a
   minute. [completion_to_yojson] writes the JSON as it was read, whether it
   reads or not. *)
type stored_slot_observations =
  { json : Yojson.Safe.t
  ; decoded : (Exact_lane_slot_observation.t list, string) result
  }

let read_slot_observations json =
  let decoded =
    match json with
    | `List values ->
      let rec decode acc = function
        | [] -> Ok (List.rev acc)
        | value::rest ->
          (match Exact_lane_slot_observation.of_yojson value with
           | Ok value -> decode (value::acc) rest
           | Error detail -> Error detail) in
      decode [] values
    | _ -> Error "exact slot observations must be a list"
  in
  { json; decoded }

let slot_observations_to_json values =
  `List (List.map Exact_lane_slot_observation.to_yojson values)

(* A run completed in this process shows what its row shows after a restart:
   the written JSON goes through the read a replay does. *)
let written_slot_observations values = read_slot_observations (slot_observations_to_json values)

let lane_of_key key =
  match Lane_run_identity.of_id key with
  | None -> Error (Printf.sprintf "unknown exact lane %S" key)
  | Some standalone ->
    (match lane_of_run_lane standalone with
     | Some lane -> Ok lane
     | None ->
       Error
         (Printf.sprintf "exact lane %S has no run records in this registry" key))
;;

let outcome_label = function
  | Succeeded -> "succeeded"
  | Cancelled -> "cancelled"
  | Failed _ -> "failed"
;;

let input_to_yojson = function
  | Exact_input payload -> `Assoc [ "kind", `String "exact"; "payload", payload ]
;;

(* Where a run's input or output value is kept. The prompt and the response
   are most of this registry's bytes (2026-09-15: 12,407 rows, 781.7 MB, row
   p90 152,676 B), so a disk-backed store writes each one to the run's payload
   file and the log row records its size and SHA-256. [In_row] is a value the
   row carries itself: the verdict replay writes for a run that did not survive
   a restart, and every value of a store with no path. *)
type payload_source =
  | In_file of
      { bytes : int
      ; sha256 : string
      }
  | In_row

let payload_source_to_yojson ~value source =
  match source with
  | In_file { bytes; sha256 } ->
    `Assoc [ "kind", `String "file"; "bytes", `Int bytes; "sha256", `String sha256 ]
  | In_row -> `Assoc [ "kind", `String "row"; "value", value ]
;;

let payload_source_of_yojson json =
  let ( let* ) = Result.bind in
  let module Json = Run_registry_core.Json in
  let* fields = Json.object_fields json in
  let* kind = Json.string_field "kind" fields in
  match kind with
  | "file" ->
    let* () = Json.exact_fields ~required:[ "kind"; "bytes"; "sha256" ] fields in
    let* sha256 = Json.string_field "sha256" fields in
    (match List.assoc_opt "bytes" fields with
     | Some (`Int bytes) when bytes >= 0 -> Ok (In_file { bytes; sha256 }, `Null)
     | Some _ | None -> Error "payload bytes must be a non-negative integer")
  | "row" ->
    let* () = Json.exact_fields ~required:[ "kind"; "value" ] fields in
    let* value = List.assoc_opt "value" fields |> Option.to_result ~none:"missing field value" in
    Ok (In_row, value)
  | value -> Error (Printf.sprintf "unknown payload source kind %S" value)
;;

module Payload = struct
  type registration =
    { lane : lane
    ; actor : string
    ; input : run_input
    ; input_source : payload_source
    }

  type completion =
    { outcome : outcome
    ; origin : completion_origin
    ; elapsed_s : float option
    ; output : Yojson.Safe.t
    ; output_source : payload_source
    ; selected_slot : string option
    ; usage : usage option
    ; slot_observations : stored_slot_observations option
    }

  let name = "exact_lane_run_registry"
  let running_noun = "exact lane run(s)"
  let restart_reason = "exact-output fibers do not survive server restart"
  let replayed_running_completion =
    Some
      (fun ~started_at:_ _registration ->
         { outcome =
             Failed
               { code = server_restarted_code
               ; detail = restart_reason
               }
         ; origin = Restart_replay
         ; elapsed_s = None
         ; output =
             `Assoc
               [ "reason", `String server_restarted_code
               ; "detail", `String restart_reason
               ]
         ; output_source = In_row
         ; selected_slot = None
         ; usage = None
         ; slot_observations = None
         })
  ;;

  (* Bounded against the surface that reads this, not against the sibling
     registries.

     [`All] was deliberate — #27823 kept every completed run so internal agent
     execution evidence survived. What it did not bound was growth: the live log
     reached 302 MiB across 14 179 rows, and server_runtime_bootstrap.ml:770
     replays all of it on every start, 2 946 ms of read and parse.

     The bound is derived from the consumer rather than copied from
     fusion/verification (which use 64 and have no paging UI).
     [GET /api/v1/dashboard/exact-lane-runs] serves the internal-agents monitor
     with cursor pagination and [exact_lane_run_page_max = 200], so a bound has
     to be a multiple of that page size or the operator's "older" button walks
     off the end of the store. 2 000 is ten full pages at the maximum size, or
     forty at the default of 50.

     [Run_registry_core.prune] keeps every in-process running entry regardless.
     On replay, the vanished fiber is converted to a durable
     [server_restarted] failure instead of disappearing or remaining Running
     forever. Only terminal runs past the bound are dropped, and replay
     compacts the log to that set on the next clean read. *)
  let completed_retention = `Latest 2000

  (* The bound is per lane: librarian fires every few turns per keeper while
     compaction fires only on a capacity refusal, and under the old global
     bound the busiest lane evicted the quietest — retained_run_count = 0 for
     compaction was indistinguishable from "never ran" (lane audit W8). *)
  let retention_group = Some (fun registration -> lane_id registration.lane)

  (* A value kept in a payload file is dropped from the copy the store keeps.
     The list projection reads none of it -- [projected_run_of_entry] sets both
     to [`Null] -- and the detail route reads the file of the one run it
     serves. What stays is what a projection reads (lane, actor, outcome) and
     the size and digest the detail read checks the file against. An [In_row]
     value has no other source and stays. *)
  let shed_registration registration =
    match registration.input_source with
    | In_file _ -> { registration with input = Exact_input `Null }
    | In_row -> registration
  ;;

  let shed_completion (completion : completion) =
    match completion.output_source with
    | In_file _ -> { completion with output = `Null }
    | In_row -> completion
  ;;

  let registration_to_yojson registration =
    `Assoc
      [ "lane", `String (lane_id registration.lane)
      ; "actor", `String registration.actor
      ; ( "input"
        , match registration.input with
          | Exact_input value ->
            payload_source_to_yojson ~value registration.input_source )
      ]
  ;;

  let registration_of_yojson json =
    let ( let* ) = Result.bind in
    let* fields = Run_registry_core.Json.object_fields json in
    let* () =
      Run_registry_core.Json.exact_fields
        ~required:[ "lane"; "actor"; "input" ]
        fields
    in
    let* lane_key = Run_registry_core.Json.string_field "lane" fields in
    let* lane = lane_of_key lane_key in
    let* actor = Run_registry_core.Json.string_field "actor" fields in
    let* input_source, value =
      match List.assoc_opt "input" fields with
      | Some value -> payload_source_of_yojson value
      | None -> Error "missing field input"
    in
    Ok { lane; actor; input = Exact_input value; input_source }
  ;;

  let retired_registration_of_yojson json =
    let ( let* ) = Result.bind in
    let* fields = Run_registry_core.Json.object_fields json in
    let* () =
      Run_registry_core.Json.exact_fields
        ~required:[ "lane"; "actor"; "input" ]
        fields
    in
    let* lane_key = Run_registry_core.Json.string_field "lane" fields in
    let* _actor = Run_registry_core.Json.string_field "actor" fields in
    let* _input_source, _value =
      match List.assoc_opt "input" fields with
      | Some value -> payload_source_of_yojson value
      | None -> Error "missing field input"
    in
    let historical_lane =
      match lane_key with
      (* The curator recorded this key before the closed lane identity was
         introduced. It is only readable in the historical registry. *)
      | "workspace_curator_exact" -> Some Lane_run_identity.Workspace_memory_curator
      | key -> Lane_run_identity.of_id key
    in
    match historical_lane with
    | Some standalone when Option.is_none (lane_of_run_lane standalone) ->
      Ok (Some (Lane_run_identity.to_id standalone))
    | Some _ -> Ok None
    | None -> Error (Printf.sprintf "unknown exact lane %S" lane_key)
  ;;

  let completion_to_yojson completion =
    let detail =
      match completion.outcome with
      | Succeeded | Cancelled -> []
      | Failed { code; detail } ->
        [ "code", `String code; "detail", `String detail ]
    in
    `Assoc
      ([ "outcome", `String (outcome_label completion.outcome)
       ; "origin", `String (match completion.origin with Producer -> "producer" | Restart_replay -> "restart_replay")
       ; "elapsed_s", (match completion.elapsed_s with None -> `Null | Some value -> `Float value)
       ; "output", payload_source_to_yojson ~value:completion.output completion.output_source
       ; ( "selected_slot"
         , match completion.selected_slot with
           | None -> `Null
           | Some selected_slot -> `String selected_slot )
       ; ( "usage"
         , match completion.usage with
           | None -> `Null
           | Some usage -> Exact_lane_usage.to_yojson usage )
       ]
       @ detail
       @ (match completion.slot_observations with
          | None -> [] | Some stored -> ["slot_observations",stored.json]))
  ;;

  let completion_of_yojson json =
    let ( let* ) = Result.bind in
    let* fields = Run_registry_core.Json.object_fields json in
    let* label = Run_registry_core.Json.string_field "outcome" fields in
    let detail_fields =
      match label with
      | "succeeded" | "cancelled" -> Ok []
      | "failed" -> Ok [ "code"; "detail" ]
      | value -> Error (Printf.sprintf "unknown exact lane outcome %S" value)
    in
    let* detail_fields = detail_fields in
    let* () =
      Run_registry_core.Json.exact_fields
        ~required:([ "outcome"; "origin"; "elapsed_s"; "output"; "selected_slot"; "usage" ] @ detail_fields)
        ~optional:["slot_observations"]
        fields
    in
    let* origin = match List.assoc_opt "origin" fields with
      | Some (`String "producer") -> Ok Producer
      | Some (`String "restart_replay") -> Ok Restart_replay
      | Some _ | None -> Error "completion origin is absent or unknown" in
    let* elapsed_s = match List.assoc_opt "elapsed_s" fields with
      | Some `Null -> Ok None
      | Some (`Float value) when Float.is_finite value && value >= 0. -> Ok (Some value)
      | Some (`Int value) when value >= 0 -> Ok (Some (float_of_int value))
      | Some _ | None -> Error "elapsed_s must be null or a nonnegative finite duration" in
    let* () = match origin,elapsed_s with
      | Restart_replay,Some _ -> Error "restart observation cannot carry a measured duration"
      | Restart_replay,None | Producer,(None|Some _) -> Ok () in
    let* output_source, output =
      match List.assoc_opt "output" fields with
      | Some value -> payload_source_of_yojson value
      | None -> Error "missing field output"
    in
    let* outcome =
      match label with
      | "succeeded" -> Ok Succeeded
      | "cancelled" -> Ok Cancelled
      | "failed" ->
        let* code = Run_registry_core.Json.string_field "code" fields in
        let* detail = Run_registry_core.Json.string_field "detail" fields in
        Ok (Failed { code; detail })
      | value -> Error (Printf.sprintf "unknown exact lane outcome %S" value)
    in
    let* selected_slot =
      match List.assoc_opt "selected_slot" fields with
      | Some `Null -> Ok None
      | Some (`String selected_slot) when String.trim selected_slot <> "" ->
        Ok (Some selected_slot)
      | Some _ -> Error "field selected_slot must be a non-empty string"
      | None -> Error "missing field selected_slot"
    in
    let* usage =
      match List.assoc_opt "usage" fields with
      | Some `Null -> Ok None
      | None -> Error "missing field usage"
      | Some json ->
        (match Exact_lane_usage.of_yojson json with
         | Ok usage -> Ok (Some usage)
         | Error detail -> Error (Printf.sprintf "field usage: %s" detail))
    in
    let* () = match origin with
      | Producer -> Ok ()
      | Restart_replay ->
        let valid_outcome = match outcome with
          | Failed {code;detail} -> code=server_restarted_code && detail=restart_reason
          | Succeeded | Cancelled -> false in
        let inline = match output_source with In_row -> true | In_file _ -> false in
        let expected=`Assoc ["reason",`String server_restarted_code;"detail",`String restart_reason] in
        if valid_outcome && inline && selected_slot=None && usage=None
           && Yojson.Safe.equal (Yojson.Safe.sort output) (Yojson.Safe.sort expected) then Ok ()
        else Error "restart completion does not match the original replay observation" in
    let slot_observations=Option.map read_slot_observations (List.assoc_opt "slot_observations" fields) in
    Ok { outcome; origin; elapsed_s; output; output_source; selected_slot; usage; slot_observations }
  ;;
end

module Store = Run_registry_core.Make (Payload)

type failed_completion =
  { intended_outcome : outcome
  ; elapsed_s : float option
  ; output : Yojson.Safe.t
  ; selected_slot : string option
  ; usage : usage option
  ; slot_observations : stored_slot_observations option
  ; failure : persistence_failure
  }

type payload_sweep_counts =
  { examined_root_entries : int
  ; unlinked_entries : int
  ; removed_run_directories : int
  ; failed_root_entries : int
  }

type payload_sweep_status =
  | Not_attempted
  | Replay_not_trusted
  | Root_absent
  | Root_unavailable
  | Swept of payload_sweep_counts
  | Sweep_scope_failed of payload_sweep_counts

type startup_observation =
  { replay : Run_registry_core.replay_status
  ; payload_sweep : payload_sweep_status
  }

module String_set = Set.Make (String)
module String_map = Map.Make (String)

(* Newest first, ties broken by run_id, so a page boundary is a total order and
   two runs recorded in the same float second cannot straddle it. *)
module Run_order = struct
  type t =
    { started_at : float
    ; run_id : string
    }

  let compare left right =
    match Float.compare right.started_at left.started_at with
    | 0 -> String.compare right.run_id left.run_id
    | order -> order
  ;;
end

module Projected_order_map = Map.Make (Run_order)

type projection_state =
  { by_id : (Run_order.t * run) String_map.t
  ; ordered : run Projected_order_map.t
  ; count : int
  ; cached_list : run list option Atomic.t
  }

type t =
  { store : Store.t
  ; path : string option
  ; failed_completions : failed_completion String_map.t Atomic.t
  ; projection : projection_state Atomic.t
  ; observation_mutex : Cross_context_mutex.t
  ; startup_observation : startup_observation
  ; mutable pending_evictions : int
  }

type completion_error =
  | Unknown_run
  | Invalid_selected_slot
  | Invalid_elapsed_duration
  | Persistence_failed of persistence_failure

let completion_error_to_string = function
  | Unknown_run -> "completion referenced an unknown exact-lane run"
  | Invalid_selected_slot -> "selected exact-lane slot must be non-blank"
  | Invalid_elapsed_duration -> "measured exact-lane duration must be nonnegative and finite"
  | Persistence_failed failure -> failure.detail
;;

(* The row shape is tied to this name: a row records where its input and
   output are kept ([payload_source]) rather than the values, and this binary
   reads only this generation. [test_store_version_pins_the_registration_shape]
   holds the row shape and this name together. *)
let storage_filename = "exact-lane-runs-v7.jsonl"

(* Next to the log: [<dir>/exact-lane-run-payloads-v7/<run_id>/input-<sha256>.json]
   and [output-<sha256>.json]. The digest is part of the name, so writing a new
   value for a run never replaces the bytes a durable row already names: a
   second registration of one id whose append then fails leaves the first
   registration's file as it was. *)
let payload_dirname = "exact-lane-run-payloads-v7"

type payload_kind =
  | Input_payload
  | Output_payload

let payload_leaf kind ~sha256 =
  match kind with
  | Input_payload -> Printf.sprintf "input-%s.json" sha256
  | Output_payload -> Printf.sprintf "output-%s.json" sha256
;;

(* A run id names a directory. Producers mint them with [Random_id.prefixed];
   an id that is not one plain path segment could escape the payload
   directory, so it is refused before anything is written. *)
let run_id_is_a_segment run_id =
  (not (String.equal run_id ""))
  && (not (String.equal run_id "."))
  && (not (String.equal run_id ".."))
  && not (String.exists (fun c -> Char.equal c '/' || Char.equal c '\\' || Char.equal c '\000') run_id)
;;

let payload_run_dir ~log_path ~run_id =
  Filename.concat (Filename.concat (Filename.dirname log_path) payload_dirname) run_id
;;

let payload_path ~log_path ~run_id kind ~sha256 =
  Filename.concat (payload_run_dir ~log_path ~run_id) (payload_leaf kind ~sha256)
;;

(* Written before the row that points at it, so a durable row always names a
   file that exists. A row whose append then fails leaves the file behind for
   the replay sweep. *)
let write_payload ~log_path ~run_id kind value =
  let text = Yojson.Safe.to_string value in
  let sha256 = Agent_core_sha256.(digest_string text |> to_hex) in
  match
    Keeper_fs.save_bytes_durable_atomic (payload_path ~log_path ~run_id kind ~sha256) text
  with
  | Ok () -> Ok (In_file { bytes = String.length text; sha256 })
  | Error error -> Error (Keeper_fs.durable_write_error_to_string error)
;;

(* Re-exported from the store rather than re-derived from [Payload], so the
   bound a test reads is the bound [prune] applies. *)
let max_completed_retained = Store.max_completed_retained
let cut_replay_log = Store.cut_replay_log

let change_observer_fn = Run_registry_core.Observer.make ()

let notify_changed () =
  Run_registry_core.Observer.notify change_observer_fn ~on_failure:(fun exn ->
      Log.Keeper.warn
        "exact_lane_run_registry change observer failed: %s"
        (Printexc.to_string exn))
;;

let find_failed_completion failed_completions run_id =
  if String_map.is_empty failed_completions
  then None
  else String_map.find_opt run_id failed_completions
;;

let remove_failed_completion t run_id =
  let current = Atomic.get t.failed_completions in
  if String_map.mem run_id current
  then Atomic.set t.failed_completions (String_map.remove run_id current)
;;

let projected_run_of_entry failed_completions (entry : Store.entry) =
  let failed_opt =
    match entry.status with
    | Store.Completed _ -> None
    | Store.Running -> find_failed_completion failed_completions entry.id
  in
  let status =
    match failed_opt, entry.status with
    | Some failed, Store.Running ->
      Completion_persistence_failed
        { intended_outcome = failed.intended_outcome
        ; elapsed_s = failed.elapsed_s
        ; output = `Null
        ; selected_slot = failed.selected_slot
        ; usage = failed.usage
        ; failure = failed.failure
        }
    | None, Store.Running -> Running
    | _, Store.Completed completion ->
      Completed
        { outcome = completion.outcome
        ; origin = completion.origin
        ; elapsed_s = completion.elapsed_s
        ; output = `Null
        ; selected_slot = completion.selected_slot
        ; usage = completion.usage
        }
  in
  { run_id = entry.id
  ; lane = entry.registration.lane
  ; actor = entry.registration.actor
  ; started_at = entry.started_at
  ; input = Exact_input `Null
  ; status
  ; slot_observations =
      Option.map
        (fun stored -> stored.decoded)
        (match entry.status, failed_opt with
         | Store.Completed completion, _ -> completion.slot_observations
         | Store.Running, Some failed -> failed.slot_observations
         | Store.Running, None -> None)
  ; input_availability = Not_loaded
  ; output_availability =
      (match status with
       | Running -> None
       | Completed _ | Completion_persistence_failed _ -> Some Not_loaded)
  }
;;

let full_run_of_entry failed_completions (entry : Store.entry) =
  let failed_opt =
    match entry.status with
    | Store.Completed _ -> None
    | Store.Running -> find_failed_completion failed_completions entry.id
  in
  let status =
    match failed_opt, entry.status with
    | Some failed, Store.Running ->
      Completion_persistence_failed
        { intended_outcome = failed.intended_outcome
        ; elapsed_s = failed.elapsed_s
        ; output = failed.output
        ; selected_slot = failed.selected_slot
        ; usage = failed.usage
        ; failure = failed.failure
        }
    | None, Store.Running -> Running
    | _, Store.Completed completion ->
      (* A committed completion always wins. This also keeps a stale
         diagnostic overlay from masking durable evidence. *)
      Completed
        { outcome = completion.outcome
        ; origin = completion.origin
        ; elapsed_s = completion.elapsed_s
        ; output = completion.output
        ; selected_slot = completion.selected_slot
        ; usage = completion.usage
        }
  in
  { run_id = entry.id
  ; lane = entry.registration.lane
  ; actor = entry.registration.actor
  ; started_at = entry.started_at
  ; input = entry.registration.input
  ; status
  ; slot_observations =
      Option.map
        (fun stored -> stored.decoded)
        (match entry.status, failed_opt with
         | Store.Completed completion, _ -> completion.slot_observations
         | Store.Running, Some failed -> failed.slot_observations
         | Store.Running, None -> None)
  ; input_availability = Available
  ; output_availability =
      (match status with
       | Running -> None
       | Completed _ | Completion_persistence_failed _ -> Some Available)
  }
;;

module Payload_directory = Fs_compat.Retention_directory

(* The registry path already names its admitted log parent. Resolve aliases
   only in that parent; never realpath the payload root or a run directory.
   The existing capability then binds every physical component with no-follow
   openat and keeps those descriptors for the complete callback. *)
let with_payload_root ~log_path f =
  let parent =
    Eio_guard.run_in_systhread ~label:"exact-lane-payload-parent" (fun () ->
      Unix.realpath (Filename.dirname log_path))
  in
  Payload_directory.with_root (Filename.concat parent payload_dirname) f
;;

let remove_files_in directory ~keep ~on_unlink =
  let foreign = ref [] in
  Payload_directory.names directory
  |> List.iter (fun name ->
    if not (String_set.mem name keep) then
      match Payload_directory.unlink_entry directory name with
      | true -> on_unlink ()
      | false -> ()
      | exception Unix.Unix_error (Unix.EISDIR, _, _) ->
        (* This entry is not a leaf the registry creates. Never recurse into
           it, but do not let it block the cleanup of sibling leaves either. *)
        foreign := name :: !foreign);
  List.rev !foreign
;;

let warn_payload_removal ~run_id exn =
  Log.Keeper.warn
    "exact_lane_run_registry: could not remove payload files of %s: %s"
    run_id
    (Printexc.to_string exn)
;;

let remove_payload_directory ~parent ~directory ~log_path ~run_id
      ~on_unlink ~on_directory_removed =
  try
    let foreign = remove_files_in directory ~keep:String_set.empty ~on_unlink in
    (match foreign with
     | [] -> ()
     | _ ->
       warn_payload_removal ~run_id
         (Unix.Unix_error (Unix.EISDIR, "retention_unlinkat", String.concat ", " foreign)));
    if foreign = [] && Payload_directory.remove_empty_child_checked parent run_id
    then on_directory_removed ();
    Keeper_fs.invalidate_dir (payload_run_dir ~log_path ~run_id);
    if foreign = [] then Ok () else Error ()
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | (Sys_error _ | Unix.Unix_error _) as exn ->
    warn_payload_removal ~run_id exn;
    Error ()
;;

let remove_payload_dir ~log_path ~run_id ~on_unlink ~on_directory_removed =
  try
    match with_payload_root ~log_path (fun parent ->
      Payload_directory.with_child parent run_id (fun directory ->
        remove_payload_directory ~parent ~directory ~log_path ~run_id
          ~on_unlink ~on_directory_removed)) with
    | None | Some None -> Ok ()
    | Some (Some result) -> result
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | (Sys_error _ | Unix.Unix_error _) as exn ->
    warn_payload_removal ~run_id exn;
    Error ()
;;

let empty_projection =
  { by_id = String_map.empty
  ; ordered = Projected_order_map.empty
  ; count = 0
  ; cached_list = Atomic.make (Some [])
  }
;;

let run_order_of_run (run : run) =
  { Run_order.started_at = run.started_at; run_id = run.run_id }
;;

let remove_run_from_projection proj run_id =
  match String_map.find_opt run_id proj.by_id with
  | None -> proj
  | Some (old_key, _old_run) ->
    { by_id = String_map.remove run_id proj.by_id
    ; ordered = Projected_order_map.remove old_key proj.ordered
    ; count = proj.count - 1
    ; cached_list = Atomic.make None
    }
;;

let upsert_run_in_projection proj (run : run) =
  let key = run_order_of_run run in
  match String_map.find_opt run.run_id proj.by_id with
  | None ->
    { by_id = String_map.add run.run_id (key, run) proj.by_id
    ; ordered = Projected_order_map.add key run proj.ordered
    ; count = proj.count + 1
    ; cached_list = Atomic.make None
    }
  | Some (old_key, _old_run) ->
    let ordered =
      if Run_order.compare old_key key = 0
      then Projected_order_map.add key run proj.ordered
      else
        proj.ordered
        |> Projected_order_map.remove old_key
        |> Projected_order_map.add key run
    in
    { by_id = String_map.add run.run_id (key, run) proj.by_id
    ; ordered
    ; count = proj.count
    ; cached_list = Atomic.make None
    }
;;

let initial_projection_of_store store failed_completions =
  List.fold_left
    (fun proj entry ->
       upsert_run_in_projection proj (projected_run_of_entry failed_completions entry))
    empty_projection
    (Store.list_entries store)
;;

(* Batch online log compaction at one maximum monitor page (10% of the
   per-lane retention bound = 200 evictions) so live eviction does not rewrite
   and fsync the whole JSONL on every completion past cap while keeping dead
   [file] pointers strictly bounded below one page. *)
let eviction_compaction_batch = max 1 (max_completed_retained / 10)

let compact_retained_log_locked t ~log_path =
  t.pending_evictions <- 0;
  let result = Store.compact_retained_log t.store in
  (match result with
   | Run_registry_core.Compacted
   | Run_registry_core.Nothing_to_compact
   | Run_registry_core.Skipped_volatile
   | Run_registry_core.Skipped_retained_history
   | Run_registry_core.Skipped_unbounded_retention -> ()
   | Run_registry_core.Skipped_incomplete_startup _ ->
     Log.Keeper.warn
       "exact_lane_run_registry: skipped online compaction of %s after incomplete startup"
       log_path
   | Run_registry_core.Skipped_unterminated_tail ->
     Log.Keeper.warn
       "exact_lane_run_registry: skipped online compaction of %s because the log has an unterminated tail"
       log_path
   | Run_registry_core.Skipped_malformed detail ->
     Log.Keeper.warn
       "exact_lane_run_registry: skipped online compaction of %s due to malformed row: %s"
       log_path
       detail
   | Run_registry_core.Compaction_failed { rewritten; detail } ->
     Log.Keeper.warn
       "exact_lane_run_registry: online compaction failed for %s (rewritten=%b): %s"
       log_path
       rewritten
       detail);
  result
;;

let compact_retained_log t =
  Cross_context_mutex.with_durable_lock t.observation_mutex (fun () ->
    match t.path with
    | None -> Run_registry_core.Skipped_volatile
    | Some log_path -> compact_retained_log_locked t ~log_path)
;;

let apply_projection_delta t ~run_id ~(delta : Store.mutation_delta) =
  let failed_completions = Atomic.get t.failed_completions in
  let proj = Atomic.get t.projection in
  let proj = List.fold_left remove_run_from_projection proj delta.evicted in
  let proj =
    match delta.updated with
    | Some entry ->
      upsert_run_in_projection proj (projected_run_of_entry failed_completions entry)
    | None -> remove_run_from_projection proj run_id
  in
  Atomic.set t.projection proj;
  match t.path, delta.evicted with
  | None, _ | Some _, [] -> ()
  | Some log_path, evicted ->
    t.pending_evictions <- t.pending_evictions + List.length evicted;
    if t.pending_evictions >= eviction_compaction_batch
    then
      ignore
        (compact_retained_log_locked t ~log_path
         : Run_registry_core.live_compaction_result);
    List.iter
      (fun evicted_id ->
         if not (String_map.mem evicted_id proj.by_id)
         then
           ignore
             (remove_payload_dir ~log_path ~run_id:evicted_id
                ~on_unlink:(fun () -> ()) ~on_directory_removed:(fun () -> ())))
      evicted
;;

let refresh_projection_entry t ~run_id =
  let failed_completions = Atomic.get t.failed_completions in
  let proj = Atomic.get t.projection in
  let next =
    match Store.get_metadata t.store ~id:run_id with
    | Some entry ->
      upsert_run_in_projection proj (projected_run_of_entry failed_completions entry)
    | None -> remove_run_from_projection proj run_id
  in
  Atomic.set t.projection next
;;

let referenced_leaves (entry : Store.entry) =
  let leaf kind = function
    | In_file { sha256; _ } -> [ payload_leaf kind ~sha256 ]
    | In_row -> []
  in
  let output =
    match entry.status with
    | Store.Running -> []
    | Store.Completed completion -> leaf Output_payload completion.output_source
  in
  String_set.of_list (leaf Input_payload entry.registration.input_source @ output)
;;

(* Only after a replay that read every row and refused none: a replay whose
   read failed or stopped at a torn tail publishes fewer runs than the log
   holds, and sweeping against that would delete payloads the log still
   names. *)
let sweep_payload_dirs t ~log_path =
  let root = Filename.concat (Filename.dirname log_path) payload_dirname in
  let sweep parent =
    let names = Payload_directory.names parent in
    let referenced =
      List.fold_left
        (fun acc (entry : Store.entry) ->
          String_map.add entry.id (referenced_leaves entry) acc)
        String_map.empty
        (Store.list_entries t.store)
    in
    let retired_ids = String_set.of_list (Store.retired_ids t.store) in
    (* These counters belong only to this synchronous startup sweep. Increment
       immediately after each joined operation acknowledges its successful
       effect, so a later failure cannot erase earlier successful removals. *)
    let unlinked_entries = ref 0 in
    let removed_run_directories = ref 0 in
    let failed_root_entries = ref 0 in
    let on_unlink () = incr unlinked_entries in
    let on_directory_removed () = incr removed_run_directories in
    let sweep_entry name =
      if String_set.mem name retired_ids
      then Ok ()
      else
        match Payload_directory.with_child parent name (fun directory ->
        match String_map.find_opt name referenced with
        | None ->
          remove_payload_directory ~parent ~directory ~log_path ~run_id:name
            ~on_unlink ~on_directory_removed
        | Some keep ->
          (* Only the original retained digest names survive. A leaf link is
             either retained by that name or unlinked through the held parent;
             its target is never opened for cleanup. A foreign entry is kept
             and reported through [failed_root_entries], not swallowed. *)
          let foreign = remove_files_in directory ~keep ~on_unlink in
          if foreign = [] then Ok () else Error ()) with
      | Some result -> result
      | None ->
        (* Non-directory entries, including directory links, cannot be opened
           by with_child. Unlink only this name, never a link target. *)
        if Payload_directory.unlink_entry parent name then on_unlink ();
        Ok ()
    in
    List.iter
      (fun name ->
         match sweep_entry name with
         | Ok () -> ()
         | Error () -> incr failed_root_entries
         | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
         | exception ((Sys_error _ | Unix.Unix_error _) as exn) ->
           incr failed_root_entries;
           Log.Keeper.warn
             "exact_lane_run_registry: could not sweep payload entry %s under %s: %s"
             name
             root
             (Printexc.to_string exn))
      names;
    { examined_root_entries = List.length names
    ; unlinked_entries = !unlinked_entries
    ; removed_run_directories = !removed_run_directories
    ; failed_root_entries = !failed_root_entries
    }
  in
  match Store.replay_status t.store with
  | Run_registry_core.Replayed { reached_end = true; malformed_lines = 0; _ } ->
    let completed = ref None in
    (match with_payload_root ~log_path (fun parent ->
       let counts = sweep parent in
       completed := Some counts;
       counts) with
     | None -> Root_absent
     | Some counts -> Swept counts
     | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
     | exception ((Sys_error _ | Unix.Unix_error _) as exn) ->
       Log.Keeper.warn
         "exact_lane_run_registry: could not list payload entries under %s: %s"
         root
         (Printexc.to_string exn);
       (match !completed with
        | None -> Root_unavailable
        | Some counts -> Sweep_scope_failed counts))
  | Run_registry_core.Replayed _ | Run_registry_core.Log_absent | Run_registry_core.Not_replayed
    -> Replay_not_trusted
;;

let make ?path store =
  let failed_completions = String_map.empty in
  { store
  ; path
  ; failed_completions = Atomic.make failed_completions
  ; projection = Atomic.make (initial_projection_of_store store failed_completions)
  ; observation_mutex = Cross_context_mutex.create ()
  ; startup_observation =
      { replay = Store.replay_status store; payload_sweep = Not_attempted }
  ; pending_evictions = 0
  }
;;

let create ?path () = make ?path (Store.create ?path ())
let replay path =
  let t = make ~path (Store.replay path) in
  let payload_sweep = sweep_payload_dirs t ~log_path:path in
  { t with startup_observation = { t.startup_observation with payload_sweep } }
;;

let startup_observation t = t.startup_observation

(* [Cross_context_mutex], not [Stdlib.Mutex]: this lock wraps
   [Store.register] / [Store.complete], whose critical section performs a
   durable JSONL append and therefore suspends the fiber. A raw pthread mutex
   held across that suspension is still held by the *same OS thread* when the
   scheduler runs the next fiber on this domain, so that fiber's acquisition
   is recursive and pthreads rejects it with
   [Sys_error "Mutex.lock: Resource deadlock avoided"].

   #28391 fixed the same shape inside [Run_registry_core], which this module
   wraps; the outer lock kept reproducing it. Measured on the live fleet: 231
   occurrences reached this lane through the board attention worker
   ("Board attention worker raised unexpectedly"), which swallows them, plus
   10 through the librarian lane. *)
let register_running t ~run_id ~lane ~actor ~started_at ~input =
  if not (run_id_is_a_segment run_id)
  then invalid_arg (Printf.sprintf "exact lane run id %S is not a path segment" run_id);
  (* Outside the lock: the file name carries its digest, so this write shares
     nothing with another run's or with this run's earlier files. *)
  let input_source =
    match t.path, input with
    | None, Exact_input _ -> In_row
    | Some log_path, Exact_input value ->
      (match write_payload ~log_path ~run_id Input_payload value with
       | Ok source -> source
       | Error detail -> raise (Sys_error detail))
  in
  Cross_context_mutex.with_durable_lock t.observation_mutex (fun () ->
    let delta =
      Store.register_with_delta
        t.store
        ~id:run_id
        ~started_at
        ~registration:{ Payload.lane; actor; input; input_source }
    in
    remove_failed_completion t run_id;
    apply_projection_delta t ~run_id ~delta);
  notify_changed ()
;;

let mark_completed_internal t ~run_id ~outcome ~elapsed_s ~selected_slot ~usage ~slot_observations ~output =
  let slot_observations=Option.map written_slot_observations slot_observations in
  (* Outside the lock, as in [register_running]. A run that stops being known
     before the lock is taken leaves this file for the replay sweep. *)
  let stored =
    match t.path with
    | None -> Ok In_row
    | Some log_path ->
      (match Store.get_metadata t.store ~id:run_id with
       | None -> Error `Unknown
       | Some _ ->
         (match write_payload ~log_path ~run_id Output_payload output with
          | Ok source -> Ok source
          | Error detail ->
            Error
              (`Persistence_failed
                { Run_registry_core.detail; state = Run_registry_core.Not_persisted })))
  in
  let result =
    Cross_context_mutex.with_durable_lock t.observation_mutex (fun () ->
      let completed =
        match stored with
        | Error _ as error -> error
        | Ok output_source ->
          let completion = { Payload.outcome; origin=Producer; elapsed_s; output; output_source; selected_slot; usage; slot_observations } in
          (match Store.complete_with_delta t.store ~id:run_id ~completion with
           | `Completed delta -> Ok delta
           | (`Unknown | `Persistence_failed _) as error -> Error error)
      in
      match completed with
      | Ok delta ->
        remove_failed_completion t run_id;
        apply_projection_delta t ~run_id ~delta;
        Ok ()
      | Error `Unknown -> Error Unknown_run
      | Error (`Persistence_failed (failure : Run_registry_core.persistence_failure)) ->
        let state =
          match failure.state with
          | Run_registry_core.Not_persisted -> Not_persisted
          | Run_registry_core.Durability_unknown -> Durability_unknown
        in
        let failure = { detail = failure.detail; state } in
        let failed =
          { intended_outcome = outcome; elapsed_s; output; selected_slot; usage; slot_observations; failure }
        in
        Atomic.set
          t.failed_completions
          (String_map.add run_id failed (Atomic.get t.failed_completions));
        refresh_projection_entry t ~run_id;
        Error (Persistence_failed failure))
  in
  match result with
  | Ok () ->
    notify_changed ();
    Ok ()
  | Error Unknown_run -> Error Unknown_run
  | Error Invalid_selected_slot -> Error Invalid_selected_slot
  | Error Invalid_elapsed_duration -> Error Invalid_elapsed_duration
  | Error (Persistence_failed _ as error) ->
    notify_changed ();
    Error error
;;

let mark_completed t ~run_id ~outcome ~elapsed_s ~selected_slot ?usage ?slot_observations ~output () =
  if not (Float.is_finite elapsed_s) || elapsed_s < 0. then Error Invalid_elapsed_duration else
  match selected_slot with
  | Some selected_slot when String.trim selected_slot = "" -> Error Invalid_selected_slot
  | None | Some _ ->
    mark_completed_internal t ~run_id ~outcome ~elapsed_s:(Some elapsed_s) ~selected_slot ~usage ~slot_observations ~output
;;

let mark_completed_unmeasured t ~run_id ~outcome ~selected_slot ?usage ?slot_observations ~output () =
  match selected_slot with
  | Some selected_slot when String.trim selected_slot = "" -> Error Invalid_selected_slot
  | None | Some _ ->
    mark_completed_internal t ~run_id ~outcome ~elapsed_s:None ~selected_slot ~usage ~slot_observations ~output
;;

(* [total] counts every retained run, not the page, so a caller can say
   "50 of 5,908" without asking for the rest. *)
type run_page =
  { runs : run list
  ; total : int
  ; has_more : bool
  }

let list_runs t =
  let proj = Atomic.get t.projection in
  match Atomic.get proj.cached_list with
  | Some runs -> runs
  | None ->
    let runs =
      Projected_order_map.fold (fun _key run acc -> run :: acc) proj.ordered []
      |> List.rev
    in
    Atomic.set proj.cached_list (Some runs);
    runs
;;

let recent_runs t ~limit ~before =
  let proj = Atomic.get t.projection in
  if limit <= 0
  then { runs = []; total = proj.count; has_more = false }
  else (
    let seq =
      match before with
      | None -> Projected_order_map.to_seq proj.ordered
      | Some (started_at, run_id) ->
        let bound = { Run_order.started_at; run_id } in
        let s = Projected_order_map.to_seq_from bound proj.ordered in
        (match s () with
         | Seq.Nil -> Seq.empty
         | Seq.Cons ((key, _run), rest) when Run_order.compare key bound = 0 -> rest
         | Seq.Cons (first, rest) -> fun () -> Seq.Cons (first, rest))
    in
    let rec take taken count seq =
      match seq () with
      | Seq.Nil -> List.rev taken, false
      | Seq.Cons ((_key, run), rest) ->
        if count >= limit
        then List.rev taken, true
        else take (run :: taken) (count + 1) rest
    in
    let runs, has_more = take [] 0 seq in
    { runs; total = proj.count; has_more })
;;

(* A detail read opens the run's payload file and checks it against the size
   and SHA-256 its row recorded. It never reads the log. *)
let read_payload_file ~log_path ~run_id kind ~bytes ~sha256 ~missing =
  let path = payload_path ~log_path ~run_id kind ~sha256 in
  match Fs_compat.load_file path with
  | exception Sys_error detail ->
    (match Unix.stat path with
     | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Error missing
     | exception Unix.Unix_error (error, operation, _) ->
       Error (Source_unavailable (Printf.sprintf "%s: %s" operation (Unix.error_message error)))
     | _ -> Error (Source_unavailable detail))
  | text when String.length text <> bytes ->
    Error
      (Invalid_payload
         (Printf.sprintf "%s holds %d bytes; its row recorded %d" path (String.length text) bytes))
  | text when not (String.equal (Agent_core_sha256.(digest_string text |> to_hex)) sha256) ->
    Error (Invalid_payload (Printf.sprintf "%s does not match the SHA-256 its row recorded" path))
  | text ->
    (match Yojson.Safe.from_string text with
     | value -> Ok value
     | exception Yojson.Json_error detail ->
       Error (Invalid_payload (Printf.sprintf "%s is not JSON: %s" path detail)))
;;

let payload_value ~log_path ~run_id kind ~value ~source ~missing =
  match source with
  | In_row -> Ok value
  | In_file { bytes; sha256 } -> read_payload_file ~log_path ~run_id kind ~bytes ~sha256 ~missing
;;

let availability_of = function
  | Ok _ -> Available
  | Error error -> Unavailable error
;;

let selected_entry t run_id =
  Store.get_metadata t.store ~id:run_id
;;

let get t ~run_id =
  match selected_entry t run_id with
  | None -> None
  | Some entry ->
    let failed_completions = Atomic.get t.failed_completions in
    let base_run = full_run_of_entry failed_completions entry in
    (match t.path with
     | None -> Some base_run
     | Some log_path ->
       let read kind ~value ~source ~missing =
         Eio_guard.run_in_systhread ~label:"exact-lane-payload-read" (fun () ->
           payload_value ~log_path ~run_id kind ~value ~source ~missing)
       in
       let input =
         match entry.registration.input with
         | Exact_input value ->
           read
             Input_payload
             ~value
             ~source:entry.registration.input_source
             ~missing:Missing_registration
       in
       let stored_output =
         match entry.status with
         | Store.Running -> None
         | Store.Completed completion ->
           Some
             ( completion
             , read
                 Output_payload
                 ~value:completion.output
                 ~source:completion.output_source
                 ~missing:Missing_completion )
       in
       let unchanged =
         Option.equal ( == ) (Some entry) (selected_entry t run_id)
         && Option.equal ( == )
              (find_failed_completion failed_completions run_id)
              (find_failed_completion (Atomic.get t.failed_completions) run_id)
       in
       let settled read = if unchanged then read else Error Snapshot_changed in
       let input = settled input in
       let value_or_null = function
         | Ok value -> value
         | Error _ -> `Null
       in
       let status, output_availability =
         match stored_output, find_failed_completion failed_completions run_id with
         | Some (completion, output), _ ->
           (* A committed completion always wins over a diagnostic overlay. *)
           let output = settled output in
           ( Completed
               { outcome = completion.outcome
               ; origin = completion.origin
               ; elapsed_s = completion.elapsed_s
               ; output = value_or_null output
               ; selected_slot = completion.selected_slot
               ; usage = completion.usage
               }
           , Some (availability_of output) )
         | None, Some failed ->
           (* The failed append retained this exact output in memory. *)
           ( Completion_persistence_failed
               { intended_outcome = failed.intended_outcome
               ; elapsed_s = failed.elapsed_s
               ; output = failed.output
               ; selected_slot = failed.selected_slot
               ; usage = failed.usage
               ; failure = failed.failure
               }
           , Some Available )
         | None, None -> Running, None
       in
       Some
         { base_run with
           input = Exact_input (value_or_null input)
         ; input_availability = availability_of input
         ; status
         ; output_availability
         })
;;

let status_label = function
  | Running -> "running"
  | Completed { outcome; _ } -> outcome_label outcome
  | Completion_persistence_failed { failure = { state = Not_persisted; _ }; _ } ->
    "completion_persistence_failed"
  | Completion_persistence_failed
      { failure = { state = Durability_unknown; _ }; _ } ->
    "completion_durability_unknown"
;;

(* Identity and outcome of a run, without either exact payload. A lane run
   embeds the captured template and actual input material that reconstructs
   the rendered prompt — on this host one field,
   [rendered_prompt_variables.conversation_history], was 136.6 MB of a 286 MB
   store — so a list that carried payloads shipped hundreds of megabytes to
   draw a table of timestamps. The payloads live behind {!run_to_yojson}, which
   the detail route serves for one run at a time. *)
let run_summary_fields run =
  let base =
    [ "run_id", `String run.run_id
    ; "lane", `String (lane_id run.lane)
    ; ( "subject_id"
      , `Null
        (* This registry has no generic subject identity. Keep absence explicit
           instead of deriving one from a lane-specific payload. *) )
    ; "actor", `String run.actor
    ; "started_at", `Float run.started_at
    ; "status", `String (status_label run.status)
    ; "slot_observations", (match run.slot_observations with
        | None -> `Assoc ["state",`String "unobserved"]
        | Some (Error detail) -> `Assoc ["state",`String "unavailable";"detail",`String detail]
        | Some (Ok observations) -> `Assoc ["state",`String "available";
            "observations",slot_observations_to_json observations])
    ]
  in
  let completion =
    match run.status with
    | Running -> []
    | Completed { outcome; origin; elapsed_s; output = _; selected_slot; usage } ->
      let detail =
        match outcome with
        | Succeeded | Cancelled -> []
        | Failed { code; detail } ->
          [ "code", `String code; "detail", `String detail ]
      in
      [ "completion_origin", `String (match origin with Producer -> "producer" | Restart_replay -> "restart_replay")
      ; "elapsed_s", (match elapsed_s with None -> `Null | Some value -> `Float value)
      ; ( "selected_slot"
        , match selected_slot with
          | None -> `Null
          | Some selected_slot -> `String selected_slot )
      ; ( "usage"
        , match usage with
          | None -> `Null
          | Some usage -> Exact_lane_usage.to_yojson usage )
      ]
      @ detail
    | Completion_persistence_failed
        { intended_outcome; elapsed_s; output = _; selected_slot; usage; failure } ->
      let intended_failure =
        match intended_outcome with
        | Succeeded | Cancelled -> []
        | Failed { code; detail } ->
          [ "intended_code", `String code; "intended_detail", `String detail ]
      in
      [ "intended_status", `String (outcome_label intended_outcome)
      ; "completion_origin", `String "producer"
      ; "elapsed_s", (match elapsed_s with None -> `Null | Some value -> `Float value)
      ; ( "selected_slot"
        , match selected_slot with
          | None -> `Null
          | Some selected_slot -> `String selected_slot )
      ; ( "usage"
        , match usage with
          | None -> `Null
          | Some usage -> Exact_lane_usage.to_yojson usage )
      ; "persistence_error", `String failure.detail
      ; ( "persistence_state"
        , `String
            (match failure.state with
             | Not_persisted -> "not_persisted"
             | Durability_unknown -> "durability_unknown") )
      ]
      @ intended_failure
  in
  base @ completion
;;

let run_summary_to_yojson run = `Assoc (run_summary_fields run)

(* The whole record, exact payloads included. Served one run at a time by the
   detail route; a list never carries these. *)
let run_to_yojson run =
  let output_field =
    match run.status with
    | Running -> []
    | Completed { output; _ } | Completion_persistence_failed { output; _ } ->
      [ "output", output ]
  in
  let payload_availability =
    `Assoc
      [ "input", availability_to_yojson run.input_availability
      ; "output", (match run.output_availability with
                   | None -> `Null
                   | Some availability -> availability_to_yojson availability)
      ]
  in
  `Assoc
    (run_summary_fields run
     @ [ "input", input_to_yojson run.input
       ; "payload_availability", payload_availability ]
     @ output_field)
;;

module Global = Run_registry_core.Global (struct
    type nonrec t = t

    let initial = create ()
  end)

type global_install_error = Global.install_error = Already_installed

let global = Global.current
let install_global = Global.install
