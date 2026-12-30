open Result.Syntax

(* These are named permissions profile ids, which the app-server keeps in a
   different value space from sandbox modes. [ThreadStartParams] carries both
   and admits only one: [permissions] is "Named profile id for this thread.
   Cannot be combined with `sandbox`." The field list below writes
   [permissions], so a [SandboxMode] value here names nothing.

   The two ids are MASC's own profiles, defined on the command line
   ([permission_profile_overrides]) rather than the vendor's [:read-only] and
   [:workspace]: under [:read-only] [view_image] reads a file anywhere on
   disk, and under [:workspace] the shell does
   (RFC-a-keeper-built-in-tool-reads-only-its-own-folder §1.2). Measured on
   codex-cli 0.179.0 app-server: a profile defined with [-c] and named in
   [thread/start] is the one the OS sandbox holds the tools to.

   [Native_none] names the read profile too, though its thread holds no tool
   of Codex's own ([isolated_thread_field]): [thread/start] states a profile
   under every posture. [Native_full] names its profile only with the folders
   its shell may not read. *)
let read_profile_id = "masc-keeper-read"
let full_profile_id = "masc-keeper-full"
let full_shell_boundary_missing = "Codex native full needs the folders its shell may not read"

let permissions_profile_of_posture ~full_shell_boundary posture =
  match posture, full_shell_boundary with
  | (Runtime_native_tools.Native_read | Runtime_native_tools.Native_none), (Some _ | None) ->
    Ok read_profile_id
  | Runtime_native_tools.Native_full, Some (_ : Runtime_codex_config.full_shell_boundary) -> Ok full_profile_id
  | Runtime_native_tools.Native_full, None -> Error (Runtime_codex_error.Invalid_config full_shell_boundary_missing)
;;

let toml_basic_string value = "\"" ^ Toml_line_editor.escape_string value ^ "\""

(* Which kind of entry of the full profile holds a path. *)
type boundary_entry =
  | Refused_entry
  | Reopened_entry

(* What the [masc-keeper-full] profile refuses and the HOME its commands have,
   computed once before spawning so validation and argv generation share a
   single source of truth. *)
type resolved_full_boundary =
  { denied : string list
  ; home : string
  }

(* Codex runtime state entries under a Codex home. When a refused Codex home
   is carved into sibling deny entries to keep an install subfolder runnable,
   these names are added as well so state created after startup stays masked. *)
let codex_runtime_state_entries =
  [ "auth.json"
  ; "config.toml"
  ; "sessions"
  ; "archived_sessions"
  ; "history.jsonl"
  ; "log"
  ; "memories"
  ; "sqlite"
  ; "shell_snapshots"
  ]
;;

let same_path a b =
  Runtime_antigravity_policy.path_is_within ~root:a b
  && Runtime_antigravity_policy.path_is_within ~root:b a
;;

let strictly_within ~root path =
  Runtime_antigravity_policy.path_is_within ~root path && not (same_path root path)
;;

let path_segments path =
  String.split_on_char '/' path |> List.filter (fun seg -> not (String.equal seg ""))
;;

let rec drop_segment_prefix prefix full =
  match prefix, full with
  | [], rest -> Some rest
  | p :: ps, f :: fs when String.equal p f -> drop_segment_prefix ps fs
  | _ :: _, _ -> None
;;

let spine_siblings_of_refused ~cli_path ~exec_folder ~home ~codex_homes root =
  let cannot_inspect ~what path detail =
    Error
      (Runtime_codex_error.Invalid_config
         (Printf.sprintf
            "cannot inspect refused %s %s while carving Codex executable %s: %s"
            what
            path
            cli_path
            detail))
  in
  let sibling_is_denied path =
    (not (Runtime_antigravity_policy.path_is_within ~root:exec_folder path))
    && (not (Runtime_antigravity_policy.path_is_within ~root:path exec_folder))
    && not (same_path path home)
  in
  let state_entries =
    if List.exists (same_path root) codex_homes
    then
      List.filter_map
        (fun name ->
          let path = Filename.concat root name in
          if sibling_is_denied path then Some path else None)
        codex_runtime_state_entries
    else []
  in
  let rec walk dir remaining acc =
    match remaining with
    | [] -> Ok acc
    | spine_name :: rest ->
      (match Sys.readdir dir with
       | exception Sys_error detail -> cannot_inspect ~what:"folder" dir detail
       | exception Unix.Unix_error (err, _, _) ->
         cannot_inspect ~what:"folder" dir (Unix.error_message err)
       | entries ->
         let step =
           Array.fold_left
             (fun acc_res name ->
               let* acc = acc_res in
               if String.equal name spine_name
               then Ok acc
               else (
                 let child = Filename.concat dir name in
                 if same_path child home
                 then Ok acc
                 else (
                   match Unix.lstat child with
                   | exception Unix.Unix_error ((Unix.ENOENT | Unix.ENOTDIR), _, _) ->
                     Ok acc
                   | exception Unix.Unix_error (err, _, _) ->
                     cannot_inspect ~what:"entry" child (Unix.error_message err)
                   | { Unix.st_kind = Unix.S_LNK; _ } ->
                     (match Unix.realpath child with
                      | exception Unix.Unix_error ((Unix.ENOENT | Unix.ENOTDIR), _, _) ->
                        Ok acc
                      | exception Unix.Unix_error (err, _, _) ->
                        cannot_inspect ~what:"entry" child (Unix.error_message err)
                      | resolved ->
                        if Runtime_antigravity_policy.path_is_within ~root resolved
                           && sibling_is_denied resolved
                        then Ok (resolved :: acc)
                        else Ok acc)
                   | { Unix.st_kind =
                         ( Unix.S_REG | Unix.S_DIR | Unix.S_CHR | Unix.S_BLK
                         | Unix.S_FIFO | Unix.S_SOCK )
                     ; _
                     } ->
                     Ok (child :: acc))))
             (Ok acc)
             entries
         in
         let* acc = step in
         walk (Filename.concat dir spine_name) rest acc)
  in
  match drop_segment_prefix (path_segments root) (path_segments exec_folder) with
  | None | Some [] ->
    cannot_inspect ~what:"folder" root "refused folder does not strictly contain executable folder"
  | Some (_ :: _ as suffix) -> walk root suffix state_entries
;;

(* Resolve [full_shell_boundary] for [cli_path] before spawning (applied
   consistently on Linux and macOS).

   Under [extends = ":workspace"], codex-cli 0.179.0's Linux bubblewrap sandbox
   ignores ["read"] entries under ["deny"] parents and masks any ["deny"]
   directory without a ["write"] descendant. When the nearest boundary entry
   holding [exec_folder] is a refused folder [R]:
   - if [exec_folder] equals [R], fail closed with [Invalid_config] instead of
     reopening [R] and exposing siblings such as [auth.json] or [config.toml];
   - if [exec_folder] lies strictly inside [R], replace every blocking refused
     ancestor (outside a nearer HOME) with deny entries for its
     siblings along the directory spine down to [exec_folder], plus Codex
     runtime state entries when that ancestor is a Codex home. [exec_folder]
     stays read-only under [:workspace] and is never marked ["write"]. *)
let resolve_full_boundary ~cli_path ~exec_folder ~codex_homes { Runtime_codex_config.refused; home } =
  let refused =
    List.sort_uniq String.compare refused
    |> List.filter (fun path -> not (same_path path home))
  in
  let nearest_entry entries =
    List.fold_left
      (fun nearest (path, kind) ->
        if Runtime_antigravity_policy.path_is_within ~root:path exec_folder
        then
          match nearest with
          | Some (held, _)
            when Runtime_antigravity_policy.path_is_within ~root:path held ->
            nearest
          | Some _ | None -> Some (path, kind)
        else nearest)
      None
      entries
  in
  let nearest =
    nearest_entry
      (List.map (fun path -> path, Refused_entry) refused @ [ home, Reopened_entry ])
  in
  match nearest with
  | None | Some (_, Reopened_entry) -> Ok { denied = refused; home }
  | Some (r, Refused_entry) when same_path r exec_folder ->
    Error
      (Runtime_codex_error.Invalid_config
         (Printf.sprintf
            "Codex executable %s lies directly in refused folder %s; install it in a \
             dedicated subfolder"
            cli_path
            r))
  | Some (_, Refused_entry) ->
    let home_holds_client =
      Runtime_antigravity_policy.path_is_within ~root:home exec_folder
    in
    let should_carve path =
      Runtime_antigravity_policy.path_is_within ~root:path exec_folder
      && ((not home_holds_client) || strictly_within ~root:home path)
    in
    let to_carve, kept_refused = List.partition should_carve refused in
    let* carved =
      List.fold_left
        (fun acc_res root ->
          let* acc = acc_res in
          let* siblings =
            spine_siblings_of_refused ~cli_path ~exec_folder ~home ~codex_homes root
          in
          Ok (siblings @ acc))
        (Ok [])
        to_carve
    in
    Ok { denied = List.sort_uniq String.compare (kept_refused @ carved); home }
;;

(* MASC's two permissions profiles (RFC-a-keeper-built-in-tool-reads-only-its-own-folder
   §3.2). The read profile reads the turn's workspace roots and the minimal
   system set and nothing else. The full profile is the vendor's [:workspace]
   with the resolved denied paths masked and the workspace roots and the
   commands' HOME writable again; the more specific entry wins. A config that
   defines profiles must name a default, or the app-server does not start.
   Each [-c] key is a dotted path whose names hold no dot; a path with dots
   is a quoted key inside the inline table. A key given twice is not TOML and
   the app-server does not start, so each path is given once, and a refused
   path that is the HOME is reopened.

   [shell_environment_policy.set] reaches the commands Codex runs in its
   sandbox and nothing it runs by itself, and joins what the account's own
   config.toml sets there (codex-cli 0.180.0, 2026-12-26).

   The client holds the keys of its account in its environment, and by default
   its commands inherit all of it. [ignore_default_excludes=false] turns on
   Codex's own filter: a command gets no inherited variable whose name holds
   KEY, SECRET or TOKEN. The client keeps them for its model calls, and what
   the account's config.toml sets for commands stays (codex-cli 0.180.0,
   2026-12-30). *)
let permission_profile_overrides full_boundary =
  let entry access path = toml_basic_string path ^ "=" ^ toml_basic_string access in
  [ "-c"
  ; Printf.sprintf "permissions.%s.filesystem={%s}" read_profile_id
      (String.concat "," [ entry "read" ":minimal"; entry "read" ":workspace_roots" ])
  ; "-c"
  ; "default_permissions=" ^ toml_basic_string read_profile_id
  ]
  @
  match full_boundary with
  | None -> []
  | Some { denied; home } ->
    [ "-c"
    ; Printf.sprintf "permissions.%s.extends=%s" full_profile_id (toml_basic_string ":workspace")
    ; "-c"
    ; Printf.sprintf "permissions.%s.filesystem={%s}" full_profile_id
        (String.concat ","
           (List.map (entry "deny") denied
            @ [ entry "write" ":workspace_roots"; entry "write" home ]))
    ; "-c"
    ; "shell_environment_policy.set.HOME=" ^ toml_basic_string home
    ; "-c"
    ; "shell_environment_policy.ignore_default_excludes=false"
    ]
;;
