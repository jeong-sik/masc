(** Which file a tool's definition was read from.

    A tool that behaved unexpectedly is one an operator wants to open. A
    shipped tool is defined by a TOML asset. The post-tool log line and the
    tool-call inspector both name that file, and both ask here, so the two
    give one answer. *)

val resolve : string -> string option
(** [resolve tool_name] is the file the tool's definition came from,
    relative to [config/]: ["tools/<name>.toml"]. [None] means no
    file under [config/tools/] ships under that name — an answer, not a failure to
    look. *)

val annotate_row : Yojson.Safe.t -> Yojson.Safe.t
(** Add [definition_source] to one tool-call log row, read from its ["tool"]
    field when the tool has a definition file. Internal MCP indexes are
    replaced with a filter hint on eligible successful calls. Reading a
    result still requires the original, authorized execution page.

    Derived on read rather than written onto the row: the path is a fact
    about the name, so rows written before this projection existed answer it
    too, and a definition that moves answers where it is now. *)
