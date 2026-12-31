(** Single source of truth for confidential workspace path components and
    non-confidential directory-tree noise exclusions.

    Shared by HTTP workspace file/tree routes
    ({!Server_routes_http_routes_workspace}) and cross-domain global search
    ({!Global_search}) so every file read, tree listing, and host-checkout
    search enforces the exact same secret denylist. *)

val component_is_confidential : string -> bool
(** [component_is_confidential name] is [true] when a single path component
    [name] matches a secret or agent-internal store that must never be served,
    listed, or indexed ([.git], [.masc*], [.env*], [*.env], [.ssh], or any
    name containing ["credentials"], matched ASCII case-insensitively). *)

val path_has_confidential_component : string -> bool
(** [path_has_confidential_component path] splits [path] on ['/'] and ['\\']
    and returns [true] if any component satisfies
    {!component_is_confidential}. *)

val tree_noise_dirs : string list
(** Directory names skipped from recursive tree walks and non-git scans solely
    to reduce noise. These are NOT confidential — direct reads under them
    remain permitted by the file routes. *)

val is_noise_dir : string -> bool
(** [is_noise_dir name] is [List.mem name tree_noise_dirs]. *)
