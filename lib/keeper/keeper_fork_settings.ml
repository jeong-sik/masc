module Policy = Keeper_fork_policy

type current = { sha256 : string; policy : Policy.t }

type read_error =
  | Unreadable of { sha256 : string; detail : string }
  | Read_failed of string

type saved =
  { after_sha256 : string; changed : bool; snapshot : string option; policy : Policy.t }

type save_error =
  | Stale of { sha256 : string }
  | Unreadable_file of string
  | Rejected of string
  | Store_failed of string

let ( let* ) = Result.bind
let sha256_hex text = Agent_core_sha256.(digest_string text |> to_hex)

let io_error = function
  | Sys_error detail -> Some detail
  | Unix.Unix_error (error, operation, _) -> Some (operation ^ ": " ^ Unix.error_message error)
  | _ -> None
;;

let attempt f =
  match f () with
  | value -> Ok value
  | exception exn ->
    (match io_error exn with Some detail -> Error detail | None -> raise exn)
;;

let read_text path = attempt (fun () -> Fs_compat.load_file_opt path)

let read ~base_path =
  match read_text (Policy.path ~base_path) with
  | Error detail -> Error (Read_failed detail)
  | Ok on_disk ->
    let text = Option.value on_disk ~default:"" in
    let sha256 = sha256_hex text in
    (match Policy.parse text with
     | Ok policy -> Ok { sha256; policy }
     | Error detail -> Error (Unreadable { sha256; detail }))
;;

(* Entries are checked when they are built. Reading the rendered file back
   proves the TOML printer quoted every key and string, so a channel id cannot
   open a table of its own, and a string it cannot write turns off no one's
   forks: one unreadable file would stop every Keeper's. *)
let render_checked next =
  let text = Policy.render next in
  match Policy.parse text with
  | Ok read_back when Policy.equal read_back next -> Ok text
  | Ok _ -> Error (Rejected "the settings do not read back as written")
  | Error detail -> Error (Rejected detail)
;;

(* The same short hash the config patch snapshots use. *)
let snapshot_sha_length = 12

(* A failure after the rename leaves the new file in place: the save
   happened, so it is reported as one and only logged. *)
let replace path text =
  let* () = attempt (fun () -> Fs_compat.mkdir_p (Filename.dirname path)) in
  match Fs_compat.save_file_atomic_staged path text with
  | Ok () -> Ok ()
  | Error ({ stage = Before_rename; _ } as failure) ->
    Error (Fs_compat.atomic_replace_failure_to_string failure)
  | Error ({ stage = After_rename; _ } as failure) ->
    Log.Keeper.warn "%s replaced, parent directory sync unconfirmed: %s" path
      (Fs_compat.atomic_replace_failure_to_string failure);
    Ok ()
;;

let back_up ~base_path ~now ~sha256 previous =
  let id = Printf.sprintf "keeper-forks-%.0f-%s" now (String.sub sha256 0 snapshot_sha_length) in
  let copy = Filename.concat (Config_dir_resolver.config_snapshots_dir ~base_path) (id ^ ".toml") in
  replace copy previous
  |> Result.map (fun () -> id)
  |> Result.map_error (fun detail -> Store_failed ("snapshot: " ^ detail))
;;

let save_locked ~base_path ~now ~keeper ~expected_sha256 row =
  let path = Policy.path ~base_path in
  let* on_disk = read_text path |> Result.map_error (fun detail -> Store_failed detail) in
  let text = Option.value on_disk ~default:"" in
  let sha256 = sha256_hex text in
  if not (String.equal sha256 expected_sha256) then Error (Stale { sha256 })
  else
    let* policy = Policy.parse text |> Result.map_error (fun detail -> Unreadable_file detail) in
    let next = Policy.set_entry policy ~keeper row in
    let* after = render_checked next in
    if Policy.equal next policy then Ok { after_sha256 = sha256; changed = false; snapshot = None; policy }
    else
      let* snapshot =
        match on_disk with
        | None -> Ok None
        | Some previous -> back_up ~base_path ~now ~sha256 previous |> Result.map Option.some in
      let* () = replace path after |> Result.map_error (fun detail -> Store_failed detail) in
      Ok { after_sha256 = sha256_hex after; changed = true; snapshot; policy = next }
;;

let save ~base_path ~now ~keeper ~expected_sha256 row =
  let lock_path = Config_dir_resolver.config_patch_lock_path ~base_path in
  match attempt (fun () -> Fs_compat.mkdir_p (Filename.dirname lock_path)) with
  | Error detail -> Error (Store_failed detail)
  | Ok () ->
    (match
       File_lock_eio.with_durable_lock_observed ~lock_path (fun () ->
         save_locked ~base_path ~now ~keeper ~expected_sha256 row)
     with
     | File_lock_eio.Lock_not_acquired error ->
       Error (Store_failed (File_lock_eio.durable_lock_error_to_string error))
     | File_lock_eio.Body_completed { value; release_error } ->
       Option.iter (fun error ->
           Log.Keeper.warn ~keeper_name:(Keeper_id.Keeper_name.to_string keeper)
             "fork settings lock release unconfirmed: %s"
             (File_lock_eio.durable_lock_error_to_string error))
         release_error;
       value)
;;
