open Schedule_domain

type state =
  { version : int
  ; updated_at : float
  ; schedules : Schedule_domain.schedule_request list
  ; wakes : Schedule_domain.wake_record list
  }

type attempted_transition =
  | Modify_schedule
  | Cancel_schedule
  | Cancel_for_consumer_retirement

type mutation_authority =
  | Operator_authority
  | Named_authority of
      { name : string
      ; wake_keeper_name : Schedule_domain.schedule_request -> string option
      }

type recovery_cause =
  | Primary_missing
  | Primary_unusable
  | Finished_unusable

type queue_check = Before_withdrawal | After_withdrawal

type queued_wake_withdrawal_error =
  | Discovery_unavailable of
      { check : queue_check; directory_entry : string option; detail : string }
  | Invalid_keeper_directory of
      { check : queue_check; directory_entry : string; detail : string }
  | Keeper_queue_unreadable of
      { check : queue_check; keeper_name : string; detail : string }
  | Keeper_transfer_pending of { check : queue_check; keeper_name : string }
  | Keeper_withdrawal_failed of { keeper_name : string; detail : string }
  | Keeper_wake_still_pending of { keeper_name : string }

type store_error =
  | Schedule_already_exists
  | Schedule_not_found
  | Not_schedule_owner of
      { schedule_id : string
      ; caller : string
      ; scheduled_by_id : string
      ; wake_target : string option
      }
  | Invalid_initial_status of string
  | Invalid_timing of string
  | Transition_refused of
      { schedule_id : string
      ; current : Schedule_domain.schedule_status
      ; attempted : attempted_transition
      ; last_wake : Schedule_domain.wake_record option
      }
  | Occurrence_may_have_begun of { schedule_id : string; due_at : float }
  | Changed_due_already_past of
      { schedule_id : string
      ; stored_due_at : float
      ; due_at : float
      ; now : float
      }
  | Interval_below_runner_tick of
      { schedule_id : string
      ; below : Schedule_domain.interval_below_runner_tick
      }
  | Expiry_before_reachable_due of
      { schedule_id : string
      ; expiry : Schedule_domain.expiry_before_reachable_due
      }
  | Running_wake_absent of { schedule_id : string }
  | Running_wake_settled of
      { schedule_id : string
      ; wake : Schedule_domain.wake_record
      }
  | Schedule_not_due_candidate
  | Running_attempt_superseded of { schedule_id : string }
  | Running_attempt_unavailable of { schedule_id : string; reason : string }
  | Stale_instance of
      { schedule_id : string
      ; expected : string
      ; found : string
      }
  | Queued_wake_withdrawal_failed of
      { schedule_id : string; failure : queued_wake_withdrawal_error }
  | Persistence_failed of string
  | Primary_ledger_unavailable of recovery_cause
  | Corrupt_ledger of
      { primary_err : string
      ; recovery_err : string option
      }

type failure_scope = Occurrence_failure | Schedule_failure

type running_recovery_reason =
  | Retryable_dispatch_failure of string
  | Interrupted_by_process_restart

type attempt_scope =
  { root : string
  ; device : int
  ; inode : int
  ; backend : Workspace_utils.storage_backend
  }

type running_attempt =
  { original : Schedule_domain.schedule_request
  ; attempt_id : Schedule_domain.wake_attempt_id
  ; scope : attempt_scope
  }

type started_dispatch =
  { request : Schedule_domain.schedule_request
  ; attempt : running_attempt
  }

type read_error =
  | Corrupt_read_ledger of
      { primary_err : string
      ; recovery_err : string option
      }

type notes_read_error =
  | Corrupt_notes_log of string
  | Corrupt_notes_ledger of read_error

type read_source =
  | Uninitialized
  | Primary_ledger
  | Recovery_mirror of recovery_cause

(* A parsed-or-absent ledger load.

   [Fresh] = neither the primary ledger nor its [.last-good] mirror exists and
   no schedule has finished, so [default_state] is correct. [write_state] commits
   the primary before its mirror, so the mirror can lag an acknowledged write. A
   parseable mirror beside an absent or broken primary yields [Recovered] for
   observation only; [load_for_mutation] refuses that source and preserves the
   surviving bytes.

   [Corrupt] = at least one of these files exists and no state can be parsed
   from the ledger or its mirror; callers must NOT collapse this to
   [default_state] and must NOT overwrite the on-disk files, because the bytes
   may still hold schedule intent worth manual recovery. *)
type load_outcome =
  | Loaded of state
  | Recovered of state * recovery_cause
  | Fresh
  | Corrupt of
      { primary_err : string
      ; recovery_err : string option
      }

(* Raised by the read-only accessor [get_schedule] when ledger bytes exist on
   disk but yield no state. Read paths cannot silently return an empty list
   (that would hide operator data) and they have no [result] channel, so they
   fail loud. The mutating paths use [load] directly and refuse via
   [Corrupt_ledger] instead of raising, so they never overwrite those bytes. *)
exception
  Corrupt_ledger_exn of
    { primary_err : string
    ; recovery_err : string option
    }

open Result.Syntax

(* [primary_err] states why the primary yielded no state (unparseable, or
   absent while a mirror file remains). [recovery_err] is [None] when no
   [.last-good] mirror exists and [Some _] when the mirror exists but yields no
   state. *)
let corrupt_message ~primary_err ~recovery_err =
  match recovery_err with
  | None ->
    Printf.sprintf
      "schedule ledger could not be loaded (primary: %s); no .last-good recovery \
       file exists"
      primary_err
  | Some recovery_err ->
    Printf.sprintf
      "schedule ledger could not be loaded (primary: %s; .last-good recovery: %s)"
      primary_err recovery_err
;;

let attempted_transition_to_string = function
  | Modify_schedule -> "modify"
  | Cancel_schedule -> "cancel"
  | Cancel_for_consumer_retirement -> "cancel_for_consumer_retirement"
;;

let queued_wake_withdrawal_error_to_string ~schedule_id = function
  | Discovery_unavailable { directory_entry = None; detail; _ } ->
    "schedule cancellation discovery failed: " ^ detail
  | Discovery_unavailable { directory_entry = Some name; detail; _ } ->
    Printf.sprintf "schedule cancellation discovery failed at queue directory %S: %s" name detail
  | Invalid_keeper_directory { directory_entry; detail; _ } ->
    Printf.sprintf "invalid Keeper directory %S with durable event queue state: %s"
      directory_entry detail
  | Keeper_queue_unreadable { keeper_name; detail; _ } ->
    Printf.sprintf "cannot read the queue at Keeper %s: %s" keeper_name detail
  | Keeper_transfer_pending { keeper_name; _ } ->
    Printf.sprintf
      "schedule %s has an unfinished transfer at Keeper %s; recover the transfer before retrying cancellation"
      schedule_id keeper_name
  | Keeper_withdrawal_failed { keeper_name; detail } ->
    Printf.sprintf "cannot withdraw the scheduled wake at Keeper %s: %s" keeper_name detail
  | Keeper_wake_still_pending { keeper_name } ->
    Printf.sprintf "schedule %s still has pending work at Keeper %s; retry cancellation"
      schedule_id keeper_name
;;

let schedules_filename = Masc_entry.(name Schedules)
let finished_schedules_filename = Masc_entry.(name Schedules_finished)

let store_error_to_string = function
  | Schedule_already_exists -> "schedule ID is already in use. Choose a different ID"
  | Schedule_not_found -> "schedule not found"
  | Not_schedule_owner { schedule_id; caller; scheduled_by_id; wake_target = _ } ->
    Printf.sprintf
      "schedule %s was scheduled by %s and would not wake %s; a caller \
       changes only the schedules it made or the ones that wake it"
      schedule_id scheduled_by_id caller
  | Invalid_initial_status reason -> "invalid initial schedule status: " ^ reason
  | Invalid_timing reason -> "invalid schedule timing: " ^ reason
  | Transition_refused { schedule_id; current; attempted; last_wake = _ } ->
    let current = Schedule_domain.schedule_status_to_string current in
    (match attempted with
     | Modify_schedule ->
       Printf.sprintf
         "schedule %s is %s; only scheduled or due requests can be modified"
         schedule_id
         current
     | Cancel_schedule ->
       Printf.sprintf
         "schedule %s is %s; only scheduled or due requests can be cancelled"
         schedule_id
         current
     | Cancel_for_consumer_retirement ->
       Printf.sprintf
         "schedule %s is %s; its consumer cannot be retired while that wake is \
          being delivered"
         schedule_id
         current)
  | Occurrence_may_have_begun { schedule_id; due_at } ->
    Printf.sprintf
      "schedule %s: its action due at %s may have started, and the schedule \
       runner has not recorded that yet; read the schedule again after the \
       runner's next pass"
      schedule_id
      (Time_codec.rfc3339_of_unix due_at)
  | Changed_due_already_past { schedule_id; stored_due_at; due_at; now } ->
    Printf.sprintf
      "schedule %s: due time %s replaces %s and is before now (%s); a changed due \
       time is due at or after the current second"
      schedule_id
      (Time_codec.rfc3339_of_unix due_at)
      (Time_codec.rfc3339_of_unix stored_due_at)
      (Time_codec.rfc3339_of_unix now)
  | Interval_below_runner_tick
      { schedule_id; below = { interval_sec; runner_tick_sec; minimum_interval_sec } } ->
    Printf.sprintf
      "schedule %s: recurrence.interval_sec %d is shorter than %gs, the \
       shortest interval that the schedule runner can keep for this schedule \
       with its %gs tick; it would fire less often than every %d seconds"
      schedule_id
      interval_sec
      minimum_interval_sec
      runner_tick_sec
      interval_sec
  | Expiry_before_reachable_due
      { schedule_id
      ; expiry = { due_at; expires_at; runner_tick_sec; minimum_expires_at }
      } ->
    Printf.sprintf
      "schedule %s: expires_at %s does not leave one schedule runner tick \
       (%gs) after due_at %s; expires_at must be after %s"
      schedule_id
      (Time_codec.rfc3339_of_unix expires_at)
      runner_tick_sec
      (Time_codec.rfc3339_of_unix due_at)
      (Time_codec.rfc3339_of_unix minimum_expires_at)
  | Running_wake_absent { schedule_id } ->
    Printf.sprintf "running schedule %s has no wake record" schedule_id
  | Running_wake_settled { schedule_id; wake } ->
    Printf.sprintf
      "running schedule %s has no running wake; its newest wake already %s"
      schedule_id
      (Schedule_domain.wake_status_to_string wake.Schedule_domain.status)
  | Schedule_not_due_candidate -> "schedule is not due"
  | Running_attempt_superseded { schedule_id } ->
    Printf.sprintf "schedule %s running attempt was superseded" schedule_id
  | Running_attempt_unavailable { schedule_id; reason } ->
    Printf.sprintf "schedule %s running attempt authority unavailable: %s" schedule_id reason
  | Stale_instance { schedule_id; expected; found } ->
    Printf.sprintf
      "schedule %s is now instance %s; this action refers to instance %s"
      schedule_id
      found
      expected
  | Queued_wake_withdrawal_failed { schedule_id; failure } ->
    "schedule persistence failed: queued wake withdrawal failed: "
    ^ queued_wake_withdrawal_error_to_string ~schedule_id failure
  | Persistence_failed msg -> "schedule persistence failed: " ^ msg
  | Primary_ledger_unavailable cause ->
    let reason = match cause with
      | Primary_missing -> "schedule primary ledger is missing"
      | Primary_unusable -> "schedule primary ledger is unreadable"
      | Finished_unusable ->
        Printf.sprintf "%s is unreadable (%s beside it can be read)"
          finished_schedules_filename schedules_filename
    in
    reason ^ "; the .last-good recovery mirror is read-only"
  | Corrupt_ledger { primary_err; recovery_err } ->
    corrupt_message ~primary_err ~recovery_err
;;

let running_recovery_reason_to_string = function
  | Retryable_dispatch_failure detail ->
    "retryable schedule dispatch failure: " ^ detail
  | Interrupted_by_process_restart ->
    "schedule wake interrupted by process restart"
;;

let read_error_to_string = function
  | Corrupt_read_ledger { primary_err; recovery_err } ->
    corrupt_message ~primary_err ~recovery_err
;;

(* NDT-OK: store boundary timestamp for projection metadata; replay uses the
   persisted [updated_at] value instead of recomputing it. *)
let now () = Unix.gettimeofday ()

let schedule_notes_filename = Masc_entry.(name Schedule_notes)

let schedules_path config =
  Filename.concat (Workspace_utils.masc_dir config) schedules_filename
;;

let finished_schedules_path config =
  Filename.concat (Workspace_utils.masc_dir config) finished_schedules_filename
;;

let schedule_notes_path config =
  Filename.concat (Workspace_utils.masc_dir config) schedule_notes_filename
;;

let with_ledger_lock config f =
  Workspace_utils.with_file_lock config (schedules_path config) f
;;

let with_ledger_lock_r config f =
  Workspace_utils.with_file_lock_r config (schedules_path config) f
;;

let recovery_path config = schedules_path config ^ Common.recovery_mirror_suffix

let ensure_dirs config = Workspace_utils.mkdir_p (Workspace_utils.masc_dir config)

let default_state () =
  { version = 1
  ; updated_at = now ()
  ; schedules = []
  ; wakes = []
  }
;;

let state_to_yojson (state : state) =
  `Assoc
    [ "version", `Int state.version
    ; "updated_at", `Float state.updated_at
    ; ( "schedules"
      , `List (List.map Schedule_domain.schedule_request_to_yojson state.schedules)
      )
    ; ( "wakes"
      , `List
          (List.map Schedule_domain.wake_record_to_yojson state.wakes) )
    ]
;;

let int_field name fields =
  match List.assoc_opt name fields with
  | Some (`Int value) -> Ok value
  | Some _ -> Error ("expected int field: " ^ name)
  | None -> Error ("missing field: " ^ name)
;;

let list_field name fields =
  match List.assoc_opt name fields with
  | Some (`List value) -> Ok value
  | Some _ -> Error ("expected list field: " ^ name)
  | None -> Error ("missing field: " ^ name)
;;

;;

module Schedule_id_map = Map.Make (String)
module Schedule_id_set = Set.Make (String)
module Attempt_id_set = Set.Make (String)
module Note_id_map = Map.Make (String)

module Schedule_instance_key = struct
  type t = string * string

  let compare (id_a, inst_a) (id_b, inst_b) =
    let c = String.compare id_a id_b in
    if c <> 0 then c else String.compare inst_a inst_b
  ;;
end

module Schedule_instance_map = Map.Make (Schedule_instance_key)
module Schedule_instance_set = Set.Make (Schedule_instance_key)

let state_of_yojson = function
  | `Assoc fields ->
    let rec validate_fields seen = function
      | [] -> Ok ()
      | (field, _) :: rest ->
        (match field with
         (* Earlier writers always emitted the derived timestamp map. Accept
            the retired key without using its value as evidence of a note. *)
         | "version" | "updated_at" | "schedules" | "wakes" | "note_last_written_at" ->
           if List.mem field seen
           then Error ("duplicate schedule ledger field: " ^ field)
           else validate_fields (field :: seen) rest
         | _ -> Error ("unexpected schedule ledger field: " ^ field))
    in
    let* () = validate_fields [] fields in
    let* version = int_field "version" fields in
    let* updated_at = Schedule_domain.float_field "updated_at" fields in
    let* schedules_json = list_field "schedules" fields in
    let* wakes_json = list_field "wakes" fields in
    let* schedules =
      Masc_result_list.map Schedule_domain.schedule_request_of_yojson schedules_json
    in
    let* () =
      let rec unique seen = function
        | [] -> Ok ()
        | (row : schedule_request) :: rest ->
          if Schedule_id_set.mem row.schedule_id seen then Error "duplicate schedule id"
          else unique (Schedule_id_set.add row.schedule_id seen) rest
      in
      unique Schedule_id_set.empty schedules
    in
    let* wakes =
      Masc_result_list.map Schedule_domain.wake_record_of_yojson wakes_json
    in
    let* () =
      let rec unique seen = function
        | [] -> Ok ()
        | (wake : wake_record) :: rest ->
          (match wake.attempt_identity with
           | Unidentified -> unique seen rest
           | Identified id ->
             let key = wake_attempt_id_to_string id in
             if Attempt_id_set.mem key seen
             then Error "duplicate wake attempt_id"
             else unique (Attempt_id_set.add key seen) rest)
      in
      unique Attempt_id_set.empty wakes
    in
    Ok { version; updated_at; schedules; wakes }
  | json -> Error ("state_of_yojson: " ^ Yojson.Safe.to_string json)
;;

let schedule_ids schedules =
  List.fold_left
    (fun ids (request : schedule_request) -> Schedule_id_set.add request.schedule_id ids)
    Schedule_id_set.empty
    schedules
;;

(* [schedules.json] is rewritten by every step of every occurrence, and a
   schedule that finished never changes again. So a finished schedule is stored
   with its wakes in [schedules-finished.json], which is written only when what
   it holds changes. On a live workspace 7.0 of the ledger's 8.7 MB were
   finished schedules, and an occurrence is three writes (2026-12-26).

   A row of a finished schedule may stand in either file: the ledger of an
   earlier build holds them all, and the next write moves them. *)
let split_finished (state : state) =
  let finished, unfinished =
    List.partition
      (fun (request : schedule_request) -> Schedule_domain.is_terminal request.status)
      state.schedules
  in
  let finished_ids = schedule_ids finished in
  let finished_wakes, other_wakes =
    List.partition
      (fun (wake : wake_record) -> Schedule_id_set.mem wake.schedule_id finished_ids)
      state.wakes
  in
  ( { state with schedules = unfinished; wakes = other_wakes }
  , { state with schedules = finished; wakes = finished_wakes } )
;;

(* The finished file is written before the ledger. When the ledger write does
   not follow, the ledger still holds the schedule as it was last committed, so
   its row wins over the finished one. *)
let join_finished ~(ledger : state) ~(finished : state) =
  let held = schedule_ids ledger.schedules in
  let only_finished schedule_id = not (Schedule_id_set.mem schedule_id held) in
  { ledger with
    schedules =
      ledger.schedules
      @ List.filter
          (fun (request : schedule_request) -> only_finished request.schedule_id)
          finished.schedules
  ; wakes =
      ledger.wakes
      @ List.filter (fun (wake : wake_record) -> only_finished wake.schedule_id) finished.wakes
  }
;;

type joined =
  { ledger : state
  ; finished : state
  ; whole : state
  }

let last_joined : joined option Atomic.t = Atomic.make None

(* Readers of unchanged files share one state, which {!prepared_of_state}
   recognises by identity. *)
let joined_state ~ledger ~finished =
  match Atomic.get last_joined with
  | Some last when last.ledger == ledger && last.finished == finished -> last.whole
  | Some _ | None ->
    let whole = join_finished ~ledger ~finished in
    Atomic.set last_joined (Some { ledger; finished; whole });
    whole
;;

(* Probe result for the [.last-good] recovery mirror. An absent mirror and an
   unparseable mirror are kept apart because they lead to opposite outcomes when
   the primary is also absent: no mirror means an uninitialised store ([Fresh]),
   an unparseable mirror means corruption the operator must see ([Corrupt]). *)
type recovery_outcome =
  | Recovery_loaded of state
  | Recovery_absent
  | Recovery_unparseable of string

let absent_primary_message path =
  Printf.sprintf "primary ledger file does not exist: %s" path
;;

(* Probe result for the primary ledger. [Primary_absent] is a constructor, not
   an [if] above the recovery match: the decision has two axes, and one match
   over both keeps the two halves from drifting apart. *)
type primary_failure =
  | Primary_absent
  | Primary_unparseable of string

(* A file that exists but is broken -- unreadable, unparsable, blank, or not a
   state -- surfaces as [Primary_unparseable] rather than being silently
   swallowed; only a file that does not exist is [Primary_absent]. *)
let decode_file config path : (state, primary_failure) Result.t =
  match Workspace_utils.read_json_doc config path with
  | Ok None -> Error Primary_absent
  | Ok (Some json) ->
    (match state_of_yojson json with
     | Ok raw -> Ok raw
     | Error parse_err -> Error (Primary_unparseable parse_err))
  | Error read_err ->
    Error (Primary_unparseable (Workspace_utils.json_doc_error_to_string read_err))
;;

(* The decoded ledger and finished file, each kept with the version of the file
   it was read from. They are read far more often than they are written --
   every Keeper's world observation, the dashboard and the schedule tools read
   all of it, a runner commit writes it -- so a reader of an unchanged file
   takes the state the last miss decoded. [write_state] keeps what it wrote, so
   its own write is not a miss. A miss reads, parses and decodes as one job on
   the domain pool when one is installed. *)
let decoded_files : state File_version_cache.t = File_version_cache.create ()

(* The Memory backend is authoritative over its local mirror. A mirror's
   inode/mtime cannot version backend state, nor distinguish two independent
   backend instances using the same workspace path. *)
let load_file config path : (state, primary_failure) Result.t =
  let decode () =
    Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () -> decode_file config path) in
  match config.Workspace_utils.backend with
  | Workspace_utils.FileSystem _ -> File_version_cache.load decoded_files path ~decode
  | Workspace_utils.Memory _ -> decode ()
;;

(* [None] until a schedule of this workspace has finished. *)
let load_finished config : (state option, string) result =
  let path = finished_schedules_path config in
  if not (Workspace_utils.path_exists config path)
  then Ok None
  else
    match load_file config path with
    | Ok finished -> Ok (Some finished)
    | Error Primary_absent -> Ok None
    | Error (Primary_unparseable detail) ->
      Error (Printf.sprintf "%s: %s" finished_schedules_filename detail)
;;

(* Read after [ledger]: a schedule leaves the ledger only once the finished
   file holds it, so a reader beside a writer finds it in one of the two. *)
let with_finished config ledger : (state, string) result =
  let+ finished = load_finished config in
  match finished with
  | None -> ledger
  | Some finished -> joined_state ~ledger ~finished
;;

type load_failure =
  | Ledger_failed of primary_failure
  | Finished_failed of string

let load_primary config : (state, load_failure) Result.t =
  let* ledger =
    load_file config (schedules_path config)
    |> Result.map_error (fun failure -> Ledger_failed failure)
  in
  with_finished config ledger |> Result.map_error (fun detail -> Finished_failed detail)
;;

(* Parse the [.last-good] recovery file. A mirror that exists but yields no
   state -- unreadable, unparsable, blank, or not a state -- is reported as
   [Recovery_unparseable] either way. The mirror is of the ledger alone: beside
   a finished file that cannot be read it still shows the schedules that can
   run, and [load] has the reason from [load_primary]. *)
let load_recovery config : recovery_outcome =
  match Workspace_utils.read_json_doc config (recovery_path config) with
  | Ok None -> Recovery_absent
  | Ok (Some recovery_json) ->
    (match state_of_yojson recovery_json with
     | Ok ledger ->
       Recovery_loaded (Result.value (with_finished config ledger) ~default:ledger)
     | Error parse_err -> Recovery_unparseable parse_err)
  | Error read_err ->
    Recovery_unparseable (Workspace_utils.json_doc_error_to_string read_err)
;;

let load_failure_message ~path = function
  | Ledger_failed Primary_absent -> absent_primary_message path
  | Ledger_failed (Primary_unparseable detail) | Finished_failed detail -> detail
;;

(* Total load that distinguishes an uninitialised store from a corrupt one and
   from a primary removed out-of-band. An existing-but-broken primary surfaces
   here rather than being silently swallowed.

   The absent-primary branch consults the [.last-good] mirror for the same reason
   the present-but-unparseable branch does: [write_state] writes both files, so
   the mirror is the surviving copy whenever the primary is removed after a
   successful commit. Reporting [Fresh] there would hand [default_state] to the
   callers below, and the next [write_state] would overwrite the mirror with it. *)
let load config : load_outcome =
  ensure_dirs config;
  let path = schedules_path config in
  (* A mirror may lag an acknowledged primary write. Keep it available for
     observation, with its provenance, but never authorize mutations from it. *)
  let recovered_from_mirror ~primary_err ~cause (raw : state) =
    Log.Misc.warn
      "schedule_store: %s; loaded %d schedules and %d wakes from recovery \
       mirror %s"
      primary_err
      (List.length raw.schedules)
      (List.length raw.wakes)
      (recovery_path config);
    Recovered (raw, cause)
  in
  match load_primary config with
  | Ok raw -> Loaded raw
  | Error primary ->
    let primary_err = load_failure_message ~path primary in
    (* The outcome depends on both probes, so both are matched together. The
       recovery axis is enumerated in full; the primary axis is collapsed only
       where the answer provably does not depend on it, because [primary_err]
       already carries the difference.

       The one cell where the primary axis does decide is [Recovery_absent]:
       no primary, no mirror and nothing finished is an uninitialised store
       ([Fresh]), while a broken primary and no mirror is corruption the
       operator must see. *)
    (match primary, load_recovery config with
     | Ledger_failed Primary_absent, Recovery_loaded raw ->
       recovered_from_mirror ~primary_err ~cause:Primary_missing raw
     | Ledger_failed (Primary_unparseable _), Recovery_loaded raw ->
       recovered_from_mirror ~primary_err ~cause:Primary_unusable raw
     | Finished_failed _, Recovery_loaded raw ->
       recovered_from_mirror ~primary_err ~cause:Finished_unusable raw
     | Ledger_failed Primary_absent, Recovery_absent ->
       if Workspace_utils.path_exists config (finished_schedules_path config)
       then
         Corrupt
           { primary_err =
               Printf.sprintf "%s, and %s says there was one" primary_err
                 finished_schedules_filename
           ; recovery_err = None
           }
       else Fresh
     | (Ledger_failed (Primary_unparseable _) | Finished_failed _), Recovery_absent ->
       Corrupt { primary_err; recovery_err = None }
     | ( ( Ledger_failed (Primary_absent | Primary_unparseable _) | Finished_failed _ )
       , Recovery_unparseable recovery_err ) ->
       Corrupt { primary_err; recovery_err = Some recovery_err })
;;

(* Read-only accessor used by [get_schedule]. [Fresh] yields the empty default,
   and [load] narrows [Fresh] to "neither the primary nor the [.last-good] mirror
   exists"; a primary removed out-of-band arrives here as [Recovered] from the
   mirror instead of as an empty state. [Corrupt] errors rather than returning an
   empty list, so a ledger that cannot be parsed is operator-visible instead of
   masquerading as "no schedules". Does not write to disk. *)
let read_state_observed config =
  match load config with
  | Loaded raw -> Ok (raw, Primary_ledger)
  | Recovered (raw, cause) -> Ok (raw, Recovery_mirror cause)
  | Fresh -> Ok (default_state (), Uninitialized)
  | Corrupt { primary_err; recovery_err } ->
    Error (Corrupt_read_ledger { primary_err; recovery_err })
;;

let read_state_result config =
  read_state_observed config |> Result.map fst
;;

let read_state config =
  match read_state_result config with
  | Ok state -> state
  | Error (Corrupt_read_ledger { primary_err; recovery_err }) ->
    raise (Corrupt_ledger_exn { primary_err; recovery_err })
;;

(* The primary is the mutation authority. Recovery mirrors can lag successful
   commits, so promoting one would lose accepted work or revive settled wakes.
   [Fresh] means neither file exists and may initialize a new ledger. *)
let load_for_mutation config : (state, store_error) result =
  match load config with
  | Loaded raw -> Ok raw
  | Recovered (_, cause) -> Error (Primary_ledger_unavailable cause)
  | Fresh -> Ok (default_state ())
  | Corrupt { primary_err; recovery_err } ->
    Error (Corrupt_ledger { primary_err; recovery_err })
;;

(* Append-only schedule note log ([schedule_notes.jsonl]). Notes are history,
   never edited or pruned with terminal schedules; keeping them out of hot
   [schedules.json] keeps runner ticks and [.last-good] rewrites bounded by
   active and recent schedules instead of unbounded note history. *)
type notes_index =
  { rev_by_schedule_id : Schedule_domain.schedule_note list Schedule_id_map.t
        (** Newest-first by [created_at] so monotonic appends are O(1) and
            [List.rev] yields oldest-first chronological order. *)
  ; counts : int Schedule_id_map.t
  ; by_id : Schedule_domain.schedule_note Note_id_map.t
  ; max_numeric_id : int
  ; rows_end : int
  ; file_snapshot : Unix.stats option
        (** Validated local binding and file version for reusing this index. *)
  }

let empty_notes_index =
  { rev_by_schedule_id = Schedule_id_map.empty
  ; counts = Schedule_id_map.empty
  ; by_id = Note_id_map.empty
  ; max_numeric_id = 0
  ; rows_end = 0
  ; file_snapshot = None
  }
;;

let numeric_note_id_opt id =
  match int_of_string_opt id with
  | Some n when n > 0 -> Some n
  | Some _ | None -> None
;;

(* Insert into a newest-first list (descending [created_at]). Equal timestamps
   stay newer-first so [List.rev] preserves earlier-appended notes first. *)
let rec insert_newest_first (note : Schedule_domain.schedule_note) = function
  | [] -> [ note ]
  | (head : Schedule_domain.schedule_note) :: tail as list ->
    if Float.compare note.created_at head.created_at >= 0
    then note :: list
    else head :: insert_newest_first note tail
;;

let insert_note_into_index (idx : notes_index) (note : Schedule_domain.schedule_note) =
  if Note_id_map.mem note.note_id idx.by_id
  then idx
  else (
    let by_id = Note_id_map.add note.note_id note idx.by_id in
    let max_numeric_id =
      match numeric_note_id_opt note.note_id with
      | Some n -> max idx.max_numeric_id n
      | None -> idx.max_numeric_id
    in
    let prev_rev =
      Option.value (Schedule_id_map.find_opt note.schedule_id idx.rev_by_schedule_id) ~default:[]
    in
    let prev_count =
      Option.value (Schedule_id_map.find_opt note.schedule_id idx.counts) ~default:0
    in
    { rev_by_schedule_id =
        Schedule_id_map.add note.schedule_id (insert_newest_first note prev_rev) idx.rev_by_schedule_id
    ; counts = Schedule_id_map.add note.schedule_id (prev_count + 1) idx.counts
    ; by_id
    ; max_numeric_id
    ; rows_end = idx.rows_end
    ; file_snapshot = idx.file_snapshot
    })
;;

let decode_note_row ~path (line_no, index) raw =
  let decoded =
    let* idx = index in
    let trimmed = String.trim raw in
    if String.equal trimmed ""
    then Ok idx
    else
      match Yojson.Safe.from_string trimmed with
      | exception Yojson.Json_error msg ->
        Error (Printf.sprintf "%s line %d: invalid JSON (%s)" path line_no msg)
      | json ->
        (match Schedule_domain.schedule_note_of_yojson json with
         | Error msg -> Error (Printf.sprintf "%s line %d: %s" path line_no msg)
         | Ok note -> Ok (insert_note_into_index idx note))
  in
  line_no + 1, decoded
;;

let decode_notes_jsonl_bytes ~path content =
  let _, decoded =
    List.fold_left (decode_note_row ~path) (1, Ok empty_notes_index)
      (String.split_on_char '\n' content)
  in
  Result.map (fun idx -> { idx with rows_end = String.length content }) decoded
;;

let decoded_notes : notes_index File_version_cache.t = File_version_cache.create ()

let local_notes_snapshot path =
  match Unix.lstat path with
  | stats when stats.Unix.st_kind = Unix.S_REG && stats.st_nlink = 1 -> Ok (Some stats)
  | _ -> Error ("schedule note log must be a uniquely linked regular file: " ^ path)
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok None
  | exception (Unix.Unix_error _ as error) -> Error (Printexc.to_string error)
;;

let same_local_notes_snapshot before after =
  Option.equal
    (fun left right ->
       left.Unix.st_dev = right.Unix.st_dev && left.st_ino = right.st_ino
       && left.st_size = right.st_size && left.st_mtime = right.st_mtime
       && left.st_ctime = right.st_ctime)
    before after
;;

let read_notes_from_local_file path ~snapshot =
  let handle_rows rows =
    match rows, snapshot with
    | Fs_compat.Private_jsonl_fold.Missing, None -> Ok empty_notes_index
    | Fs_compat.Private_jsonl_fold.Present { value = _, decoded; rows_end; end_offset }, Some stats
      when end_offset = stats.Unix.st_size ->
      Result.map (fun idx -> { idx with rows_end; file_snapshot = snapshot }) decoded
    | (Fs_compat.Private_jsonl_fold.Missing | Present _), (Some _ | None) ->
      Error ("schedule note log changed during reading: " ^ path)
  in
  let error_to_string = Fs_compat.Private_jsonl_unique_fold.error_to_string in
  match
    Fs_compat.fold_private_jsonl_unique_regular_locked_result path
      ~init:(1, Ok empty_notes_index) ~f:(decode_note_row ~path)
  with
  | Fs_compat.Private_file_succeeded rows -> handle_rows rows
  | Fs_compat.Private_file_succeeded_with_cleanup_failure { value = rows; cleanup_failure } ->
    Log.Misc.warn
      "schedule_store: schedule notes read succeeded; descriptor cleanup failed for %s: %s"
      path
      (Fs_compat.private_jsonl_operation_failure_to_string cleanup_failure);
    handle_rows rows
  | Fs_compat.Private_file_failed error -> Error (error_to_string error)
  | Fs_compat.Private_file_failed_with_cleanup_failure { error; cleanup_failure } ->
    Error
      (error_to_string error ^ "; "
       ^ Fs_compat.private_jsonl_operation_failure_to_string cleanup_failure)
;;

let load_local_notes_index path =
  (* Retention can delete schedule rows based on this read. Recheck the leaf
     binding even on cache hits, where the shared file cache follows stat. *)
  let* before = local_notes_snapshot path in
  let decode () =
    let* notes = read_notes_from_local_file path ~snapshot:before in
    let* after = local_notes_snapshot path in
    if same_local_notes_snapshot before after
    then Ok notes
    else Error ("schedule note log changed during reading: " ^ path)
  in
  let* notes = File_version_cache.load decoded_notes path ~decode in
  let* notes =
    if same_local_notes_snapshot before notes.file_snapshot
    then Ok notes
    else (
      File_version_cache.forget decoded_notes path;
      File_version_cache.load decoded_notes path ~decode)
  in
  let* after = local_notes_snapshot path in
  if same_local_notes_snapshot before after
     && same_local_notes_snapshot notes.file_snapshot after
  then Ok notes
  else Error ("schedule note log changed during reading: " ^ path)
;;

let load_notes_index config : (notes_index, string) result =
  let path = schedule_notes_path config in
  match config.Workspace_utils.backend with
  | Workspace_utils.FileSystem _ ->
    load_local_notes_index path
  | Workspace_utils.Memory _ ->
    (match Workspace_utils.key_of_path config path with
     | Some key ->
       (match Workspace_utils.backend_get config ~key with
        | Error err ->
          Error
            (Printf.sprintf "backend_get failed for %s: %s" key (Backend_types.show_error err))
        | Ok None -> Ok empty_notes_index
        | Ok (Some content) ->
          decode_notes_jsonl_bytes ~path content)
     | None -> load_local_notes_index path)
;;

let encode_note_line (note : Schedule_domain.schedule_note)
  : (string * Schedule_domain.schedule_note, string) result
  =
  let* encoded, repaired_json =
    Workspace_utils.encode_json_compact_with_value
      (Schedule_domain.schedule_note_to_yojson note)
  in
  let* repaired_note = Schedule_domain.schedule_note_of_yojson repaired_json in
  Ok ((encoded :> string), repaired_note)
;;

(* Precondition: for [FileSystem], caller already holds the lease fence via
   [Workspace_utils.commit_under_held_lease config (schedules_path config)].
   [keep_written] runs inside that fence only when the observed inode and
   exact byte size match the expected append end offset. *)
let append_encoded_note_under_fence config ~(current_index : notes_index) ~note line
  : (notes_index, store_error) result
  =
  ensure_dirs config;
  let path = schedule_notes_path config in
  let suffix = line ^ "\n" in
  let updated_idx = insert_note_into_index current_index note in
  match config.Workspace_utils.backend with
  | Workspace_utils.Memory _ ->
    (match Workspace_utils.key_of_path config path with
     | Some key ->
       let* existing =
         match Workspace_utils.backend_get config ~key with
         | Ok None -> Ok ""
         | Ok (Some content) -> Ok content
         | Error err ->
           Error
             (Persistence_failed
                (Printf.sprintf "backend_get failed for %s: %s" key (Backend_types.show_error err)))
       in
       let next_content = existing ^ suffix in
       let* () =
         match Workspace_utils.backend_set config ~key ~value:next_content with
         | Ok () -> Ok ()
         | Error err ->
           Error
             (Persistence_failed
                (Printf.sprintf "backend_set failed for %s: %s" key (Backend_types.show_error err)))
       in
       if Workspace_utils.should_dual_write_local config
       then (
         match Fs_compat.save_file_atomic_rename_only path next_content with
         | Ok () -> ()
         | Error detail ->
           Log.Misc.warn
             "schedule_store: authoritative notes committed; local mirror write failed for %s: %s"
             path
             detail);
       File_version_cache.forget decoded_notes path;
       Ok { updated_idx with rows_end = String.length next_content; file_snapshot = None }
     | None ->
       Error (Persistence_failed ("schedule notes path outside workspace: " ^ path)))
  | Workspace_utils.FileSystem _ ->
    let* end_offset =
      match Fs_compat.append_private_jsonl_durable_locked_with_end_offset_result path suffix with
      | Fs_compat.Private_file_succeeded end_offset -> Ok end_offset
      | Fs_compat.Private_file_succeeded_with_cleanup_failure { value = end_offset; cleanup_failure } ->
        Log.Misc.warn
          "schedule_store: schedule notes append committed; descriptor cleanup failed for %s: %s"
          path
          (Fs_compat.private_jsonl_operation_failure_to_string cleanup_failure);
        Ok end_offset
      | Fs_compat.Private_file_failed error ->
        File_version_cache.forget decoded_notes path;
        Error (Persistence_failed (Fs_compat.private_jsonl_append_error_to_string error))
      | Fs_compat.Private_file_failed_with_cleanup_failure { error; cleanup_failure } ->
        File_version_cache.forget decoded_notes path;
        Error
          (Persistence_failed
             (Fs_compat.private_jsonl_append_error_to_string error
              ^ "; "
              ^ Fs_compat.private_jsonl_operation_failure_to_string cleanup_failure))
    in
    let expected_end = current_index.rows_end + String.length suffix in
    match local_notes_snapshot path with
    | Ok (Some current as snapshot)
      when end_offset = expected_end
           && current.Unix.st_size = end_offset
           && (match current_index.file_snapshot with
               | None -> current_index.rows_end = 0
               | Some previous ->
                 previous.Unix.st_dev = current.st_dev && previous.st_ino = current.st_ino) ->
      let next_idx = { updated_idx with rows_end = end_offset; file_snapshot = snapshot } in
      File_version_cache.keep_written decoded_notes path next_idx;
      Ok next_idx
    | Ok (Some _ | None) | Error _ ->
      File_version_cache.forget decoded_notes path;
      (* The note append already committed durably; never report a reload error
         as [Persistence_failed] that could invite a duplicate retry. *)
      (match load_local_notes_index path with
       | Ok refreshed -> Ok refreshed
       | Error msg ->
         Log.Misc.warn
           "schedule_store: notes committed; post-append reload failed for %s: %s"
           path
           msg;
         Ok { updated_idx with rows_end = end_offset; file_snapshot = None })
;;

let notes_ledger config =
  read_state_observed config
  |> Result.map_error (fun error -> Corrupt_notes_ledger error)
;;

let notes_for_id config ~schedule_id =
  let* notes_idx =
    load_notes_index config
    |> Result.map_error (fun detail -> Corrupt_notes_log detail)
  in
  let rev_notes =
    Option.value
      (Schedule_id_map.find_opt schedule_id notes_idx.rev_by_schedule_id)
      ~default:[]
  in
  Ok (List.rev rev_notes)
;;

let read_notes_for_schedule_result config ~schedule_id =
  let* _ = notes_ledger config in
  notes_for_id config ~schedule_id
;;

let read_notes_for_schedule config ~schedule_id =
  match read_notes_for_schedule_result config ~schedule_id with
  | Ok notes -> notes
  | Error (Corrupt_notes_ledger (Corrupt_read_ledger { primary_err; recovery_err })) ->
    raise (Corrupt_ledger_exn { primary_err; recovery_err })
  | Error (Corrupt_notes_log detail) ->
    failwith ("schedule notes log could not be read: " ^ detail)
;;

type encoded_file =
  { content : Workspace_utils.encoded_json
  ; reread : state  (* What [content] reads back as. *)
  }

type encoded_state =
  { ledger : encoded_file
  ; finished : encoded_file option  (* [None]: the file already holds it. *)
  }

(* The encoder repairs text, and a repair can change what a field says: a
   cancellation reason made of control characters is not blank when it is
   asked for, and is blank once they are spaces. The repaired form is read
   back before anything is written, so a state this store could not load is an
   error to the caller and leaves the ledger as it was. *)
let encode_file state =
  let raw_json = state_to_yojson state in
  let* content, json =
    Workspace_utils.encode_json_compact_with_value raw_json
    |> Result.map_error (fun msg -> "ledger encoding failed: " ^ msg)
  in
  let+ reread =
    if json == raw_json then Ok state
    else
      state_of_yojson json
      |> Result.map_error (fun msg ->
        "ledger not written, the schedule reader would refuse it: " ^ msg)
  in
  { content; reread }
;;

(* A mutation passes on the rows it does not change, so a finished file with
   the same rows holds the very same values. *)
let already_stored ~(stored : state option) (finished : state) =
  match stored with
  | None -> List.is_empty finished.schedules && List.is_empty finished.wakes
  | Some stored ->
    List.equal ( == ) stored.schedules finished.schedules
    && List.equal ( == ) stored.wakes finished.wakes
;;

let encode_state_payload ~stored state =
  Domain_pool_ref.submit_cpu_or_inline ~name:"Schedule_store.write_state" (fun () ->
    let ledger, finished = split_finished state in
    let* finished =
      if already_stored ~stored finished
      then Ok None
      else encode_file finished |> Result.map Option.some
    in
    let+ ledger = encode_file ledger in
    { ledger; finished })
  |> Result.map_error (fun msg -> Persistence_failed msg)
;;

(* Precondition: caller already holds the lease fence via
   [Workspace_utils.commit_under_held_lease config (schedules_path config)]. *)
let write_encoded_file_under_fence config path { content; reread } =
  let written = Workspace_utils.write_encoded_json_commit_result config path content in
  (* Every writer of these files holds the ledger's lock and lease fence, and the
     FileSystem backend renames a new file into place, so after a write that
     landed the file at [path] is the bytes [reread] was decoded for. Anything
     else -- a write that failed and may or may not have landed, a Memory
     backend whose local file is a mirror -- leaves the file a version nothing
     is kept for. *)
  (match written, config.Workspace_utils.backend with
   | Ok { Workspace_utils.mirror_error = None }, Workspace_utils.FileSystem _ ->
     File_version_cache.keep_written decoded_files path reread
   | (Ok _ | Error _), (Workspace_utils.FileSystem _ | Workspace_utils.Memory _) ->
     File_version_cache.forget decoded_files path);
  let+ commit = written |> Result.map_error (fun msg -> Persistence_failed msg) in
  (* Memory's backend is authoritative. Its local mirror can fail after that
     commit; reporting failure then would tell the runner to retry a settlement
     whose schedule and wake have already changed. Memory is volatile: this
     success reports in-process authority, not persistence across restart.
     FileSystem publication failures remain errors. *)
  match commit.Workspace_utils.mirror_error with
  | None -> ()
  | Some msg ->
    Log.Misc.warn
      "schedule_store: authoritative ledger committed; local mirror write failed for %s: %s"
      path
      msg
;;

(* The finished file first, then the primary ledger, whose write is the commit
   ({!join_finished}), then the ledger's [.last-good] mirror: all inside one
   fence so a lost lease cannot clobber what a newer holder wrote. Finished
   schedules the mutation forgets are gone with the first write. *)
let write_encoded_state_under_fence config { ledger; finished } =
  ensure_dirs config;
  let* () =
    match finished with
    | None -> Ok ()
    | Some finished ->
      write_encoded_file_under_fence config (finished_schedules_path config) finished
  in
  let+ () = write_encoded_file_under_fence config (schedules_path config) ledger in
  match Workspace_utils.write_encoded_json_result config (recovery_path config) ledger.content with
  | Ok () -> ()
  | Error msg ->
    Log.Misc.warn
      "schedule_store: primary ledger committed; recovery mirror write failed for %s: %s"
      (recovery_path config)
      msg
;;

let publish_under_ledger_lease config publish =
  match Workspace_utils.commit_under_held_lease config (schedules_path config) publish with
  | Ok outcome -> outcome
  | Error refusal ->
    Error (Persistence_failed (Workspace_utils.lease_commit_refusal_to_string refusal))
;;

let change_observer : (base_path:string -> unit) Atomic.t =
  Atomic.make (fun ~base_path:_ -> ())

let install_change_observer observer = Atomic.set change_observer observer

let replace_change_observer_if_current ~current ~replacement =
  Atomic.compare_and_set change_observer current replacement
;;

let notify_change_observer config =
  let base_path = config.Workspace_utils.base_path in
  let report exn =
    Log.Misc.warn "schedule_store: change observer failed for %s: %s"
      base_path (Printexc.to_string exn)
  in
  match (Atomic.get change_observer) ~base_path with
  | () -> ()
  | exception (Eio.Cancel.Cancelled _ as exn) ->
    (match Fs_compat.execution_context () with
     | Eio_fiber -> Eio.Fiber.check ()
     | Non_eio -> ());
    report exn
  | exception exn -> report exn
;;

(* A publication can fail after landing. Remember an attempted write under the
   lock, but notify only after releasing it: an observer may re-read the
   ledger. A no-op runner tick and a rejected mutation do not notify. *)
let with_observed_mutation_core config f =
  let attempted = ref false in
  let mark_attempted () = attempted := true in
  let result =
    try
      Ok (Workspace_utils.with_file_lock config (schedules_path config)
            (fun () -> f ~mark_attempted))
    with exn -> Error (exn, Printexc.get_raw_backtrace ())
  in
  match result with
  | Ok value ->
    if !attempted then notify_change_observer config;
    value
  | Error (exn, backtrace) ->
    if !attempted then (
      match notify_change_observer config with
      | () -> ()
      | exception (Eio.Cancel.Cancelled _ as cancelled) ->
        (match exn with
         | Eio.Cancel.Cancelled _ -> ()
         | _ -> raise cancelled));
    Printexc.raise_with_backtrace exn backtrace
;;

let with_observed_mutation config f =
  with_observed_mutation_core config (fun ~mark_attempted ->
    let observed_write config state =
      (* Mark attempted before encoding so failures also trigger revalidation. *)
      mark_attempted ();
      let* stored =
        load_finished config |> Result.map_error (fun msg -> Persistence_failed msg)
      in
      let* encoded = encode_state_payload ~stored state in
      publish_under_ledger_lease config (fun () ->
        write_encoded_state_under_fence config encoded)
    in
    f observed_write)
;;

(* Terminal wake records are history, not state: the runner never reads a
   finished wake back, only [update_latest_running_wake] touches one, and it
   looks for a [Wake_running] row. Kept unbounded they grew to 6,534 records /
   5.3 MB against 64 schedules (measured 2026-08-29, 24 days of history — the
   history was 90x the state it annotated), and every mutation rewrites that
   whole file under the store lock. On 2026-08-28 two runner ticks died on it:

     schedule_runner: startup recovery crashed / tick crashed:
       Failed to acquire distributed lock for key: schedules.json
       (50 attempts exhausted)

   The bound is per schedule_id, not global, because a broken schedule
   out-writes a healthy one by two orders of magnitude. Three schedules alone
   held 3,757 of the 6,534 records after one four-hour incident; a global cap
   would have been spent entirely on them and evicted every other schedule's
   history — exactly the record an operator needs to tell a broken schedule
   from a quiet one. *)
let terminal_wakes_retained_per_schedule = 32

let is_running_wake (wake : Schedule_domain.wake_record) =
  match wake.Schedule_domain.status with
  | Schedule_contract_values.Wake_running -> true
  | Schedule_contract_values.Wake_succeeded | Schedule_contract_values.Wake_failed -> false
;;

(* A running wake is live only while something can still settle it.
   [cancel_request] refuses to cancel a Running schedule and the settle
   paths ([accept_running] and its failure twin) only move a Running
   request, so the moment a schedule lands in a terminal state its
   still-[Wake_running] rows are orphaned: no runner will ever return for
   them, yet [is_running_wake] kept classifying them as live state. That is
   how a cancelled schedule's wake rows survived every prune (observed
   2026-08-25, sched-0f061d3a: rows retained across restarts and builds).
   A wake with no schedule row at all is the same fact one step earlier --
   the owner left the store. Fold both into the terminal side below so the
   per-schedule retention cap, not eternity, bounds them. *)
let settleable_schedule_ids (schedules : Schedule_domain.schedule_request list) =
  List.fold_left
    (fun (settleable, seen) (request : Schedule_domain.schedule_request) ->
       let id = request.Schedule_domain.schedule_id in
       if Schedule_id_set.mem id seen
       then settleable, seen
       else
         let seen = Schedule_id_set.add id seen in
         match request.Schedule_domain.status with
         | Scheduled | Due | Running -> Schedule_id_set.add id settleable, seen
         | Succeeded | Failed | Cancelled | Expired -> settleable, seen)
    (Schedule_id_set.empty, Schedule_id_set.empty)
    schedules
  |> fst
;;

let settle_running_wake ~now ~kind ~reason (wake : wake_record) =
  { wake with
    status = Wake_failed
  ; finished_at = Some now
  ; settlement_kind = Some kind
  ; error = Some reason
  }
;;

(* Disposition at the cancel boundary: when a schedule lands in Cancelled,
   its in-flight [Wake_running] rows can never be settled by the runner that
   was handed them -- no future occurrence will ever consume them (task-370
   live evidence: 17 cancelled rows held awaiting_ack up to 22.8 days across
   four restarts and three builds). Terminating the wake rows at the cancel
   boundary closes that infinite retain, while [detail] stays intact so the
   queue-evidence projection keeps reporting the receipt (and its
   awaiting_ack occurrence_status) it needs for [retained_terminal_wake].
   [error] records the disposition origin; the per-schedule terminal
   retention cap then bounds the history. *)
let settle_wakes_for_cancelled_schedule ~now wakes ~schedule_id =
  List.map
    (fun (wake : wake_record) ->
       if
         String.equal wake.Schedule_domain.schedule_id schedule_id
         && wake.status = Wake_running
       then
         settle_running_wake
           ~now
           ~kind:Cancelled_schedule
           ~reason:"cancelled schedule settles its in-flight wake"
           wake
       else wake)
    wakes
;;

(* In-flight wakes are never dropped as running rows: they are live state
   the runner settles. A running row whose schedule can no longer settle it
   (cancelled, expired, succeeded, failed, or the schedule row itself gone)
   is disposed into a terminal row here -- same boundary argument as cancel,
   because no runner will ever arrive to claim it. [detail] survives so the
   projection keeps its receipt; [error] names the origin. Only terminal
   rows are trimmed, newest first within each schedule. *)
let prune_wakes ~now ~schedules wakes =
  let running, terminal =
    List.partition
      (fun wake -> is_running_wake wake)
      wakes
  in
  let settleable_ids = settleable_schedule_ids schedules in
  let live, to_dispose =
    List.partition
      (fun (wake : Schedule_domain.wake_record) ->
         Schedule_id_set.mem wake.Schedule_domain.schedule_id settleable_ids)
      running
  in
  let dispositions =
    List.map
      (fun wake ->
         settle_running_wake
           ~now
           ~kind:Orphaned_attempt
           ~reason:"schedule left running; wake disposed at store sweep"
           wake)
      to_dispose
  in
  let terminal' = dispositions @ terminal in
  let newest_first =
    List.stable_sort
      (fun (left : Schedule_domain.wake_record) (right : Schedule_domain.wake_record) ->
         Float.compare right.Schedule_domain.started_at left.Schedule_domain.started_at)
      terminal'
  in
  let _, retained_rev =
    List.fold_left
      (fun (kept_per_schedule, acc) (wake : Schedule_domain.wake_record) ->
         let schedule_id = wake.Schedule_domain.schedule_id in
         let kept =
           Option.value
             (Schedule_id_map.find_opt schedule_id kept_per_schedule)
             ~default:0
         in
         if kept < terminal_wakes_retained_per_schedule
         then
           ( Schedule_id_map.add schedule_id (kept + 1) kept_per_schedule
           , wake :: acc )
         else kept_per_schedule, acc)
      (Schedule_id_map.empty, [])
      newest_first
  in
  live @ List.rev retained_rev
;;

(* Every mutation prunes the wakes of the whole ledger, so the work grows with
   the history the ledger holds and runs on the pool. *)
let bump_state state ~schedules ~wakes =
  let stamp = now () in
  let wakes =
    Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
      prune_wakes ~now:stamp ~schedules wakes)
  in
  { version = state.version + 1; updated_at = stamp; schedules; wakes }
;;

let retention_anchor ~finished_by_instance (request : schedule_request) =
  if Schedule_domain.is_terminal request.status
  then
    Schedule_instance_map.find_opt
      (request.schedule_id, request.schedule_instance_id)
      finished_by_instance
    |> Option.map (fun finished_at ->
      match request.cancelled_at with
      | None -> finished_at
      | Some cancelled_at -> Float.max finished_at cancelled_at)
  else None
;;

(* A note can only extend retention. Until a terminal instance reaches its
   window, the note log cannot affect the decision. *)
let oldest_retention_anchor ~finished_by_instance schedules =
  List.fold_left
    (fun oldest request ->
       match retention_anchor ~finished_by_instance request, oldest with
       | None, _ -> oldest
       | Some at, None -> Some at
       | Some at, Some earlier -> Some (Float.min earlier at))
    None
    schedules
;;

type prepared_state =
  { state : state
  ; schedules_by_id : Schedule_domain.schedule_request Schedule_id_map.t
  ; wakes_by_instance : Schedule_domain.wake_record list Schedule_instance_map.t
  ; finished_by_instance : float Schedule_instance_map.t
  ; oldest_retention_anchor : float option
  }

let build_prepared_state (state : state) : prepared_state =
  let schedules_by_id =
    List.fold_left
      (fun acc (request : Schedule_domain.schedule_request) ->
         if Schedule_id_map.mem request.schedule_id acc
         then acc
         else Schedule_id_map.add request.schedule_id request acc)
      Schedule_id_map.empty
      state.schedules
  in
  let wakes_rev_by_instance, finished_by_instance =
    List.fold_left
      (fun (wakes, finished) (wake : Schedule_domain.wake_record) ->
         let key = wake.schedule_id, wake.schedule_instance_id in
         let existing =
           Option.value (Schedule_instance_map.find_opt key wakes) ~default:[]
         in
         let finished =
           match wake.status, wake.finished_at with
           | (Wake_succeeded | Wake_failed), Some at when Float.is_finite at ->
             Schedule_instance_map.update key
               (function None -> Some at | Some previous -> Some (Float.max previous at))
               finished
           | (Wake_succeeded | Wake_failed), (Some _ | None) | Wake_running, _ -> finished
         in
         Schedule_instance_map.add key (wake :: existing) wakes, finished)
      (Schedule_instance_map.empty, Schedule_instance_map.empty)
      state.wakes
  in
  let wakes_by_instance =
    Schedule_instance_map.map List.rev wakes_rev_by_instance
  in
  { state
  ; schedules_by_id
  ; wakes_by_instance
  ; finished_by_instance
  ; oldest_retention_anchor = oldest_retention_anchor ~finished_by_instance state.schedules
  }
;;

let last_prepared_state : prepared_state option Atomic.t = Atomic.make None

let prepared_of_state (state : state) : prepared_state =
  match Atomic.get last_prepared_state with
  | Some prepared when prepared.state == state -> prepared
  | Some _ | None ->
    let prepared =
      Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
        build_prepared_state state)
    in
    Atomic.set last_prepared_state (Some prepared);
    prepared
;;

let find_schedule state ~schedule_id =
  let prepared = prepared_of_state state in
  Schedule_id_map.find_opt schedule_id prepared.schedules_by_id
;;

let check_expected_instance expected (request : schedule_request) =
  match expected with
  | Some expected when not (String.equal expected request.schedule_instance_id) ->
    Error (Stale_instance
      { schedule_id = request.schedule_id; expected; found = request.schedule_instance_id })
  | Some _ | None -> Ok ()
;;

(* The caller authorized this instance before reading. Check the primary
   again after taking the notes snapshot. A replacement gets a fresh
   instance and a recovery mirror can predate that replacement. *)
let read_notes_for_request_result config (request : schedule_request) =
  let schedule_id = request.schedule_id in
  let* notes = notes_for_id config ~schedule_id in
  let* state, source = notes_ledger config in
  match source with
  | Recovery_mirror _ | Uninitialized -> Ok None
  | Primary_ledger ->
    (match find_schedule state ~schedule_id with
     | Some current when String.equal current.schedule_instance_id request.schedule_instance_id ->
       Ok (Some notes)
     | Some _ | None -> Ok None)
;;

type id_prefix_match =
  | Begins_no_schedule
  | Begins_one_schedule of Schedule_domain.schedule_request
  | Begins_several_schedules

(* Ids that begin with [prefix] sit next to each other in key order, starting
   at the first key not below [prefix], so two steps tell none, one and more
   than one apart. An id equal to [prefix] begins with it. *)
let schedules_beginning_with state ~prefix =
  let prepared = prepared_of_state state in
  let begins (id, _) = String.starts_with ~prefix id in
  let matching =
    Schedule_id_map.to_seq_from prefix prepared.schedules_by_id
    |> Seq.take_while begins
  in
  match matching () with
  | Seq.Nil -> Begins_no_schedule
  | Seq.Cons ((_, request), rest) ->
    (match rest () with
     | Seq.Nil -> Begins_one_schedule request
     | Seq.Cons _ -> Begins_several_schedules)
;;

let replace_schedule schedules (updated : schedule_request) =
  List.map
    (fun (request : schedule_request) ->
      if String.equal request.schedule_id updated.schedule_id then
        updated
      else
        request)
    schedules
;;

let notes_for_mutation config =
  load_notes_index config
  |> Result.map_error (fun msg -> Persistence_failed ("schedule notes load failed: " ^ msg))
;;

type note_submission_id = string
let note_submission_id_of_string = Random_id.parse_uuid_v7

type note_receipt =
  | Recorded_note of Schedule_domain.schedule_note * int
  | Note_submission_conflict

let recorded_count notes_idx schedule_id =
  match Schedule_id_map.find_opt schedule_id notes_idx.counts with
  | Some count -> Ok count
  | None -> Error (Persistence_failed "stored note has no schedule count")
;;

(* Lookup and append share the existing schedule lock. Replays do not mark
   a write attempt or notify observers. Only an append takes the write lease. *)
let with_note_writer ?expected_instance_id config ~schedule_id ~author_id ~author_kind
      ~body ~now decide =
  with_observed_mutation_core config (fun ~mark_attempted ->
    let* state = load_for_mutation config in
    match find_schedule state ~schedule_id with
    | None -> Error Schedule_not_found
    | Some request ->
      let* () = check_expected_instance expected_instance_id request in
      let* body =
        Schedule_domain.note_body_for_publication ~author_id ~body
        |> Result.map_error (fun message -> Persistence_failed message)
      in
      let* notes_idx = notes_for_mutation config in
      let append note_id =
        mark_attempted ();
        let note =
          { Schedule_domain.note_id
          ; schedule_id
          ; author_id
          ; author_kind
          ; created_at = now
          ; body
          }
        in
        let* encoded_line, repaired_note =
          encode_note_line note
          |> Result.map_error (fun msg ->
            Persistence_failed ("schedule note encoding failed: " ^ msg))
        in
        publish_under_ledger_lease config (fun () ->
          let* next_idx =
            append_encoded_note_under_fence config ~current_index:notes_idx
              ~note:repaired_note encoded_line
          in
          let* count = recorded_count next_idx schedule_id in
          Ok (repaired_note, count))
      in
      decide ~body ~notes_idx ~version:state.version ~append)
;;

let append_note ?expected_instance_id config ~schedule_id ~author_id ~author_kind ~body ~now =
  with_note_writer ?expected_instance_id config ~schedule_id ~author_id ~author_kind ~body ~now
    (fun ~body:_ ~notes_idx ~version ~append ->
      (* Independent appends keep their monotonically allocated numeric ids. *)
      append (string_of_int (max version notes_idx.max_numeric_id + 1)))
;;

(* A note cannot be edited or detached from its schedule. Its own immutable
   row can answer a retry. A new definition still has to pass the instance
   check above. Do not expose the caller's submission id to other readers. *)
let submit_note ~expected_instance_id ~submission_id config ~schedule_id ~author_id
      ~author_kind ~body ~now =
  let recorded (note, count) = Recorded_note (note, count) in
  match submission_id with
  | None ->
    append_note ~expected_instance_id config ~schedule_id ~author_id ~author_kind ~body ~now
    |> Result.map recorded
  | Some id ->
    let note_id =
      `List [ `String (Schedule_domain.actor_kind_to_string author_kind)
            ; `String author_id; `String id ]
      |> Yojson.Safe.to_string
      |> Agent_core_sha256.(fun key -> "note-" ^ to_hex (digest_string key))
    in
    with_note_writer ~expected_instance_id config ~schedule_id ~author_id ~author_kind ~body ~now
      (fun ~body ~notes_idx ~version:_ ~append ->
        match Note_id_map.find_opt note_id notes_idx.by_id with
        | None -> Result.map recorded (append note_id)
        | Some note ->
          if String.equal note.schedule_id schedule_id
             && String.equal note.author_id author_id && note.author_kind = author_kind
             && String.equal note.body body
          then
            let* count = recorded_count notes_idx schedule_id in
            Ok (Recorded_note (note, count))
          else Ok Note_submission_conflict)
;;

let is_due_wake_candidate (request : schedule_request) =
  match request.status with
  | Due -> true
  | Scheduled | Running | Succeeded | Failed | Cancelled | Expired ->
    false
;;

let get_schedule config ~schedule_id = find_schedule (read_state config) ~schedule_id

let make_wake_record ~attempt_id ~now (request : schedule_request) =
  { schedule_instance_id = request.schedule_instance_id
  ; schedule_id = request.schedule_id
  ; attempt_identity = Identified attempt_id
  ; settlement_kind = None
  ; started_at = now
  ; finished_at = None
  ; due_at = request.due_at
  ; payload_digest = Schedule_domain.payload_digest request.payload
  ; status = Wake_running
  ; detail = None
  ; error = None
  }
;;

let wakes_for_schedule_instance state ~schedule_instance_id ~schedule_id =
  let prepared = prepared_of_state state in
  Option.value
    (Schedule_instance_map.find_opt
       (schedule_id, schedule_instance_id)
       prepared.wakes_by_instance)
    ~default:[]
;;

let last_wake_for_schedule_instance state ~schedule_instance_id ~schedule_id =
  match wakes_for_schedule_instance state ~schedule_instance_id ~schedule_id with
  | wake :: _ -> Some wake
  | [] -> None
;;

let last_wake_of_request state (request : schedule_request) =
  last_wake_for_schedule_instance
    state
    ~schedule_instance_id:request.schedule_instance_id
    ~schedule_id:request.schedule_id
;;

let transition_refused state (request : schedule_request) ~attempted =
  Transition_refused
    { schedule_id = request.schedule_id
    ; current = request.status
    ; attempted
    ; last_wake = last_wake_of_request state request
    }
;;

(* The wake of exactly this occurrence: a recurring request keeps its instance
   id across occurrences, so the instance alone would also match the wakes of
   the ones already delivered. *)
let is_occurrence_wake (request : schedule_request) (wake : wake_record) =
  String.equal wake.schedule_instance_id request.schedule_instance_id
  && String.equal wake.schedule_id request.schedule_id
  && Float.equal wake.due_at request.due_at
  && String.equal wake.payload_digest (Schedule_domain.payload_digest request.payload)
;;

(* Called once no wake of the request's schedule is running. A wake of this
   occurrence that is still in the ledger has therefore finished, which says
   the delivery already happened; no wake of this occurrence says it was
   never recorded. *)
let running_wake_missing wakes (request : schedule_request) =
  match List.find_opt (is_occurrence_wake request) wakes with
  | Some wake -> Running_wake_settled { schedule_id = request.schedule_id; wake }
  | None -> Running_wake_absent { schedule_id = request.schedule_id }
;;

let update_latest_running_wake wakes (request : schedule_request) update =
  let rec loop acc = function
    | [] -> Error (running_wake_missing wakes request)
    | (wake : wake_record) :: rest
      when is_occurrence_wake request wake
           && wake.status = Wake_running ->
      Ok (List.rev_append acc (update wake :: rest))
    | wake :: rest -> loop (wake :: acc) rest
  in
  loop [] wakes
;;

let fail_wake_for_recovery ~now ~reason wake =
  { wake with
    status = Wake_failed
  ; finished_at = Some now
  ; settlement_kind = Some (match reason with
      | Retryable_dispatch_failure _ -> Retryable_failure
      | Interrupted_by_process_restart -> Process_interrupted)
  ; detail = None
  ; error = Some (running_recovery_reason_to_string reason)
  }
;;

let validate_initial_request (request : Schedule_domain.schedule_request) =
  if Schedule_domain.is_terminal request.status then
    Error (Invalid_initial_status "terminal requests cannot be inserted")
  else
    match request.status with
    | Scheduled -> Ok ()
    | Due | Running | Succeeded | Failed | Cancelled | Expired ->
      Error
        (Invalid_initial_status
           "new requests must start scheduled")
;;

let check_new_timing request =
  Schedule_domain.validate_new_timing request |> Result.map_error (fun reason -> Invalid_timing reason)
;;

let interval_fires_as_declared ~runner_tick_sec ?passes_per_run (request : schedule_request) =
  Schedule_domain.interval_fires_as_declared ~runner_tick_sec ?passes_per_run request.recurrence
  |> Result.map_error (fun below ->
    Interval_below_runner_tick { schedule_id = request.schedule_id; below })
;;

let expiry_reaches_first_due ~runner_tick_sec (request : schedule_request) =
  Schedule_domain.expiry_reaches_first_due
    ~runner_tick_sec
    ~due_at:request.due_at
    ~expires_at:request.expires_at
  |> Result.map_error (fun expiry ->
    Expiry_before_reachable_due { schedule_id = request.schedule_id; expiry })
;;

let insert_request config ~runner_tick_sec ?passes_per_run
    (request : Schedule_domain.schedule_request) =
  with_observed_mutation config (fun write_state ->
    let* state = load_for_mutation config in
    (* Compare the spelling that the ledger encoder will write. *)
    let schedule_id = Safe_ops.sanitize_text_utf8 request.schedule_id in
    match find_schedule state ~schedule_id with
    | Some _ -> Error Schedule_already_exists
    | None ->
      let* () = validate_initial_request request in
      let* () = check_new_timing request in
      let* () = interval_fires_as_declared ~runner_tick_sec ?passes_per_run request in
      let* () = expiry_reaches_first_due ~runner_tick_sec request in
      (* Notes outlive pruning. Only an edit can inherit them. A new
         schedule has no way to separate those notes from its own. *)
      let* notes = notes_for_mutation config in
      let* () =
        if Schedule_id_map.mem schedule_id notes.rev_by_schedule_id
        then Error Schedule_already_exists
        else Ok ()
      in
      let request =
        { request with schedule_id; created_at = Some (now ()); edited_at = None; prior_instance_ids = [] }
      in
      let schedules = request :: state.schedules in
      let next_state =
        bump_state state ~schedules ~wakes:state.wakes
      in
      let* () = write_state config next_state in
      Ok request)
;;

(* "The same due time" and "before now" are read at whole-second resolution:
   a due time is shown, and sent back by an edit form, as RFC 3339 whole
   seconds, while the stored value may carry a fraction. A replacement that
   carries the stored due time back unchanged is accepted even when that time
   has passed: the occurrence it replaces has not begun, which
   [update_request] asks first, so the replacement fires for that time in its
   place. A replacement that moves the due time behind the clock would
   fire at once for a time nobody chose. Judged under the ledger lock, against
   the row as stored, so a concurrent edit cannot make a stale "unchanged"
   true. *)
let same_due_second ~(current : schedule_request) (request : schedule_request) =
  Float.equal (Float.floor request.due_at) (Float.floor current.due_at)
;;

let changed_due_not_past ~now ~(current : schedule_request) (request : schedule_request) =
  let current_second = Float.floor now in
  if same_due_second ~current request || Float.compare request.due_at current_second >= 0
  then Ok ()
  else
    Error
      (Changed_due_already_past
         { schedule_id = request.schedule_id
         ; stored_due_at = current.due_at
         ; due_at = request.due_at
         ; now = current_second
         })
;;

type timing_update =
  | Replace_timing
  | Replace_upcoming of { expected_due_at : float; clock : unit -> float }
  | Keep_timing
  | Keep_recurrence

(* A recurring definition keeps its instance id while its occurrences
   advance. Check the occurrence itself after acquiring the ledger lock,
   including a clock crossing the deadline before the runner marks it Due. *)
let check_occurrence timing ~(current : schedule_request) (replacement : schedule_request) =
  match timing with
  | Replace_timing | Keep_timing | Keep_recurrence -> Ok ()
  | Replace_upcoming { expected_due_at; clock } ->
    let now = clock () in
    if not (Float.equal current.due_at expected_due_at) then
      Error (Invalid_timing "the next occurrence changed, compare the schedule again")
    else if (Schedule_domain.mark_due ~now current).status <> Scheduled then
      Error (Invalid_timing "the scheduled occurrence is no longer upcoming, compare again after it settles")
    else if replacement.due_at <= now then
      Error (Invalid_timing "the proposed first occurrence has passed, compare the schedule again")
    else Ok ()
;;

(* Only the locked row establishes who scheduled this id. For replacement
   ownership, the target comes from the proposed payload but the scheduler
   still comes from [current], never a stale request supplied by the caller. *)
let authorize_mutation authority ~(current : schedule_request) ~target =
  match authority with
  | Operator_authority -> Ok ()
  | Named_authority { name; wake_keeper_name } ->
    let wake_target = wake_keeper_name target in
    if String.equal current.scheduled_by.id name
       || Option.fold ~none:false ~some:(String.equal name) wake_target
    then Ok ()
    else Error (Not_schedule_owner
      { schedule_id = current.schedule_id
      ; caller = name
      ; scheduled_by_id = current.scheduled_by.id
      ; wake_target
      })
;;

let update_request config ~authority ~now ~runner_tick_sec ?passes_per_run
    ?(timing_update = Replace_timing) ?expected_instance_id
    ?(may_have_begun = fun (_ : schedule_request) -> false)
    (request : Schedule_domain.schedule_request) =
  with_observed_mutation config (fun write_state ->
    let* state = load_for_mutation config in
    match find_schedule state ~schedule_id:request.schedule_id with
    | None -> Error Schedule_not_found
    | Some current ->
      let* () = authorize_mutation authority ~current ~target:current in
      let* () = authorize_mutation authority ~current ~target:request in
      (* After authorization, so a caller that may not change the row does not
         learn which instance it holds. *)
      let* () = check_expected_instance expected_instance_id current in
      if Schedule_domain.modify_allowed current.status
      then (
        (* The replacement gets an occurrence of its own. Beside one that may
           have begun it would fire a second time for one due time. *)
        let* () =
          if current.status = Due && may_have_begun current
          then
            Error
              (Occurrence_may_have_begun
                 { schedule_id = current.schedule_id; due_at = current.due_at })
          else Ok ()
        in
        let request =
          { request with
            requested_by = current.requested_by
          ; scheduled_by = current.scheduled_by
          ; written_in =
              (match request.written_in with
               | Some _ as rewritten -> rewritten
               | None -> current.written_in)
          }
        in
        let request = match timing_update with
          | Replace_timing | Replace_upcoming _ -> request
          | Keep_recurrence -> { request with recurrence = current.recurrence }
          | Keep_timing ->
            (* The expiry is part of the timing a content edit keeps: a
               replacement that carries none must not turn an expiring
               schedule into one that never reaches [Expired]. An explicit
               expiry on the call still wins. *)
            let expires_at = match request.expires_at with
              | Some _ as given -> given
              | None -> current.expires_at
            in
            { request with
              due_at = current.due_at
            ; recurrence = current.recurrence
            ; expires_at
            }
        in
        let* () = validate_initial_request request in
        let* () = changed_due_not_past ~now ~current request in
        let* () =
          match timing_update with
          | Keep_timing -> Ok ()
          | Keep_recurrence when same_due_second ~current request -> Ok ()
          | Keep_recurrence | Replace_timing | Replace_upcoming _ -> check_new_timing request
        in
        let* () = interval_fires_as_declared ~runner_tick_sec ?passes_per_run request in
        let* () = expiry_reaches_first_due ~runner_tick_sec request in
        let known_instances = current.schedule_instance_id :: current.prior_instance_ids in
        let prior_instance_ids =
          state.wakes
          |> List.filter_map (fun (wake : wake_record) ->
               if String.equal wake.schedule_id current.schedule_id
                  && List.mem wake.schedule_instance_id known_instances
               then Some wake.schedule_instance_id
               else None)
          |> List.sort_uniq String.compare
        in
        let request =
          { request with created_at = current.created_at
          ; edited_at = Some (Unix.gettimeofday ())
          ; prior_instance_ids }
        in
        let* () = check_occurrence timing_update ~current request in
        let schedules = replace_schedule state.schedules request in
        let next_state = bump_state state ~schedules ~wakes:state.wakes in
        let* () = write_state config next_state in
        Ok request)
      else Error (transition_refused state current ~attempted:Modify_schedule))
;;

(* The queued wake is withdrawn under the ledger lock, before the row turns
   [Cancelled]. A Keeper wake is enqueued only while its row is [Running]
   ([start_due_candidate] to [accept_running], both under this lock), and a
   [Running] row is refused below, so while the lock is held no wake of this
   schedule can be enqueued after the withdrawal and survive the cancel.
   A Lane act is not withdrawn here. It is handed over while its row is still
   [Due], and its worker starts it only after a look at this ledger under this
   lock, which finds the cancel.
   A failed withdrawal writes no schedule ledger change: the row stays active
   and the caller can cancel again. Earlier queue withdrawals remain durable.
   A ledger write that fails after the withdrawal also leaves the
   row active; the withdrawn occurrence stays cancelled in the queue, with the
   queue's own cancellation receipt, and the next occurrence fires as due. *)
let cancel_request ?expected_instance_id config ~authority ~schedule_id ~cancellation ~withdraw_queued_wakes =
  with_observed_mutation config (fun write_state ->
    let* state = load_for_mutation config in
    match find_schedule state ~schedule_id with
    | None -> Error Schedule_not_found
    | Some request ->
      let* () = authorize_mutation authority ~current:request ~target:request in
      let* () = check_expected_instance expected_instance_id request in
      (match request.status with
       | Running | Succeeded | Failed | Cancelled | Expired ->
         Error (transition_refused state request ~attempted:Cancel_schedule)
       | Scheduled | Due ->
         let* () =
           withdraw_queued_wakes request cancellation
           |> Result.map_error (fun failure ->
             Queued_wake_withdrawal_failed { schedule_id; failure })
         in
         let stamp = now () in
         let updated_request =
           { request with
             Schedule_domain.status = Schedule_domain.Cancelled
           ; cancellation = Some cancellation
           ; cancelled_at = Some stamp
           }
         in
         let schedules = replace_schedule state.schedules updated_request in
         (* Disposition at the cancel boundary: settle this schedule's
            in-flight wake rows here rather than sweeping them later, so the
            awaiting_ack retain cannot outlive the cancel (22.8-day live
            evidence). [bump_state] then sees finished rows, not orphaned
            running ones. *)
         let wakes =
           settle_wakes_for_cancelled_schedule ~now:stamp state.wakes ~schedule_id
         in
         let next_state =
           bump_state state ~schedules ~wakes
         in
         let* () = write_state config next_state in
         Ok updated_request))
;;

(* How long a finished schedule is kept after the wake that ended it, when the
   caller has nothing else to say. Every schedule that finishes rewrites the
   finished file whole. Seven days is the window the user chose on 2026-09-16,
   and it is what the runtime setting starts at; the caller passes the window
   it wants to each pass.

   For a schedule that ran, a recorded cancellation extends the window beyond
   the last wake. Schedules with no finished wake are handled by explicit
   [prune_completed], independent of this runner pass. *)
let terminal_schedule_retention_days = 7

let retention_seconds ~retention_days =
  float_of_int retention_days *. 24.0 *. 60.0 *. 60.0
;;

(* One pass forgets at most this many, so a clock that jumps forward cannot take
   every finished schedule in a single write. *)
let schedules_forgotten_per_pass = 64

let past_retention ~now ~retention_days last_written =
  now -. last_written > retention_seconds ~retention_days
;;

(* The schedules to keep and the wakes of those forgotten. Notes stay: they are
   append-only evidence about intent and history, which [prune_completed] also
   leaves behind, and a note about a schedule the ledger no longer holds is
   still what someone wrote. *)
let forget_finished_schedules ~now ~retention_days ~finished_by_instance ~notes schedules wakes =
  let forgettable request =
    match retention_anchor ~finished_by_instance request with
    | None -> false
    | Some anchor ->
      let last_written =
        match Schedule_id_map.find_opt request.schedule_id notes.rev_by_schedule_id with
        | Some (note :: _) -> Float.max anchor note.created_at
        | Some [] | None -> anchor
      in
      past_retention ~now ~retention_days last_written
  in
  let kept_rev, forgotten_instances, forgotten_count =
    List.fold_left
      (fun (kept_rev, forgotten_instances, forgotten_count) (request : schedule_request) ->
         let key = request.schedule_id, request.schedule_instance_id in
         if Schedule_instance_set.mem key forgotten_instances
         then kept_rev, forgotten_instances, forgotten_count
         else if forgotten_count >= schedules_forgotten_per_pass || not (forgettable request)
         then request :: kept_rev, forgotten_instances, forgotten_count
         else
           ( kept_rev
           , Schedule_instance_set.add key forgotten_instances
           , forgotten_count + 1 ))
      ([], Schedule_instance_set.empty, 0)
      schedules
  in
  ( List.rev kept_rev
  , List.filter
      (fun (wake : Schedule_domain.wake_record) ->
         not
           (Schedule_instance_set.mem
              (wake.schedule_id, wake.schedule_instance_id) forgotten_instances))
      wakes
  , forgotten_count )
;;

let refresh_due ?(may_have_begun = fun (_ : schedule_request) -> false) config ~now ~retention_days =
  with_observed_mutation config (fun write_state ->
    let* state = load_for_mutation config in
    (* [Expired] says that the occurrence did not run, so a due one that may
       have begun stays due for its dispatch to settle. *)
    let stays_due (request : schedule_request) (updated : schedule_request) =
      request.status = Due && updated.status = Expired && may_have_begun request
    in
    let schedules_rev, changed =
      List.fold_left
        (fun (schedules, changed) request ->
          let updated = Schedule_domain.mark_due ~now request in
          let updated = if stays_due request updated then request else updated in
          let changed =
            if updated.Schedule_domain.status <> request.Schedule_domain.status
            then changed + 1
            else changed
          in
          updated :: schedules, changed)
        ([], 0)
        state.schedules
    in
    let schedules = List.rev schedules_rev in
    let kept_all = schedules, state.wakes, 0 in
    let schedules, wakes, forgotten =
      (* A clock behind the ledger's last write only marks due work. The
         lower bound avoids reading the note log until a terminal
         instance can actually be old enough to forget. *)
      if now < state.updated_at
      then kept_all
      else
        let prepared = prepared_of_state state in
        let oldest =
          if changed = 0 then prepared.oldest_retention_anchor
          else
            Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
              oldest_retention_anchor
                ~finished_by_instance:prepared.finished_by_instance
                schedules)
        in
        match oldest with
        | Some at when past_retention ~now ~retention_days at ->
          (match load_notes_index config with
           | Ok notes ->
             Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
               forget_finished_schedules ~now ~retention_days
                 ~finished_by_instance:prepared.finished_by_instance ~notes schedules
                 state.wakes)
           | Error detail ->
             Log.Misc.warn
               "schedule_store: retention skipped because schedule notes could not be read: %s"
               detail;
             kept_all)
        | Some _ | None -> kept_all
    in
    if changed = 0 && forgotten = 0
    then Ok (state, 0)
    else (
      if forgotten > 0
      then
        Log.Misc.info
          "schedule_store: forgot %d schedule(s) past the %d-day retention window"
          forgotten
          retention_days;
      let next_state = bump_state state ~schedules ~wakes in
      let* () = write_state config next_state in
      Ok (next_state, changed)))
;;

(* Report only committed stops, outside the ledger lock. The wake describes
   the occurrence just delivered and must keep that result on replay. *)
let with_rescheduling config update =
  let+ result, stopped = with_observed_mutation config update in
  List.iter
    (fun (schedule_id, failure) ->
       match failure with
       | Schedule_calendar.Unavailable_zone { timezone; reason } ->
         Log.Misc.warn "schedule_store: stopped repeating %S, cannot use zone %S: %s"
           schedule_id timezone reason
       | Schedule_calendar.No_future_occurrence ->
         Log.Misc.warn "schedule_store: stopped repeating %S, no future occurrence"
           schedule_id)
    stopped;
  result
;;

let same_occurrence (left : schedule_request) (right : schedule_request) =
  String.equal left.schedule_id right.schedule_id
  && String.equal left.schedule_instance_id right.schedule_instance_id
  && Float.equal left.due_at right.due_at
  && String.equal (payload_digest left.payload) (payload_digest right.payload)
;;

let attempt_unavailable schedule_id reason =
  Error (Running_attempt_unavailable { schedule_id; reason })
;;

let load_authoritative config ~schedule_id =
  match load_primary config with
  | Ok raw -> Ok raw
  | Error failure ->
    attempt_unavailable schedule_id
      (load_failure_message ~path:(schedules_path config) failure)
;;

let attempt_scope config ~schedule_id =
  Cancel_safe.protect
    ~on_exn:(fun exn -> attempt_unavailable schedule_id (Printexc.to_string exn))
    (fun () ->
      let root = Fs_compat.realpath (Workspace_utils.masc_dir config) in
      let stat = Unix.stat root in
      Ok { root; device = stat.st_dev; inode = stat.st_ino; backend = config.Workspace_utils.backend })
;;

let same_backend left right =
  match left, right with
  | Workspace_utils.Memory left, Workspace_utils.Memory right -> left == right
  | Workspace_utils.FileSystem left, Workspace_utils.FileSystem right -> left == right
  | Workspace_utils.Memory _, Workspace_utils.FileSystem _
  | Workspace_utils.FileSystem _, Workspace_utils.Memory _ -> false
;;

let same_scope left right =
  String.equal left.root right.root && left.device = right.device && left.inode = right.inode
  && same_backend left.backend right.backend
;;

let start_due_candidate ?started_at config ~now ~(candidate : schedule_request) =
  (* [now] is the runner tick that judged the candidate due; [started_at] is
     the moment this attempt actually began. They differ by however long the
     tick spent before reaching this schedule, and a wake stamped with the
     tick time reports that delay as zero. *)
  let started_at = Option.value started_at ~default:now in
  let schedule_id = candidate.schedule_id in
  with_observed_mutation config (fun write_state ->
    let* state = load_authoritative config ~schedule_id in
    match find_schedule state ~schedule_id with
    | None -> Error Schedule_not_found
    | Some request ->
      if not (is_due_wake_candidate request && same_occurrence candidate request) then
        Error Schedule_not_due_candidate
      else
        let updated = { request with status = Running } in
        let* scope = attempt_scope config ~schedule_id in
        let attempt_id = fresh_wake_attempt_id () in
        let wake = make_wake_record ~attempt_id ~now:started_at request in
        let schedules = replace_schedule state.schedules updated in
        let wakes = wake :: state.wakes in
        let next_state = bump_state state ~schedules ~wakes in
        let* () = write_state config next_state in
        Ok { request = updated; attempt = { original = updated; attempt_id; scope } })
;;

type settlement = Accept of Yojson.Safe.t option | Fail of failure_scope * string
  | Retry of running_recovery_reason

let settled_request ~now (request : schedule_request) verdict =
  let finish one_shot =
    match Schedule_domain.reschedule_recurring ~now request with
    | Rescheduled updated -> updated, []
    | Unchanged -> { request with status = one_shot }, []
    | Repetition_stopped (updated, reason) -> updated, [ updated.schedule_id, reason ]
  in
  match verdict with
  | Retry _ -> { request with status = Due }, []
  | Fail (Schedule_failure, _) -> { request with status = Failed }, []
  | Accept _ -> finish Succeeded
  | Fail (Occurrence_failure, _) -> finish Failed
;;

let settle_wake ~finished_at verdict wake =
  match verdict with
  | Accept detail -> { wake with status = Wake_succeeded; finished_at = Some finished_at;
      settlement_kind = Some Accepted; detail; error = None }
  | Fail (scope, error) -> { wake with status = Wake_failed; finished_at = Some finished_at;
      settlement_kind = Some (match scope with Schedule_failure -> Schedule_rejected
        | Occurrence_failure -> Occurrence_rejected); detail = None; error = Some error }
  | Retry reason -> fail_wake_for_recovery ~now:finished_at ~reason wake
;;

let same_verdict ~now attempt (request : schedule_request) (wake : wake_record) verdict =
  match wake.finished_at with
  | None -> false
  | Some finished_at ->
    let expected, _ = settled_request ~now attempt.original verdict in
    let expected_wake = settle_wake ~finished_at verdict wake in
    request.status = expected.status && Float.equal request.due_at expected.due_at
    && wake.status = expected_wake.status
    && wake.settlement_kind = expected_wake.settlement_kind
    && Option.equal String.equal wake.error expected_wake.error
    && Option.equal Yojson.Safe.equal wake.detail expected_wake.detail
;;

let terminal_evidence_valid (wake : wake_record) =
  wake.finished_at <> None
  && (match wake.settlement_kind with
      | None -> false
      | Some Accepted -> wake.status = Wake_succeeded && wake.error = None
      | Some (Schedule_rejected | Occurrence_rejected | Retryable_failure
             | Process_interrupted | Unsupported_payload) ->
        wake.status = Wake_failed && wake.error <> None && wake.detail = None
      (* Cancellation/orphan writers preserve any prior receipt detail for
         queue evidence projection; dispatch-failure writers clear it. *)
      | Some (Cancelled_schedule | Orphaned_attempt) ->
        wake.status = Wake_failed && wake.error <> None)
;;

let settle_running config ~now ~finished_at ~(attempt : running_attempt) verdict =
  let schedule_id = attempt.original.schedule_id in
  with_rescheduling config (fun write_state ->
    let* scope = attempt_scope config ~schedule_id in
    let* () = if same_scope scope attempt.scope then Ok ()
      else attempt_unavailable schedule_id "workspace or backend changed" in
    let* state = load_authoritative config ~schedule_id in
    match find_schedule state ~schedule_id with
    | None -> Error Schedule_not_found
    | Some request ->
      let superseded () = Error (Running_attempt_superseded { schedule_id }) in
      let is_attempt (wake : wake_record) = match wake.attempt_identity with
        | Identified id -> String.equal (wake_attempt_id_to_string id)
            (wake_attempt_id_to_string attempt.attempt_id)
        | Unidentified -> false in
      let* current_running =
        let running = List.filter (fun (wake : wake_record) ->
          is_occurrence_wake request wake && wake.status = Wake_running) state.wakes in
        match request.status, running with
        | Running, [ wake ] ->
          if wake.settlement_kind <> None || wake.finished_at <> None
             || wake.error <> None || wake.detail <> None
          then attempt_unavailable schedule_id "running wake carries terminal settlement evidence"
          else (match wake.attempt_identity with
           | Unidentified -> attempt_unavailable schedule_id "current running wake is unidentified"
           | Identified _ -> Ok (Some wake))
        | Running, [] -> Error (running_wake_missing state.wakes request)
        | Running, _ :: _ :: _ -> attempt_unavailable schedule_id "multiple current running wakes"
        | (Scheduled | Due | Succeeded | Failed | Cancelled | Expired), [] -> Ok None
        | (Scheduled | Due | Succeeded | Failed | Cancelled | Expired), _ :: _ ->
          attempt_unavailable schedule_id "non-running request retains a current running wake" in
      if not (String.equal request.schedule_instance_id attempt.original.schedule_instance_id)
      then superseded ()
      else if (match current_running with Some wake -> not (is_attempt wake) | None -> false)
      then superseded ()
      else match List.find_opt is_attempt state.wakes with
      | None ->
        if not (Float.equal request.due_at attempt.original.due_at) then superseded ()
        else attempt_unavailable schedule_id "the exact attempt wake is absent"
      | Some wake when not (is_occurrence_wake attempt.original wake) ->
        attempt_unavailable schedule_id "attempt identity contradicts its occurrence"
      | Some ({ status = (Wake_succeeded | Wake_failed); _ } as wake) ->
        if not (terminal_evidence_valid wake)
        then attempt_unavailable schedule_id "terminal wake lacks consistent typed settlement evidence"
        else if same_verdict ~now attempt request wake verdict then Ok (request, []) else superseded ()
      | Some ({ status = Wake_running; _ } as wake) ->
        if request.status <> Running || not (same_occurrence request attempt.original)
        then attempt_unavailable schedule_id "the exact running wake contradicts its request"
        else
        let updated, stopped = settled_request ~now request verdict in
        let schedules = replace_schedule state.schedules updated in
        let wakes = List.map (fun current -> if is_attempt current
          then settle_wake ~finished_at verdict wake else current) state.wakes in
        let next_state = bump_state state ~schedules ~wakes in
        let* () = write_state config next_state in
        Ok (updated, stopped))
;;

let accept_running ?finished_at config ~now ~attempt ?detail () =
  settle_running config ~now ~finished_at:(Option.value finished_at ~default:now) ~attempt (Accept detail)
;;

let cancel_matching ?withdraw_queued_wakes config ~should_cancel =
  with_observed_mutation config (fun write_state ->
    let* state = load_for_mutation config in
    let rec collect rows cancelled_ids matched = function
      | [] -> Ok (List.rev rows, cancelled_ids, List.rev matched)
      | (request : schedule_request) :: rest when not (should_cancel request) ->
        collect ((request, false) :: rows) cancelled_ids matched rest
      | ({ status = (Scheduled | Due); _ } as request) :: rest ->
        collect ((request, true) :: rows)
          (Schedule_id_set.add request.schedule_id cancelled_ids) (request :: matched) rest
      | ({ status = Running; _ } as request) :: _ ->
        Error
          (transition_refused state request ~attempted:Cancel_for_consumer_retirement)
      (* Already terminal: nothing to cancel in the ledger, and no error to raise,
         but still pass to [withdraw_queued_wakes] so already-delivered stimuli
         waiting in the consumer's queue are withdrawn under the ledger lock. *)
      | ({ status = Succeeded | Failed | Cancelled | Expired; _ } as request) :: rest ->
        collect ((request, false) :: rows) cancelled_ids (request :: matched) rest
    in
    let* rows, cancelled_ids, matched = collect [] Schedule_id_set.empty [] state.schedules in
    let* () =
      match withdraw_queued_wakes, matched with
      | None, ([] | _ :: _) | Some _, [] -> Ok ()
      | Some withdraw, (_ :: _ as matched) ->
        withdraw matched
        |> Result.map_error (fun detail ->
          Persistence_failed ("scheduled wake withdrawal failed: " ^ detail))
    in
    if not (Schedule_id_set.is_empty cancelled_ids)
    then
      (* Disposition at the cancel boundary: the matched schedules just
         landed in Cancelled, so their in-flight wake rows are settled
         here -- same boundary, same argument as [cancel_request]. *)
      let stamp = now () in
      let schedules =
        List.map
          (fun ((request : schedule_request), selected) ->
             if selected
             then { request with status = Cancelled; cancelled_at = Some stamp }
             else request)
          rows
      in
      let wakes =
        List.map
          (fun (wake : wake_record) ->
             if Schedule_id_set.mem wake.Schedule_domain.schedule_id cancelled_ids
                && wake.status = Wake_running
             then
               settle_running_wake
                 ~now:stamp
                 ~kind:Cancelled_schedule
                 ~reason:"cancelled schedule settles its in-flight wake"
                 wake
             else wake)
          state.wakes
      in
      write_state config (bump_state state ~schedules ~wakes)
    else Ok ())
;;

let fail_running ?finished_at config ~now ~attempt ~failure_scope ~error =
  settle_running config ~now ~finished_at:(Option.value finished_at ~default:now) ~attempt
    (Fail (failure_scope, error))
;;

let retry_running ?finished_at config ~now ~attempt ~reason =
  settle_running config ~now ~finished_at:(Option.value finished_at ~default:now) ~attempt (Retry reason)
;;

let recover_running_on_startup config ~now =
  let reason = Interrupted_by_process_restart in
  with_observed_mutation config (fun write_state ->
    let* state = load_for_mutation config in
    let rec recover schedules_rev wakes recovered = function
      | [] -> Ok (List.rev schedules_rev, wakes, recovered)
      | (request : schedule_request) :: rest ->
        (match request.status with
         | Running ->
           (match List.find_opt (is_occurrence_wake request) wakes with
            | Some { status = Wake_running; _ } ->
              let* wakes =
                update_latest_running_wake wakes request
                  (fail_wake_for_recovery ~now ~reason)
              in
              recover
                ({ request with status = Due } :: schedules_rev)
                wakes
                (recovered + 1)
                rest
            | Some ({ status = (Wake_succeeded | Wake_failed); _ } as wake) ->
              Error
                (Running_wake_settled { schedule_id = request.schedule_id; wake })
            | None -> Error (Running_wake_absent { schedule_id = request.schedule_id }))
         | Scheduled | Due | Succeeded | Failed | Cancelled | Expired ->
           recover (request :: schedules_rev) wakes recovered rest)
    in
    let* schedules, wakes, recovered =
      recover [] state.wakes 0 state.schedules
    in
    if recovered = 0 then
      Ok (state, 0)
    else
      let next_state = bump_state state ~schedules ~wakes in
      let* () = write_state config next_state in
      Ok (next_state, recovered))
;;

let fail_due_candidate ?attempted_at config ~now ~(candidate : schedule_request) ~error =
  (* The consumer refused the payload before any work began, so the attempt
     starts and ends at the same instant: [attempted_at] (default [now]). *)
  let attempted_at = Option.value attempted_at ~default:now in
  let schedule_id = candidate.schedule_id in
  with_observed_mutation config (fun write_state ->
    let* state = load_authoritative config ~schedule_id in
    match find_schedule state ~schedule_id with
    | None -> Error Schedule_not_found
    | Some request ->
      if not (is_due_wake_candidate request && same_occurrence candidate request) then
        Error Schedule_not_due_candidate
      else
        let updated = { request with status = Failed } in
        let wake =
          { (make_wake_record ~attempt_id:(fresh_wake_attempt_id ()) ~now:attempted_at request) with
            status = Wake_failed
          ; settlement_kind = Some Unsupported_payload
          ; finished_at = Some attempted_at
          ; error = Some error
          }
        in
        let schedules = replace_schedule state.schedules updated in
        let wakes = wake :: state.wakes in
        let next_state = bump_state state ~schedules ~wakes in
        let* () = write_state config next_state in
        Ok updated)
;;

type prune_scope =
  | All_terminal
  | Selected_terminal of { schedule_id : string; instance_id : string }

type prune_receipt =
  { selection : prune_scope
  ; pruned_count : int
  ; pruned_wake_count : int
  }

let schedule_instances requests =
  List.fold_left
    (fun ids (request : schedule_request) ->
      List.fold_left
        (fun ids instance ->
          Schedule_instance_set.add (request.schedule_id, instance) ids)
        ids
        (request.schedule_instance_id :: request.prior_instance_ids))
    Schedule_instance_set.empty requests
;;

let prune_completed ~scope config =
  with_observed_mutation config (fun write_state ->
    let* state = load_for_mutation config in
    let selected (request : schedule_request) =
      Schedule_domain.is_terminal request.status
      && match scope with
         | All_terminal -> true
         | Selected_terminal { schedule_id; instance_id } ->
           String.equal request.schedule_id schedule_id
           && String.equal request.schedule_instance_id instance_id
    in
    let removed, schedules = List.partition selected state.schedules in
    let keep_wake =
      match scope with
      | All_terminal ->
        (* Older active definitions may not record prior instance ids. A
           broad cleanup keeps all history under any remaining schedule. *)
        let remaining = schedule_ids schedules in
        fun (id, _) -> Schedule_id_set.mem id remaining
      | Selected_terminal _ ->
        let selected = schedule_instances removed in
        fun key -> not (Schedule_instance_set.mem key selected)
    in
    let wakes =
      List.filter
        (fun (wake : wake_record) ->
           keep_wake (wake.schedule_id, wake.schedule_instance_id))
        state.wakes
    in
    let receipt =
      { selection = scope
      ; pruned_count = List.length removed
      ; pruned_wake_count = List.length state.wakes - List.length wakes
      }
    in
    if receipt.pruned_count = 0 && receipt.pruned_wake_count = 0
    then Ok (state, receipt)
    else
      let next_state = bump_state state ~schedules ~wakes in
      let* () = write_state config next_state in
      Ok (next_state, receipt))
;;

let due_wake_candidates state =
  state.schedules
  |> List.filter is_due_wake_candidate
;;
