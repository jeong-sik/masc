(** Resolve '.' and '..' segments in a path without filesystem access.
    This prevents path traversal attacks like /tmp/../../etc/passwd. *)
let normalize_path ?base_dir path =
  let abs =
    if Filename.is_relative path then
      let base =
        match base_dir with
        | Some dir -> dir
        | None -> Config_dir_resolver.current_working_dir ()
      in
      Filename.concat base path
    else
      path
  in
  Masc_exec.Path_scope.lexical_normalize_abs abs

(** Resolve symlinks in the existing prefix of a path before collapsing
    remaining '.' and '..' segments lexically, so [<symlink>/..] follows the
    symlink target before stepping to its parent. *)
let resolve_path ?base_dir path =
  let abs =
    if Filename.is_relative path then
      let base =
        match base_dir with
        | Some dir -> dir
        | None -> Config_dir_resolver.current_working_dir ()
      in
      Filename.concat base path
    else
      path
  in
  Fs_compat.realpath_lenient abs |> normalize_path

(** Check whether [path] is exactly [dir] or a descendant of [dir]. *)
let is_within_dir ~dir path =
  path = dir || String.starts_with ~prefix:(dir ^ "/") path

(** [Some p] when [path] lies within one of [extra_roots], [p] being its
    lexical normal form; [None] otherwise. The roots are endpoint-side paths
    (an ssh endpoint's [allowed_paths]) that may not exist on this host, so
    both sides are normalized lexically: resolving them with the host's
    [Unix.realpath] would judge another machine's filesystem by this one. *)
type extra_root_match = { root : string; path : string }

let extra_root_match ?workdir ~extra_roots path =
  match extra_roots with
  | [] -> None
  | _ :: _ ->
      let lexical = normalize_path ?base_dir:workdir path in
      (* The narrowest root that admits the path: a reader holds the opened
         file to this root, and a wider declared root would admit more than
         the declaration nearest the path. Roots that admit a path all lie on
         its ancestor chain, so the longest is the narrowest. *)
      List.fold_left
        (fun best root ->
          let root = normalize_path root in
          if not (is_within_dir ~dir:root lexical) then best
          else
            match best with
            | Some { root = held; _ } when String.length held >= String.length root -> best
            | Some _ | None -> Some { root; path = lexical })
        None extra_roots

let extra_root_path ?workdir ~extra_roots path =
  Option.map (fun m -> m.path) (extra_root_match ?workdir ~extra_roots path)

let is_within_extra_root ?workdir ~extra_roots path =
  Option.is_some (extra_root_path ?workdir ~extra_roots path)

type host_mount_alias =
  { container_root : string
  ; host_root : string
  }

let split_nonempty_segments path =
  String.split_on_char '/' path
  |> List.filter (fun seg -> not (String.equal seg ""))

let rec drop_prefix_segments prefix segs =
  match prefix, segs with
  | [], rest -> Some rest
  | p :: prest, s :: srest when String.equal p s -> drop_prefix_segments prest srest
  | _ :: _, ([] | _ :: _) -> None

let suffix_stays_within_root segs =
  let rec loop depth = function
    | [] -> true
    | ("." | "") :: rest -> loop depth rest
    | ".." :: rest ->
      let next = depth - 1 in
      next >= 0 && loop next rest
    | _ :: rest -> loop (depth + 1) rest
  in
  loop 0 segs

let project_host_mount_alias (alias : host_mount_alias) path =
  let raw_container = String.trim alias.container_root in
  let raw_host = String.trim alias.host_root in
  if
    Filename.is_relative path
    || String.equal raw_container ""
    || Filename.is_relative raw_container
    || String.equal raw_host ""
    || Filename.is_relative raw_host
  then None
  else
    let container_root = Masc_exec.Path_scope.lexical_normalize_abs raw_container in
    let host_root = Masc_exec.Path_scope.lexical_normalize_abs raw_host in
    if String.equal container_root "/" || String.equal host_root "/"
    then None
    else
      let container_segs = split_nonempty_segments container_root in
      let path_segs = split_nonempty_segments path in
      match drop_prefix_segments container_segs path_segs with
      | None -> None
      | Some suffix_segs ->
        if not (suffix_stays_within_root suffix_segs)
        then None
        else Some (List.fold_left Filename.concat host_root suffix_segs)

let project_host_mount_aliases ~aliases path =
  match aliases with
  | [] -> path
  | _ :: _ ->
    let rec find = function
      | [] -> path
      | alias :: rest ->
        (match project_host_mount_alias alias path with
         | Some projected -> projected
         | None -> find rest)
    in
    find aliases

(** Path allowlist. When workdir is set, restrict to workdir + /tmp only.
    When unset, allow /tmp, cwd subtree, and the documented sandbox workspace
    root from [Host_config.sandbox_workspace_root]. In both cases a path
    within one of [host_extra_roots] (after {!project_host_mount_aliases}
    and {!resolve_path}) or [extra_roots] (lexically) is also allowed. *)
let validate_path
      ?workdir
      ?(host_extra_roots = [])
      ?(host_mount_aliases = [])
      ~extra_roots
      path
  =
  let host_path = project_host_mount_aliases ~aliases:host_mount_aliases path in
  let resolved = resolve_path ?base_dir:workdir host_path in
  let within_default_boundary =
    match workdir with
    | Some wd ->
        let resolved_wd = resolve_path wd in
        is_within_dir ~dir:(resolve_path "/tmp") resolved
        || is_within_dir ~dir:resolved_wd resolved
    | None ->
        let cfg = Host_config.host () in
        let cwd = Config_dir_resolver.current_working_dir () in
        is_within_dir ~dir:(resolve_path "/tmp") resolved
        || is_within_dir ~dir:(resolve_path cwd) resolved
        || is_within_dir ~dir:(resolve_path cfg.sandbox_workspace_root) resolved
  in
  let within_host_extra_roots =
    List.exists
      (fun root -> is_within_dir ~dir:(resolve_path root) resolved)
      host_extra_roots
  in
  within_default_boundary
  || within_host_extra_roots
  || is_within_extra_root ?workdir ~extra_roots path
