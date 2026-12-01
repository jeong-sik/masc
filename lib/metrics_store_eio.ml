(** MASC Metrics Store - Agent Performance Tracking (Eio Native)

    Pure synchronous metrics operations.
    Compatible with Eio direct-style concurrency.

    에이전트 성과 측정 데이터 저장:
    - Task completion rates
    - Response times
    - Error rates
    - Collaboration patterns (for Hebbian learning)

    Storage: .masc/metrics/<SHA256(exact agent)>/YYYY-MM.jsonl
*)

(** Task completion metric *)
type task_metric = {
  id: string;               (* Unique metric ID *)
  agent_id: string;         (* Agent name: claude, gemini, codex *)
  task_id: string;          (* Task being measured *)
  started_at: float;        (* Unix timestamp *)
  completed_at: float option [@default None];  (* None if still in progress *)
  success: bool;            (* Recorded Task lifecycle approval, not external acceptance. *)
  error_message: string option [@default None];  (* Error if failed *)
  collaborators: string list;  (* Other agents involved - for Hebbian *)
  handoff_from: string option [@default None];  (* Previous agent if handoff *)
  handoff_to: string option [@default None];    (* Next agent if handoff out *)
} [@@deriving yojson, show]

(** Aggregated metrics for fitness calculation *)
type agent_metrics = {
  agent_id: string;
  period_start: float;      (* Start of measurement period *)
  period_end: float;        (* End of measurement period *)
  record_count: int;
  outcome_basis: Task_outcome_measurement.basis;
  external_acceptance: Task_outcome_measurement.external_acceptance;
  total_tasks: int;
  conflicting_tasks: int;
  completed_tasks: int;
  successful_tasks: int;
  failed_tasks: int;
  avg_completion_time_s: float option;
  task_completion_rate: float;
  task_success_rate: float option;
  error_rate: float option;
  handoff_tasks: int;
  completed_handoff_tasks: int;
  successful_handoff_tasks: int;
  handoff_task_success_rate: float option;
  unique_collaborators: string list;
} [@@deriving yojson, show]

(** Config type alias for clarity *)
type config = Workspace_utils.config

let metrics_dirname = "metrics"

(** Get metrics directory *)
let metrics_dir (config : config) =
  Filename.concat (Workspace_utils.masc_dir config) metrics_dirname

(** Get agent-specific metrics directory *)
let agent_metrics_dir config agent_id =
  Filename.concat (metrics_dir config) Agent_core_sha256.(digest_string agent_id |> to_hex)

type read_error =
  | Invalid_agent_id of string
  | Invalid_window of int
  | Source_unavailable of { path : string; message : string }
  | Invalid_record of { path : string; line : int; message : string }

let read_error_to_string = function
  | Invalid_agent_id name -> Printf.sprintf "invalid metric agent identity: %S" name
  | Invalid_window days -> Printf.sprintf "metric days must be positive: %d" days
  | Source_unavailable { path; message } -> Printf.sprintf "%s: %s" path message
  | Invalid_record { path; line; message } ->
      Printf.sprintf "%s:%d: %s" path line message

open Result.Syntax

let valid_agent_id name =
  not (String.equal (String.trim name) "")

let owned_error path error =
  Source_unavailable
    { path; message = Fs_compat.owned_regular_file_read_error_to_string error }

let read_inventory config path =
  Fs_compat.read_owned_directory_if_present ~owner_uid:(Unix.getuid ())
    ~ownership_root:(Workspace_utils.masc_dir config) path
  |> Result.map_error (owned_error path)

type record_receipt = Enqueued | Written

type record_error =
  | Invalid_metric_identity of string
  | Invalid_metric_record of { task_id : string; message : string }
  | Metric_store_failure of { path : string; message : string }

let record_error_to_string = function
  | Invalid_metric_identity name -> Printf.sprintf "invalid metric identity: %S" name
  | Invalid_metric_record { task_id; message } ->
      Printf.sprintf "invalid metric Task %S: %s" task_id message
  | Metric_store_failure { path; message } -> Printf.sprintf "%s: %s" path message

(** Shared writer/reader validation; no storage or clock effects. *)
let validate_metric (metric : task_metric) =
  if String.equal (String.trim metric.task_id) "" then Error "Task identity must be nonblank"
  else if not (List.for_all valid_agent_id metric.collaborators
    && Option.fold ~none:true ~some:valid_agent_id metric.handoff_from
    && Option.fold ~none:true ~some:valid_agent_id metric.handoff_to)
  then Error "collaborator and handoff identities must be nonblank"
  else if not (Float.is_finite metric.started_at) then Error "start time must be finite"
  else match metric.completed_at with
    | None -> if metric.success then Error "pending Task cannot have a successful outcome" else Ok ()
    | Some completed_at ->
        let duration = completed_at -. metric.started_at in
        if not (Float.is_finite completed_at && Float.is_finite duration) || duration < 0.0
        then Error "completed duration must be finite and nonnegative"
        else Ok ()

let store_schema = "masc.agent-metrics/v1"
let identity_schema = "masc.agent-metric-identity/v1"
let store_document config = Filename.concat (metrics_dir config) "store.json"
let identity_document config agent_id = Filename.concat (agent_metrics_dir config agent_id) "identity.json"

let parse_document bytes =
  try Ok (Yojson.Safe.from_string bytes)
  with Yojson.Json_error _ -> Error "invalid metric identity JSON"

let check_store_document bytes =
  let* json = parse_document bytes in
  match json with
  | `Assoc fields when List.length fields = 1 && List.assoc_opt "schema" fields = Some (`String store_schema) -> Ok ()
  | _ -> Error "unsupported metric store format"

let parse_identity_document bytes =
  let* json = parse_document bytes in
  match json with
  | `Assoc fields when List.length fields = 2 && List.assoc_opt "schema" fields = Some (`String identity_schema) ->
      (match List.assoc_opt "agent_id" fields with
       | Some (`String name) when valid_agent_id name -> Ok name
       | _ -> Error "invalid metric identity document")
  | _ -> Error "unsupported metric identity document"

let read_document_opt config path =
  Fs_compat.load_owned_regular_file_with_snapshot ~owner_uid:(Unix.getuid ())
    ~ownership_root:(Workspace_utils.masc_dir config) path
  |> Result.map_error (owned_error path)
  |> Result.map (Option.map (fun (document : Fs_compat.owned_regular_file_contents) -> document.content))

let read_document config path =
  let* bytes = read_document_opt config path in
  match bytes with
  | Some bytes -> Ok bytes
  | None -> Error (Source_unavailable { path; message = "metric identity document is absent" })

(** Once a store is bound, a named read only checks the fixed format document.
    Inventory is needed only to distinguish a truly empty unbound store. *)
let check_store_layout config =
  let path = store_document config in
  let* document = read_document_opt config path in
  match document with
  | Some bytes ->
      let* () = check_store_document bytes
        |> Result.map_error (fun message -> Source_unavailable {path;message}) in
      Ok true
  | None ->
      let* inventory = read_inventory config (metrics_dir config) in
      (match inventory with
       | None | Some [] -> Ok false
       | Some (_ :: _) -> Error (Source_unavailable {path;message="nonempty metric store has no format binding"}))

let read_store_inventory config =
  let* bound = check_store_layout config in
  if not bound then Ok None
  else
    let* inventory = read_inventory config (metrics_dir config) in
    match inventory with
    | Some names -> Ok (Some names)
    | None -> Error (Source_unavailable {path=metrics_dir config;message="bound metric store disappeared"})

let read_agent_identity config ~directory =
  let path = Filename.concat directory "identity.json" in
  let* bytes = read_document config path in
  let* agent_id = parse_identity_document bytes
    |> Result.map_error (fun message -> Source_unavailable { path; message }) in
  if String.equal directory (agent_metrics_dir config agent_id) then Ok agent_id
  else Error (Source_unavailable { path; message = "metric identity differs from storage key" })

let check_agent_identity config agent_id =
  let directory = agent_metrics_dir config agent_id in
  let* observed = read_agent_identity config ~directory in
  if String.equal observed agent_id then Ok ()
  else Error (Source_unavailable { path = directory; message = "metric identity differs from requested agent" })

let record_source_error path error =
  Metric_store_failure { path; message = read_error_to_string error }

let expected_io path action =
  try action () with
  | Unix.Unix_error _ as error -> Error (Metric_store_failure { path; message = Printexc.to_string error })
  | Fs_compat.Append_io_error { detail = message; _ }
  | Sys_error message -> Error (Metric_store_failure { path; message })
  | Eio.Io _ as error -> Error (Metric_store_failure { path; message = Printexc.to_string error })

(** Stage outside the unbound directory so another initializer's inventory
    does not mistake our private work for an incompatible store. Publish only
    complete, synced bytes; a competing binding is never replaced. *)
let publish_document ~directory ~path ~contents =
  let publish () =
    let staging_directory = Filename.dirname directory in
    let staged, channel = Fs_compat.open_atomic_temp_file ~temp_dir:staging_directory () in
    Fun.protect
      ~finally:(fun () ->
        close_out_noerr channel;
        try Unix.unlink staged with Unix.Unix_error (Unix.ENOENT, _, _) -> ())
      (fun () ->
        output_string channel (contents ^ "\n");
        flush channel;
        Unix.fsync (Unix.descr_of_out_channel channel);
        close_out channel;
        (try Fs_compat.rename_noreplace staged path
         with Unix.Unix_error (Unix.EEXIST, _, _) -> ());
        (* Even the losing publisher syncs the complete winner. A sync failure
           leaves any published document in place; there is no rollback. *)
        Keeper_fs_durable_directory.fsync_directory directory;
        Keeper_fs_durable_directory.fsync_directory staging_directory)
  in
  match Fs_compat.execution_context () with
  | Non_eio -> publish ()
  | Eio_fiber -> Eio_unix.run_in_systhread ~label:"metric-identity-publication" publish

let bind_document config ~directory ~path ~contents ~validate =
  let read () = read_document_opt config path |> Result.map_error (record_source_error path) in
  let check bytes = validate bytes |> Result.map_error (fun message -> Metric_store_failure {path;message}) in
  let* prior = read () in
  match prior with
  | Some bytes -> check bytes
  | None ->
      let* inventory = read_inventory config directory |> Result.map_error (record_source_error directory) in
      let* () = match inventory with
        | None | Some [] -> Ok ()
        | Some (_ :: _) ->
            (* Another initializer may have published after our first read.
               Only a complete, matching binding can admit this inventory. *)
            let* current = read () in
            (match current with
             | Some bytes -> check bytes
             | None -> Error (Metric_store_failure {path;message="nonempty metric storage has no identity binding"})) in
      publish_document ~directory ~path ~contents;
      let* current = read () in
      match current with
      | Some bytes -> check bytes
      | None -> Error (Metric_store_failure {path;message="published metric identity disappeared"})

let prepare_directory config path =
  match Keeper_fs_durable_directory.ensure ~before_prepare:(fun () -> ())
    ~before_directory_fsync:(fun _ -> ()) ~ownership_root:(Workspace_utils.masc_dir config) path with
  | Ok _ -> Ok ()
  | Error (Operation_failed (error, backtrace)) -> Printexc.raise_with_backtrace error backtrace
  | Error (Directory_chain_failed failure) ->
      let path, message = match failure with
        | Non_directory_ancestor {path} -> path, "metric ancestor is not a directory"
        | Outside_ownership_root {ownership_root;path} -> path, "metric path is outside " ^ ownership_root
        | Missing_root {path} -> path, "metric ownership root is absent"
        | Creation_not_observed {path} -> path, "metric directory creation was not observed" in
      Error (Metric_store_failure {path;message})

let prepare_identity config agent_id =
  let root = metrics_dir config in
  let* () = prepare_directory config root in
  let* () = bind_document config ~directory:root ~path:(store_document config)
    ~contents:(Yojson.Safe.to_string (`Assoc ["schema", `String store_schema])) ~validate:check_store_document in
  let directory = agent_metrics_dir config agent_id in
  let* () = prepare_directory config directory in
  bind_document config ~directory ~path:(identity_document config agent_id)
    ~contents:(Yojson.Safe.to_string (`Assoc ["schema", `String identity_schema; "agent_id", `String agent_id]))
    ~validate:(fun bytes ->
      let* observed = parse_identity_document bytes in
      if String.equal observed agent_id then Ok () else Error "metric identity binding conflict")

let append_bound config ~agent_id file bytes =
  let* bound = check_store_layout config |> Result.map_error (record_source_error file) in
  let* () = if bound then Ok () else Error (Metric_store_failure {path=file;message="metric store binding disappeared"}) in
  let* () = check_agent_identity config agent_id |> Result.map_error (record_source_error file) in
  Fs_compat.append_lines file bytes;
  Ok ()

(** Get current month's file path *)
let current_month_file config agent_id =
  let tm = Unix.gmtime (Time_compat.now ()) in
  let filename = Printf.sprintf "%04d-%02d.jsonl"
    (tm.Unix.tm_year + 1900)
    (tm.Unix.tm_mon + 1) in
  Filename.concat (agent_metrics_dir config agent_id) filename

(** Generate unique metric ID *)
let metric_counter = Atomic.make 0

let generate_id () =
  (* Use [fetch_and_add] rather than [Atomic.incr; Atomic.get] so the counter
     read is atomic with the increment. With the split pair, two fibers can
     both [incr] before either [get], and both observe the same post-increment
     value, producing duplicate IDs for entries in the same millisecond. *)
  let sequence = Atomic.fetch_and_add metric_counter 1 + 1 in
  let timestamp_ms = Stdlib.Int.of_float (Time_compat.now () *. 1000.) in
  Printf.sprintf "metric-%d-%06d" timestamp_ms sequence

(* Async write queue: callers push (file, line) entries into a bounded stream.
   A background fiber drains the stream and batches file appends, eliminating
   the previous global mutex + synchronous I/O pattern that blocked all writers. *)

type write_entry = { config: config; agent_id: string; file: string; line: string }

let max_write_queue = 256
let write_queue : write_entry Eio.Stream.t = Eio.Stream.create max_int

let queue_mutex = Stdlib.Mutex.create ()
let queue_active = Atomic.make false

(** Bind the exact store/agent identity, then admit a queue entry or append.
    Metadata preparation performs I/O even when the metric body is queued. *)
let record config (metric : task_metric) =
  if not (valid_agent_id metric.agent_id) then Error (Invalid_metric_identity metric.agent_id)
  else
    let* () = validate_metric metric
      |> Result.map_error (fun message -> Invalid_metric_record { task_id = metric.task_id; message }) in
    let directory = agent_metrics_dir config metric.agent_id in
    expected_io directory (fun () ->
      let* () = prepare_identity config metric.agent_id in
      let file = current_month_file config metric.agent_id in
      let line = Yojson.Safe.to_string (task_metric_to_yojson metric) ^ "\n" in
      let enqueued =
        Stdlib.Mutex.protect queue_mutex (fun () ->
          if Atomic.get queue_active && Eio.Stream.length write_queue < max_write_queue then (
            Eio.Stream.add write_queue {config;agent_id=metric.agent_id;file;line};
            true)
          else false)
      in
      if enqueued then Ok Enqueued
      else
        let* () = append_bound config ~agent_id:metric.agent_id file line in
        Ok Written)

module File_batch_map = Map.Make (String)

(** Drain all pending entries from the write queue, batching by file. *)
let flush_pending () =
  let rec drain batch =
    match Eio.Stream.take_nonblocking write_queue with
    | None -> batch
    | Some entry ->
        let config, agent_id, entries_rev =
          match File_batch_map.find_opt entry.file batch with
          | Some existing -> existing
          | None -> entry.config, entry.agent_id, []
        in
        drain (File_batch_map.add entry.file (config, agent_id, entry :: entries_rev) batch)
  in
  let requeue_remaining batches =
    List.iter
      (fun (_file, (_config, _agent_id, entries_rev)) ->
        List.iter (Eio.Stream.add write_queue) (List.rev entries_rev))
      batches
  in
  let rec write_batches = function
    | [] -> ()
    | (file, (config, agent_id, entries_rev)) :: rest as remaining ->
        let payload =
          List.rev_map (fun e -> e.line) entries_rev |> String.concat ""
        in
        (match expected_io file (fun () -> append_bound config ~agent_id file payload) with
         | Ok () -> write_batches rest
         | Error error ->
             Log.Metrics.error "flush_pending: %s" (record_error_to_string error);
             write_batches rest
         | exception (Eio.Cancel.Cancelled _ as error) ->
             let bt = Printexc.get_raw_backtrace () in
             requeue_remaining remaining;
             Printexc.raise_with_backtrace error bt
         | exception error ->
             Log.Metrics.error "flush_pending: %s: %s" file (Printexc.to_string error);
             write_batches rest)
  in
  write_batches (File_batch_map.bindings (drain File_batch_map.empty))

(** Start the background flush fiber. Call once inside Eio_main.run.
    Drains the write queue every 500ms or when the stream has entries. *)
let start_flush_fiber ~clock =
  let flush_interval_s = 0.5 in
  Stdlib.Mutex.protect queue_mutex (fun () -> Atomic.set queue_active true);
  Fun.protect
    ~finally:(fun () ->
      Stdlib.Mutex.protect queue_mutex (fun () -> Atomic.set queue_active false);
      Eio.Cancel.protect (fun () ->
        try flush_pending ()
        with exn ->
          Log.Metrics.error "flush_pending on shutdown: %s" (Printexc.to_string exn)))
    (fun () ->
      let rec loop () =
        Eio.Time.sleep clock flush_interval_s;
        flush_pending ();
        loop ()
      in
      loop ())

(** Create a new task metric (helper) - pure *)
let create_metric ~agent_id ~task_id ?(collaborators=[]) ?handoff_from () =
  {
    id = generate_id ();
    agent_id;
    task_id;
    started_at = Time_compat.now ();
    completed_at = None;
    success = false;
    error_message = None;
    collaborators;
    handoff_from;
    handoff_to = None;
  }

(** Mark task as completed - pure *)
let complete_metric metric ~success ?error_message ?handoff_to () =
  { metric with
    completed_at = Some (Time_compat.now ());
    success;
    error_message;
    handoff_to;
  }

(** Every nonblank physical line must decode under the exact source identity.
    A rejected row never becomes an empty or partially successful metric pool. *)
let read_metrics_file config ~agent_id file =
  let* contents =
    Fs_compat.load_owned_regular_file
      ~ownership_root:(Workspace_utils.masc_dir config) file
    |> Result.map_error (owned_error file)
  in
  match contents with
  | None -> Error (Source_unavailable { path = file; message = "captured metric file disappeared" })
  | Some contents ->
      let rec parse line_number acc = function
        | [] -> Ok (List.rev acc)
        | line :: rest when String.equal (String.trim line) "" ->
            parse (line_number + 1) acc rest
        | line :: rest ->
            let invalid message = Error (Invalid_record { path = file; line = line_number; message }) in
            let decoded =
              try Ok (Yojson.Safe.from_string line)
              with Yojson.Json_error _ -> invalid "invalid metric JSON"
            in
            let* json = decoded in
            (match task_metric_of_yojson json with
             | Error _ -> invalid "invalid metric record"
             | Ok metric ->
                 if not (String.equal metric.agent_id agent_id) then
                   invalid "metric agent identity differs from directory"
                 else
                   let* () = validate_metric metric |> Result.map_error (fun message ->
                     Invalid_record { path = file; line = line_number; message }) in
                   parse (line_number + 1) (metric :: acc) rest)
      in
      parse 1 [] (String.split_on_char '\n' contents)

let month_key ~year ~month =
  (year * 12) + (month - 1)

let month_key_of_unix timestamp =
  let tm = Unix.gmtime timestamp in
  month_key ~year:(tm.Unix.tm_year + 1900) ~month:(tm.Unix.tm_mon + 1)

let parse_month_key_from_filename filename =
  if not (Filename.check_suffix filename ".jsonl") then
    None
  else
    match String.split_on_char '-' (Filename.chop_suffix filename ".jsonl") with
    | [ year_s; month_s ] -> (
        match Stdlib.int_of_string_opt year_s, Stdlib.int_of_string_opt month_s with
        | Some year, Some month when month >= 1 && month <= 12 ->
            Some (month_key ~year ~month)
        | _ -> None)
    | _ -> None

let filter_recent_month_filenames ~now ~days filenames =
  let cutoff = now -. Masc_time_constants.days_to_seconds days in
  let min_month = month_key_of_unix cutoff in
  let max_month = month_key_of_unix now in
  List.filter
    (fun filename ->
      match parse_month_key_from_filename filename with
      | Some key -> key >= min_month && key <= max_month
      | None -> true)
    filenames

(** Read and filter against one query window, without changing raw identity. *)
let read_recent config ~agent_id ~days =
  if not (valid_agent_id agent_id) then Error (Invalid_agent_id agent_id)
  else if days <= 0 then Error (Invalid_window days)
  else
    let now = Time_compat.now () in
    let cutoff = now -. Masc_time_constants.days_to_seconds days in
    let dir = agent_metrics_dir config agent_id in
    let* bound = check_store_layout config in
    let* inventory = if bound then read_inventory config dir else Ok None in
    let* () = match inventory with
      | None -> Ok ()
      | Some _ -> check_agent_identity config agent_id in
    let files =
      match inventory with
      | None -> []
      | Some names ->
          names
          |> List.filter (fun name -> Filename.check_suffix name ".jsonl")
          |> filter_recent_month_filenames ~now ~days
          |> List.map (Filename.concat dir)
    in
    let rec read acc = function
      | [] -> Ok (List.rev acc)
      | file :: rest ->
          Eio_guard.fair_yield ();
          let* rows = read_metrics_file config ~agent_id file in
          read (List.rev_append rows acc) rest
    in
    let* rows = read [] files in
    Ok (now, List.filter
      (fun (metric : task_metric) -> metric.started_at >= cutoff && metric.started_at <= now)
      rows)

let get_recent config ~agent_id ~days =
  Result.map snd (read_recent config ~agent_id ~days)

module Task_map = Map.Make (String)
module Collaborators = Set.Make (String)

type task_outcome =
  | Pending
  | Completed of { at : float; success : bool }
  | Conflicting_terminal of float

type task_start = Consistent_start of float | Conflicting_start

type task_observation = {
  start : task_start;
  outcome : task_outcome;
  has_handoff : bool;
  collaborators : Collaborators.t;
}

(* Completion timestamps order observations, never file order or generated IDs.
   Equal-time contradictions stay unknown until superseded by a later terminal. *)
let latest_outcome previous next =
  match previous, next with
  | Pending, outcome | outcome, Pending -> outcome
  | Completed a, Completed b ->
      if a.at > b.at then previous
      else if a.at < b.at then next
      else if a.success = b.success then previous
      else Conflicting_terminal a.at
  | Conflicting_terminal a, Conflicting_terminal b -> Conflicting_terminal (Float.max a b)
  | Conflicting_terminal at, Completed terminal ->
      if terminal.at > at then next else previous
  | Completed terminal, Conflicting_terminal at ->
      if terminal.at > at then previous else next

let observe_tasks metrics =
  List.fold_left (fun tasks (metric : task_metric) ->
    let outcome = match metric.completed_at with
      | None -> Pending
      | Some at -> Completed { at; success = metric.success } in
    let has_handoff = Option.is_some metric.handoff_from || Option.is_some metric.handoff_to in
    let collaborators = Collaborators.of_list metric.collaborators in
    let observation = match Task_map.find_opt metric.task_id tasks with
      | None -> { start = Consistent_start metric.started_at; outcome; has_handoff; collaborators }
      | Some previous ->
          let start = match previous.start with
            | Consistent_start at when at = metric.started_at -> previous.start
            | Consistent_start _ | Conflicting_start -> Conflicting_start in
          { start; outcome = latest_outcome previous.outcome outcome;
            has_handoff = previous.has_handoff || has_handoff;
            collaborators = Collaborators.union previous.collaborators collaborators }
    in
    Task_map.add metric.task_id observation tasks) Task_map.empty metrics

let outcome_ratio numerator denominator =
  if denominator = 0 then None
  else Some (Float.of_int numerator /. Float.of_int denominator)

(** Aggregate exact Task identities; preserve missing denominators as absence. *)
let calculate_agent_metrics config ~agent_id ~days =
  let* now, metrics = read_recent config ~agent_id ~days in
  match metrics with
  | [] -> Ok None
  | _ :: _ ->
    let tasks = observe_tasks metrics in
    let observations = List.map snd (Task_map.bindings tasks) in
    let conflicting_tasks = List.length (List.filter (fun task ->
      match task.start, task.outcome with
      | Conflicting_start, (Pending | Completed _ | Conflicting_terminal _)
      | Consistent_start _, Conflicting_terminal _ -> true
      | Consistent_start _, (Pending | Completed _) -> false) observations) in
    let completed = List.filter_map (fun task -> match task.start, task.outcome with
      | Conflicting_start, (Pending | Completed _ | Conflicting_terminal _)
      | Consistent_start _, (Pending | Conflicting_terminal _) -> None
      | Consistent_start start, Completed outcome -> Some (task, start, outcome.at, outcome.success)) observations in
    let completed_tasks = List.length completed in
    let successful_tasks = List.length (List.filter (fun (_, _, _, success) -> success) completed) in
    let handoff_tasks = List.length (List.filter (fun task -> task.has_handoff) observations) in
    let completed_handoffs = List.filter (fun (task, _, _, _) -> task.has_handoff) completed in
    let completed_handoff_tasks = List.length completed_handoffs in
    let successful_handoff_tasks = List.length (List.filter (fun (_, _, _, success) -> success) completed_handoffs) in
    (* Online mean avoids overflowing the sum of individually finite durations. *)
    let _, avg_completion_time_s = List.fold_left (fun (count, mean) (_, start, at, _) ->
      let duration = at -. start in
      match mean with
      | None -> 1, Some duration
      | Some mean ->
          let count = count + 1 in
          count, Some (mean +. (duration -. mean) /. Float.of_int count)) (0, None) completed in
    let total_tasks = Task_map.cardinal tasks in
    let failed_tasks = completed_tasks - successful_tasks in
    let collaborators = List.fold_left (fun acc task ->
      Collaborators.union acc task.collaborators) Collaborators.empty observations in
    Ok (Some {
      agent_id;
      period_start = now -. Masc_time_constants.days_to_seconds days;
      period_end = now;
      record_count = List.length metrics;
      outcome_basis = Task_outcome_measurement.Task_lifecycle;
      external_acceptance = Task_outcome_measurement.Unobserved { completed_tasks };
      total_tasks; conflicting_tasks; completed_tasks; successful_tasks; failed_tasks;
      avg_completion_time_s;
      task_completion_rate = Float.of_int completed_tasks /. Float.of_int total_tasks;
      task_success_rate = outcome_ratio successful_tasks completed_tasks;
      error_rate = outcome_ratio failed_tasks completed_tasks;
      handoff_tasks; completed_handoff_tasks; successful_handoff_tasks;
      handoff_task_success_rate = outcome_ratio successful_handoff_tasks completed_handoff_tasks;
      unique_collaborators = Collaborators.elements collaborators;
    })

(** Successful inventory includes only observed agent directories. *)
let get_all_agents config =
  let dir = metrics_dir config in
  let* inventory = read_store_inventory config in
  let rec directories acc = function
    | [] -> Ok (List.sort_uniq String.compare acc)
    | name :: rest ->
        let path = Filename.concat dir name in
        (match Fs_compat.exact_path_kind ~follow:false path with
         | Exact_kind Unix.S_DIR ->
             let* agent_id = read_agent_identity config ~directory:path in
             directories (agent_id :: acc) rest
         | Exact_kind (Unix.S_REG | Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK) ->
             directories acc rest
         | Exact_kind Unix.S_LNK | Exact_missing | Exact_unknown ->
             Error (Source_unavailable { path; message = "metric directory identity unavailable" }))
  in
  match inventory with None -> Ok [] | Some names -> directories [] names
