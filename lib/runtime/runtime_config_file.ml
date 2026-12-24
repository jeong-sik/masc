open Runtime_config_projection
open Runtime_schema
open Runtime_config_error
open Runtime_config_text
open Result.Syntax

let config_path () : string option =
  Config_dir_resolver.log_warnings ~context:"Runtime" ();
  let resolution = Config_dir_resolver.resolve () in
  match resolution.config_root.source with
  | Local_masc ->
      let path =
        Filename.concat resolution.config_root.path
          Config_dir_resolver.runtime_toml_filename
      in
      if Sys.file_exists path then Some path else None
  | Missing -> None
;;

(* The one spelling of "no runtime config path resolves". Two producers
   (this resolver and the assignment transaction below) and the dashboard
   route's 404 mapping share it; a consumer that needs to BRANCH on the
   condition asks [runtime_config_path_opt] instead of matching the
   sentence. *)
let runtime_config_path_missing_message = "runtime config path not found"

let runtime_config_path_opt ?runtime_config_path () =
  match runtime_config_path with
  | Some path -> Some path
  | None -> config_path ()
;;

let runtime_config_path_result ?runtime_config_path () =
  Option.to_result
    (runtime_config_path_opt ?runtime_config_path ())
    ~none:runtime_config_path_missing_message
;;

let load_file_result path =
  try Ok (Fs_compat.load_file path) with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn ->
    Error
      (Printf.sprintf
         "failed to read runtime config %s: %s"
         path
         (Printexc.to_string exn))
;;

type config_obs_file_stamp =
  { cofs_dev : int
  ; cofs_ino : int
  ; cofs_size : int
  ; cofs_mtime : float
  ; cofs_ctime : float
  ; cofs_perm : int
  ; cofs_uid : int
  ; cofs_gid : int
  }

let equal_config_obs_file_stamp a b =
  a.cofs_dev = b.cofs_dev
  && a.cofs_ino = b.cofs_ino
  && a.cofs_size = b.cofs_size
  && Float.equal a.cofs_mtime b.cofs_mtime
  && Float.equal a.cofs_ctime b.cofs_ctime
  && a.cofs_perm = b.cofs_perm
  && a.cofs_uid = b.cofs_uid
  && a.cofs_gid = b.cofs_gid
;;

let config_obs_lstat_regular path =
  match Unix.lstat path with
  | st ->
    (match st.Unix.st_kind with
     | Unix.S_REG ->
       Some
         { cofs_dev = st.Unix.st_dev
         ; cofs_ino = st.Unix.st_ino
         ; cofs_size = st.Unix.st_size
         ; cofs_mtime = st.Unix.st_mtime
         ; cofs_ctime = st.Unix.st_ctime
         ; cofs_perm = st.Unix.st_perm
         ; cofs_uid = st.Unix.st_uid
         ; cofs_gid = st.Unix.st_gid
         }
     | Unix.S_DIR | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK ->
       None)
  | exception Unix.Unix_error _ -> None
;;

let config_obs_stamp_is_settled ~now stamp =
  now -. stamp.cofs_mtime > 0.05 && now -. stamp.cofs_ctime > 0.05
;;

let config_observation_cache_max_entries = 32
let config_observation_cache_mu = Stdlib.Mutex.create ()
let config_observation_cache_forget_gen = Atomic.make 0

let config_observation_cache
    : (string, config_obs_file_stamp * Runtime_config_projection.config_observation) Hashtbl.t
  =
  Hashtbl.create 8
;;

let forget_config_observation_cache path =
  Stdlib.Mutex.protect config_observation_cache_mu (fun () ->
    Atomic.incr config_observation_cache_forget_gen;
    Hashtbl.remove config_observation_cache path)
;;

let load_config_observation ?runtime_config_path () =
  let* path = runtime_config_path_result ?runtime_config_path () in
  let now_before = Unix.gettimeofday () in
  let start_gen = Atomic.get config_observation_cache_forget_gen in
  let before = config_obs_lstat_regular path in
  let cached =
    match before with
    | Some stamp when config_obs_stamp_is_settled ~now:now_before stamp ->
      Stdlib.Mutex.protect config_observation_cache_mu (fun () ->
        match Hashtbl.find_opt config_observation_cache path with
        | Some (cached_stamp, obs) when equal_config_obs_file_stamp cached_stamp stamp ->
          Some obs
        | Some _ | None -> None)
    | Some _ | None -> None
  in
  match cached with
  | Some obs ->
    (match Eio_guard.execution_context () with
     | Eio_guard.Eio_fiber -> Eio.Fiber.check ()
     | Eio_guard.Non_eio -> ());
    Ok obs
  | None ->
    let* content = load_file_result path in
    let obs = config_observation ~path content in
    (match before, config_obs_lstat_regular path with
     | Some s1, Some s2
       when config_obs_stamp_is_settled ~now:now_before s1
            && equal_config_obs_file_stamp s1 s2
            && config_obs_stamp_is_settled ~now:(Unix.gettimeofday ()) s2 ->
       Stdlib.Mutex.protect config_observation_cache_mu (fun () ->
         if Atomic.get config_observation_cache_forget_gen = start_gen
         then (
           if
             Hashtbl.length config_observation_cache >= config_observation_cache_max_entries
             && not (Hashtbl.mem config_observation_cache path)
           then Hashtbl.clear config_observation_cache;
           Hashtbl.replace config_observation_cache path (s2, obs)))
     | (Some _ | None), (Some _ | None) -> ());
    Ok obs
;;

let runtime_parse_errors_to_string errs =
  errs
  |> List.map (fun (err : Runtime_toml.parse_error) ->
    Printf.sprintf "%s: %s" err.path err.message)
  |> String.concat "; "
;;

let runtime_config_commit_order = ref Int64.zero
let runtime_config_commit_order_mu = Stdlib.Mutex.create ()

let committed_receipt ~observation ~durability ~exact_output_registry =
  let order =
    (* Process-global publication order spans every runtime.toml authority.
       The file lock is path-scoped, so distinct config paths can commit on
       different domains and must synchronize this shared sequence here. *)
    Stdlib.Mutex.protect runtime_config_commit_order_mu (fun () ->
      runtime_config_commit_order := Int64.succ !runtime_config_commit_order;
      !runtime_config_commit_order)
  in
  { observation
  ; durability
  ; order = Config_commit_order order
  ; lock_warnings = []
  ; exact_output_registry
  }
;;

let with_runtime_config_lock_using observe path f =
  let lock_path = path ^ ".lock" in
  match observe ~lock_path f with
  | File_lock_eio.Lock_not_acquired error ->
    Error (File_lock_eio.durable_lock_error_to_string error)
  | File_lock_eio.Body_completed { value; release_error = None } ->
    Ok { value; warnings = [] }
  | File_lock_eio.Body_completed { value; release_error = Some error } ->
    Ok
      { value
      ; warnings =
          [ Config_lock_release_unconfirmed
              (File_lock_eio.durable_lock_error_to_string error)
          ]
      }
;;

let with_runtime_config_write_lock_using
    ?(require_resolved = Keeper_config_journal.require_resolved) observe path f =
  let* locked = with_runtime_config_lock_using observe path (fun () ->
    let* () = require_resolved ~runtime_config_path:path in
    Ok (f ())) in
  match locked.value with
  | Ok value -> Ok { value; warnings = locked.warnings }
  | Error detail ->
    let warnings = List.map (function Config_lock_release_unconfirmed warning -> warning)
      locked.warnings in
    Error (String.concat "; " (detail :: warnings))
;;

let with_runtime_config_write_lock path f =
  with_runtime_config_write_lock_using
    File_lock_eio.with_durable_lock_observed path f
;;

let attach_lock_warnings warnings receipt =
  { receipt with lock_warnings = receipt.lock_warnings @ warnings }
;;

let with_config_lock_observed ~runtime_config_path action =
  let* locked = with_runtime_config_write_lock runtime_config_path action in
  List.iter (function Config_lock_release_unconfirmed detail ->
    Log.Misc.warn "runtime activation lock release unconfirmed: %s" detail) locked.warnings;
  Ok locked
;;

let with_config_lock ~runtime_config_path action =
  let* locked = with_config_lock_observed ~runtime_config_path action in
  locked.value
;;

let with_manifest_config_lock ~runtime_config_path ~manifest_path action =
  match File_lock_eio.with_durable_lock_observed
          ~lock_path:(manifest_path ^ ".lock")
          (fun () -> with_config_lock ~runtime_config_path action) with
  | File_lock_eio.Lock_not_acquired error ->
    Error (File_lock_eio.durable_lock_error_to_string error)
  | File_lock_eio.Body_completed { value; release_error } ->
    Option.iter (fun error ->
      Log.Misc.warn "manifest activation lock release unconfirmed: %s"
        (File_lock_eio.durable_lock_error_to_string error)) release_error;
    value
;;

let assignment_state_of_config (config : Runtime_schema.config) keeper_name =
  match List.assoc_opt keeper_name config.keeper_assignments with
  | None -> Assignment_missing
  | Some runtime_id -> Assignment_present runtime_id
;;

let assignment_transaction_of_source ~path ~source_text ~keeper_name =
  let* (config : Runtime_schema.config) =
    Runtime_toml.parse_string source_text
    |> Result.map_error (fun errors ->
      Printf.sprintf
        "runtime config parse failed (%s): %s"
        path
        (runtime_parse_errors_to_string errors))
  in
  let observation = config_observation ~path source_text in
  Ok
    (Present_runtime_config
       { path
       ; source_text
       ; keeper_name
       ; orders = Runtime_schema.order_names config.orders
       ; revision =
           Runtime_config_present
             { source_revision = observation.source_revision
             ; assignment = assignment_state_of_config config keeper_name
             }
       })
;;

let with_keeper_assignment_transaction_using ~with_lock ?runtime_config_path
    ~keeper_name f =
  let keeper_name = String.trim keeper_name in
  if String.equal keeper_name ""
  then Error "keeper_name must not be empty"
  else if contains_newline keeper_name
  then Error "keeper_name must not contain newlines"
  else
    (* Ask the condition, not the sentence: the old arm matched the error
       string exactly, so rewording the message would have silently turned
       every benign missing-config read into a hard error. *)
    match runtime_config_path_opt ?runtime_config_path () with
    | None ->
      Ok { value = f (Missing_runtime_config { keeper_name }); warnings = [] }
    | Some path ->
      let* locked =
        with_lock path (fun () ->
          if not (Fs_compat.file_exists path)
          then Ok (f (Missing_runtime_config { keeper_name }))
          else
            let* source_text = load_file_result path in
            let* transaction =
              assignment_transaction_of_source ~path ~source_text ~keeper_name
            in
            Ok (f transaction))
      in
      let* value = locked.value in
      Ok { value; warnings = locked.warnings }
;;

let with_keeper_assignment_transaction ?runtime_config_path ~keeper_name f =
  with_keeper_assignment_transaction_using
    ~with_lock:with_runtime_config_write_lock
    ?runtime_config_path ~keeper_name f
;;

let keeper_assignment_revision = function
  | Missing_runtime_config _ -> Runtime_config_missing
  | Present_runtime_config transaction -> transaction.revision

let keeper_assignment_orders = function
  | Missing_runtime_config _ -> []
  | Present_runtime_config transaction -> transaction.orders

let keeper_assignment_transaction_path = function
  | Missing_runtime_config _ -> None
  | Present_runtime_config transaction -> Some transaction.path

(* A text writer refused the file or the key, and changed nothing. *)
let closed_edit result = Result.map_error Toml_line_editor.refusal_message result
