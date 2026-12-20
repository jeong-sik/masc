(** Tool_definition_embedded — the tool definitions shipped inside the binary,
    looked up by tool name.

    The [config/tools/<name>.toml] files are crunched into the binary as
    {!Embedded_config} entries. Every module that publishes a tool schema
    reads its definitions through here, so the entry path and the wording of
    a boot failure live in one place.

    {!Tool_definition_toml} stays source agnostic: it decodes bytes and never
    reads the tree itself. *)

val path : string -> string
(** [path name] is the key of [name]'s definition in the embedded tree:
    [tools/<name>.toml]. *)

val tree : Tool_definition_toml.tree
(** Read and validate the immutable embedded declarations once at module
    initialization. Invalid trees refuse startup before any projection. *)

val lookup : string -> Tool_definition_toml.loaded option
(** Unknown names do not add entries. *)

val find : string -> (Tool_definition_toml.loaded, string) result
(** Same lookup with a diagnostic naming a missing file. *)

val load : string -> Tool_definition_toml.loaded
(** [load name] is [find name] with an [Error] raised as [Failure]. For required
    names such as the built-in schemas. *)

val schema : string -> Masc_domain.tool_schema
(** [schema name] is the [schema] of [load name]. *)

val path_params : string -> string list
(** [path_params name] is the [path_params] of [name]'s embedded definition —
    the params it declares [role = "path"] — or [[]] when the tree holds no
    definition for [name] (an attached service tool, a composition, a name
    that is not a built-in). *)
