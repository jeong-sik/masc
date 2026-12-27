module Names = Set.Make (String)

let entry_key entry =
  match String.index_opt entry '=' with
  | Some index when index > 0 -> Some (String.sub entry 0 index)
  | Some _ | None -> None
;;

let entry_name entry =
  match String.index_opt entry '=' with
  | Some index -> String.sub entry 0 index
  | None -> entry
;;

(* Shared OS/runtime base keys safe to project into official-client child
   processes. Aligned with [Runtime_claude_environment_projection],
   [Runtime_codex_environment_projection], and [Runtime_antigravity_usage]:
   process basics, locale, terminal display, XDG directories, and TLS CA
   bundles. No credentials, server tokens, proxy URLs, SSH agent sockets,
   dynamic-linker hooks, or runtime code-injection knobs belong here. *)
let base_allowlist =
  [ "COLORTERM"
  ; "HOME"
  ; "LANG"
  ; "LC_ALL"
  ; "LC_CTYPE"
  ; "LOGNAME"
  ; "NO_COLOR"
  ; "PATH"
  ; "SHELL"
  ; "SSL_CERT_DIR"
  ; "SSL_CERT_FILE"
  ; "TEMP"
  ; "TERM"
  ; "TMP"
  ; "TMPDIR"
  ; "TZ"
  ; "USER"
  ; "XDG_CACHE_HOME"
  ; "XDG_CONFIG_HOME"
  ; "XDG_DATA_HOME"
  ; "XDG_RUNTIME_DIR"
  ]
;;

let base_allowlist_set = Names.of_list base_allowlist

let is_base_allowed name = Names.mem name base_allowlist_set

let non_blank_trimmed names =
  List.filter_map
    (fun raw ->
       let trimmed = String.trim raw in
       if String.equal trimmed "" then None else Some trimmed)
    names
;;

let project_allowlist
      ?(extra_allow = [])
      ?(strip = [])
      ?(strip_prefixes = [])
      ?(overrides = [])
      base_env
  =
  let allowed =
    List.fold_left
      (fun acc name -> Names.add name acc)
      base_allowlist_set
      (non_blank_trimmed extra_allow)
  in
  let stripped = Names.of_list (non_blank_trimmed strip) in
  let strip_prefixes = non_blank_trimmed strip_prefixes in
  let override_names = Names.of_list (List.map fst overrides) in
  let stripped_by_prefix key =
    List.exists (fun prefix -> String.starts_with ~prefix key) strip_prefixes
  in
  let inherited =
    Array.to_list base_env
    |> List.filter (fun entry ->
      match entry_key entry with
      | None -> false
      | Some key ->
        Names.mem key allowed
        && (not (Names.mem key stripped))
        && (not (stripped_by_prefix key))
        && not (Names.mem key override_names))
  in
  let additions = List.map (fun (name, value) -> name ^ "=" ^ value) overrides in
  Array.of_list (inherited @ additions)
;;

(* A child that sees a name twice reads the first ([getenv] walks the array
   from its start), so an inherited entry would win over one appended after
   it. *)
let set entries environment =
  let names = List.map fst entries in
  let inherited =
    Array.to_list environment
    |> List.filter (fun entry -> not (List.mem (entry_name entry) names))
  in
  Array.of_list (inherited @ List.map (fun (name, value) -> name ^ "=" ^ value) entries)
;;

let non_empty name environment =
  let prefix = name ^ "=" in
  let prefix_length = String.length prefix in
  Array.find_map
    (fun entry ->
       if String.starts_with ~prefix entry && String.length entry > prefix_length
       then Some (String.sub entry prefix_length (String.length entry - prefix_length))
       else None)
    environment
;;
