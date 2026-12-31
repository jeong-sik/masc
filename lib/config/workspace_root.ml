type source =
  | Flag
  | Current_directory
  | Recorded of { record : string }

type t =
  { root : string
  ; requested : string
  ; source : source
  }

type recorded =
  | No_record
  | Record of { record : string; path : string }

type observation =
  { flag : string option
  ; cwd : string option
  ; recorded : recorded
  ; is_folder : string -> bool
  ; is_workspace : string -> bool
  ; realpath : string -> string option
  }

type error =
  | No_workspace of
      { cwd : string option
      ; stale_record : (string * string) option
      }
  | Unanchored of { source : source; requested : string }
  | Not_created of t

let absolute ~cwd path =
  if not (Filename.is_relative path) then Some path
  else Option.map (fun cwd -> Filename.concat cwd path) cwd

let expand_tilde raw =
  let raw = if String.equal raw "~" then "~/" else raw in
  if String.starts_with ~prefix:"~/" raw
  then Env_config_core.normalize_masc_base_path_input raw
  else raw

(* A reader further in normalizes the root once more, and has to get the same
   folder. So no root ends in [.masc], also when a link led to one. *)
let rec outside_masc path =
  let normalized = Env_config_core.normalize_masc_base_path_input path in
  if String.equal normalized path then path else outside_masc normalized

(* A folder that is not there yet is named by where it will be, below the
   nearest folder that is. Making it does not change its name then. *)
let rec canonical realpath path =
  match realpath path with
  | Some canonical -> canonical
  | None ->
    let parent = Filename.dirname path in
    if String.equal parent path then path
    else Filename.concat (canonical realpath parent) (Filename.basename path)

let chosen observation source raw =
  let expanded = expand_tilde raw in
  match absolute ~cwd:observation.cwd expanded with
  | None -> Error (Unanchored { source; requested = raw })
  | Some path ->
    let root = outside_masc (canonical observation.realpath (outside_masc path)) in
    let workspace = { root; requested = raw; source } in
    if observation.is_folder root then Ok workspace else Error (Not_created workspace)

let inferred_recorded observation =
  match observation.recorded with
  | No_record ->
    Error (No_workspace { cwd = observation.cwd; stale_record = None })
  | Record { record; path } ->
    if (not (Filename.is_relative path)) && observation.is_workspace path
    then chosen observation (Recorded { record }) path
    else
      Error
        (No_workspace { cwd = observation.cwd; stale_record = Some (record, path) })

let inferred observation =
  match observation.cwd with
  | Some cwd when observation.is_workspace cwd ->
    chosen observation Current_directory cwd
  | Some _ | None -> inferred_recorded observation

let resolve observation =
  match String_util.option_trim observation.flag with
  | Some raw -> chosen observation Flag raw
  | None -> inferred observation

let directory_exists path =
  try Sys.is_directory path with
  | Sys_error _ -> false

let holds_config dir =
  directory_exists
    (Filename.concat (Filename.concat dir Common.masc_dirname) "config")

(* macOS shows a folder of its data volume under two names, [/Users/x] and
   [/System/Volumes/Data/Users/x], and [Unix.realpath] answers either one as it
   was asked. The short one is what a link to the folder resolves to and what a
   process inside it gets as its current directory. [/home] is no such pair: it
   is a link into the volume, so its realpath is already the long name. *)
let data_volume = "/System/Volumes/Data"

let has_two_names short =
  match Unix.realpath short, Unix.stat short, Unix.stat (data_volume ^ short) with
  | canonical, short_stat, long_stat ->
    String.equal canonical short
    && Int.equal short_stat.Unix.st_dev long_stat.Unix.st_dev
    && Int.equal short_stat.Unix.st_ino long_stat.Unix.st_ino
  | exception Unix.Unix_error _ -> false

let without_data_volume path =
  if not (String.starts_with ~prefix:(data_volume ^ "/") path)
  then path
  else (
    let prefix = String.length data_volume in
    let short = String.sub path prefix (String.length path - prefix) in
    if has_two_names short then short else path)

let data_volume_name path =
  if has_two_names path then Some (data_volume ^ path) else None

let realpath path =
  match Unix.realpath path with
  | canonical -> Some (without_data_volume canonical)
  | exception Unix.Unix_error _ -> None

let recorded_now () =
  match Env_config_core.persisted_default_base_path () with
  | Env_config_core.Usable { record; base_path } -> Record { record; path = base_path }
  | Env_config_core.Stale { record; recorded_path } -> Record { record; path = recorded_path }
  | Env_config_core.No_record | Env_config_core.Unread_under_test _ -> No_record

let observe ~flag () =
  { flag
  ; cwd = (try Some (Sys.getcwd ()) with Sys_error _ -> None)
  ; recorded = recorded_now ()
  ; is_folder = directory_exists
  ; is_workspace = holds_config
  ; realpath
  }

let resolve_current ~flag = resolve (observe ~flag ())

type choice =
  | Named_by_operator
  | Current_directory_only

(* The recorded default is still the operator's choice when the command also
   runs inside it, and then the current directory is what found it. *)
let choice_of workspace =
  match workspace.source with
  | Flag | Recorded _ -> Named_by_operator
  | Current_directory ->
    (match resolve { (observe ~flag:None ()) with cwd = None } with
     | Ok recorded when String.equal recorded.root workspace.root -> Named_by_operator
     | Ok _ | Error _ -> Current_directory_only)

let unchosen_message { root; _ } =
  let root = Filename.quote root in
  Printf.sprintf
    "Only the current directory led to the workspace %s. This command uses the accounts \
     of a workspace you select with --base-path or record as the default workspace. Run \
     it again with --base-path %s, or record the workspace with `masc init --base-path \
     %s --record-default`."
    root root root

(* Only an entry point adopts through here, so this is how the workspace the
   process started in was found. A later [Adopted_workspace.adopt] of the
   canonical spelling of the same root keeps it. *)
let adopted_source_cell : source option Atomic.t = Atomic.make None

let adopt workspace =
  Atomic.set adopted_source_cell (Some workspace.source);
  Adopted_workspace.adopt workspace.root

let adopted_source () = Atomic.get adopted_source_cell

(* The labels the server has always reported in its health diagnostics. *)
let source_label = function
  | Flag -> "explicit_cli"
  | Recorded _ -> "persisted_default"
  | Current_directory -> "current_directory"

let choices config =
  [ "Choose one:"
  ; "  masc <command> --base-path <workspace>"
  ; Printf.sprintf "  run the command inside a workspace (a directory holding %s)" config
  ; "`masc init --base-path <workspace> --record-default` makes that workspace the default."
  ]

let error_message = function
  | Not_created { root; _ } ->
    Printf.sprintf
      "No folder was found at %s. Check the path, or make a workspace there with \
       `masc init --base-path %s`."
      root (Filename.quote root)
  | Unanchored { source; requested } ->
    let config = Filename.concat Common.masc_dirname "config" in
    let named =
      match source with
      | Flag -> "--base-path"
      | Current_directory | Recorded _ -> "The workspace"
    in
    String.concat "\n"
      (Printf.sprintf
         "%s is the relative path %s, and the current directory cannot be read to \
          anchor it. Give an absolute path."
         named requested
       :: choices config)
  | No_workspace { cwd; stale_record } ->
  let config = Filename.concat Common.masc_dirname "config" in
  let cwd_line =
    match cwd with
    | Some cwd -> Printf.sprintf "The current directory %s holds no %s." cwd config
    | None -> "The current directory could not be read."
  in
  let record_line =
    match stale_record with
    | Some (record, path) ->
      [ Printf.sprintf
          "The default recorded in %s names %s, which is not an absolute path \
           holding %s, so it was ignored."
          record path config ]
    | None -> []
  in
  String.concat "\n"
    ([ "No MASC workspace was found."; cwd_line ] @ record_line @ choices config)
