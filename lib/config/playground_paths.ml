(** Playground path SSOT.

    Canonical layout for a keeper's playground bundle, relative to the
    server [base_path]:

    - [.masc/playground/<keeper>/]        — bundle root
    - [.masc/playground/<keeper>/repos/]  — git clones (one dir per repo)

    These helpers are the single source of truth. Both [masc_workspace]
    (worktree resolver) and the keeper modules
    ([Keeper_alerting_path.playground_*]) delegate here so the literal
    [".masc/playground"] and sanitization rules exist in one place. *)

let dirname = Masc_entry.(name Playground)

(* A Docker Keeper's bundle sits one directory deeper. *)
let docker_dirname = "docker"

(** Shared prefix for all keeper playgrounds, relative to the
    server's [base_path].  Built from {!Common.masc_dirname} so the
    literal ["".masc""] lives in a single place
    ([Common.masc_dirname]); this module remains the SSOT for the
    [<.masc>/playground] sub-tree. *)
let all_playgrounds_prefix : string =
  Filename.concat Common.masc_dirname dirname

(** The [repos] segment inside a keeper's bundle, spelled once. The repo
    tree has a second, unrelated [repos]: the server-side registration
    store under [.masc/repos/<id>] owned by [Config_dir_resolver]. Same
    spelling, different concept — one names the clone directory inside
    one keeper's bundle, the other a store under the server base path.
    They are two constants. *)
let bundle_repos_dirname = "repos"

(** Sanitize a keeper name into a filesystem-safe component.

    The keeper name is the only spelling, so no wrapper
    stripping happens here. Allows [A-Za-z0-9._-] and replaces
    everything else with [_]. An empty input or the special path
    components [.] / [..] are replaced with [_], so
    [sanitize_keeper_name ".."] returns ["__"] rather than returning a
    traversal segment as a directory name. *)
let sanitize_keeper_name (name : string) : string =
  let mapped =
    String.map (fun c ->
      if (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z')
         || (c >= '0' && c <= '9') || c = '-' || c = '_' || c = '.'
      then c else '_') name
  in
  match mapped with
  | "" -> "_"
  | "." -> "_"
  | ".." -> "__"
  | _ -> mapped

(** Relative path [".masc/playground/<safe_name>/"] (trailing slash). *)
let bundle_root (name : string) : string =
  Printf.sprintf "%s/%s/" all_playgrounds_prefix (sanitize_keeper_name name)

let docker_bundle_root name =
  Printf.sprintf "%s/%s/%s/" all_playgrounds_prefix docker_dirname
    (sanitize_keeper_name name)

(* The [repos/<repo_id>/<rel>] anchor inside one keeper's bundle.

   A producer that knows whose bundle it is holds the bundle-relative form
   directly -- an action_radius target_path is written that way, and the
   sandbox flavour changes where the bundle lives on disk, not what the path
   inside it looks like. Taking an absolute path here would make the caller
   assert a layout it does not know. *)
let parse_bundle_relative_repo_path bundle_relative =
  match String.split_on_char '/' bundle_relative with
  | "repos" :: repo :: rest when repo <> "" && rest <> [] ->
    Some (repo, String.concat "/" rest)
  | _ -> None
;;
