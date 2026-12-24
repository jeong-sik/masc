(** Whether a host may make a tool call, and which answer its permission request gets. *)

type permission_policy =
  | Allow_all
  | Allow_masc_mcp_only of
      { mcp_server_name : string
      ; allowed_tool_names : string list
      }
  | Allow_read_and_masc_mcp of
      { mcp_server_name : string
      ; allowed_tool_names : string list
      ; read_roots : read_root list
      }
    (** As [Allow_masc_mcp_only], and a native [think] call, and a native
        read or search call whose every named path resolves inside one of
        [read_roots]. A read or search that names no path, a relative path,
        or a path that does not resolve is refused. The check reads the
        path when the host asks; a file that turns into a link after the
        answer is outside it. *)
  | Allow_host_image_generation
    (** Only the host's own image tool: a native tool named as one
        ([image_gen], [generate_image], ...) whose frames say kind [other] or
        no kind. Every other native call, every MCP call, every host
        session tool and every call whose frames conflict is refused. Only
        calls the host asks about are judged; Grok Build asks about all of
        them but its web search ({!Runtime_grok_home}). An image generation
        run uses it only on Grok Build, which asks before it draws and names
        every tool in [_meta]. *)
  | Deny_all

(** A folder a [Native_read] host reads, as an absolute directory with no
    link in it. *)
and read_root

val read_root_of_dir : string -> (read_root, string) result
(** Resolves [dir] with [Unix.realpath]. Error when it is relative, does not
    resolve, or is not a directory. *)

val permission_policy_of_posture
  :  mcp_server_name:string
  -> allowed_tool_names:string list
  -> read_roots:read_root list
  -> Runtime_native_tools.posture
  -> permission_policy
(** [read_roots] are what a [Native_read] host reads. The other postures do
    not use them. *)

val should_allow_tool_call
  :  ?server_isolation:Runtime_acp_driver.mcp_server_isolation
  -> policy:permission_policy
  -> Runtime_acp_protocol.tool_call_identity
  -> bool
(** Pure total permission decision over the closed {!Runtime_acp_protocol.tool_call_identity}
    variant. [server_isolation] defaults fail-closed to
    {!Runtime_acp_driver.Shared_or_multi_server}, which rejects unqualified {!Runtime_acp_protocol.Implicit_mcp_kind}
    calls unless the caller proves {!Runtime_acp_driver.Single_pinned_server} isolation from a
    live client handle via {!Runtime_acp_connection.mcp_server_isolation}. *)

val should_allow_permission :
  driver:Runtime_acp_driver.driver -> policy:permission_policy -> title:string ->
  kind:Runtime_acp_protocol.tool_kind option -> bool

val choose_permission_option : allow:bool -> Yojson.Safe.t list -> string option
