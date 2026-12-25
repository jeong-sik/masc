type running =
  { chosen : ((Lane_addon_retained_gc.chosen, string) result * float) Eio.Promise.or_exn
  ; awaited : bool Atomic.t  (* [finish] waits for the sweep. *)
  ; domains : int
  ; go_on : unit -> (unit, string) result
  ; on_own_domain : 'a. (unit -> 'a) -> 'a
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
  let choose () =
    let started = Unix.gettimeofday () in
    let chosen = Lane_addon_retained_gc.choose ~domains ~go_on ~lane_addons_root () in
    chosen, Unix.gettimeofday () -. started
  in
  (* The sweep blocks on the file system from its first line to its last. *)
  let on_own_domain work = Eio.Domain_manager.run_raw domain_mgr work in
  { chosen = Eio.Fiber.fork_promise ~sw (fun () -> on_own_domain choose)
  ; awaited
  ; domains
  ; go_on
  ; on_own_domain
  }
;;

let finish { chosen; awaited; domains; go_on; on_own_domain } =
  Atomic.set awaited true;
  let asked = Unix.gettimeofday () in
  let swept () =
    let chosen, chose_s = Eio.Promise.await_exn chosen in
    let deleting = Unix.gettimeofday () in
    let swept =
      Result.bind chosen (fun chosen ->
        on_own_domain (fun () -> Lane_addon_retained_gc.delete ~domains ~go_on chosen))
    in
    swept, chose_s +. (Unix.gettimeofday () -. deleting)
  in
  match swept () with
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
