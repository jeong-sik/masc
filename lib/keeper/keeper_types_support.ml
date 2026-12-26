(** Keeper_types_support — model selection, path utilities,
    and JSONL append/rotation helpers.

    Extracted from keeper_types.ml to reduce file size.
    Depends on Keeper_config and, for the metrics ledger's write
    announcement, Workspace_dataset_event (no Keeper_types dependency). The
    [Keeper_costs] announcement goes through an observer the server
    installs, so the server can drop its cached cost answers first. *)

include Keeper_config

let ensure_dir_ = Keeper_fs.ensure_dir

let keeper_dir_ (config : Workspace.config) =
  let d = Workspace.keepers_runtime_dir config in
  ensure_dir_ d

let session_base_dir_ (config : Workspace.config) = Keeper_fs.session_base_dir config

(** Date-split metrics store: [.masc/keepers/<name>/metrics/YYYY-MM/DD.jsonl].
    Cached per keeper name so all callers share the same Eio.Mutex. *)
let metrics_store_cache : (string, Keeper_metrics_storage.t) Hashtbl.t = Hashtbl.create 8
let metrics_store_mu = Eio.Mutex.create ()

(* Where one of a keeper's date-split stores lives: a path, with no look at
   the file system. A store's append makes its directories, and a read of a
   store that is not there reads no row.

   This made the keepers directory first, with an existence check each time.
   In a fiber that check is an Eio [stat], which a worker thread answers
   while the fiber waits for its next turn. Every read of a fact a store
   keeps in memory ([Dated_jsonl.read_fact]) paid it to open the store. *)
let keeper_store_location config name store =
  Dated_jsonl.Store.keeper (Workspace.dated_store_root config) ~keeper:name store

let keeper_metrics_storage config name =
  let location = keeper_store_location config name Dated_jsonl.Store.Keeper.Metrics in
  let dir = Dated_jsonl.Store.dir location in
  let lookup () =
    match Hashtbl.find_opt metrics_store_cache dir with
    | Some store -> store
    | None ->
      let store =
        Keeper_metrics_storage.create ~location
          ~max_bytes:(Env_config_keeper.KeeperMetrics.store_max_bytes ())
      in
      Hashtbl.replace metrics_store_cache dir store;
      store
  in
  Eio_guard.with_mutex metrics_store_mu lookup

let keeper_metrics_store config name : Dated_jsonl.t =
  Keeper_metrics_storage.read_store (keeper_metrics_storage config name)

(* The observer is called after every appended row the cost window counts,
   with the workspace the ledger belongs to, under no lock of this module. *)
let cost_row_written_observer : (base_path:string -> unit) Atomic.t =
  Atomic.make (fun ~base_path:_ -> ())

let install_cost_row_written_observer observer =
  Atomic.set cost_row_written_observer observer

let append_keeper_metrics (config : Workspace.config) name json =
  Fun.protect ~finally:(fun () ->
    Dashboard_observation_commit.written ~base_path:config.base_path ~scope:`Workspace `Telemetry)
    (fun () -> Keeper_metrics_storage.append (keeper_metrics_storage config name) json);
  Workspace_dataset_event.announce (Workspace_dataset_event.Keeper_metrics { keeper = name });
  (* The cost window counts every row but a heartbeat: a turn, or a row of a
     kind it cannot read, which may have been one. *)
  match Keeper_metrics_record.kind_of_json json with
  | Some Keeper_metrics_record.Heartbeat -> ()
  | Some Keeper_metrics_record.Turn | None ->
    (Atomic.get cost_row_written_observer) ~base_path:config.base_path

let keeper_metrics_dir config name =
  Dated_jsonl.base_dir (keeper_metrics_store config name)

let execution_receipt_store_cache : (string, Dated_jsonl.t) Hashtbl.t =
  Hashtbl.create 8

let execution_receipt_store_mu = Eio.Mutex.create ()

let execution_receipt_schema = "keeper.execution_receipt.v1"
let execution_receipts_dirname = Dated_jsonl.Store.Keeper.(dirname Execution_receipts)

let keeper_execution_receipt_store config name : Dated_jsonl.t =
  let location =
    keeper_store_location config name Dated_jsonl.Store.Keeper.Execution_receipts
  in
  let dir = Dated_jsonl.Store.dir location in
  let lookup () =
    match Hashtbl.find_opt execution_receipt_store_cache dir with
    | Some store -> store
    | None ->
      let store = Dated_jsonl.open_store location in
      Hashtbl.replace execution_receipt_store_cache dir store;
      store
  in
  Eio_guard.with_mutex execution_receipt_store_mu lookup

(* TurnRecord JSONL store next to the receipt store. *)
let turn_record_store_cache : (string, Dated_jsonl.t) Hashtbl.t = Hashtbl.create 8
let turn_record_store_mu = Eio.Mutex.create ()

let keeper_turn_record_store config name : Dated_jsonl.t =
  let location = keeper_store_location config name Dated_jsonl.Store.Keeper.Turn_records in
  let dir = Dated_jsonl.Store.dir location in
  let lookup () =
    match Hashtbl.find_opt turn_record_store_cache dir with
    | Some store -> store
    | None ->
      let store = Dated_jsonl.open_store location in
      Hashtbl.replace turn_record_store_cache dir store;
      store
  in
  Eio_guard.with_mutex turn_record_store_mu lookup

let provider_input_store_cache : (string, Dated_jsonl.t) Hashtbl.t =
  Hashtbl.create 8

let provider_input_store_mu = Eio.Mutex.create ()

let provider_input_store config name kind : Dated_jsonl.t =
  let location = keeper_store_location config name kind in
  let dir = Dated_jsonl.Store.dir location in
  let lookup () =
    match Hashtbl.find_opt provider_input_store_cache dir with
    | Some store -> store
    | None ->
      let store = Dated_jsonl.open_store location in
      Hashtbl.replace provider_input_store_cache dir store;
      store
  in
  Eio_guard.with_mutex provider_input_store_mu lookup

let keeper_provider_input_store config name =
  provider_input_store config name Dated_jsonl.Store.Keeper.Provider_inputs

let keeper_provider_input_message_rows_store config name =
  provider_input_store config name Dated_jsonl.Store.Keeper.Provider_input_message_rows

let prompt_capture_store_cache : (string, Dated_jsonl.t) Hashtbl.t =
  Hashtbl.create 8

let prompt_capture_store_mu = Eio.Mutex.create ()

let keeper_prompt_capture_store config name : Dated_jsonl.t =
  let location =
    keeper_store_location config name Dated_jsonl.Store.Keeper.Prompt_captures
  in
  let dir = Dated_jsonl.Store.dir location in
  let lookup () =
    match Hashtbl.find_opt prompt_capture_store_cache dir with
    | Some store -> store
    | None ->
      let store = Dated_jsonl.open_store location in
      Hashtbl.replace prompt_capture_store_cache dir store;
      store
  in
  Eio_guard.with_mutex prompt_capture_store_mu lookup

let keeper_runtime_dir config name =
  let dir = Filename.concat (keeper_dir_ config) name in
  ensure_dir_ dir

(* Per-keeper AGENT_CORE raw-trace store: one JSONL file per keeper turn under
   [.masc/keepers/<name>/raw-traces/].  A fresh file per turn keeps
   [Agent_core.Raw_trace.create] from ever scanning previous turns' data
   (AGENT_CORE [create -> scan_next_seq -> read_all] parses the whole target
   file to resume its seq counter), so a corrupt or oversized historical
   trace cannot block keeper dispatch and per-turn sink creation stays
   O(1) in lifetime trace volume.  Each turn's [run_ref] (path + seq
   range) recorded in the run result is the index into this store. *)
let raw_traces_dirname = "raw-traces"
let raw_trace_file_extension = ".jsonl"

let keeper_raw_trace_dir config name =
  Filename.concat
    (Filename.concat (Workspace.keepers_runtime_dir config) name)
    raw_traces_dirname

(* Strictly-increasing per-process discriminator so two turns created in
   the same millisecond never share a file name. *)
let raw_trace_turn_counter = Atomic.make 0

(* Cross-process same-millisecond collisions are disambiguated by the pid
   fragment; the bounded retry below covers even that residue.  If the
   bound is ever exhausted the candidate is still safe: [Raw_trace.create]
   resume-appends to the (tiny, same-millisecond) existing file. *)
let raw_trace_fresh_name_attempts = 8

(* Shape mirrors AGENT_CORE [Raw_trace.next_worker_run_id] (ts + pid + counter). *)
let raw_trace_turn_basename () =
  let now_ms =
    (* NDT-OK: file-name prefix only — zero-padded ms sorts retention
       chronologically; keeper control flow never branches on it. *)
    Int64.of_float (Unix.gettimeofday () *. 1000.0)
  in
  let pid_fragment =
    (* NDT-OK: pid only disambiguates cross-process same-millisecond
       file names; no control flow reads it. *)
    Unix.getpid () land 0xFFFF
  in
  Printf.sprintf "turn-%013Ld-%04x-%06d%s" now_ms pid_fragment
    (Atomic.fetch_and_add raw_trace_turn_counter 1)
    raw_trace_file_extension

let keeper_raw_trace_turn_path config name =
  (* [keeper_runtime_dir] keeps the keeper dir creation of the receipt /
     checkpoint stores; the raw-traces subdir is ensured on top of it. *)
  let dir =
    ensure_dir_
      (Filename.concat (keeper_runtime_dir config name) raw_traces_dirname)
  in
  let rec fresh attempts =
    let candidate = Filename.concat dir (raw_trace_turn_basename ()) in
    if Fs_compat.file_exists candidate && attempts < raw_trace_fresh_name_attempts
    then fresh (attempts + 1)
    else candidate
  in
  fresh 0

let keeper_session_dir config trace_id =
  Filename.concat (session_base_dir_ config) trace_id

let history_file_name = "history.jsonl"
let internal_history_file_name = "history.internal.jsonl"

let keeper_history_path config trace_id =
  Filename.concat (keeper_session_dir config trace_id) history_file_name

let keeper_internal_history_path config trace_id =
  Filename.concat (keeper_session_dir config trace_id) internal_history_file_name

type history_source =
  | Direct_user
  | Direct_assistant
  | World_state_prompt
  | Internal_assistant

let history_source_to_string = function
  | Direct_user -> "direct_user"
  | Direct_assistant -> "direct_assistant"
  | World_state_prompt -> "world_state_prompt"
  | Internal_assistant -> "internal_assistant"

let history_source_of_string = function
  | "direct_user" -> Some Direct_user
  | "direct_assistant" -> Some Direct_assistant
  | "world_state_prompt" -> Some World_state_prompt
  | "internal_assistant" -> Some Internal_assistant
  | _ -> None

let is_internal_history_source = function
  | Direct_user | Direct_assistant -> false
  | World_state_prompt | Internal_assistant -> true

(* The decision record a Keeper keeps in the keepers directory: a path, with
   no look at the file system, for the same reason as [keeper_store_location].
   The newest decision row is kept in memory ([Keeper_row_facts]) and its
   readers ask for it by this path on every Keeper row. The directory is
   made by the write of a row ([append_jsonl_line],
   [append_decision_record]). *)
let keeper_decision_log_path config name =
  Filename.concat
    (Workspace.keepers_runtime_dir config)
    (Keeper_runtime_root_entry.keeper_basename
       ~keeper_name:name
       Keeper_runtime_root_entry.Decision_log)

(* Whether a rotation renamed the file away or removed it. *)
type rotation =
  | Rotated
  | Not_rotated

(** Enforce retention when rotating. Work follows existing backup entries,
    rather than iterating through every possible configured backup slot.
    [append_row] is its one caller and holds the path's lock. *)
let rotate_file_when_full path =
  let max_bytes = (Env_config.KeeperMetrics.max_file_bytes ()) in
  let max_rotated = (Env_config.KeeperMetrics.max_rotated_files ()) in
  if max_bytes <= 0 then Not_rotated
  else
    match Fs_compat.file_size path with
    | None -> Not_rotated
    | Some size ->
        if size < max_bytes then Not_rotated
        else begin
          let backups =
            Fs_compat.read_dir (Filename.dirname path)
            |> List.filter_map (Keeper_log_rotation.backup_number ~basename:(Filename.basename path))
            |> List.sort (fun a b -> Int.compare b a)
          in
          List.iter (fun number ->
            let backup = Printf.sprintf "%s.%d" path number in
            match Fs_compat.exact_path_kind ~follow:false backup with
            | Fs_compat.Exact_kind Unix.S_DIR ->
              raise (Sys_error ("metrics backup is a directory: " ^ backup))
            | Fs_compat.Exact_unknown ->
              raise (Sys_error ("could not inspect metrics backup: " ^ backup))
            | Fs_compat.Exact_kind
                (Unix.S_REG | Unix.S_LNK | Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK)
            | Fs_compat.Exact_missing -> ()) backups;
          List.iter (fun number ->
            let src = Printf.sprintf "%s.%d" path number in
            if number >= max_rotated then
              ignore (Fs_compat.unlink_if_exists src)
            else
              ignore (Fs_compat.rename_if_exists ~src
                ~dst:(Printf.sprintf "%s.%d" path (number + 1)))) backups;
          if max_rotated = 0 then ignore (Fs_compat.unlink_if_exists path)
          else ignore (Fs_compat.rename_if_exists ~src:path ~dst:(path ^ ".1"));
          Rotated
        end

(* The text of a JSONL row as it goes to disk, without its newline. *)
let jsonl_row (json : Yojson.Safe.t) = utf8_repair_string (Yojson.Safe.to_string json)

(* Append [row], after rotating a file that is full.

   Writers of one path take turns, from the look at the size to the end of
   the append. Two that both found the file full used to rotate it twice:
   the second moved the file the first had just begun over the backup the
   first had just made, and the rows of that backup were gone.

   The two callers give this to a system thread, in one job with the making of
   the row: a caller cancelled during it waits for its end, so no rotation is
   left half done and no row is made and then not written. *)
let append_row path row =
  File_lock_eio.with_mutex path (fun () ->
    let rotation = rotate_file_when_full path in
    Fs_compat.append_jsonl_rows path (row ^ "\n");
    rotation)

let in_append_job work = Eio_guard.run_in_systhread ~label:"keeper-jsonl-append" work

(* The writer of the JSONL files a Keeper keeps beside its dated stores,
   other than the decision record: runtime manifests.
   The decision record has its own writer below, which goes by the same
   write. That write makes the file's directory, so no caller makes it first:
   a caller that did paid an Eio [stat] on its fiber for every row. *)
let append_jsonl_line path (json : Yojson.Safe.t) =
  match in_append_job (fun () -> append_row path (jsonl_row json)) with
  | Rotated | Not_rotated -> ()

(* The newest row of a Keeper's decision record is kept in memory
   ([Keeper_row_facts]), and this is the record's one writer: it moves the
   kept row over the row it wrote. The runtime history reads every Keeper's
   decision log too, so a row written moves it. *)
let append_decision_record config name json =
  let path = keeper_decision_log_path config name in
  Keeper_row_facts.appending_decision ~path (fun () ->
    in_append_job (fun () ->
      let text = jsonl_row json in
      let row = Keeper_row_facts.decision_row text in
      match append_row path text with
      | Rotated -> row, Keeper_row_facts.After_a_rotation
      | Not_rotated -> row, Keeper_row_facts.To_the_file_there));
  Workspace_dataset_event.announce Workspace_dataset_event.Runtime_metrics
