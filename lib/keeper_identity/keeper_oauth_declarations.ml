(** See keeper_oauth_declarations.mli. *)

module Provider = Keeper_oauth_provider

type declaration =
  | Declared of Provider.t
  | Unreadable of { id : string; problem : string }

type runtime_dirs =
  { identity_dir : string option
  ; overrides_dir : string
  ; client_setup_dir : string option
  }

type edit_promotion =
  | Promoted of { key : string }
  | Override_exists of { key : string }
  | Not_promotable of { reason : string }

let id_of = function
  | Declared provider -> provider.Provider.id
  | Unreadable { id; _ } -> id
;;

let directory = "identity/"
let client_setup_prefix = "identity-client-setup/"

let runtime_dirs_cell : runtime_dirs option Atomic.t = Atomic.make None

let set_runtime_dirs dirs = Atomic.set runtime_dirs_cell (Some dirs)
let clear_runtime_dirs () = Atomic.set runtime_dirs_cell None
let runtime_dirs () = Atomic.get runtime_dirs_cell

let is_valid_id id =
  id <> ""
  && id <> "."
  && id <> ".."
  && (not (String.starts_with ~prefix:"." id))
  && (not (String.contains id '/'))
  && (not (String.contains id '\\'))
  && not (String.contains id '\000')
;;

let normalize_dir dir =
  let rec strip s =
    let len = String.length s in
    if len > 1 && Char.equal s.[len - 1] '/' then strip (String.sub s 0 (len - 1))
    else s
  in
  strip dir
;;

(* Read a regular file inside an owned directory without following symlinks on
   either the directory or the leaf, running blocking I/O on a systhread when
   Eio is active. Using [dir] itself as [ownership_root] matches
   [Managed_asset_sync]: it strictly rejects a symlinked [dir] or leaf symlink
   while still allowing a symlinked parent such as a linked [.masc/config]. *)
let load_owned_toml ~dir ~filename =
  let dir = normalize_dir dir in
  let path = Filename.concat dir filename in
  match Fs_compat.load_owned_regular_file ~ownership_root:dir path with
  | Ok contents_opt -> Ok contents_opt
  | Error err -> Error (Fs_compat.owned_regular_file_read_error_to_string err)
;;

module File_version = File_version_cache.Strict

(* A declaration file as a listing finds it. [version] is [None] for an entry
   that is not a regular file. *)
type listed =
  { id : string
  ; version : File_version.version option
  }

type dir_scan =
  | Dir_missing
  | Dir_entries of listed list
  | Dir_rejected

let scan_owned_toml dir =
  let dir = normalize_dir dir in
  match Fs_compat.inspect_owned_directory_chain ~ownership_root:dir dir with
  | Ok Fs_compat.Owned_directory_missing -> Dir_missing
  | Error _ -> Dir_rejected
  | Ok (Fs_compat.Owned_directory _) ->
    (match Fs_compat.read_owned_directory ~ownership_root:dir dir with
     | Error _ -> Dir_rejected
     | Ok entries ->
       Dir_entries
         (List.filter_map
            (fun entry ->
              if not (Filename.check_suffix entry ".toml") then None
              else
                let id = Filename.remove_extension entry in
                if is_valid_id id
                then Some { id; version = File_version.lstat_regular (Filename.concat dir entry) }
                else None)
            entries))
;;

(* Everything [all] reads from, as one look at the directories finds it. *)
type look =
  { overrides : dir_scan
  ; identity : dir_scan
  ; client_setup : dir_scan
  }

(* One system-thread call for the three directories, and no file opened. A
   call for each file would wait its turn once for each file. *)
let look dirs =
  let scan = Option.fold ~none:Dir_missing ~some:scan_owned_toml in
  Eio_guard.run_in_systhread ~label:"identity declaration files" (fun () ->
    { overrides = scan (Some dirs.overrides_dir)
    ; identity = scan dirs.identity_dir
    ; client_setup = scan dirs.client_setup_dir
    })
;;

let same_file a b =
  String.equal a.id b.id
  &&
  match a.version, b.version with
  | Some a, Some b -> File_version.same_version a b
  | None, (Some _ | None) | Some _, None -> false
;;

let same_scan a b =
  match a, b with
  | Dir_missing, Dir_missing -> true
  | Dir_entries a, Dir_entries b -> List.equal same_file a b
  | Dir_missing, (Dir_entries _ | Dir_rejected)
  | Dir_entries _, (Dir_missing | Dir_rejected)
  | Dir_rejected, (Dir_missing | Dir_entries _ | Dir_rejected) -> false
;;

let same_look a b =
  same_scan a.overrides b.overrides
  && same_scan a.identity b.identity
  && same_scan a.client_setup b.client_setup
;;

(* [Provider.load] requires the declared id to match this filename.
   An unreadable declaration also carries that id. Keep the same order
   for both readers, but never parse all providers to recheck one. *)
let embedded_keys =
  Embedded_config.file_list
  |> List.filter_map (fun key ->
       if String.starts_with ~prefix:directory key && Filename.check_suffix key ".toml"
       then Some (Filename.remove_extension (Filename.basename key), key)
       else None)
  |> List.stable_sort (fun (left, _) (right, _) -> String.compare left right)
;;

let read_client_setup_from_dir ~client_setup_dir path =
  match client_setup_dir with
  | None -> Ok (Embedded_config.read path)
  | Some dir ->
    if String.starts_with ~prefix:client_setup_prefix path && Filename.check_suffix path ".toml"
    then
      let rel =
        String.sub path (String.length client_setup_prefix)
          (String.length path - String.length client_setup_prefix)
      in
      let group = Filename.remove_extension rel in
      if is_valid_id group then
        match load_owned_toml ~dir ~filename:rel with
        | Ok (Some contents) -> Ok (Some contents)
        | Ok None -> Ok (Embedded_config.read path)
        | Error reason -> Error reason
      else Ok (Embedded_config.read path)
    else Ok (Embedded_config.read path)
;;

let decode_declaration ~read_client_setup ~id contents =
  match Provider.load_with_setup_reader ~read_client_setup ~file_name:id ~contents with
  | Ok provider -> Declared provider
  | Error err -> Unreadable { id; problem = Provider.error_to_string err }
;;

let resolve_id ~dirs ~skip_overrides ~skip_identity id =
  let read_client_setup =
    match dirs with
    | Some { client_setup_dir; _ } -> read_client_setup_from_dir ~client_setup_dir
    | None -> fun path -> Ok (Embedded_config.read path)
  in
  let from_embedded () =
    match List.assoc_opt id embedded_keys with
    | None -> None
    | Some key ->
      (match Embedded_config.read key with
       | None -> Some (Unreadable { id; problem = "the file is not readable" })
       | Some contents -> Some (decode_declaration ~read_client_setup ~id contents))
  in
  let from_identity_dir d =
    match d.identity_dir with
    | None -> from_embedded ()
    | Some _ when skip_identity -> from_embedded ()
    | Some dir ->
      (match load_owned_toml ~dir ~filename:(id ^ ".toml") with
       | Ok (Some contents) -> Some (decode_declaration ~read_client_setup ~id contents)
       | Error problem ->
         Some (Unreadable { id; problem = "declaration file could not be read: " ^ problem })
       | Ok None -> from_embedded ())
  in
  match dirs with
  | None -> from_embedded ()
  | Some d ->
    if skip_overrides then from_identity_dir d
    else
      (match load_owned_toml ~dir:d.overrides_dir ~filename:(id ^ ".toml") with
       | Ok (Some contents) -> Some (decode_declaration ~read_client_setup ~id contents)
       | Error problem ->
         Some (Unreadable { id; problem = "override file could not be read: " ^ problem })
       | Ok None -> from_identity_dir d)
;;

let ensure_owned_overrides_dir overrides_dir =
  let overrides_dir = normalize_dir overrides_dir in
  match Fs_compat.inspect_owned_directory_chain ~ownership_root:overrides_dir overrides_dir with
  | Ok (Fs_compat.Owned_directory _) -> Ok ()
  | Error rejection ->
    Error (Fs_compat.owned_directory_chain_rejection_to_string rejection)
  | Ok Fs_compat.Owned_directory_missing ->
    (try
       Fs_compat.mkdir_p overrides_dir;
       match
         Fs_compat.inspect_owned_directory_chain ~ownership_root:overrides_dir overrides_dir
       with
       | Ok (Fs_compat.Owned_directory _) -> Ok ()
       | Ok Fs_compat.Owned_directory_missing ->
         Error "overrides directory disappeared after creation"
       | Error rejection ->
         Error (Fs_compat.owned_directory_chain_rejection_to_string rejection)
     with
     | Eio.Io _ as ex -> Error (Format.asprintf "%a" Eio.Exn.pp ex)
     | Sys_error msg -> Error msg
     | Unix.Unix_error (err, fn, arg) ->
       Error (Printf.sprintf "%s(%s): %s" fn arg (Unix.error_message err)))
;;

let promote_file_edit ~overrides_dir ~client_setup_dir ~file ~embedded:_ ~edited =
  if not (Filename.check_suffix file ".toml") then
    Not_promotable { reason = "edited identity file does not end in .toml" }
  else
    let id = Filename.remove_extension file in
    if not (is_valid_id id) then
      Not_promotable { reason = "edited identity file is not a top-level provider declaration" }
    else
      let read_client_setup = read_client_setup_from_dir ~client_setup_dir in
      match Provider.load_with_setup_reader ~read_client_setup ~file_name:id ~contents:edited with
      | Error err -> Not_promotable { reason = Provider.error_to_string err }
      | Ok _ ->
        (match ensure_owned_overrides_dir overrides_dir with
         | Error reason -> Not_promotable { reason }
         | Ok () ->
           let filename = id ^ ".toml" in
           let override_path = Filename.concat overrides_dir filename in
           (match Fs_compat.create_file_atomic_staged override_path edited with
            | Ok () -> Promoted { key = id }
            | Error failure ->
              (match failure.Fs_compat.stage with
               | Fs_compat.After_rename ->
                 (* The override is already durably renamed into place; parent
                    directory fsync failed afterwards. Treat as promoted so the
                    managed copy resets cleanly instead of creating a duplicate
                    sidecar. *)
                 Promoted { key = id }
               | Fs_compat.Before_rename ->
                 (match failure.Fs_compat.exception_ with
                  | Unix.Unix_error (err, _, _) when err = Unix.EEXIST ->
                    (match load_owned_toml ~dir:overrides_dir ~filename with
                     | Ok (Some existing) when String.equal existing edited ->
                       Promoted { key = id }
                     | Ok (Some _) -> Override_exists { key = id }
                     | Ok None ->
                       Not_promotable
                         { reason = "existing override disappeared during concurrent promotion" }
                     | Error reason ->
                       Not_promotable
                         { reason = "existing override could not be read: " ^ reason })
                  | _ ->
                    Not_promotable { reason = Fs_compat.atomic_replace_failure_to_string failure }))))
;;

let embedded_ids = List.map fst embedded_keys

let read_all dirs found =
  let ids = function
    | Dir_entries listed -> List.map (fun file -> file.id) listed
    | Dir_missing | Dir_rejected -> []
  in
  let empty = function
    | Dir_missing | Dir_entries [] -> true
    | Dir_entries (_ :: _) | Dir_rejected -> false
  in
  embedded_ids @ ids found.identity @ ids found.overrides
  |> List.sort_uniq String.compare
  |> List.filter_map
       (resolve_id ~dirs:(Some dirs) ~skip_overrides:(empty found.overrides)
          ~skip_identity:(empty found.identity))
;;

type kept =
  { dirs : runtime_dirs
  ; found : look
  ; declarations : declaration list
  }

let kept : kept option Atomic.t = Atomic.make None

let is_declared = function
  | Declared _ -> true
  | Unreadable _ -> false
;;

let all () =
  match Atomic.get runtime_dirs_cell with
  | None ->
    List.filter_map
      (resolve_id ~dirs:None ~skip_overrides:true ~skip_identity:true)
      embedded_ids
  | Some dirs ->
    (* The look comes before the read. A file that changes in between is not
       the one the look found, so the next call reads again. *)
    let found = look dirs in
    (match Atomic.get kept with
     | Some kept when kept.dirs == dirs && same_look kept.found found -> kept.declarations
     | Some _ | None ->
       let declarations = read_all dirs found in
       (* What kept a file from being read can pass without the file changing.
          [Unreadable] is also a file that does not parse. A list with one is
          read again too, and costs what every list did. *)
       if List.for_all is_declared declarations
       then Atomic.set kept (Some { dirs; found; declarations });
       declarations)
;;

let find wanted =
  if not (is_valid_id wanted) then None
  else
    resolve_id ~dirs:(Atomic.get runtime_dirs_cell) ~skip_overrides:false
      ~skip_identity:false wanted
;;
