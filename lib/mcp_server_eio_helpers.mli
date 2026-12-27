(** Mcp_server_eio_helpers — small utility functions extracted
    from [mcp_server_eio.ml] so [mcp_server_eio.ml] and
    [mcp_tool_runtime.ml] can share them without a circular
    dependency. *)

val log_mcp_exn : label:string -> exn -> unit
(** Log an MCP server-side exception, in one line. Recognised I/O / parse /
    control-flow exceptions ([Sys_error] / [Fs_compat.Append_io_error] /
    [Failure] / [Not_found] / [End_of_file] / [Yojson.Json_error] /
    [Yojson.Safe.Util.Type_error]) are logged at [Info]; any other exception at
    [Warn] with the prefix ["[UNEXPECTED] "], which is what operators grep for
    to find genuine surprises (docs/spec/18-log-severity-taxonomy.md). *)

val auth_refusal_data : Masc_domain.masc_error -> Yojson.Safe.t
(** The structured data of a tool call refused for its caller's permission:
    that nothing ran, and the error's stable code. *)
