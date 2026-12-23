open Cmdliner

open Result.Syntax

let errorf format = Printf.ksprintf (fun message -> Error (`Msg message)) format

let cmdliner_result = function
  | Ok value -> `Ok value
  | Error (`Msg message) -> `Error (false, message)
;;

let validate_signal_file path =
  try
    In_channel.with_open_text path (fun input ->
      let rec loop line_number row_count =
        match In_channel.input_line input with
        | None -> Ok row_count
        | Some line ->
          let* json =
            try Ok (Yojson.Safe.from_string line) with
            | Yojson.Json_error detail ->
              errorf
                "schedule signal JSON is malformed path=%s line=%d: %s"
                path
                line_number
                detail
          in
          let* (_ : Schedule_runner.wake_signal) =
            Schedule_runner.wake_signal_of_yojson json
            |> Result.map_error (fun detail ->
              `Msg
                (Printf.sprintf
                   "schedule signal contract rejected path=%s line=%d: %s"
                   path
                   line_number
                   detail))
          in
          loop (line_number + 1) (row_count + 1)
      in
      loop 1 0)
  with
  | Sys_error detail ->
    errorf "schedule signal file is unreadable path=%s: %s" path detail
;;

let validate_signals paths =
  let* row_count =
    List.fold_left
      (fun result path ->
         let* count = result in
         let* file_count = validate_signal_file path in
         Ok (count + file_count))
      (Ok 0)
      paths
  in
  Printf.printf "%d\n%!" row_count;
  Ok ()
;;

(* The two rejection classes call for different operator action, so each
   verdict carries a single-token [class=] label: cmdliner re-wraps the error
   text at the terminal margin and can split a phrase across lines, a token
   survives intact. *)
let validate_current_meta path =
  Masc.Keeper_meta_store.validate_current_meta_file_result path
  |> Result.map_error (function
    | Masc.Keeper_meta_store.Unreadable detail ->
      `Msg
        (Printf.sprintf
           "current keeper meta is unreadable class=unreadable_file path=%s \
            (on boot the runtime refuses this keeper instead of \
            re-materialising it; repair file access or file kind; \
            quarantine cannot bypass this I/O failure): %s"
           path
           detail)
    | Masc.Keeper_meta_store.Invalid_json detail ->
      `Msg
        (Printf.sprintf
           "current keeper meta is invalid JSON class=invalid_json path=%s \
            (repair the content or explicitly accept boot quarantine and \
            the loss of this Keeper's persisted state): %s"
           path
           detail)
    | Masc.Keeper_meta_store.Not_current detail ->
      `Msg
        (Printf.sprintf
           "current keeper meta production validation rejected \
            class=not_current_schema path=%s (boot refuses this content \
            unless quarantine is explicitly accepted, losing accumulated \
            counters and the task binding; strip retired fields or fill \
            missing ones): %s"
           path
           detail))
;;

(* Read the original bytes with the production decoder: jq object projection
   loses duplicate fields before it can judge the intent field. The decoder
   refuses any intent on an awaiting row, so a row this version would
   reinterpret as a completion fails the whole backlog here. *)
let validate_task_backlog path =
  try
    let json = Yojson.Safe.from_file path in
    let* _backlog =
      Masc_domain.backlog_of_yojson json
      |> Result.map_error (fun detail ->
        `Msg (Printf.sprintf "task backlog contract rejected path=%s: %s" path detail))
    in
    Ok ()
  with
  | Sys_error detail -> errorf "task backlog unreadable path=%s: %s" path detail
  | Yojson.Json_error detail -> errorf "task backlog JSON malformed path=%s: %s" path detail
;;

(* The gate prints this next to its verdict so the operator can tell a
   freshly built helper from an older installed one. [binary_commit] is the
   SHA the Dune build rule embeds; a helper built outside a checkout has none. *)
let print_build_commit () =
  match (Masc.Build_identity.current ()).Masc.Build_identity.binary_commit with
  | Some commit -> Printf.printf "%s\n%!" commit
  | None -> Printf.printf "unstamped\n%!"
;;

let validate_schedule_ledger path =
  try
    let json = Yojson.Safe.from_file path in
    let* state =
      Schedule_store.state_of_yojson json
      |> Result.map_error (fun detail ->
        `Msg
          (Printf.sprintf
             "schedule ledger contract rejected path=%s: %s"
             path
             detail))
    in
    let nonempty field value =
      if String.equal (String.trim value) ""
      then errorf "schedule ledger has an empty %s path=%s" field path
      else Ok ()
    in
    let* () =
      List.fold_left
        (fun result (schedule : Schedule_domain.schedule_request) ->
           let* () = result in
           nonempty "schedule.schedule_instance_id" schedule.schedule_instance_id)
        (Ok ())
        state.schedules
    in
    let* () =
      List.fold_left
        (fun result (wake : Schedule_domain.wake_record) ->
           let* () = result in
           nonempty "wake.schedule_instance_id" wake.schedule_instance_id)
        (Ok ())
        state.wakes
    in
    let in_progress =
      List.filter
        (fun (wake : Schedule_domain.wake_record) ->
           match wake.status with
           | Schedule_domain.Wake_running -> true
           | Schedule_domain.Wake_succeeded
           | Schedule_domain.Wake_failed -> false)
        state.wakes
    in
    let wake_json (wake : Schedule_domain.wake_record) =
      `Assoc
        [ "schedule_instance_id", `String wake.schedule_instance_id
        ; "schedule_id", `String wake.schedule_id
        ; "due_at", `Float wake.due_at
        ; "status", `String (Schedule_domain.wake_status_to_string wake.status)
        ]
    in
    Yojson.Safe.to_channel
      stdout
      (`Assoc
         [ "in_progress_count", `Int (List.length in_progress)
         ; "in_progress", `List (List.map wake_json in_progress)
         ]);
    output_char stdout '\n';
    flush stdout;
    Ok ()
  with
  | Sys_error detail ->
    errorf "schedule ledger file is unreadable path=%s: %s" path detail
  | Yojson.Json_error detail ->
    errorf "schedule ledger JSON is malformed path=%s: %s" path detail
;;

(* [Unix.WSIGNALED] carries OCaml's signal number, which is negative for the
   signals OCaml knows ([Sys.sigterm] is -11). The shell convention needs the
   host number, so SIGTERM exits 143. *)
let child_exit_code = function
  | Unix.WEXITED code -> code
  | Unix.WSIGNALED signal | Unix.WSTOPPED signal -> 128 + Sys.signal_to_int signal
;;

let lease_owner_environment_key = "MASC_DEPLOYMENT_LEASE_OWNER_PID="
;;

let environment_without_lease_owner () =
  Unix.environment ()
  |> Array.to_list
  |> List.filter (fun binding ->
    not (String.starts_with ~prefix:lease_owner_environment_key binding))
;;

let environment_for_lease_child () =
  Printf.sprintf "%s%d" lease_owner_environment_key (Unix.getpid ())
  :: environment_without_lease_owner ()
  |> Array.of_list
;;

let rec waitpid_nointr pid =
  try Unix.waitpid [] pid |> snd with
  | Unix.Unix_error (Unix.EINTR, _, _) -> waitpid_nointr pid
;;

let run_child command environment =
  match command with
  | [] -> errorf "lease command is empty"
  | executable :: _ ->
    (try
       let arguments = Array.of_list command in
       (* [Process_eio_detached] redirects child output and returns immediately.
          Deployment preparation must inherit the operator streams and be reaped
          synchronously, so this helper owns the process group directly. *)
       let forwarded_signals = [ Sys.sigterm; Sys.sigint ] in
       let previous_signal_mask =
         Unix.sigprocmask Unix.SIG_BLOCK forwarded_signals
       in
       let restore_signal_mask () =
         (* See the pre-fork signal masking protocol below. *)
         ignore (Unix.sigprocmask Unix.SIG_SETMASK previous_signal_mask)
       in
       let pid =
         try Unix.fork () with
         | exn ->
           restore_signal_mask ();
           raise exn
       in
       if pid = 0
       then (
         try
           (* See the parent-side process-group signal forwarding below. *)
           ignore (Unix.setsid ());
           restore_signal_mask ();
           Unix.execvpe executable arguments environment
         with
         | exn ->
           Printf.eprintf
             "deployment command failed to start executable=%s: %s\n%!"
             executable
             (Printexc.to_string exn);
           Unix._exit 127);
       let forwarded_signal = ref None in
       let signal_process_group signal =
         try Unix.kill (-pid) signal with
         | Unix.Unix_error (Unix.ESRCH, _, _) ->
           (try Unix.kill pid signal with
            | Unix.Unix_error (Unix.ESRCH, _, _) -> ())
       in
       let forward signal =
         forwarded_signal := Some signal;
         signal_process_group signal
       in
       let previous_sigterm =
         try Sys.signal Sys.sigterm (Sys.Signal_handle forward) with
         | exn ->
           restore_signal_mask ();
           raise exn
       in
       let previous_sigint =
         try Sys.signal Sys.sigint (Sys.Signal_handle forward) with
         | exn ->
           Sys.set_signal Sys.sigterm previous_sigterm;
           restore_signal_mask ();
           raise exn
       in
       restore_signal_mask ();
       Fun.protect
         ~finally:(fun () ->
           (* See the pre-fork signal masking protocol above. *)
           ignore (Unix.sigprocmask Unix.SIG_BLOCK forwarded_signals);
           (match !forwarded_signal with
            | Some _ ->
              (try Unix.kill (-pid) Sys.sigkill with
               | Unix.Unix_error (Unix.ESRCH, _, _) -> ())
            | None -> ());
           Sys.set_signal Sys.sigterm previous_sigterm;
           Sys.set_signal Sys.sigint previous_sigint;
           restore_signal_mask ())
         (fun () ->
            let status = waitpid_nointr pid in
            match !forwarded_signal with
            | Some signal -> Ok (Unix.WSIGNALED signal)
            | None -> Ok status)
     with
     | Unix.Unix_error (error, syscall, argument) ->
       errorf
         "deployment command failed to start or wait syscall=%s argument=%s: %s"
         syscall
         argument
         (Unix.error_message error))
;;

let verify_base_path_lease_owner base_path owner_pid =
  if owner_pid <= 0
  then errorf "lease owner PID must be positive"
  else if owner_pid = Unix.getpid ()
  then errorf "lease owner verification requires another process base_path=%s" base_path
  else (
    let reject detail =
      errorf
        "workspace writer lease verification rejected base_path=%s: %s"
        base_path
        detail
    in
    let root = (Host_config.host ()).base_path_lease_root in
    let* present =
      Server_startup_takeover.lease_file_present root ~base_path
      |> Result.map_error (fun error ->
        `Msg (Server_startup_takeover.base_path_lock_rejection_to_string error))
    in
    if not present then
      errorf
        "workspace writer lease is not held by the expected process base_path=%s expected_pid=%d"
        base_path
        owner_pid
    else (
      (* Presence avoids creating a never-held lease. It is a separate read,
         not a lifetime guarantee: the validated owner read can race removal.
         No acquisition or advisory PID write is used as an observation. *)
      let* run_dir =
        Server_startup_takeover.lease_run_dir root ~base_path
        |> Result.map_error (fun error ->
          `Msg (Server_startup_takeover.base_path_lock_rejection_to_string error))
      in
      match Server_startup_takeover.existing_owner_pid ~run_dir ~base_path with
      | Ok actual_pid when actual_pid = owner_pid -> Ok ()
      | Ok actual_pid ->
        errorf
          "workspace writer lease owner mismatch base_path=%s expected_pid=%d actual_pid=%d"
          base_path owner_pid actual_pid
      | Error error -> reject (Server_startup_takeover.owner_capture_error_to_string error)))
;;

(* The Workspace writer lease of [base_path], or the reason it is not ours. *)
let acquire_base_path_lease base_path =
  match
    Server_startup_takeover.acquire_owner_lease
      (Host_config.host ()).base_path_lease_root base_path
  with
  | Server_startup_takeover.Base_path_acquired lease -> Ok lease
  | Server_startup_takeover.Base_path_already_owned { owner; _ } ->
    let pid = Server_startup_takeover.base_path_owner_pid owner in
    errorf
      "workspace writer lease is already owned base_path=%s pid=%s"
      base_path
      (match pid with
       | Some value -> string_of_int value
       | None -> "unknown")
  | Server_startup_takeover.Base_path_rejected rejection ->
    errorf
      "workspace writer lease rejected base_path=%s: %s"
      base_path
      (Server_startup_takeover.base_path_lock_rejection_to_string rejection)
;;

(* [run ()] while the lease is held. The lease is released when [run] returns
   or raises. *)
let with_base_path_lease base_path run =
  let* lease = acquire_base_path_lease base_path in
  Fun.protect
    ~finally:(fun () -> Server_startup_takeover.release_base_path_lease lease)
    run
;;

(* [run canonical_base_path] while the lease is held, with [base_path] resolved
   to its real path first. *)
let with_canonical_base_path_lease base_path run =
  with_base_path_lease base_path (fun () ->
    match Unix.realpath base_path with
    | exception exn ->
      errorf
        "workspace BasePath canonicalization failed base_path=%s: %s"
        base_path
        (Printexc.to_string exn)
    | canonical_base_path -> run canonical_base_path)
;;

let run_under_base_path_lease base_path command =
  match command with
  | [] -> errorf "lease-run requires a command"
  | _ :: _ ->
    let* status =
      with_base_path_lease base_path (fun () ->
        run_child command (environment_for_lease_child ()))
    in
    Stdlib.exit (child_exit_code status)
;;

let run_tool_blob_maintenance base_path delete_previous_candidates =
  with_canonical_base_path_lease base_path (fun canonical_base_path ->
    let mode =
      if delete_previous_candidates
      then Tool_blob_maintenance.Delete_previous_candidates
      else Tool_blob_maintenance.Observe_only
    in
    (match
       Tool_blob_maintenance.run ~scope:Server_tool_blob_scope.scope
         ~base_path:canonical_base_path
         ~mode
     with
     | Error error ->
       errorf
         "tool blob maintenance failed base_path=%s: %s"
         canonical_base_path
         (Tool_blob_maintenance.error_to_string error)
     | Ok report ->
       Yojson.Safe.to_channel
         stdout
         (`Assoc
           [ "base_path", `String canonical_base_path
           ; "live_references", `Int report.live_references
           ; "blobs_observed", `Int report.blobs_observed
           ; "candidates_recorded", `Int report.candidates_recorded
           ; "deleted", `Int report.deleted
           ]);
       output_char stdout '\n';
       flush stdout;
       Ok ()))
;;

(* #39331 milestone B: the reference-based sweep for every Keeper's kept
   vision store. It runs under the same exclusive BasePath lease as
   [tool-blob-maintenance] so a sweep never races a live writer, and it
   reports per-store counts so the operator can measure before/after. A
   store whose scan cannot complete is reported and makes the command fail;
   the sweep itself deletes nothing in that store. *)
let run_vision_kept_maintenance base_path =
  with_canonical_base_path_lease base_path (fun canonical_base_path ->
    let consumer_paths =
      Tool_blob_maintenance.consumer_paths Server_tool_blob_scope.scope
        ~base_path:canonical_base_path
    in
    let keepers_dir =
      Config_dir_resolver.keepers_dir_for_base_path
        ~base_path:canonical_base_path
    in
    let* vision_dirs =
      match Sys.readdir keepers_dir with
      | exception Sys_error reason ->
        errorf "keepers dir unreadable path=%s: %s" keepers_dir reason
      | entries ->
        Ok
          (Array.to_list entries
           |> List.filter (fun name -> Filename.check_suffix name ".vision")
           |> List.sort String.compare
           |> List.map (fun name -> Filename.concat keepers_dir name))
    in
    let reports =
      List.map
        (fun dir ->
           let keeper = Filename.basename dir in
           keeper, dir, Multimodal.Vision_kept_maintenance.run ~consumer_paths ~dir)
        vision_dirs
    in
    let failed =
      List.filter_map
        (fun (keeper, dir, result) ->
           match result with
           | Ok _ -> None
           | Error error ->
             Some
               (Printf.sprintf
                  "%s (%s): %s"
                  keeper
                  dir
                  (Multimodal.Vision_kept_maintenance.error_to_string error)))
        reports
    in
    if failed <> []
    then
      errorf
        "vision kept maintenance failed: %s"
        (String.concat "; " failed)
    else begin
      Yojson.Safe.to_channel
        stdout
        (`Assoc
          [ "base_path", `String canonical_base_path
          ; ( "stores"
            , `List
                (List.map
                   (fun (keeper, dir, result) ->
                      match result with
                      | Ok (report : Multimodal.Vision_kept_maintenance.report) ->
                        `Assoc
                          [ "keeper", `String keeper
                          ; "dir", `String dir
                          ; "scanned", `Int report.scanned
                          ; "live", `Int report.live
                          ; ( "candidates_recorded"
                            , `Int report.candidates_recorded
                            )
                          ; "deleted", `Int report.deleted
                          ; ( "reclaimed_bytes"
                            , `Intlit
                                (Int64.to_string report.reclaimed_bytes)
                            )
                          ; "remaining_count", `Int report.remaining_count
                          ; ( "remaining_bytes"
                            , `Intlit
                                (Int64.to_string report.remaining_bytes)
                            )
                          ]
                      | Error error ->
                        `Assoc
                          [ "keeper", `String keeper
                          ; "dir", `String dir
                          ; ( "error"
                            , `String
                                (Multimodal.Vision_kept_maintenance.error_to_string
                                   error)
                            )
                          ])
                   reports)
            )
          ]);
      output_char stdout '\n';
      flush stdout;
      Ok ()
    end)
;;

(* task-2187 (H5): the same reference-based sweep for every Keeper's stored
   media readings ([<masc_dir>/media-readings/<keeper>/]). Same lease, same
   failure rule as [vision-kept-maintenance]: a directory whose scan cannot
   complete fails the command and deletes nothing in that directory. *)
let run_media_reading_maintenance base_path =
  with_canonical_base_path_lease base_path (fun canonical_base_path ->
    let module M = Masc.Keeper_media_reading_maintenance in
    let masc_dir =
      Common.masc_dir_from_base_path ~base_path:canonical_base_path
    in
    (* One scan of the durable consumers serves every keeper directory. *)
    (match
       ( M.keeper_dirs ~masc_dir
       , Tool_blob_maintenance.live_references
           ~scope:Server_tool_blob_scope.scope
           ~base_path:canonical_base_path )
     with
     | Error error, _ ->
       errorf "media reading store unreadable: %s" (M.error_to_string error)
     | Ok _, Error error ->
       errorf
         "durable reference scan failed base_path=%s: %s"
         canonical_base_path
         (Tool_blob_maintenance.error_to_string error)
     | Ok dirs, Ok live ->
       let reports =
         List.map (fun dir -> Filename.basename dir, dir, M.run ~live ~dir) dirs
       in
       let failed =
         List.filter_map
           (fun (keeper, dir, result) ->
              match result with
              | Ok _ -> None
              | Error error ->
                Some (Printf.sprintf "%s (%s): %s" keeper dir (M.error_to_string error)))
           reports
       in
       if failed <> []
       then errorf "media reading maintenance failed: %s" (String.concat "; " failed)
       else begin
         Yojson.Safe.to_channel
           stdout
           (`Assoc
             [ "base_path", `String canonical_base_path
             ; ( "stores"
               , `List
                   (List.filter_map
                      (fun (keeper, dir, result) ->
                         match result with
                         | Error _ -> None
                         | Ok (report : M.report) ->
                           Some
                             (`Assoc
                               [ "keeper", `String keeper
                               ; "dir", `String dir
                               ; "scanned", `Int report.scanned
                               ; "live", `Int report.live
                               ; "candidates_recorded", `Int report.candidates_recorded
                               ; "deleted", `Int report.deleted
                               ; ( "reclaimed_bytes"
                                 , `Intlit (Int64.to_string report.reclaimed_bytes) )
                               ; "remaining_count", `Int report.remaining_count
                               ; ( "remaining_bytes"
                                 , `Intlit (Int64.to_string report.remaining_bytes) )
                               ]))
                      reports) )
             ]);
         output_char stdout '\n';
         flush stdout;
         Ok ()
       end))
;;

let handoff_base_path_lease
      base_path
      next_executable
      next_arguments
      prepare_command
  =
  match prepare_command with
  | [] -> errorf "lease-handoff requires a preparation command"
  | _ ->
    let* lease = acquire_base_path_lease base_path in
    let release () = Server_startup_takeover.release_base_path_lease lease in
    (match run_child prepare_command (environment_for_lease_child ()) with
     | Error _ as error ->
       release ();
       error
     | Ok prepare_status ->
       let prepare_exit_code = child_exit_code prepare_status in
       if prepare_exit_code <> 0
       then (
         release ();
         Stdlib.exit prepare_exit_code)
       else (
         match Server_startup_takeover.prepare_base_path_lease_exec_handoff lease with
         | Error rejection ->
           release ();
           errorf
             "workspace writer lease handoff rejected base_path=%s: %s"
             base_path
             (Server_startup_takeover.base_path_lock_rejection_to_string rejection)
         | Ok () ->
           let arguments = Array.of_list (next_executable :: next_arguments) in
           let environment = environment_without_lease_owner () |> Array.of_list in
           (try Unix.execve next_executable arguments environment with
            | exn ->
              release ();
              errorf
                "deployment runtime handoff failed executable=%s: %s"
                next_executable
                (Printexc.to_string exn))))
;;

let signal_files =
  let doc = "Validate each schedule signal JSONL file with the production decoder." in
  Arg.(non_empty & pos_all file [] & info [] ~docv:"SIGNAL_FILE" ~doc)
;;

let validate_signals_cmd =
  let doc = "validate current schedule signal rows" in
  Cmd.v
    (Cmd.info "validate-signals" ~doc)
    Term.(ret (const (fun paths -> cmdliner_result (validate_signals paths)) $ signal_files))
;;

let durable_filenames_cmd =
  let doc = "print the durable event-queue filenames this binary reads and writes" in
  Cmd.v
    (Cmd.info "durable-filenames" ~doc)
    Term.(
      const (fun () ->
        (* The preflight script builds fixtures at these exact names. It used
           to spell them out, so bumping the snapshot filename in OCaml left
           the fixtures one version behind and the self-test failed. *)
        Printf.printf
          "snapshot=%s\nwal=%s\n"
          Keeper_event_queue_persistence.snapshot_filename
          Keeper_event_queue_persistence.transition_wal_filename)
      $ const ())
;;

let current_meta_file =
  let doc = "Validate one persisted Keeper meta against the current closed schema." in
  Arg.(required & pos 0 (some file) None & info [] ~docv:"KEEPER_META" ~doc)
;;

let validate_current_meta_cmd =
  let doc = "validate one keeper meta with the production decoder" in
  Cmd.v
    (Cmd.info "validate-current-meta" ~doc)
    Term.(
      ret
        (const (fun path -> cmdliner_result (validate_current_meta path))
           $ current_meta_file))
;;

let task_backlog_file =
  let doc = "Validate one task backlog without changing its bytes." in
  Arg.(required & pos 0 (some file) None & info [] ~docv:"TASK_BACKLOG" ~doc)
;;

let validate_task_backlog_cmd =
  let doc = "validate one task backlog with the production decoder" in
  Cmd.v (Cmd.info "validate-task-backlog" ~doc)
    Term.(ret (const (fun path -> cmdliner_result (validate_task_backlog path))
               $ task_backlog_file))
;;

let build_commit_cmd =
  let doc = "print the git commit stamped into this helper at build time" in
  Cmd.v (Cmd.info "build-commit" ~doc) Term.(const print_build_commit $ const ())
;;

let schedule_ledger_file =
  let doc = "Validate one current schedule ledger." in
  Arg.(required & pos 0 (some file) None & info [] ~docv:"SCHEDULE_LEDGER" ~doc)
;;

let validate_schedule_ledger_cmd =
  let doc = "validate one schedule ledger with the production decoder" in
  Cmd.v
    (Cmd.info "validate-schedule-ledger" ~doc)
    Term.(
      ret
        (const
           (fun path -> cmdliner_result (validate_schedule_ledger path))
         $ schedule_ledger_file))
;;

let base_path =
  let doc = "Workspace BasePath whose process-lifetime writer lease must be free." in
  Arg.(required & opt (some dir) None & info [ "base-path" ] ~docv:"PATH" ~doc)
;;

let command =
  let doc = "Command executed while the BasePath writer lease remains held." in
  Arg.(non_empty & pos_all string [] & info [] ~docv:"COMMAND" ~doc)
;;

let lease_run_cmd =
  let doc = "run a deployment check under the canonical BasePath writer lease" in
  Cmd.v
    (Cmd.info "lease-run" ~doc)
    Term.(
      ret
        (const
           (fun base_path command ->
              cmdliner_result (run_under_base_path_lease base_path command))
         $ base_path
         $ command))
;;

let delete_previous_candidates =
  let doc =
    "Delete blobs present in both the previous and current complete candidate snapshots."
  in
  Arg.(value & flag & info [ "delete-previous-candidates" ] ~doc)
;;

let tool_blob_maintenance_cmd =
  let doc =
    "scan tool-blob ownership under the exclusive BasePath lease; record candidates by default"
  in
  Cmd.v
    (Cmd.info "tool-blob-maintenance" ~doc)
    Term.(
      ret
        (const
           (fun base_path delete_previous_candidates ->
              cmdliner_result
                (run_tool_blob_maintenance
                   base_path
                   delete_previous_candidates))
         $ base_path
         $ delete_previous_candidates))
;;

let vision_kept_maintenance_cmd =
  let doc =
    "sweep un-referenced kept vision artifacts under the exclusive BasePath lease"
  in
  Cmd.v
    (Cmd.info "vision-kept-maintenance" ~doc)
    Term.(
      ret
        (const
           (fun base_path ->
              cmdliner_result (run_vision_kept_maintenance base_path))
         $ base_path))
;;

let media_reading_maintenance_cmd =
  let doc =
    "sweep stored keeper media readings no durable record carries any more, under \
     the exclusive BasePath lease"
  in
  Cmd.v
    (Cmd.info "media-reading-maintenance" ~doc)
    Term.(
      ret
        (const
           (fun base_path ->
              cmdliner_result (run_media_reading_maintenance base_path))
         $ base_path))
;;

module D = Masc.Keeper_durable_store
module L = Masc.Lane_addon_store_preflight

(* How many store scans read at once. The default stays sequential: on the one
   real workspace measured so far, 4 processes read slower than 1 and used more
   CPU (PR #47890 Evidence), so parallel reads stay opt-in through --jobs N
   until a setup shows they help. *)
let default_scan_jobs = 1

(* What a scan hands back to the process that started it. Only plain data
   crosses: the scan itself stays in the process that runs it. *)
type scan_outcome =
  | Durable_outcome of (D.report, string) result
  | Lane_addon_outcome of (L.report, string) result

type scan_job =
  | Durable_scan of D.Id.t * D.scan
  | Lane_addon_scan of L.Store.t

let scan_name = function
  | Durable_scan (id, _) -> D.name id
  | Lane_addon_scan store -> L.name store
;;

let scan_on_refusal = function
  | Durable_scan (_, scan) -> D.on_refusal scan
  | Lane_addon_scan store -> L.on_refusal store
;;

module Tool_request_consumer = Server_tool_request_consumer

(* Each check is the decoding that consumer's own reader applies, so a hard
   cut of its records stops the install instead of stopping that consumer on
   its first pass after the deploy (#49587). Every consumer decodes only the
   original's own body, so the scan's other readers are not asked. *)
let validate_tool_request () =
  let decoded = function
    | Ok () -> L.Payload_valid
    | Error detail -> L.Payload_invalid detail
  in
  fun ~read:_ ~read_scope:_ ~read_records:_ ~read_body:_ ~read_archive:_
    ~read_exact:_ (original : L.original) ->
    match Tool_request_consumer.classify_scope (Masc.Lane_addon_tool_request_owner.Record.scope original.record) with
    | Some (Tool_request_consumer.Active consumer) ->
      (match original.restore () with
       | Error detail -> L.Body_unreadable detail
       | Ok record ->
         match consumer with
         | Tool_request_consumer.Completion_review -> decoded (Masc.Verifier_review_owner.check_retained record)
         | Goal_proof_review -> decoded (Masc.Goal_verifier_worker.check_retained record)
         | Media_reading -> decoded (Masc.Keeper_media_reading_owner.check_retained record)
         (* Candle reads its originals back by request ID and decodes nothing
            past the owner and body restoration above. *)
         | Candle_appraisal -> L.Payload_valid)
    (* Retired historical scopes have no active reader schema in this build,
       but body restoration still validates that the retained payload is intact
       rather than corrupt. *)
    | Some (Tool_request_consumer.Retired _) ->
      (match original.restore () with
       | Error detail -> L.Body_unreadable detail
       | Ok _ -> L.Payload_valid)
    (* No active or retired consumer of this build recognizes this scope, so
       fresh state deletes it. The refusal's fresh-state line names the scope's
       directories; the detail does not list them again. *)
    | None ->
      (match original.restore () with
       | Error detail -> L.Body_unreadable detail
       | Ok _ -> L.Payload_invalid
           "no consumer of this build reads tool request originals of this scope")
;;

let run_scan ~base_path = function
  | Durable_scan (_, scan) -> Durable_outcome (D.run scan ~base_path)
  | Lane_addon_scan store ->
    Lane_addon_outcome
      (L.scan ~validate_tool_request
         store ~base_path)
;;

(* A scan whose process ended without an answer failed: the store was not read. *)
let failed_outcome job detail =
  match job with
  | Durable_scan _ -> Durable_outcome (Error detail)
  | Lane_addon_scan _ -> Lane_addon_outcome (Error detail)
;;

let timed_scan ~base_path job =
  let started = Mtime_clock.elapsed_ns () in
  let outcome = run_scan ~base_path job in
  let elapsed_s =
    Int64.to_float (Int64.sub (Mtime_clock.elapsed_ns ()) started) /. 1_000_000_000.
  in
  elapsed_s, outcome
;;

let tool_blob_scope_scan_name = "tool blob scope"

(* A file of a store this build removed is read by no scan of
   [validate_stores], and the blob sweep's scope classifies no such name.
   While one exists neither the blob sweep nor attachment garbage collection
   deletes anything (the [unclassified] field of [Tool_blob_maintenance.report],
   [blocked_by_unclassified] of attachment collection), so each one is named
   here with the step that clears it. An unclassified entry does not refuse
   the deploy: no reader of this build opens the file. A scope that cannot be
   read is a failed scan, named in [Error] for the caller's failed list. *)
let report_unclassified_scope_entries base_path =
  match
    Tool_blob_maintenance.unclassified_entries ~base_path Server_tool_blob_scope.scope
  with
  | Error error ->
    Printf.printf
      "%s scan_failed=%s\n%!"
      tool_blob_scope_scan_name
      (Tool_blob_maintenance.error_to_string error);
    Error tool_blob_scope_scan_name
  | Ok entries ->
    Printf.printf
      "%s unclassified=%d\n%!"
      tool_blob_scope_scan_name
      (List.length entries);
    List.iter
      (fun entry ->
         Printf.printf
           "  unclassified: %s\n%!"
           (Tool_blob_maintenance.unclassified_entry_to_string entry))
      entries;
    (match entries with
     | [] -> ()
     | _ :: _ ->
       Printf.printf
         "  while one exists the blob sweep and attachment collection delete \
          nothing: delete what a changelog Fresh state required entry names, \
          or classify the name in Server_tool_blob_scope\n%!");
    Ok ()
;;

(* Every store [Keeper_durable_store.preflight_scan] names: a deploy is where
   the operator watches, so any file or row this build cannot read stops it.
   The Lane Add-on records follow, with current consumer payload checks for
   the originals of each consumer [Server_tool_request_consumer] names.
   Refusals name the file and its store-specific fresh state requirements; a
   coupled original is not repaired by moving one file. *)
let validate_stores ~jobs base_path =
  (* The scans decode short-lived JSON like server and pool work, so they
     collect on the server's heap; an operator's OCAMLRUNPARAM remains
     authoritative. *)
  Minor_heap.apply Minor_heap.Tuned;
  let print_store (name, on_refusal, result) =
    match result with
    | Error detail -> Printf.printf "%s scan_failed=%s\n%!" name detail
    | Ok (report : D.report) ->
      Printf.printf "%s rows=%d refused=%d\n%!" name report.rows report.refused;
      (match report.first_refusal with
       | None -> ()
       | Some detail ->
         Printf.printf "  first refusal: %s\n%!" detail;
         Printf.printf "  on refusal: %s\n%!" on_refusal;
         Printf.printf
           "  fresh state: stop the server, delete what this store's Fresh state required entry names, run this check again (docs/guides/DURABLE-STORE-HARD-CUT.md)\n%!")
  in
  let print_lane_addon (name, on_refusal, result) =
    match result with
    | Error detail -> Printf.printf "%s scan_failed=%s\n%!" name detail
    | Ok (report : L.report) ->
      Printf.printf
        "%s rows=%d refused=%d\n%!"
        name
        report.rows
        (List.length report.refusals);
      List.iter
        (fun (refusal : L.refusal) ->
           Printf.printf
             "  refusal: %s: %s: %s\n%!"
             refusal.path
             (L.decoder_name refusal.decoder)
             refusal.detail;
           Printf.printf "  fresh state: %s\n%!" (L.fresh_state_step refusal))
        report.refusals;
      if report.refusals <> [] then Printf.printf "  on refusal: %s\n%!" on_refusal
  in
  let scans =
    List.filter_map
      (fun id -> Option.map (fun scan -> Durable_scan (id, scan)) (D.preflight_scan id))
      D.Id.all
    @ List.map (fun store -> Lane_addon_scan store) L.Store.all
  in
  let scan_array = Array.of_list scans in
  let outcome_of job = function
    | Ok (elapsed_s, outcome) -> Some elapsed_s, outcome
    | Error failure -> None, failed_outcome job (Forked_map.failure_to_string failure)
  in
  (* Scans start together and their results print in the order of the list, as
     each earlier scan finishes. *)
  let settled =
    Forked_map.map
      ~jobs
      ~on_start:(fun index ->
        Printf.printf "%s scan_started\n%!" (scan_name scan_array.(index)))
      ~on_result:(fun index result ->
        let job = scan_array.(index) in
        let elapsed_s, outcome = outcome_of job result in
        Option.iter
          (fun elapsed_s ->
             Printf.printf "%s scan_elapsed_s=%.3f\n%!" (scan_name job) elapsed_s)
          elapsed_s;
        match outcome with
        | Durable_outcome result ->
          print_store (scan_name job, scan_on_refusal job, result)
        | Lane_addon_outcome result ->
          print_lane_addon (scan_name job, scan_on_refusal job, result))
      (List.map (fun job () -> timed_scan ~base_path job) scans)
  in
  let outcomes =
    List.map2 (fun job result -> job, snd (outcome_of job result)) scans settled
  in
  let reports =
    List.filter_map
      (fun (job, outcome) ->
         match outcome with
         | Durable_outcome result -> Some (scan_name job, scan_on_refusal job, result)
         | Lane_addon_outcome _ -> None)
      outcomes
  in
  let lane_addon_reports =
    List.filter_map
      (fun (job, outcome) ->
         match outcome with
         | Lane_addon_outcome result -> Some (scan_name job, scan_on_refusal job, result)
         | Durable_outcome _ -> None)
      outcomes
  in
  let refused =
    List.fold_left
      (fun total (_, _, result) ->
         match result with
         | Ok (report : D.report) -> total + report.refused
         | Error _ -> total)
      0
      reports
    + List.fold_left
        (fun total (_, _, result) ->
           match result with
           | Ok (report : L.report) -> total + List.length report.refusals
           | Error _ -> total)
        0
        lane_addon_reports
  in
  let failed_scans =
    List.filter_map
      (fun (name, _, result) ->
         match result with
         | Error _ -> Some name
         | Ok _ -> None)
      reports
    @ List.filter_map
        (fun (name, _, result) ->
           match result with
           | Error _ -> Some name
           | Ok _ -> None)
        lane_addon_reports
  in
  let failed_scans =
    match report_unclassified_scope_entries base_path with
    | Ok () -> failed_scans
    | Error name -> failed_scans @ [ name ]
  in
  if failed_scans <> []
  then errorf "store scan failed: %s" (String.concat ", " failed_scans)
  else if refused = 0
  then Ok ()
  else
    let refused_stores =
      List.filter_map
        (fun (name, _, result) ->
           match result with
           | Ok (report : D.report) when report.refused > 0 ->
             Some (Printf.sprintf "%s=%d" name report.refused)
           | Ok _ | Error _ -> None)
        reports
      @ List.filter_map
          (fun (name, _, result) ->
             match result with
             | Ok (report : L.report) when report.refusals <> [] ->
               Some (Printf.sprintf "%s=%d" name (List.length report.refusals))
             | Ok _ | Error _ -> None)
          lane_addon_reports
    in
    errorf
      "%d stored row(s) the runtime about to serve them cannot read (%s)"
      refused
      (String.concat "; " refused_stores)
;;

let scan_jobs =
  let doc =
    "How many store scans read at once. 1 reads them one after another in this \
     process."
  in
  Arg.(value & opt int default_scan_jobs & info [ "jobs" ] ~docv:"N" ~doc)
;;

let validate_stores_cmd =
  let doc =
    "read every durable store this gate knows with the production decoders \
     and report unreadable rows, publications awaiting owner recovery and \
     the workspace entries the blob sweep scope does not classify"
  in
  Cmd.v
    (Cmd.info "validate-stores" ~doc)
    Term.(
      ret
        (const (fun base_path jobs ->
           cmdliner_result
             (if jobs < 1
              then errorf "--jobs must be at least 1, got %d" jobs
              else
                (* The scans read the workspace the server serves. The server
                   resolves its path with [Workspace_root] through symlinks,
                   and Exact proof links and slot observations name the store
                   root below it. *)
                match Workspace_root.resolve_current ~flag:(Some base_path) with
                | Error error -> errorf "%s" (Workspace_root.error_message error)
                | Ok workspace -> validate_stores ~jobs workspace.Workspace_root.root))
         $ base_path
         $ scan_jobs))
;;

(* The runtime.toml this BasePath's server reads, judged the way the raw save
   ([POST /api/v1/runtime/config/raw]) judges text before it writes and the way
   boot loads it. #39040 narrowed [\[skills\] resource-read-max-bytes] while the
   live file kept the old value, and the restarted server refused the whole
   Skill table: every Keeper ran without Skills for about five hours (#39311).

   The model catalog is checked first, as boot does. Then, in order, the first
   refusal wins:
   - the Keeper setting schema, which the save checks and which boot refuses to
     start on ([Server_runtime_bootstrap.apply_runtime_toml]);
   - [Runtime.validate_config_text], the rest of the save check. Its checks
     that compare the text with the file a save replaces find nothing here,
     because that file is this text;
   - the [\[fusion\]] table as every Fusion run loads it;
   - boot's runtime initialisation, refused when it would disable a runtime
     the catalog does not carry, leave a Keeper without its runtime, leave an
     exact-output slot out for a missing body deadline, the states /health
     reports as degraded, or go past an account, a step of an order, a job that
     is on or a media seat, or a service table nobody reads;
   - the tables that name models outside the orders. Boot runs such a file, but
     the Models screens neither show nor change what those tables say;
   - boot's exact-output registry step, without publishing.
   Initialisation fills this process's runtime state. The helper exits after
   its verdict, so nothing else reads that state. *)
let keeper_setting_errors (report : Keeper_runtime_config.validation_report) =
  List.filter_map
    (fun (issue : Keeper_runtime_config.validation_issue) ->
       match issue.severity with
       | Keeper_runtime_config.Error ->
         Some (Printf.sprintf "%s: %s" issue.key issue.detail)
       | Keeper_runtime_config.Warning -> None)
    report.issues
;;

let catalog_degradation_to_string (degradation : Runtime.startup_degradation) =
  let keepers =
    List.map
      (fun (assignment : Runtime.unavailable_runtime_assignment) ->
         Printf.sprintf
           "Keeper %s assigned to %s"
           assignment.Runtime.keeper_name
           assignment.runtime_id)
      degradation.Runtime.unavailable_assignments
  in
  Printf.sprintf
    "boot would disable %d runtime(s) the model catalog does not carry: %s; \
     Keepers left without their runtime: %s"
    (List.length degradation.disabled_runtime_ids)
    (String.concat
       ", "
       (List.map
          Runtime.missing_catalog_model_to_string
          degradation.report.Runtime.missing_models))
    (match keepers with
     | [] -> "none"
     | _ :: _ -> String.concat ", " keepers)
;;

let exact_slot_degradation_to_string (degradation : Runtime_config_error.exact_slot_degradation) =
  Printf.sprintf
    "boot would leave these exact-output slots out: %s%s"
    (String.concat
       "; "
       (List.map Runtime_config_error.exact_slot_body_deadline_gap_to_string degradation.Runtime_config_error.gaps))
    (match degradation.emptied_lane_ids with
     | [] -> ""
     | lane_ids -> "; lanes left with no slot: " ^ String.concat ", " lane_ids)
;;

(* The tables that name models outside the steps of an order. An account has
   such a table under its own name. *)
let tables_outside_orders toml =
  let open Runtime_toml_namespace in
  let rows path =
    try Option.value ~default:[] (Otoml.find_opt toml Otoml.get_table path) with
    | Otoml.Type_error (_ : string) -> []
  in
  [ key Models ]
  :: [ key Model_sets ]
  :: [ key Runtime; "lanes" ]
  :: List.map (fun (account, (_ : Otoml.t)) -> [ account ]) (rows [ key Providers ])
  |> List.filter (fun path -> not (List.is_empty (rows path)))
  |> List.map (fun path -> "[" ^ String.concat "." path ^ ".*]")
;;

let judge_runtime_config ~base_path path =
  let judged =
    try
      (* Boot builds the exact-output registry after it
         publishes its account access, and the registry takes the credentials
         of the runtime table only through that access (plan D4). This helper
         judges what boot would do, so it publishes the access of a host tool
         on the same BasePath first. Nothing is sent. *)
      let* () =
        Runtime_account_access.publish_host_tool ~base_path
          ~config_dir:(Env_config_core.masc_config_dir_opt ())
        |> Result.map_error (fun (first, rest) -> String.concat "; " (first :: rest))
      in
      let* observation =
        Runtime_model_catalog_boot.load_standalone_config_observation
          ~runtime_config_path:path
      in
      let source_text = observation.Runtime.source_text in
      let* _, skill_notices =
        Skill_source_config.parse_text_with_notices source_text
        |> Result.map_error
             (Skill_source_config.rejection_message ~config_path:path)
      in
      let* () =
        match skill_notices with
        | [] -> Ok ()
        | _ :: _ ->
          Error
            ("Skill settings ignored by this binary and refused by the next: "
             ^ Skill_source_config.notice_message ~config_path:path skill_notices)
      in
      let* report =
        Keeper_runtime_config.validate_source_text source_text
        |> Result.map_error (fun detail -> "runtime config parse failed: " ^ detail)
      in
      let* () =
        if Keeper_runtime_config.validation_report_is_valid report
        then Ok ()
        else
          Error
            ("Keeper setting refused: " ^ String.concat "; " (keeper_setting_errors report))
      in
      let* () = Runtime.validate_config_text ~runtime_config_path:path source_text in
      let* (_ : Fusion_policy.t) = Masc.Fusion_config_loader.load ~base_path in
      let* () =
        match Runtime.init_default_degraded_observation observation with
        | Error error -> Error (Runtime.strict_init_error_to_string error)
        | Ok (Runtime.Initialized_degraded degradation) ->
          Error (catalog_degradation_to_string degradation)
        | Ok Runtime.Initialized -> Ok ()
      in
      let* () =
        let degradation = Runtime.exact_slot_degradation () in
        match degradation.Runtime_config_error.gaps with
        | [] -> Ok ()
        | _ :: _ -> Error (exact_slot_degradation_to_string degradation)
      in
      let* () =
        match
          List.filter
            (fun (at_fault : Runtime_account_admission.at_fault) -> at_fault.called)
            (Runtime.accounts_passed_over ())
        with
        | [] -> Ok ()
        | _ :: _ as faults ->
          Error
            (Runtime_config_error.to_diagnostic_text
               ~config_path:path
               (Accounts_unusable (List.map Runtime_account_admission.by_provider_id faults)))
      in
      let* () =
        match Runtime.steps_passed_over () with
        | [] -> Ok ()
        | _ :: _ as refusals ->
          Error
            (Runtime_config_error.to_diagnostic_text ~config_path:path (Orders_refused refusals))
      in
      let* () =
        let* toml = Otoml.Parser.from_string_result source_text in
        match tables_outside_orders toml with
        | [] -> Ok ()
        | _ :: _ as tables ->
          Error
            (Printf.sprintf
               "it still names models in %s. This build runs such a file, but its Models \
                screens neither show nor change them. Write them as steps of \
                [runtime.orders.*], then install again."
               (String.concat ", " tables))
      in
      Server_runtime_bootstrap.check_exact_output_registry ();
      Ok ()
    with
    | Env_config_core.Config_error detail -> Error detail
  in
  match judged with
  | Error detail ->
    Printf.printf "runtime.toml refused path=%s: %s\n%!" path detail;
    errorf "runtime.toml is one this build refuses path=%s" path
  | Ok () ->
    Printf.printf "runtime.toml accepted path=%s\n%!" path;
    Ok ()
;;

(* The path is the one boot locks for this BasePath, read by
   [Runtime.config_path]'s rules. A relative BasePath is made absolute first:
   the resolver anchors a relative one at itself. *)
let validate_runtime_config base_path allow_empty_workspace =
  match Unix.realpath base_path with
  | exception Unix.Unix_error (error, _, _) ->
    errorf
      "workspace BasePath cannot be resolved base_path=%s: %s"
      base_path
      (Unix.error_message error)
  | base_path ->
    (* Readers still using ambient workspace resolution must see the canonical
       CLI root, just as they do after main_eio adopts its workspace. *)
    Adopted_workspace.adopt base_path;
    let resolution = Config_dir_resolver.resolve_for_base_path ~base_path in
    let config_root = resolution.config_root.path in
    let path = Filename.concat config_root Config_dir_resolver.runtime_toml_filename in
    let empty_workspace () =
      Printf.printf "runtime.toml absent path=%s empty_workspace=allowed\n%!" path;
      Ok ()
    in
    (* Boot's own config-root decision says whether it writes the file. *)
    let absent () =
      match Server_runtime_config_root_bootstrap.missing_runtime_toml_at_boot ~base_path with
      | Server_runtime_config_root_bootstrap.Written_at_boot ->
        Printf.printf "runtime.toml absent path=%s boot_writes_seed=yes\n%!" path;
        Ok ()
      | Server_runtime_config_root_bootstrap.Left_missing (_ : string)
        when allow_empty_workspace -> empty_workspace ()
      | Server_runtime_config_root_bootstrap.Left_missing reason ->
        errorf
          "runtime.toml is absent path=%s and boot does not write one (%s), so \
           the server would start with no model; wrong --base-path? \
           pass --allow-empty-workspace only for an intentional new \
           workspace"
          path
          reason
    in
    (match resolution.config_root.source with
     | Config_dir_resolver.Missing -> absent ()
     | Config_dir_resolver.Local_masc ->
       if Sys.file_exists path
       then judge_runtime_config ~base_path path
       else absent ())
;;

let allow_empty_workspace =
  let doc =
    "The workspace is intentionally new, so a runtime.toml that is absent, and \
     that boot would not write, passes instead of being refused."
  in
  Arg.(value & flag & info [ "allow-empty-workspace" ] ~doc)
;;

let validate_runtime_config_cmd =
  let doc =
    "judge the runtime.toml this BasePath's server reads with the raw save \
     check and with what boot does with it"
  in
  Cmd.v
    (Cmd.info "validate-runtime-config" ~doc)
    Term.(
      ret
        (const (fun base_path allow_empty_workspace ->
           cmdliner_result (validate_runtime_config base_path allow_empty_workspace))
         $ base_path
         $ allow_empty_workspace))
;;

(* The workspace masc would run against, found the way every masc command
   finds it ([Workspace_root]: --base-path, a current directory holding
   .masc/config, then the recorded default). A local install asks this
   before it checks runtime.toml, so the shell does not restate the order.
   Finding none is an answer, not a failure: [workspace=none], exit 0. *)
let resolve_workspace requested =
  match Workspace_root.resolve_current ~flag:requested with
  | Ok workspace ->
    Printf.printf
      "workspace=resolved\nroot=%s\nsource=%s\n%!"
      workspace.Workspace_root.root
      (Workspace_root.source_label workspace.Workspace_root.source)
  | Error (Workspace_root.No_workspace _ | Workspace_root.Unanchored _) ->
    Printf.printf "workspace=none\n%!"
;;

let requested_base_path =
  let doc =
    "Workspace named on the command line. Without it, the one masc itself \
     would use."
  in
  Arg.(value & opt (some string) None & info [ "base-path" ] ~docv:"PATH" ~doc)
;;

let resolve_workspace_cmd =
  let doc = "print the workspace masc would run against and where it came from" in
  Cmd.v
    (Cmd.info "resolve-workspace" ~doc)
    Term.(const resolve_workspace $ requested_base_path)
;;

(* A hard-cut field leaves rows no current decoder can read. [replay] refuses
   to compact while such a row is on disk and the row only leaves through
   compaction, so the store keeps it and its retention bound stops applying —
   #29277. Cutting the store is a deployment step because it drops rows, and
   the operator has to see how many before authorising it. *)
let run_registry_cuts =
  [ ( Masc.Exact_lane_run_registry.storage_filename
    , Masc.Exact_lane_run_registry.cut_replay_log )
  ; ( Masc.Verification_run_registry.storage_filename
    , Masc.Verification_run_registry.cut_replay_log )
  ; ( Masc.Goal_verification_run_registry.storage_filename
    , Masc.Goal_verification_run_registry.cut_replay_log )
  ; ( Masc.Keeper_check_run_record.storage_filename
    , Masc.Keeper_check_run_record.cut_replay_log )
  ]
;;

let scan_run_registries base_path ~execute =
  let masc_dir = Common.masc_dir_from_base_path ~base_path in
  List.map
    (fun (filename, cut) ->
       let report = cut ~execute (Filename.concat masc_dir filename) in
       Printf.printf
         "%s lines=%d unreadable=%d retained=%d whole_file=%b rewritten=%b\n%!"
         filename
         report.Run_registry_core.lines_read
         report.malformed_lines
         report.retained_entries
         report.reached_end
         report.rewritten;
       filename, report)
    run_registry_cuts
;;

let cut_run_registries_report ~execute reports =
  let dropped =
    List.fold_left
      (fun total (_, r) -> total + r.Run_registry_core.malformed_lines)
      0
      reports
  in
  (* A store whose last line is unterminated is left alone, which is what a
     crashed server leaves behind — exactly the state a deployment runs into.
     Reporting that as success would tell the deployment preflight the store
     was cleaned when it was not. *)
  let unfinished =
    List.filter (fun (_, r) -> not r.Run_registry_core.reached_end) reports
    |> List.map fst
  in
  if unfinished <> []
  then
    errorf
      "store(s) end in an unterminated line and were left alone: %s"
      (String.concat ", " unfinished)
  else if not execute
  then
    if dropped = 0
    then Ok ()
    else
      errorf
        "%d unreadable row(s) across the run registries; re-run with --execute \
         to cut them"
        dropped
  else (
    let uncut =
      List.filter
        (fun (_, r) ->
           r.Run_registry_core.malformed_lines > 0 && not r.rewritten)
        reports
      |> List.map fst
    in
    if uncut = []
    then Ok ()
    else
      errorf
        "store(s) still hold unreadable rows after the cut: %s"
        (String.concat ", " uncut))
;;

(* The rewrite replaces the inode and drops rows that are Running on disk, so
   it must not run under a live server. The lease is the same one
   [tool-blob-maintenance] takes for its own destructive pass. *)
let cut_run_registries base_path ~execute =
  let report () =
    cut_run_registries_report ~execute (scan_run_registries base_path ~execute)
  in
  if execute then with_base_path_lease base_path report else report ()
;;

let execute_cut =
  let doc = "Rewrite each store, dropping the rows no current decoder reads." in
  Arg.(value & flag & info [ "execute" ] ~doc)
;;

let cut_run_registries_cmd =
  let doc =
    "report run-registry rows the current decoders refuse; --execute rewrites \
     the stores without them (run with the server stopped)"
  in
  Cmd.v
    (Cmd.info "cut-run-registries" ~doc)
    Term.(
      ret
        (const (fun base_path execute ->
           cmdliner_result (cut_run_registries base_path ~execute))
         $ base_path
         $ execute_cut))
;;

let owner_pid =
  let doc = "Expected process ID of the current BasePath lease owner." in
  Arg.(required & opt (some int) None & info [ "owner-pid" ] ~docv:"PID" ~doc)
;;

let verify_lease_owner_cmd =
  let doc = "verify the exact process that owns the canonical BasePath lease" in
  Cmd.v
    (Cmd.info "verify-lease-owner" ~doc)
    Term.(
      ret
        (const
           (fun base_path owner_pid ->
              cmdliner_result (verify_base_path_lease_owner base_path owner_pid))
         $ base_path
         $ owner_pid))
;;

let next_executable =
  let doc = "Runtime executable that replaces the lease owner after preparation." in
  Arg.(required & opt (some string) None & info [ "next-executable" ] ~docv:"PATH" ~doc)
;;

let next_arguments =
  let doc = "One runtime argument. Repeat for every argument in order." in
  Arg.(value & opt_all string [] & info [ "next-argument" ] ~docv:"ARG" ~doc)
;;

let lease_handoff_cmd =
  let doc = "prepare a deployment under lease, then atomically exec the new runtime" in
  Cmd.v
    (Cmd.info "lease-handoff" ~doc)
    Term.(
      ret
        (const
           (fun base_path next_executable next_arguments command ->
              cmdliner_result
                (handoff_base_path_lease
                   base_path
                   next_executable
                   next_arguments
                   command))
         $ base_path
         $ next_executable
         $ next_arguments
         $ command))
;;

let () =
  let doc = "typed helpers for runtime deployment preflight" in
  exit
    (Cmd.eval
       (Cmd.group
          (Cmd.info "masc-deployment-preflight-helper" ~doc)
          [ durable_filenames_cmd
          ; lease_run_cmd
          ; lease_handoff_cmd
          ; tool_blob_maintenance_cmd
          ; vision_kept_maintenance_cmd
          ; media_reading_maintenance_cmd
          ; verify_lease_owner_cmd
          ; validate_current_meta_cmd
          ; validate_task_backlog_cmd
          ; build_commit_cmd
          ; validate_schedule_ledger_cmd
          ; validate_signals_cmd
          ; cut_run_registries_cmd
          ; validate_stores_cmd
          ; validate_runtime_config_cmd
          ; resolve_workspace_cmd
          ]))
;;
