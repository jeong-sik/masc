(* The verdict issuer holds a Keeper's intake here. A read under it must
   finish without a job of the shared pool: a single worker that waited for
   that intake would never take the job. *)
let read config f =
  match config.Workspace_utils_backend_setup.backend with
  | FileSystem _ -> Eio_guard.run_in_systhread ~label:"verdict-source" f
  | Memory _ ->
    (* Backend.Memory owns an Eio mutex. Run the decode job on the
       current fiber, including nested large JSON parsing. The binding
       ends before we commit or notify. *)
    Executor_pool_ref.with_worker_context f

let under_lock config f =
  match Workspace_utils_ops.with_file_lock_r config
          (Workspace_backlog.backlog_lock_path config) f with
  | Ok result -> result
  | Error error -> Error (Masc_domain.masc_error_to_string error)

(* A Memory writer may hold this mutex while waiting for a decode on
   the shared worker. Never wait for it while holding Keeper intake.
   A file lease is waited for in its line ([Workspace_lease_line]). The turns
   before this one wait for no intake, and no job of the shared pool waits
   for an intake or a lease ([Keeper_event_queue_recovery]), so they go on.
   A turn ends anyway once its lease has run out, and a commit is fenced. *)
let enter_for_publication config f =
  match config.Workspace_utils_backend_setup.backend with
  | FileSystem _ -> under_lock config f
  | Memory _ ->
    Eio_guard.check_if_ready ();
    match Workspace_utils_ops.try_with_file_lock config
            (Workspace_backlog.backlog_lock_path config) f with
    | Lock_acquired result -> result
    | Lock_contended -> Error "task backlog is busy during verdict delivery"
    | Lock_unavailable detail -> Error detail

let publish config ~inspect ~commit =
  let open Result.Syntax in
  enter_for_publication config (fun () ->
    Workspace_utils_ops.commit_under_held_lease config
      (Workspace_backlog.backlog_lock_path config)
      (fun () ->
        let* checked = read config inspect in
        commit checked)
    |> function
    | Ok result -> result
    | Error refusal ->
      Error (Workspace_utils_ops.lease_commit_refusal_to_string refusal))
