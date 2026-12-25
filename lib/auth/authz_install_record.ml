(* This module reads and writes the file that tells a
   boot where the external store is. A record that reads as absent when it
   should not lets a boot treat a reverted installation as a new one. *)

open Result.Syntax

(* The file name carries the start of the hash of the canonical base path. The
   record repeats the canonical base path, so a collision of the short hash is
   a [Base_path_differs] and never a silent mix of two base paths. 16 hex
   digits are 64 bits: a collision is unlikely, and it is refused when it
   happens. [scripts/install.sh] builds these names too, to remove the record
   and the store of a workspace that is purged. *)
let name_hex_length = 16
let name_prefix = "authz-install-"
let name_suffix = ".json"
let store_dir_name = "authz-stores"
let store_name_prefix = "authz-hw-"
let store_name_suffix = ".jsonl"
let store_name_random_bytes = 16
let base_path_member = "base_path"
let external_store_member = "external_store"
let directory_mode = 0o700

(* The permission bits that let the group or others write a directory. *)
let group_other_write_bits = 0o022

type t =
  { config_dir : string
  ; canonical_base_path : string
  ; file : string
  }

type located =
  | No_config_dir
  | Located of t

type locate_error =
  | Base_path_unresolved of
      { base_path : string
      ; detail : string
      }
  | Base_path_not_utf8 of { canonical : string }
  | Config_dir_not_absolute of { config_dir : string }

let locate_error_to_string = function
  | Base_path_unresolved { base_path; detail } ->
    Printf.sprintf "the base path %s cannot be resolved: %s" base_path detail
  | Base_path_not_utf8 { canonical } ->
    Printf.sprintf "the canonical base path %S is not valid UTF-8" canonical
  | Config_dir_not_absolute { config_dir } ->
    Printf.sprintf
      "the config directory %S is not an absolute path, so it would name another file for every working directory"
      config_dir
;;

let base_path_short_hex canonical_base_path =
  let hex =
    Agent_core_sha256.hex canonical_base_path
  in
  String.sub hex 0 name_hex_length
;;

let file_name canonical_base_path =
  name_prefix ^ base_path_short_hex canonical_base_path ^ name_suffix
;;

let locate ~config_dir ~base_path =
  match config_dir with
  | None -> Ok No_config_dir
  | Some config_dir when Filename.is_relative config_dir ->
    Error (Config_dir_not_absolute { config_dir })
  | Some config_dir ->
    (match Workspace_root.without_data_volume (Unix.realpath base_path) with
     | exception Unix.Unix_error (error, _, _) ->
       Error (Base_path_unresolved { base_path; detail = Unix.error_message error })
     | canonical_base_path ->
       if String.is_valid_utf_8 canonical_base_path
       then
         Ok
           (Located
              { config_dir
              ; canonical_base_path
              ; file = Filename.concat config_dir (file_name canonical_base_path)
              })
       else Error (Base_path_not_utf8 { canonical = canonical_base_path }))
;;

let file_path t = t.file

module Store_path = struct
  type t = string

  type problem =
    | Not_absolute
    | Holds_nul
    | Not_normal
    | Not_utf_8

  let problem_to_string = function
    | Not_absolute -> "it is not absolute"
    | Holds_nul -> "it holds a NUL byte"
    | Not_normal -> "it has an empty, . or .. segment, or ends with a separator"
    | Not_utf_8 -> "it is not valid UTF-8"
  ;;

  (* The install record keeps the spelling that is given and a boot opens the
     store by it, so the spelling must leave no doubt about the file. A last
     separator makes [lstat] follow a link that [Filename.dirname] steps over. *)
  let normal_form path =
    match String.split_on_char '/' path with
    | "" :: (_ :: _ as segments) ->
      List.for_all
        (fun segment -> (not (String.equal segment "")) && segment <> "." && segment <> "..")
        segments
    | "" :: [] | _ :: _ | [] -> false
  ;;

  (* [Unix] answers ENOENT for a path with a NUL byte whatever is on disk, so
     NUL is judged before the segments. *)
  let of_string path =
    if String.equal path "" || Filename.is_relative path
    then Error Not_absolute
    else if String.contains path '\000'
    then Error Holds_nul
    else if not (normal_form path)
    then Error Not_normal
    else if not (String.is_valid_utf_8 path)
    then Error Not_utf_8
    else Ok path
  ;;

  let equal = String.equal
end

let store_dir t = Filename.concat (Fs_compat.realpath_lenient t.config_dir) store_dir_name

let new_external_store_path t =
  Store_path.of_string
    (Filename.concat
       (store_dir t)
       (String.concat
          "-"
          [ store_name_prefix ^ base_path_short_hex t.canonical_base_path
          ; Random_id.hex ~bytes:store_name_random_bytes
          ]
        ^ store_name_suffix))
;;

type corruption =
  | Not_json
  | Wrong_members
  | Base_path_differs of { recorded : string }
  | Store_path_invalid of
      { recorded : string
      ; problem : Store_path.problem
      }

type read_error =
  | Unreadable of
      { path : string
      ; detail : string
      }
  | Corrupt of
      { path : string
      ; reason : corruption
      }
  | Under_longer_name of
      { path : string
      ; base_path : string
      ; new_base_path : string
      }

let corruption_to_string = function
  | Not_json -> "the text is not JSON"
  | Wrong_members ->
    Printf.sprintf
      "the record is not an object with exactly the members %s and %s, both strings"
      base_path_member
      external_store_member
  | Base_path_differs { recorded } ->
    Printf.sprintf "the record was written for the base path %s" recorded
  | Store_path_invalid { recorded; problem } ->
    Printf.sprintf
      "the path of the external store %S cannot be used: %s"
      recorded
      (Store_path.problem_to_string problem)
;;

let read_error_to_string = function
  | Unreadable { path; detail } ->
    Printf.sprintf "the install record %s cannot be read: %s" path detail
  | Corrupt { path; reason } ->
    Printf.sprintf "the install record %s is corrupt: %s" path (corruption_to_string reason)
  | Under_longer_name { path; base_path; new_base_path } ->
    Printf.sprintf
      "the install record %s gives this workspace the longer macOS name %s, and masc goes by %s"
      path
      base_path
      new_base_path
;;

(* Both members, nothing else. With exactly two members that carry the two
   names, no name can repeat. *)
let members_of_json = function
  | `Assoc [ (first_name, `String first); (second_name, `String second) ] ->
    if String.equal first_name base_path_member && String.equal second_name external_store_member
    then Some (first, second)
    else if
      String.equal first_name external_store_member && String.equal second_name base_path_member
    then Some (second, first)
    else None
  | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ -> None
;;

let members ~path text =
  match Yojson.Safe.from_string text with
  | exception Yojson.Json_error _ -> Error (Corrupt { path; reason = Not_json })
  | json ->
    Option.to_result ~none:(Corrupt { path; reason = Wrong_members }) (members_of_json json)
;;

let store_of_member ~path recorded =
  Result.map_error
    (fun problem -> Corrupt { path; reason = Store_path_invalid { recorded; problem } })
    (Store_path.of_string recorded)
;;

(* Files and directories this process creates belong to its effective uid. *)
let process_owner_uid () = Unix.geteuid ()

(* The one test that a config directory passes before a record is written into
   it and before a record is read from it. [dir] has no symbolic link left, so
   [lstat] sees the directory itself. The owner-checked read of [Fs_compat]
   applies the same test to the directory of the file: it must belong to the
   effective uid of this process and the group and others must not be able to
   write it. [write] runs this test first, so a record that [write] puts in a
   directory is a record that [read] accepts there. *)
let check_config_dir dir =
  match Unix.lstat dir with
  | exception Unix.Unix_error (error, _, _) -> Error (Unix.error_message error)
  | { Unix.st_kind = Unix.S_DIR; st_uid; st_perm; _ } ->
    if st_uid <> process_owner_uid ()
    then
      Error
        (Printf.sprintf
           "it is owned by uid %d and this process runs as uid %d"
           st_uid
           (process_owner_uid ()))
    else if st_perm land group_other_write_bits <> 0
    then Error (Printf.sprintf "its mode %04o lets the group or others write it" st_perm)
    else Ok ()
  | { Unix.st_kind = Unix.S_REG | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK; _ }
    -> Error "it is not a directory"
;;

(* The two members of the record at [path] in the config directory [dir], or
   [None] when there is no such file. *)
let read_members ~dir path =
  match
    Fs_compat.load_owned_regular_file_with_snapshot
      ~owner_uid:(process_owner_uid ())
      ~single_link:true
      ~ownership_root:dir
      path
  with
  | Ok None -> Ok None
  | Error error ->
    Error (Unreadable { path; detail = Fs_compat.owned_regular_file_read_error_to_string error })
  | Ok (Some contents) ->
    let ({ Fs_compat.content; _ } : Fs_compat.owned_regular_file_contents) = contents in
    Result.map Option.some (members ~path content)
;;

(* The config directory with its links resolved, once it passes the test, or
   [None] when there is none. The [Error] says why it cannot be used. *)
let config_directory t =
  match Unix.realpath t.config_dir with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) ->
    (* ENOENT also comes from a dangling link on the way, which may hide the
       record: a config directory on a volume that is not mounted. *)
    Result.map (fun () -> None) (Authz_presence.confirm_absent t.config_dir)
  | exception Unix.Unix_error (error, _, _) -> Error (Unix.error_message error)
  | dir ->
    (match check_config_dir dir with
     | Ok () -> Ok (Some dir)
     | Error reason ->
       Error (Printf.sprintf "the config directory %s cannot be used: %s" dir reason))
;;

let readable_directory t =
  Result.map_error (fun detail -> Unreadable { path = t.file; detail }) (config_directory t)
;;

(* The record of the longer name that macOS has for the folder of this base
   path, with that name. masc went by it when it was given, and a workspace that
   was set up then is not a new one. *)
let longer_record t dir =
  Option.map
    (fun longer -> longer, Filename.concat dir (file_name longer))
    (Workspace_root.data_volume_name t.canonical_base_path)
;;

let absent_record t dir =
  match longer_record t dir with
  | None -> Ok None
  | Some (longer, path) ->
    (match Authz_presence.of_path path with
     | Authz_presence.Not_there -> Ok None
     | Authz_presence.Cannot_check detail -> Error (Unreadable { path; detail })
     | Authz_presence.There ->
       Error
         (Under_longer_name
            { path; base_path = longer; new_base_path = t.canonical_base_path }))
;;

(* The files of [dir] that can be the record of this folder. *)
let own_records t dir =
  Filename.concat dir (Filename.basename t.file)
  :: Option.to_list (Option.map snd (longer_record t dir))
;;

let read = function
  | No_config_dir -> Ok None
  | Located t ->
    let* directory = readable_directory t in
    (match directory with
     | None -> Ok None
     | Some dir ->
       let path = Filename.concat dir (Filename.basename t.file) in
       let* found = read_members ~dir path in
       (match found with
        | None -> absent_record t dir
        | Some (recorded, (_ : string)) when not (String.equal recorded t.canonical_base_path) ->
          Error (Corrupt { path; reason = Base_path_differs { recorded } })
        | Some ((_ : string), external_store) ->
          Result.map Option.some (store_of_member ~path external_store)))
;;

type known =
  { stores : Store_path.t list
  ; unread : read_error list
  }

(* The files of [dir] whose names have the two ends, in the order of the
   names. A directory that is not there has none. *)
let files_named ~dir ~prefix ~suffix =
  let unreadable detail = Error (Unreadable { path = dir; detail }) in
  match Authz_presence.of_path dir with
  | Authz_presence.Not_there -> Ok []
  | Authz_presence.Cannot_check detail -> unreadable detail
  | Authz_presence.There ->
    (match Sys.readdir dir with
     | exception Sys_error detail -> unreadable detail
     | names ->
       Array.sort String.compare names;
       Array.to_list names
       |> List.filter (fun name ->
         String.starts_with ~prefix name && String.ends_with ~suffix name)
       |> List.map (Filename.concat dir)
       |> Result.ok)
;;

let records_in dir = files_named ~dir ~prefix:name_prefix ~suffix:name_suffix

(* The store that the record at [path] names, whatever base path the record was
   written for. *)
let named_by ~dir path =
  let* found = read_members ~dir path in
  match found with
  | None -> Ok None
  | Some ((_ : string), external_store) ->
    Result.map Option.some (store_of_member ~path external_store)
;;

let known_stores t =
  let* directory = readable_directory t in
  match directory with
  | None -> Ok { stores = []; unread = [] }
  | Some dir ->
    let* records = records_in dir in
    let* files = files_named ~dir:(store_dir t) ~prefix:"" ~suffix:store_name_suffix in
    let in_the_directory path = Result.map Option.some (store_of_member ~path path) in
    let stores, unread =
      List.partition_map
        (function
          | Ok found -> Either.Left found
          | Error error -> Either.Right error)
        (List.map (named_by ~dir) records @ List.map in_the_directory files)
    in
    let stores =
      List.fold_left
        (fun seen store ->
          if List.exists (Store_path.equal store) seen then seen else store :: seen)
        []
        (List.filter_map Fun.id stores)
    in
    Ok { stores = List.rev stores; unread }
;;

let other_record t store =
  let* directory = readable_directory t in
  match directory with
  | None -> Ok None
  | Some dir ->
    let own = own_records t dir in
    let rec naming = function
      | [] -> Ok None
      | path :: rest when List.exists (String.equal path) own -> naming rest
      | path :: rest ->
        let* named = named_by ~dir path in
        (match named with
         | Some other when Fs_compat.same_path other store -> Ok (Some path)
         | Some (_ : Store_path.t) | None -> naming rest)
    in
    let* records = records_in dir in
    naming records
;;

type forget_error = Not_removed of
  { path : string
  ; detail : string
  }

let forget_error_to_string (Not_removed { path; detail }) =
  Printf.sprintf "the install record %s was not removed: %s" path detail
;;

let remove_record path =
  match Unix.unlink path with
  | () | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok ()
  | exception Unix.Unix_error (error, _, _) ->
    Error (Not_removed { path; detail = Unix.error_message error })
;;

(* The next start does not begin a new workspace while either name has one. *)
let forget t =
  match config_directory t with
  | Error detail -> Error (Not_removed { path = t.file; detail })
  | Ok None -> Ok ()
  | Ok (Some dir) ->
    List.fold_left
      (fun removed path -> Result.bind removed (fun () -> remove_record path))
      (Ok ())
      (own_records t dir)
;;

type write_error =
  | No_config_dir_to_write
  | Config_dir_unusable of
      { dir : string
      ; detail : string
      }
  | Not_replaced of
      { path : string
      ; detail : string
      }
  | Replaced_but_not_durable of
      { path : string
      ; detail : string
      }

let write_error_to_string = function
  | No_config_dir_to_write ->
    "there is no config directory for the install record (no absolute XDG_CONFIG_HOME and no HOME are set)"
  | Config_dir_unusable { dir; detail } ->
    Printf.sprintf "the config directory %s cannot hold the install record: %s" dir detail
  | Not_replaced { path; detail } ->
    Printf.sprintf "the install record %s was not replaced: %s" path detail
  | Replaced_but_not_durable { path; detail } ->
    Printf.sprintf "the install record %s was replaced and is not known to be durable: %s" path detail
;;

(* Creates the missing directories, parents first, with mode 0700, as the XDG
   Base Directory Specification asks. A directory that is already there is left
   as it is, a symbolic link to a directory included: [check_config_dir]
   decides afterwards whether the record may go into it. *)
let rec ensure_private_directory dir =
  match Sys.is_directory dir with
  | true -> Ok ()
  | false -> Error "it exists and is not a directory"
  | exception Sys_error _ ->
    let parent = Filename.dirname dir in
    let* () = if String.equal parent dir then Ok () else ensure_private_directory parent in
    (match Unix.mkdir dir directory_mode with
     | () -> Ok ()
     | exception Unix.Unix_error (Unix.EEXIST, _, _) ->
       if (try Sys.is_directory dir with Sys_error _ -> false)
       then Ok ()
       else Error "it exists and is not a directory"
     | exception Unix.Unix_error (error, _, _) -> Error (Unix.error_message error))
;;

let encode ~canonical_base_path ~external_store =
  Yojson.Safe.to_string
    (`Assoc
        [ base_path_member, `String canonical_base_path
        ; external_store_member, `String external_store
        ])
  ^ "\n"
;;

let write located ~(external_store : Store_path.t) =
  match located with
  | No_config_dir -> Error No_config_dir_to_write
  | Located t ->
    let unusable detail = Config_dir_unusable { dir = t.config_dir; detail } in
    let* () = Result.map_error unusable (ensure_private_directory t.config_dir) in
    let* dir =
      match Unix.realpath t.config_dir with
      | dir -> Ok dir
      | exception Unix.Unix_error (error, _, _) -> Error (unusable (Unix.error_message error))
    in
    let* () = Result.map_error unusable (check_config_dir dir) in
    let path = Filename.concat dir (Filename.basename t.file) in
    (match
       Fs_compat.save_file_atomic_strict_staged
         path
         (encode ~canonical_base_path:t.canonical_base_path ~external_store)
     with
     | Ok () -> Ok ()
     | Error failure ->
       let detail = Fs_compat.atomic_replace_failure_to_string failure in
       (match failure.Fs_compat.stage with
        | Fs_compat.Before_rename -> Error (Not_replaced { path; detail })
        | Fs_compat.After_rename -> Error (Replaced_but_not_durable { path; detail })))
;;
