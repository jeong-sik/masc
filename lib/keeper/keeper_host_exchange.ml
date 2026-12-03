type t = { root : string; keeper : string; directory : string }
type entry = { name : string; bytes : int; sha256 : string }
type error = Invalid_name | Unavailable | Unsupported_file | Too_large | Different_file

let ( let* ) = Result.bind
let host_directory t = t.directory
let valid_leaf name =
  Fs_compat.is_capability_leaf name && String.is_valid_utf_8 name
  && String.for_all (fun c -> Char.code c >= 32 && c <> '\127' && c <> '\\') name
  && not (Fs_compat.is_unpublished_write_name name)

let error_message = function
  | Invalid_name -> "Choose a single file name in this Keeper's exchange folder."
  | Unavailable -> "This Keeper's private exchange folder is unavailable. Check its owner and permissions on the host."
  | Unsupported_file -> "The requested exchange file must be a regular file owned by the host service, with one link."
  | Too_large -> "This file exceeds the configured Keeper file transfer size."
  | Different_file -> "Another file has this name in from-keeper. Choose another name or move it on the host."

let private_directory path =
  (try Unix.mkdir path 0o700 with Unix.Unix_error (Unix.EEXIST, _, _) -> ());
  let st = Unix.lstat path in
  st.st_kind = Unix.S_DIR && st.st_uid = Unix.geteuid () && st.st_perm land 0o077 = 0

let prepare ~base_path ~keeper =
  if Result.is_error (Keeper_id.Keeper_name.of_string keeper) then Error Invalid_name else
  Systhread_host.run ~label:__FUNCTION__ @@ fun () ->
  try
  let base_path = Unix.realpath base_path in
  let root = Common.masc_dir_from_base_path ~base_path in
  let rooms = Filename.concat root "keeper-exchange" in
  let directory = Filename.concat rooms keeper in
    let root_stat = Unix.lstat root in
    if root_stat.st_kind = Unix.S_DIR && root_stat.st_uid = Unix.geteuid ()
       && root_stat.st_perm land 0o022 = 0
       && List.for_all private_directory
            [rooms; directory; Filename.concat directory "to-keeper"; Filename.concat directory "from-keeper"]
    then Ok {root; keeper; directory} else Error Unavailable
  with Unix.Unix_error _ -> Error Unavailable

let entry name content =
  { name; bytes = String.length content; sha256 = Agent_core_sha256.(to_hex (digest_string content)) }

let inspect_at root name f =
  let* path = Fs_compat.owned_relative_path [name] |> Result.map_error (fun _ -> Invalid_name) in
  Fs_compat.with_owned_inventory_regular_file ~owner_uid:(Unix.geteuid ()) root path f
  |> Result.map_error (fun _ -> Unsupported_file)

let read_at root name max_bytes =
  let* read = inspect_at root name (fun ~file ~parent:_ ~stat ->
        if stat.Unix.st_size > max_bytes then Error Too_large else
        let channel = Unix.in_channel_of_descr (Unix.dup ~cloexec:true file) in
        Fun.protect ~finally:(fun () -> close_in_noerr channel) (fun () ->
          try Ok (really_input_string channel stat.st_size) with End_of_file -> Error Unavailable)) in
  read

let with_inbox t f =
  Systhread_host.run ~label:__FUNCTION__ @@ fun () ->
  let path = Filename.concat t.directory "to-keeper" in
  (* Acquire the directory below its private owner without following links.
     The callback settles before the directory's identity is validated again. *)
  match Fs_compat.with_owned_inventory_root t.root (fun root ->
    Fs_compat.with_owned_directory_inventory_if_present ~owner_uid:(Unix.geteuid ())
      ~inventory_root:root ~sync_directory:ignore path f) with
  | Ok (Some result) -> result
  | Ok None | Error _ -> Error Unavailable

let receive t ~name ~max_bytes =
  if not (valid_leaf name) then Error Invalid_name
  else with_inbox t (fun root _ -> read_at root name max_bytes)

let incoming t ~max_bytes =
  with_inbox t @@ fun root names ->
  let rows, skipped = List.fold_left (fun (rows, skipped) name ->
    if not (valid_leaf name) then rows, skipped else
    match inspect_at root name (fun ~file:_ ~parent:_ ~stat -> stat.Unix.st_size) with
    | Ok bytes when bytes <= max_bytes -> (name, bytes) :: rows, skipped
    | Ok _ | Error _ -> rows, name :: skipped) ([], []) names in
  Ok (List.rev rows, List.rev skipped)

let with_private_child parent name use =
  let path = Eio.Path.(parent / name) in
  let before = Eio.Path.stat ~follow:false path in
  if before.kind <> `Directory || before.uid <> Int64.of_int (Unix.geteuid ()) || before.perm land 0o077 <> 0
  then Error Unavailable else
  Eio.Path.with_open_dir path @@ fun child ->
  let held = Eio.Path.stat ~follow:true child in
  if held.dev <> before.dev || held.ino <> before.ino then Error Unavailable else use child

let send t ~name ~content =
  if not (valid_leaf name) then Error Invalid_name else
  match Fs_compat.get_fs_opt () with
  | None -> Error Unavailable
  | Some fs ->
    try
      Eio.Path.with_open_dir Eio.Path.(fs / t.root) @@ fun state ->
      with_private_child state "keeper-exchange" @@ fun exchange ->
      with_private_child exchange t.keeper @@ fun room ->
      with_private_child room "from-keeper" @@ fun outbox ->
      let held = Eio.Path.stat ~follow:true outbox in
      let directory = Filename.concat t.directory "from-keeper" in
      let* target = Fs_compat.capability_publication_target ~allowed_root_path:directory
          ~allowed_root_device:held.dev ~allowed_root_inode:held.ino ~parent_components:[]
          ~target_leaf:name ~permissions:0o600 |> Result.map_error (fun _ -> Unavailable) in
      Eio.Switch.run @@ fun sw ->
      let* registry = Fs_compat.Publication_recovery.open_registry ~sw ~fs ~registry_root:room
          |> Result.map_error (fun _ -> Unavailable) in
      let publish recovery = Fs_compat.create_capability_file_exclusive ~recovery ~parent:outbox ~target content in
      let* result = Fs_compat.Publication_recovery.with_lane ~registry ~owner:"exchange" publish
          |> Result.map_error (fun _ -> Unavailable) in
      match result with
      | Lane_released (Ok ()) -> Ok (entry name content)
      | Lane_release_failed _ -> Error Unavailable
      | Lane_released (Error _) ->
        (* No-replace publication can race a previous send or the host. Only
           the same complete file is evidence that this transfer succeeded. *)
        Systhread_host.run ~label:__FUNCTION__ @@ fun () ->
        match Fs_compat.with_owned_inventory_root t.root (fun root ->
          Fs_compat.with_owned_directory_inventory_if_present ~owner_uid:(Unix.geteuid ())
            ~inventory_root:root ~sync_directory:ignore directory (fun root _ ->
              read_at root name (String.length content))) with
        | Ok (Some (Ok existing)) when String.equal existing content -> Ok (entry name content)
        | Ok (Some (Ok _ | Error Too_large)) -> Error Different_file
        | Ok (Some (Error (Invalid_name | Unavailable | Unsupported_file | Different_file)))
        | Ok None | Error _ -> Error Unavailable
    with Eio.Io _ -> Error Unavailable
