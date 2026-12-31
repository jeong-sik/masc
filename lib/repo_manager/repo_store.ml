open Repo_manager_types

open Result.Syntax

let repos_toml_path base_path =
  (* Layout SSOT via [Config_dir_resolver]. Byte-equal to the
     previous direct concat (test_rfc0121_repositories_toml). *)
  Config_dir_resolver.repositories_toml_path ~base_path

let now_unix_seconds () = Int64.of_float (Unix.time ())

type unreadable_row =
  { row_id : repository_id
  ; row : Otoml.t
  ; reason : string
  }

type catalog =
  { repositories : repository list
  ; unreadable : unreadable_row list
  }

let empty = { repositories = []; unreadable = [] }

let all_read catalog =
  match catalog.unreadable with
  | [] -> Ok ()
  | rows -> Stdlib.Error (String.concat "; " (List.map (fun row -> row.reason) rows))

let row_ids catalog =
  List.map (fun (repo : repository) -> repo.id) catalog.repositories
  @ List.map (fun row -> row.row_id) catalog.unreadable

let find_row catalog id =
  match
    List.find_opt (fun (repo : repository) -> String.equal repo.id id) catalog.repositories
  with
  | Some repo -> Ok (Some repo)
  | None ->
    (match List.find_opt (fun row -> String.equal row.row_id id) catalog.unreadable with
     | Some row -> Stdlib.Error row.reason
     | None -> Ok None)

let replace_row catalog (changed : repository) =
  { catalog with
    repositories =
      List.map
        (fun (repo : repository) -> if String.equal repo.id changed.id then changed else repo)
        catalog.repositories
  }

(* The folder that [local_path] leads to. Its links are followed here, once, so
   that git works in the very folder that was judged. *)
let folder_outside_keepers ~base_path local_path =
  let resolved path =
    Fs_compat.realpath_lenient
      (if Filename.is_relative path then Filename.concat base_path path else path)
  in
  if String.trim local_path = "" then
    Stdlib.Error "Repository local_path must be non-empty"
  else
    let keepers = resolved Playground_paths.all_playgrounds_prefix in
    let folder = resolved local_path in
    if String.equal folder keepers || String.starts_with ~prefix:(keepers ^ "/") folder
    then
      Stdlib.Error
        "Repository local_path must not be in a Keeper's folder: masc runs git in a \
         registered folder on this host"
    else Ok folder

let validate_local_path ~base_path local_path =
  Result.map ignore (folder_outside_keepers ~base_path local_path)

let string_of_status = function
  | Active -> "Active"
  | Paused -> "Paused"
  | Cloning -> "Cloning"
  | Error _ -> "Error"

let repository_field_names =
  [
    "name";
    "url";
    "local_path";
    "aliases";
    "default_branch";
    "keepers";
    "status";
    "status_error";
    "auto_sync";
    "sync_interval";
    "created_at";
    "updated_at";
  ]

let repository_of_toml toml id =
  let path field = ["repository"; id; field] in
  let required field = function
    | Field_resolution.Present value -> Ok value
    | Missing ->
      Error
        (Printf.sprintf "repositories.toml: required field %s is absent"
           (String.concat "." (path field)))
    | Type_mismatch { path; expected; message } ->
      Error
        (Printf.sprintf "repositories.toml: field %s must be %s (%s)"
           (String.concat "." path) expected message)
  in
  let required_string field =
    required field (Field_resolution.resolve_string toml (path field))
  in
  let required_bool field =
    required field (Field_resolution.resolve_bool toml (path field))
  in
  let required_int field =
    required field (Field_resolution.resolve_int toml (path field))
  in
  let required_strings field =
    required field (Field_resolution.resolve_strings toml (path field))
  in
  let require_no_status_error () =
    match Field_resolution.resolve_string toml (path "status_error") with
    | Missing -> Ok ()
    | Present _ ->
      Error
        (Printf.sprintf
           "repositories.toml: field %s is only valid when status is Error"
           (String.concat "." (path "status_error")))
    | Type_mismatch { path; expected; message } ->
      Error
        (Printf.sprintf "repositories.toml: field %s must be %s (%s)"
           (String.concat "." path) expected message)
  in
  let parsed field of_value value =
    of_value value
    |> Result.map_error (fun reason ->
         Printf.sprintf "repositories.toml: field %s %s"
           (String.concat "." (path field)) reason)
  in
  let* name = required_string "name" in
  let* url = required_string "url" in
  let* url = parsed "url" Git_url.of_string url in
  let* local_path = required_string "local_path" in
  let* aliases = required_strings "aliases" in
  let* default_branch =
    match Field_resolution.resolve_string toml (path "default_branch") with
    | Missing -> Ok None
    | (Present _ | Type_mismatch _) as resolved ->
      let* text = required "default_branch" resolved in
      Result.map Option.some (parsed "default_branch" Branch.of_string text)
  in
  let* keepers = required_strings "keepers" in
  let* status_name = required_string "status" in
  let* status =
    match status_name with
    | "Active" ->
      let* () = require_no_status_error () in
      Ok Active
    | "Paused" ->
      let* () = require_no_status_error () in
      Ok Paused
    | "Cloning" ->
      let* () = require_no_status_error () in
      Ok Cloning
    | "Error" ->
      let* message = required_string "status_error" in
      Ok (Error message)
    | value ->
      Error
        (Printf.sprintf "repositories.toml: field %s has the unknown status %s"
           (String.concat "." (path "status")) value)
  in
  let* auto_sync = required_bool "auto_sync" in
  let* sync_interval = required_int "sync_interval" in
  let* sync_interval = parsed "sync_interval" Sync_interval.of_int sync_interval in
  let* created_at = required_int "created_at" in
  let* updated_at = required_int "updated_at" in
  Ok
    {
      id;
      name;
      url;
      local_path;
      aliases;
      default_branch;
      keepers;
      status;
      auto_sync;
      sync_interval;
      created_at = Int64.of_int created_at;
      updated_at = Int64.of_int updated_at;
    }

let toml_of_repository repo =
  let default_branch =
    match repo.default_branch with
    | Some branch -> [ ("default_branch", Otoml.string (branch :> string)) ]
    | None -> []
  in
  let fields =
    [
      ("name", Otoml.string repo.name);
      ("url", Otoml.string (repo.url :> string));
      ("local_path", Otoml.string repo.local_path);
      ( "aliases",
        Otoml.TomlArray (List.map (fun s -> Otoml.TomlString s) repo.aliases)
      );
    ]
    @ default_branch
    @ [
      ( "keepers",
        Otoml.TomlArray (List.map (fun s -> Otoml.TomlString s) repo.keepers)
      );
      ("status", Otoml.string (string_of_status repo.status));
      ("auto_sync", Otoml.boolean repo.auto_sync);
      ("sync_interval", Otoml.integer (repo.sync_interval :> int));
      ("created_at", Otoml.integer (Int64.to_int repo.created_at));
      ("updated_at", Otoml.integer (Int64.to_int repo.updated_at));
    ]
  in
  let fields =
    match repo.status with
    | Error msg -> ("status_error", Otoml.string msg) :: fields
    | Active | Paused | Cloning -> fields
  in
  Otoml.TomlTable fields

let repository_of_row id row =
  match row with
  | Otoml.TomlTable fields | Otoml.TomlInlineTable fields ->
    (match
       List.find_opt
         (fun (field, _) -> not (List.mem field repository_field_names))
         fields
     with
     | Some (field, _) ->
       Stdlib.Error
         (Printf.sprintf "repositories.toml: unknown field repository.%s.%s" id field)
     | None ->
       repository_of_toml
         (Otoml.TomlTable [ ("repository", Otoml.TomlTable [ (id, row) ]) ])
         id)
  | Otoml.TomlString _ | Otoml.TomlInteger _
  | Otoml.TomlFloat _ | Otoml.TomlBoolean _
  | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _
  | Otoml.TomlLocalDate _ | Otoml.TomlLocalTime _
  | Otoml.TomlArray _ | Otoml.TomlTableArray _ ->
    Stdlib.Error (Printf.sprintf "repositories.toml: repository.%s must be a table" id)

let catalog_of_rows rows =
  let repositories, unreadable =
    List.partition_map
      (fun (row_id, row) ->
        match repository_of_row row_id row with
        | Ok repo -> Either.Left repo
        | Error reason -> Either.Right { row_id; row; reason })
      rows
  in
  { repositories; unreadable }

let catalog_of_content content : (catalog, string) result =
    match Otoml.Parser.from_string_result content with
    | Error msg -> Error msg
    | Ok toml -> (
        match Otoml.get_table toml with
        | exception Otoml.Type_error message ->
          Error
            (Printf.sprintf
               "repositories.toml: top level must be a table (%s)" message)
        | top_level_fields ->
          match
            List.find_opt
              (fun (field, _) -> not (String.equal field "repository"))
              top_level_fields
          with
          | Some (field, _) ->
            Error
              (Printf.sprintf
                 "repositories.toml: unknown top-level field %s" field)
          | None -> (
            match List.assoc_opt "repository" top_level_fields with
            | None ->
              Error "repositories.toml: required repository table is absent"
            | Some (Otoml.TomlTable rows | Otoml.TomlInlineTable rows) ->
              Ok (catalog_of_rows rows)
            | Some (Otoml.TomlString _ | Otoml.TomlInteger _
                   | Otoml.TomlFloat _ | Otoml.TomlBoolean _
                   | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _
                   | Otoml.TomlLocalDate _ | Otoml.TomlLocalTime _
                   | Otoml.TomlArray _ | Otoml.TomlTableArray _) ->
              Error "repositories.toml: repository must be a table"))

type reading =
  { content : string
  ; decoded : (catalog, string) result
  }

(* The last bytes of [repositories.toml] and what they decode to. A repository
   sync rewrites the file twice for each repository it visits, and tool calls
   and requests read it on their own fibers. Decoding a 48 KB file takes 16 ms
   of CPU; reading it and comparing the bytes takes 0.06 ms. So the bytes are
   read every time and decide whether the kept answer is theirs. *)
let last_reading : reading option Atomic.t = Atomic.make None

let decode_content content : (catalog, string) result =
  match Atomic.get last_reading with
  | Some last when String.equal last.content content -> last.decoded
  | Some _ | None ->
    let decoded =
      Domain_pool_ref.submit_cpu_to_end_or_inline ~name:__FUNCTION__ (fun () ->
        catalog_of_content content)
    in
    Atomic.set last_reading (Some { content; decoded });
    decoded

let load_all ~base_path : (catalog, string) result =
  let path = repos_toml_path base_path in
  let read () =
    if not (Sys.file_exists path) then Ok None
    else
      match In_channel.with_open_bin path In_channel.input_all with
      | exception Sys_error message -> Error message
      | content -> Ok (Some content)
  in
  match Fs_compat.Systhread_host.run ~label:"repository-catalog-read" read with
  | Error message -> Error message
  | Ok None -> Ok empty
  | Ok (Some content) -> decode_content content

let written_observer : (base_path:string -> unit) Atomic.t =
  Atomic.make (fun ~base_path:_ -> ())

let install_written_observer observer = Atomic.set written_observer observer

let write_all ~base_path catalog =
  let path = repos_toml_path base_path in
  let config_dir = Filename.dirname path in
  Fs_compat.mkdir_p config_dir;
  (* A row that was not read goes back as it was: a save of another repository
     is not the moment to lose it. *)
  let rows =
    List.map (fun (repo : repository) -> (repo.id, toml_of_repository repo)) catalog.repositories
    @ List.map (fun row -> (row.row_id, row.row)) catalog.unreadable
  in
  let toml = Otoml.TomlTable [("repository", Otoml.TomlTable rows)] in
  let content, decoded =
    Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
      let content = Otoml.Printer.to_string toml in
      content, catalog_of_content content)
  in
  let saved = Fs_compat.save_file_atomic_strict path content in
  (* Kept once the file is in place: until then readers find the bytes before
     these, and would decode them again. *)
  Atomic.set last_reading (Some { content; decoded });
  (Atomic.get written_observer) ~base_path;
  saved

(* A caller can be cancelled while it waits for the lock. Once it holds the
   lock, the read and the write inside finish: they wait for a pool worker, and
   a sync cancelled there would leave its row at [Cloning], which no later sync
   visits. *)
let finish_under_lock f () =
  match Eio_guard.execution_context () with
  | Eio_guard.Eio_fiber -> Eio.Cancel.protect f
  | Eio_guard.Non_eio -> f ()

let with_store_lock ~base_path (f : unit -> ('value, string) result) :
    ('value, string) result =
  let path = repos_toml_path base_path in
  try
    Fs_compat.mkdir_p (Filename.dirname path);
    File_lock_eio.with_lock path (finish_under_lock f)
  with
  | File_lock_eio.Flock_timeout { path; attempts; _ } ->
    Stdlib.Error
      (Printf.sprintf
         "timed out acquiring repository catalog lock %s after %d attempts"
         path attempts)
  | Sys_error message -> Stdlib.Error message

let save_all ~base_path repositories =
  with_store_lock ~base_path (fun () ->
    write_all ~base_path { repositories; unreadable = [] })

let not_found id = Stdlib.Error (Printf.sprintf "Repository not found: %s" id)

let find ~base_path id =
  let* catalog = load_all ~base_path in
  let* found = find_row catalog id in
  match found with
  | Some repo -> Ok repo
  | None -> not_found id

let local_path ~base_path repo =
  if Filename.is_relative repo.local_path then
    Filename.concat base_path repo.local_path
  else
    repo.local_path

let git_folder ~base_path (repo : repository) =
  folder_outside_keepers ~base_path repo.local_path

let not_read (repo : repository) reason =
  Log.Misc.warn "repository %s: its default branch was not read: %s" repo.id reason

(* A folder in which git must not work says none. *)
let read_default_branch ~base_path repo =
  match git_folder ~base_path repo with
  | Stdlib.Ok folder -> Repo_git.default_branch ~local_path:folder ()
  | Stdlib.Error _ -> Stdlib.Ok None

let default_branch_in_folder ~base_path repo =
  match read_default_branch ~base_path repo with
  | Stdlib.Ok default_branch -> default_branch
  | Stdlib.Error reason ->
    not_read repo reason;
    None

let add ~base_path (repo : repository) =
  let* () = validate_local_path ~base_path repo.local_path in
  let default_branch = default_branch_in_folder ~base_path repo in
  with_store_lock ~base_path (fun () ->
      let* catalog = load_all ~base_path in
      if List.exists (String.equal repo.id) (row_ids catalog) then
        Error (Printf.sprintf "Repository already exists: %s" repo.id)
      else
        let now = now_unix_seconds () in
        let repo =
          {
            repo with
            default_branch;
            created_at = now;
            updated_at = now;
          }
        in
        let* () =
          write_all ~base_path { catalog with repositories = repo :: catalog.repositories }
        in
        Ok repo)

let remove ~base_path id =
  with_store_lock ~base_path (fun () ->
      let* catalog = load_all ~base_path in
      if not (List.exists (String.equal id) (row_ids catalog)) then not_found id
      else
        write_all ~base_path
          { repositories =
              List.filter
                (fun (r : repository) -> not (String.equal r.id id))
                catalog.repositories
          ; unreadable =
              List.filter
                (fun row -> not (String.equal row.row_id id))
                catalog.unreadable
          })

(* [next stored] is the status to write over [stored], or [None] to keep it. *)
let change_status ~base_path id next =
  with_store_lock ~base_path (fun () ->
      let* catalog = load_all ~base_path in
      let* found = find_row catalog id in
      match found with
      | None -> not_found id
      | Some current -> (
        match next current.status with
        | None -> Ok ()
        | Some status ->
          write_all ~base_path
            (replace_row catalog { current with status; updated_at = now_unix_seconds () })))

let update_status ~base_path id status =
  change_status ~base_path id (fun _ -> Some status)

let start_sync_if ~base_path id due =
  with_store_lock ~base_path (fun () ->
      let* catalog = load_all ~base_path in
      let* found = find_row catalog id in
      match found with
      | Some current when due current ->
        let started = { current with status = Cloning; updated_at = now_unix_seconds () } in
        let* () = write_all ~base_path (replace_row catalog started) in
        Ok (Some started)
      | Some _ | None -> Ok None)

let end_sync ~base_path id status =
  change_status ~base_path id (function
    | Cloning | Error _ -> Some status
    | Active | Paused -> None)

let update_with ~base_path id ~in_folder choose =
  with_store_lock ~base_path (fun () ->
      let* catalog = load_all ~base_path in
      let* found = find_row catalog id in
      match found with
      | None -> Ok None
      | Some current ->
        match choose current with
        | None -> Ok None
        | Some repo ->
          (* The folder a row already has is not asked about again: a row stored
             in one that is refused now can still be paused. *)
          let same_folder = String.equal repo.local_path current.local_path in
          let* () =
            if same_folder then Ok ()
            else validate_local_path ~base_path repo.local_path
          in
          let persisted =
            { repo with
              id
            ; default_branch = (if same_folder then current.default_branch else in_folder)
            ; created_at = current.created_at
            ; updated_at = now_unix_seconds ()
            }
          in
          let* () = write_all ~base_path (replace_row catalog persisted) in
          Ok (Some persisted))

(* What the folder of [repo] says, asked before the store is locked. A row that
   has this folder already said it. *)
let in_folder_of ~base_path ~(stored : repository) (repo : repository) =
  if String.equal repo.local_path stored.local_path then stored.default_branch
  else default_branch_in_folder ~base_path repo

let update ~base_path id repo =
  let* stored = find ~base_path id in
  let in_folder = in_folder_of ~base_path ~stored repo in
  let* result = update_with ~base_path id ~in_folder (fun _ -> Some repo) in
  match result with
  | Some persisted -> Ok persisted
  | None -> not_found id

let update_if_current ~base_path id ~matches (repo : repository) =
  let* catalog = load_all ~base_path in
  let* found = find_row catalog id in
  match found with
  | Some stored when matches stored ->
    let in_folder = in_folder_of ~base_path ~stored repo in
    update_with ~base_path id ~in_folder (fun current ->
      if matches current then Some { repo with status = current.status } else None)
  | Some _ | None -> Ok None

(* A row whose folder changed since it was read keeps what it has. *)
let record_default_branches ~base_path read =
  with_store_lock ~base_path (fun () ->
      let* catalog = load_all ~base_path in
      let recorded (stored : repository) =
        let is_it ((asked : repository), _) =
          String.equal asked.id stored.id && String.equal asked.local_path stored.local_path
        in
        match List.find_opt is_it read with
        | Some (_, default_branch)
          when not (Option.equal Branch.equal default_branch stored.default_branch) ->
          { stored with default_branch }
        | Some _ | None -> stored
      in
      let repositories = List.map recorded catalog.repositories in
      if List.equal ( == ) repositories catalog.repositories then Ok ()
      else write_all ~base_path { catalog with repositories })

let refresh_default_branches ~base_path =
  let* catalog = load_all ~base_path in
  let read (repo : repository) =
    match read_default_branch ~base_path repo with
    | Stdlib.Ok default_branch -> Some (repo, default_branch)
    | Stdlib.Error reason ->
      not_read repo reason;
      None
  in
  match List.filter_map read catalog.repositories with
  | [] -> Ok ()
  | read -> record_default_branches ~base_path read

let default_branch_at (catalog : catalog) =
  (* A path names a repository on one machine only. *)
  let address (url : string) =
    if Agent_observation.remote_url_syntax url then
      Agent_observation.canonical_url_of_remote url
    else None
  in
  let named = Hashtbl.create 64 in
  List.iter
    (fun (repo : repository) ->
      match address (repo.url :> string), repo.default_branch with
      | Some address, Some branch ->
        let others = Option.value ~default:[] (Hashtbl.find_opt named address) in
        if not (List.exists (Branch.equal branch) others) then
          Hashtbl.replace named address (branch :: others)
      | (Some _ | None), (Some _ | None) -> ())
    catalog.repositories;
  fun url ->
    match Option.bind (address url) (Hashtbl.find_opt named) with
    | Some [ branch ] -> Some branch
    | Some _ | None -> None

let list_branches ~base_path id : (string list, string) result =
  let* repo = find ~base_path id in
  let* path = git_folder ~base_path repo in
  let* branches = Repo_git.get_branches ~repository:{ repo with local_path = path } in
  let normalize b =
    if String.starts_with ~prefix:"origin/" b then
      String.sub b 7 (String.length b - 7)
    else
      b
  in
  let seen = Hashtbl.create 16 in
  let deduped =
    List.fold_left
      (fun acc raw ->
         let name = normalize raw in
         if String.equal name "" || Hashtbl.mem seen name
         then acc
         else (
           Hashtbl.add seen name ();
           name :: acc))
      []
      branches
    |> List.rev
  in
  Ok deduped

let slugify_id s =
  String.map
    (fun c ->
      match c with
      | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '-' | '_' -> c
      | _ -> '-')
    s

let is_directory path = try Sys.is_directory path with Sys_error _ -> false

let is_symlink path =
  try (Unix.lstat path).st_kind = Unix.S_LNK
  with Unix.Unix_error _ | Sys_error _ -> false

let is_real_directory path = is_directory path && not (is_symlink path)
let is_hidden_name name = String.length name > 0 && Char.equal name.[0] '.'

let discover_git_dirs ~base_path =
  let max_git_depth = 4 in
  let rec scan_dir ~depth dir acc =
    let git_dir = Filename.concat dir ".git" in
    let acc =
      if depth + 1 <= max_git_depth && is_real_directory git_dir then git_dir :: acc
      else acc
    in
    if depth >= max_git_depth - 1 then acc
    else
      let entries =
        try Sys.readdir dir with Sys_error _ | Unix.Unix_error _ -> [||]
      in
      Array.fold_left
        (fun acc name ->
          if String.equal name "." || String.equal name ".." || is_hidden_name name
          then
            acc
          else
            let child = Filename.concat dir name in
            if is_real_directory child then scan_dir ~depth:(depth + 1) child acc
            else acc)
        acc
        entries
  in
  if is_real_directory base_path then List.rev (scan_dir ~depth:0 base_path [])
  else []

(* Pure path normalization fallback for environments where the path does
   not exist on disk yet (Unix.realpath would raise) or Unix is
   unavailable.  Drops empty segments and "."; folds ".." against the
   accumulator. *)
let normalize_path raw =
  if String.length raw = 0 then raw
  else
    let absolute = Char.equal raw.[0] '/' in
    let parts = String.split_on_char '/' raw in
    let acc = ref [] in
    List.iter
      (fun p ->
        match p with
        | "" | "." -> ()
        | ".." -> (match !acc with _ :: rest -> acc := rest | [] -> ())
        | _ -> acc := p :: !acc)
      parts;
    let body = String.concat "/" (List.rev !acc) in
    if absolute then "/" ^ body
    else if String.equal body "" then "."
    else body

let canonical_path raw =
  try Unix.realpath raw
  with Unix.Unix_error _ | Sys_error _ -> normalize_path raw

let discovery_skip_log_line ~abs_repo_dir ~detail =
  Printf.sprintf
    "repo discovery skipped %S: origin unavailable (%S)"
    abs_repo_dir
    detail
;;

let discover_repositories_with_budget_impl
    ~before_origin_inspection
    ~origin_budget_sec
    ~base_path
  =
  (* Issue #13188 + #13217 review: [find <base_path>] echoes the
     search-path prefix in every result, and a relative base_path
     (e.g. ["workspace"]) used to duplicate via [Filename.concat
     base_path repo_dir].  Beyond simple absolute conversion we also
     have to canonicalize because [Filename.concat (Sys.getcwd ())
     "."] yields ["/cwd/."] — find would then emit ["/cwd/./repo"],
     which [String.equal] does not match against existing repos
     stored as ["/cwd/repo"] and silently rediscovers them.  Resolve
     [base_path] to its canonical absolute form (symlinks + ".."
     + redundant "." collapsed) before invoking [find] so every
     downstream comparison sees a single normalized representation. *)
  let abs_base_path = canonical_path base_path in
  let* catalog = load_all ~base_path in
  let* () = all_read catalog in
  let existing_paths =
    List.map
      (fun (repo : repository) ->
        canonical_path (local_path ~base_path:abs_base_path repo))
      catalog.repositories
  in
  let git_dirs = discover_git_dirs ~base_path:abs_base_path in
  before_origin_inspection ();
  let budget = Repo_git.Inspection_budget.create ~timeout_sec:origin_budget_sec () in
  let has_hidden_segment_under_base path =
    if String.equal path abs_base_path then false
    else
      let base_prefix =
        if String.length abs_base_path > 0
           && Char.equal abs_base_path.[String.length abs_base_path - 1] '/'
        then abs_base_path
        else abs_base_path ^ "/"
      in
      let prefix_len = String.length base_prefix in
      if not (String.starts_with ~prefix:base_prefix path)
      then false
      else
        let rel =
          String.sub path prefix_len (String.length path - prefix_len)
        in
        rel
        |> String.split_on_char '/'
        |> List.exists (fun segment ->
               String.length segment > 0
               && (not (String.equal segment "." || String.equal segment ".."))
               && Char.equal segment.[0] '.')
  in
  (* A scan that ran out of time here registers the repository with none. *)
  let default_branch_of folder =
    match
      Result.bind (Repo_git.Inspection_budget.remaining_timeout budget) (fun timeout_sec ->
        Repo_git.default_branch ~timeout_sec ~local_path:folder ())
    with
    | Stdlib.Ok default_branch -> default_branch
    | Stdlib.Error reason ->
      Log.Misc.warn "repo discovery: the default branch of %S was not read: %S" folder reason;
      None
  in
  let rec collect_candidates inspected acc = function
    | [] -> Ok (List.rev acc)
    | git_dir :: rest ->
        (* Canonicalize again here in case find traversed a symlink the
           caller did not anticipate; the existing-repo membership check
           below relies on identical normalized representations. *)
        let abs_repo_dir = canonical_path (Filename.dirname git_dir) in
        if has_hidden_segment_under_base abs_repo_dir
        then collect_candidates inspected acc rest
        else if List.exists (String.equal abs_repo_dir) existing_paths
        then collect_candidates inspected acc rest
        else
          (match Repo_git.Inspection_budget.remaining_timeout budget with
           | Error _ ->
             Error
               (Printf.sprintf
                  "repository origin inspection budget exhausted after %d candidates"
                  inspected)
           | Ok timeout_sec ->
             (match
                Repo_git.get_origin_url ~timeout_sec ~local_path:abs_repo_dir ()
                |> Result.map Git_url.of_string
              with
              | Ok (Ok url) ->
              let name = Filename.basename abs_repo_dir in
              let id = slugify_id name in
              let candidate =
                { id
                ; name
                ; url
                ; local_path = abs_repo_dir
                ; aliases = []
                ; default_branch = default_branch_of abs_repo_dir
                ; keepers = []
                ; status = Active
                ; auto_sync = false
                ; sync_interval = Sync_interval.zero
                ; created_at = Int64.zero
                ; updated_at = Int64.zero
                }
              in
              collect_candidates (inspected + 1) (candidate :: acc) rest
              | Ok (Error reason) ->
                Log.Misc.warn "%s"
                  (discovery_skip_log_line ~abs_repo_dir ~detail:("the address " ^ reason));
                collect_candidates (inspected + 1) acc rest
              (* Typed origin failures let a real timeout fail the incomplete
                 scan while a missing remote remains a normal skip. The
                 rendered fields use OCaml string escaping so repository
                 names and Git stderr cannot inject terminal controls or forge
                 a second log line. *)
              | Error detail ->
                let detail_text = Repo_git.origin_lookup_error_to_string detail in
                Log.Misc.warn "%s"
                  (discovery_skip_log_line ~abs_repo_dir ~detail:detail_text);
                (match detail with
                 | Repo_git.Origin_lookup_timed_out _ ->
                   Error
                     (Printf.sprintf
                        "repository origin inspection budget exhausted after %d candidates"
                        (inspected + 1))
                 | Repo_git.Origin_missing
                 | Repo_git.Origin_lookup_failed _ ->
                   collect_candidates (inspected + 1) acc rest)))
  in
  collect_candidates 0 [] git_dirs
;;

let discover_repositories_with_budget ~origin_budget_sec ~base_path =
  discover_repositories_with_budget_impl
    ~before_origin_inspection:(fun () -> ())
    ~origin_budget_sec
    ~base_path
;;

let discover_repositories ~base_path =
  discover_repositories_with_budget
    ~origin_budget_sec:Repo_git.inspection_timeout_sec
    ~base_path
;;

module For_testing = struct
  let discover_repositories_with_budget = discover_repositories_with_budget
  let discover_repositories_with_budget_after_scan
      ~before_origin_inspection
      ~origin_budget_sec
      ~base_path
    =
    discover_repositories_with_budget_impl
      ~before_origin_inspection
      ~origin_budget_sec
      ~base_path
  ;;

  let discovery_skip_log_line = discovery_skip_log_line
end

let register_discovered ~base_path =
  let* candidates = discover_repositories ~base_path in
  with_store_lock ~base_path (fun () ->
      let* catalog = load_all ~base_path in
      let timestamp = now_unix_seconds () in
      let rec collect seen_ids acc = function
        | [] -> List.rev acc
        | (candidate : repository) :: rest ->
          if List.exists (String.equal candidate.id) seen_ids then
            collect seen_ids acc rest
          else
            let registered =
              { candidate with created_at = timestamp; updated_at = timestamp }
            in
            collect (candidate.id :: seen_ids) (registered :: acc) rest
      in
      match collect (row_ids catalog) [] candidates with
      | [] -> Ok []
      | registered ->
        let* () =
          write_all ~base_path
            { catalog with repositories = catalog.repositories @ registered }
        in
        Ok registered)
