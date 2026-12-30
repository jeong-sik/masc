type t = { root : string; keeper : string; directory : string }
type entry = { name : string; bytes : int; sha256 : string }
type error =
  | Invalid_name
  | Unavailable
  | Unsupported_file
  | Too_large
  | Different_file
  | Publication_incomplete
  | Publication_uncertain
  | Storage_error of Keeper_storage.error

type location =
  | Private
  | Shared of { storage : string; directory : string list }

type folder =
  | Exchange of t
  | Storage of { binding : Keeper_storage.binding; directory : string list }

type listing =
  { files : (string * int) list
  ; directories : string list
  ; unavailable : string list
  }

open Result.Syntax
let host_directory t = t.directory
let valid_component name =
  Fs_compat.is_capability_leaf name && String.is_valid_utf_8 name
  && String.for_all (fun c -> Char.code c >= 32 && c <> '\127' && c <> '\\') name

let valid_leaf name = valid_component name && not (Fs_compat.is_unpublished_write_name name)

(* Git starts the programs that the settings of a repository name. A file
   [.git] leads git to the settings of another folder, and a file [HEAD] makes
   its own folder a repository. A volume may ignore letter case, and HFS+ also
   ignores the invisible letters below, as git does when it checks a name. *)
let steers_git name =
  let visible = Buffer.create (String.length name) in
  let rec read index =
    if index < String.length name
    then (
      let decoded = String.get_utf_8_uchar name index in
      let letter = Uchar.utf_decode_uchar decoded in
      (match Uchar.to_int letter with
       | 0x200C | 0x200D | 0x200E | 0x200F | 0x202A | 0x202B | 0x202C | 0x202D | 0x202E
       | 0x206A | 0x206B | 0x206C | 0x206D | 0x206E | 0x206F | 0xFEFF -> ()
       | _ -> Buffer.add_utf_8_uchar visible letter);
      read (index + Uchar.utf_decode_length decoded))
  in
  read 0;
  match String.lowercase_ascii (Buffer.contents visible) with
  | ".git" | "head" -> true
  | _ -> false

let is_repository dir =
  match Eio.Path.kind ~follow:false Eio.Path.(dir / "HEAD") with
  | `Regular_file | `Symbolic_link | `Unknown -> true
  | `Not_found | `Directory | `Fifo | `Socket | `Character_special | `Block_device -> false

let error_code = function
  | Storage_error Keeper_storage.Denied -> "not_allowed"
  | Storage_error (Invalid_name | Invalid_grants | Invalid_config | Registry_unavailable
                  | Change_unconfirmed | Registration_changed | Keeper_changed | Folder_unavailable)
  | Unavailable | Unsupported_file -> "unavailable"
  | Invalid_name -> "invalid_name"
  | Different_file -> "different_file"
  | Too_large -> "too_large"
  | Publication_incomplete -> "publication_incomplete"
  | Publication_uncertain -> "publication_uncertain"
;;

let error_message = function
  | Invalid_name ->
      "Choose one file name. Use directory for a shared subfolder. A file named .git or HEAD \
       cannot be written, nor any file in a folder where git keeps a repository, such as project/.git."
  | Unavailable -> "The host folder is unavailable. Check its owner and permissions on the host."
  | Unsupported_file ->
      "The file is missing or unsupported. Check the folder and file name. \
       Local exchange files must be regular files owned by the host service with one link."
  | Too_large -> "This file exceeds the configured Keeper file transfer size."
  | Different_file -> "Another file has this name in the destination. Choose another name or move it on the host."
  | Publication_incomplete -> "The host file was created, but sync or cleanup failed. Check the file on the host."
  | Publication_uncertain -> "The host file may have been written. Check its location and contents before retrying."
  | Storage_error reason -> Keeper_storage.error_message reason

let private_directory path =
  (try Unix.mkdir path 0o700 with Unix.Unix_error (Unix.EEXIST, _, _) -> ());
  let st = Unix.lstat path in
  st.st_kind = Unix.S_DIR && st.st_uid = Unix.geteuid () && st.st_perm land 0o077 = 0

let dirname = Masc_entry.(name Keeper_exchange)

let prepare ~base_path ~keeper =
  if Result.is_error (Keeper_id.Keeper_name.of_string keeper) then Error Invalid_name else
  Systhread_host.run ~label:__FUNCTION__ @@ fun () ->
  try
  let base_path = Unix.realpath base_path in
  let root = Common.masc_dir_from_base_path ~base_path in
  let rooms = Filename.concat root dirname in
  let directory = Filename.concat rooms keeper in
    let root_stat = Unix.lstat root in
    if root_stat.st_kind = Unix.S_DIR && root_stat.st_uid = Unix.geteuid ()
       && root_stat.st_perm land 0o022 = 0
       && List.for_all private_directory
            [rooms; directory; Filename.concat directory "to-keeper"; Filename.concat directory "from-keeper"]
    then Ok {root; keeper; directory} else Error Unavailable
  with Unix.Unix_error _ -> Error Unavailable

let select_shared ~directory ~access resolve =
  if not (List.for_all valid_leaf directory) then Error Invalid_name else
  let* (binding : Keeper_storage.binding) =
    resolve () |> Result.map_error (fun reason -> Storage_error reason)
  in
  match access, binding.access with
  | Keeper_storage.Read_write, Read -> Error (Storage_error Denied)
  | Read, (Read | Read_write) | Read_write, Read_write -> Ok (Storage {binding; directory})

let select ~base_path ~keeper ~uid ~access = function
  | Private -> prepare ~base_path ~keeper |> Result.map (fun t -> Exchange t)
  | Shared {storage; directory} ->
      select_shared ~directory ~access (fun () ->
        Keeper_storage.resolve ~base_path ~keeper ~uid ~name:storage)

let select_lane ~base_path ~lane ~storage ~directory ~access =
  select_shared ~directory ~access (fun () ->
    Keeper_storage.resolve_lane ~base_path ~lane ~name:storage)

let entry name content =
  { name; bytes = String.length content; sha256 = Agent_core_sha256.hex content }

let inspect_at root components f =
  let* path = Fs_compat.owned_relative_path components |> Result.map_error (fun _ -> Invalid_name) in
  Fs_compat.with_owned_inventory_regular_file ~owner_uid:(Unix.geteuid ()) root path f
  |> Result.map_error (fun _ -> Unsupported_file)

let read_at root components max_bytes =
  let* read = inspect_at root components (fun ~file ~parent:_ ~stat ->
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

let error_of_s3_transfer = function
  | Keeper_s3_client.Not_found -> Unsupported_file
  | Keeper_s3_client.Too_large -> Too_large
  | Keeper_s3_client.Different_file -> Different_file
  | Keeper_s3_client.Publication_uncertain -> Publication_uncertain
  | Keeper_s3_client.Unavailable -> Unavailable
;;

let read_local_shared ~directory ~stat components max_bytes =
  Systhread_host.run ~label:__FUNCTION__ @@ fun () ->
  match Fs_compat.with_owned_inventory_root directory (fun root ->
    let held = Fs_compat.owned_inventory_root_stat root in
    if held.st_dev <> stat.Unix.st_dev || held.st_ino <> stat.Unix.st_ino
       || not (String.equal (Fs_compat.owned_inventory_root_path root) directory)
    then Ok (Error Unavailable)
    else Ok (read_at root components max_bytes)) with
  | Ok result -> result
  | Error _ -> Error Unavailable

let receive folder ~name ~max_bytes =
  if not (valid_leaf name) then Error Invalid_name else
  match folder with
  | Exchange t -> with_inbox t (fun root _ -> read_at root [name] max_bytes)
  | Storage {binding; directory} ->
      (match binding.target with
       | Keeper_storage.Local_target { directory = root_dir; stat } ->
           read_local_shared ~directory:root_dir ~stat (directory @ [name]) max_bytes
       | Keeper_storage.S3_target { config; credentials } ->
           Keeper_s3_client.get_object ~config ~credentials ~directory ~name ~max_bytes ()
           |> Result.map_error error_of_s3_transfer)

let private_incoming t ~max_bytes =
  with_inbox t @@ fun root names ->
  let rows, skipped = List.fold_left (fun (rows, skipped) name ->
    if not (valid_leaf name) then rows, skipped else
    match inspect_at root [name] (fun ~file:_ ~parent:_ ~stat -> stat.Unix.st_size) with
    | Ok bytes when bytes <= max_bytes -> (name, bytes) :: rows, skipped
    | Ok _ | Error _ -> rows, name :: skipped) ([], []) names in
  Ok {files = List.rev rows; directories = []; unavailable = List.rev skipped}

let with_private_child parent name use =
  let path = Eio.Path.(parent / name) in
  let before = Eio.Path.stat ~follow:false path in
  let matches (st : Eio.File.Stat.t) =
    st.dev = before.dev && st.ino = before.ino && st.kind = `Directory
    && st.uid = Int64.of_int (Unix.geteuid ()) && st.perm land 0o077 = 0
  in
  if not (matches before) then Error Unavailable else
  Eio.Path.with_open_dir path @@ fun child ->
  let held = Eio.Path.stat ~follow:true child in
  let attached () =
    match Eio.Path.stat ~follow:false path with
    | current -> matches current
    | exception Eio.Io _ -> false
  in
  if not (matches held) then Error Unavailable else use child attached

let owned_directory (st : Eio.File.Stat.t) =
  st.kind = `Directory && st.uid = Int64.of_int (Unix.geteuid ()) && st.perm land 0o022 = 0

(* Open one directory at a time. Compare each held capability with the
   no-follow observation, including the registration at the root. A write stays
   out of every folder in which git keeps a repository. *)
let with_shared_dir ~access ~root_dir ~stat directory ~detached use =
  match Fs_compat.get_fs_opt () with
  | None -> Error Unavailable
  | Some fs ->
      try
        let rec descend path dev ino rest =
          let attached () =
            match Eio.Path.stat ~follow:false path with
            | st -> owned_directory st && st.dev = dev && st.ino = ino
            | exception Eio.Io _ -> false
          in
          if not (attached ()) then Error Unavailable else
          Eio.Path.with_open_dir path @@ fun dir ->
          let held = Eio.Path.stat ~follow:true dir in
          if not (owned_directory held && held.dev = dev && held.ino = ino)
          then Error Unavailable else
          let* () = match access with
            | Keeper_storage.Read_write when is_repository dir -> Error Invalid_name
            | Read_write | Read -> Ok ()
          in
          let* result = match rest with
            | [] -> use fs dir held
            | name :: tail ->
                let child = Eio.Path.(dir / name) in
                let next = Eio.Path.stat ~follow:false child in
                descend child next.dev next.ino tail
          in
          if attached () then Ok result else Error detached
        in
        descend Eio.Path.(fs / root_dir)
          (Int64.of_int stat.Unix.st_dev) (Int64.of_int stat.Unix.st_ino) directory
      with Eio.Io _ -> Error Unavailable

(* Directory browsing must not open every file. On a sync drive even a
   read-only open may start downloading a file that is only online. *)
let shared_incoming (binding : Keeper_storage.binding) directory ~max_bytes =
  match binding.target with
  | Keeper_storage.Local_target { directory = root_dir; stat } ->
      with_shared_dir ~access:Read ~root_dir ~stat directory ~detached:Unavailable @@ fun _ dir _ ->
      let classify name acc =
        if not (valid_leaf name) then acc else
        let skip () = {acc with unavailable = name :: acc.unavailable} in
        match Eio.Path.stat ~follow:false Eio.Path.(dir / name) with
        | stat when owned_directory stat ->
            {acc with directories = name :: acc.directories}
        | stat when stat.kind = `Regular_file && stat.nlink = 1L
                    && stat.uid = Int64.of_int (Unix.geteuid ()) && stat.perm land 0o022 = 0
                    && Optint.Int63.compare stat.size (Optint.Int63.of_int max_bytes) <= 0 ->
            {acc with files = (name, Optint.Int63.to_int stat.size) :: acc.files}
        | _ | exception Eio.Io _ -> skip ()
      in
      Ok (List.fold_right classify (Eio.Path.read_dir dir)
            {files = []; directories = []; unavailable = []})
  | Keeper_storage.S3_target { config; credentials } ->
      let* res =
        Keeper_s3_client.list_directory ~config ~credentials ~directory ~max_bytes ~valid_leaf ()
        |> Result.map_error error_of_s3_transfer
      in
      Ok { files = res.files; directories = res.directories; unavailable = res.unavailable }

let incoming folder ~max_bytes =
  match folder with
  | Exchange t -> private_incoming t ~max_bytes
  | Storage {binding; directory} -> shared_incoming binding directory ~max_bytes

let reconcile ~name ~content ~existing (failure : Fs_compat.capability_write_error) =
  let open Fs_compat in
  match failure.target_effect with
  | Target_created | Target_replaced -> Error Publication_incomplete
  | Target_state_unknown -> Error Publication_uncertain
  | Target_unchanged ->
      let conflict = match failure.primary_failure with
        | Write_primary_failure reason -> reason.cause = Target_already_exists
        | Recovery_primary_failure _ | Recovery_access_primary_failure _ -> false
      in
      if not conflict || failure.cleanup_failures <> [] then Error Unavailable else
      (* Only a clean no-replace conflict can be an identical retry. *)
      match existing () with
      | Ok data when String.equal data content -> Ok (entry name content)
      | Ok _ | Error Too_large -> Error Different_file
      | Error ((Invalid_name | Unavailable | Unsupported_file | Different_file
               | Publication_incomplete | Publication_uncertain | Storage_error _) as reason) ->
          Error reason

let publish ~fs ~registry_root ~attached ~with_outbox ~root ~dev ~ino ~components ~name ~content ~existing =
  let module Recovery = Fs_compat.Publication_recovery in
  let* target = Fs_compat.capability_publication_target ~allowed_root_path:root
      ~allowed_root_device:dev ~allowed_root_inode:ino ~parent_components:components
      ~target_leaf:name ~permissions:0o600 |> Result.map_error (fun _ -> Unavailable) in
  (* Each open checks the same owner's recovery records. Keep the next
     check out of an active write through lane release. All local drives
     registered in one workspace share this wait. Each private room has
     its own registry. The parent lock covers aliases across registries. *)
  let held = Eio.Path.stat ~follow:true registry_root in
  let key = Filename.concat Filename.dir_sep
      (Printf.sprintf "keeper-exchange-recovery:%Ld:%Ld" held.dev held.ino) in
  File_lock_eio.with_mutex_canonical key @@ fun () ->
  if not (attached ()) then Error Unavailable else
  Eio.Switch.run @@ fun sw ->
  let* registry = Recovery.open_registry ~sw ~fs ~registry_root
      |> Result.map_error (fun error ->
        Log.Keeper.warn "exchange recovery registry unavailable: %s" (Recovery.safe_registry_error error);
        Unavailable) in
  let write recovery =
    with_outbox @@ fun parent ->
    if not (attached ()) then Error Unavailable else
    match Fs_compat.create_capability_file_exclusive ~recovery ~parent ~target content with
    | Ok () -> Ok (entry name content)
    | Error failure -> reconcile ~name ~content ~existing failure
  in
  let* result = Recovery.with_lane ~registry ~owner:"exchange" write
      |> Result.map_error (fun error ->
        Log.Keeper.warn "exchange recovery lane unavailable: %s" (Recovery.safe_lane_open_error error);
        Unavailable) in
  match result with
  | Lane_released (Ok receipt) -> if attached () then Ok receipt else Error Publication_uncertain
  | Lane_released (Error reason) -> Error reason
  | Lane_release_failed { release_failure; value = _ } ->
      Log.Keeper.warn "exchange recovery release failed: %s" (Recovery.safe_lane_release_failure release_failure);
      Error Publication_uncertain

let send_private t ~name ~content =
  match Fs_compat.get_fs_opt () with
  | None -> Error Unavailable
  | Some fs ->
    try
      Eio.Path.with_open_dir Eio.Path.(fs / t.root) @@ fun state ->
      with_private_child state dirname @@ fun exchange exchange_attached ->
      with_private_child exchange t.keeper @@ fun room room_attached ->
      with_private_child room "from-keeper" @@ fun outbox outbox_attached ->
      let attached () = exchange_attached () && room_attached () && outbox_attached () in
      let with_outbox write =
        if is_repository outbox then Error Invalid_name else write outbox
      in
      let held = Eio.Path.stat ~follow:true outbox in
      let directory = Filename.concat t.directory "from-keeper" in
      let existing () =
        Systhread_host.run ~label:__FUNCTION__ @@ fun () ->
        match Fs_compat.with_owned_inventory_root t.root (fun root ->
          Fs_compat.with_owned_directory_inventory_if_present ~owner_uid:(Unix.geteuid ())
            ~inventory_root:root ~sync_directory:ignore directory (fun root _ ->
              read_at root [name] (String.length content))) with
        | Ok (Some result) -> result
        | Ok None | Error _ -> Error Unavailable
      in
      publish ~fs ~registry_root:room ~attached ~with_outbox ~root:directory ~dev:held.dev ~ino:held.ino
        ~components:[] ~name ~content ~existing
    with Eio.Io _ -> Error Unavailable

let send folder ~name ~content =
  if not (valid_leaf name) || steers_git name then Error Invalid_name else
  match folder with
  | Exchange t -> send_private t ~name ~content
  | Storage {binding = {access = Read; _}; _} -> Error (Storage_error Denied)
  | Storage {binding = ({access = Read_write; _} as binding); directory} ->
      (match binding.target with
       | Keeper_storage.S3_target { config; credentials } ->
           let* receipt =
             Keeper_s3_client.put_object_exclusive ~config ~credentials ~directory ~name ~content ()
             |> Result.map_error error_of_s3_transfer
           in
           Ok { name = receipt.name; bytes = receipt.bytes; sha256 = receipt.sha256 }
       | Keeper_storage.Local_target { directory = root_dir; stat } ->
           (* Exclusive creation takes a non-waiting lease on the physical parent,
              even for distinct new names. Wait on that same identity, without
              creating a sidecar in the shared folder or holding it open. *)
           let* fs, parent =
             with_shared_dir ~access:Read_write ~root_dir ~stat directory ~detached:Unavailable
               (fun fs _ held -> Ok (fs, held))
           in
           let key = Filename.concat Filename.dir_sep
               (Printf.sprintf "keeper-storage:%Ld:%Ld" parent.dev parent.ino) in
           File_lock_eio.with_mutex_canonical key @@ fun () ->
           try
             Eio.Path.with_open_dir Eio.Path.(fs / Filename.dirname binding.registry) @@ fun state ->
             with_private_child state (Filename.basename binding.registry) @@ fun registry_root attached ->
             let with_outbox write =
               (* Resolve again after both waits. A sync client may have moved
                  the directory or put another one under the same name. *)
               with_shared_dir ~access:Read_write ~root_dir ~stat directory ~detached:Publication_uncertain
               @@ fun _ outbox held ->
               if held.dev = parent.dev && held.ino = parent.ino then write outbox
               else Error Unavailable
             in
             publish ~fs ~registry_root ~attached ~with_outbox ~root:root_dir
               ~dev:(Int64.of_int stat.st_dev) ~ino:(Int64.of_int stat.st_ino)
               ~components:directory ~name ~content
               ~existing:(fun () ->
                 read_local_shared ~directory:root_dir ~stat (directory @ [name]) (String.length content))
           with Eio.Io _ -> Error Unavailable)
