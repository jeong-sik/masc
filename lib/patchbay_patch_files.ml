(* Shared with operator saves and deletes: issuance can only add a
   storage header to a document that is still current under this lock. *)
let with_lock ~config_root (f : unit -> 'a) : ('a, string) result =
  let lock_path =
    File_lock_eio.lock_file_path (Patchbay_toml.patches_dir ~config_root)
  in
  match File_lock_eio.with_durable_lock_observed ~lock_path f with
  | File_lock_eio.Lock_not_acquired err ->
      Error (File_lock_eio.durable_lock_error_to_string err)
  | File_lock_eio.Body_completed { value; release_error } ->
      (match release_error with
      | None -> ()
      | Some err ->
          Log.Keeper.warn
            "patchbay_patch_files: patches lock release warning lock=%s: %s"
            lock_path (File_lock_eio.durable_lock_error_to_string err));
      Ok value
;;

let register_mentions ~config_root patch =
  match with_lock ~config_root (fun () ->
    Patchbay_toml.register_mentions_locked ~config_root patch)
  with
  | Ok result -> result
  | Error detail ->
    Log.Keeper.warn "Slack mention registration lock failed: %s" detail;
    Error Patchbay_toml.Storage_unavailable
;;
