type running =
  { swept : ((Lane_addon_retained_gc.report, string) result * float) Eio.Promise.or_exn
  ; awaited : bool Atomic.t  (* [finish] waits for the sweep. *)
  }

let start ~sw ~domain_mgr ~domains ~base_path =
  let lane_addons_root =
    Lane_addon_store.directory ~masc_dir:(Common.masc_dir_from_base_path ~base_path)
  in
  let awaited = Atomic.make false in
  let go_on () =
    if Atomic.get awaited then Startup_progress.beat ();
    if Shutdown.is_shutting_down_global () then Error "the server is stopping" else Ok ()
  in
  let sweep () =
    let started = Unix.gettimeofday () in
    let swept =
      Lane_addon_retained_gc.sweep_unreachable ~domains ~go_on ~lane_addons_root ()
    in
    swept, Unix.gettimeofday () -. started
  in
  (* On a domain of its own: the sweep blocks on the file system from its first
     line to its last. *)
  { swept = Eio.Fiber.fork_promise ~sw (fun () -> Eio.Domain_manager.run_raw domain_mgr sweep)
  ; awaited
  }
;;

let finish { swept; awaited } =
  Atomic.set awaited true;
  let asked = Unix.gettimeofday () in
  match Eio.Promise.await_exn swept with
  | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
  | exception exn ->
    Log.Server.warn "[Startup] lane evidence sweep raised: %s" (Printexc.to_string exn)
  | Error detail, (_ : float) ->
    Log.Server.warn "[Startup] lane evidence sweep stopped: %s" detail
  | Ok report, elapsed_s ->
    Log.Server.info
      "[Startup] lane evidence sweep: removed_files=%d removed_bytes=%Ld kept_files=%d just_written=%d elapsed_s=%.3f waited_s=%.3f"
      (report.Lane_addon_retained_gc.deleted_evidence_files + report.deleted_sequence_files)
      report.deleted_bytes
      report.kept_files
      report.protected_in_flight
      elapsed_s
      (Unix.gettimeofday () -. asked)
;;
