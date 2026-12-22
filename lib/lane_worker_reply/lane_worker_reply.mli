(** MCP reply limits shared by the Lane host and stdio workers. *)

val bytes : Mcp_protocol.Mcp_types.tool_result -> int
(** Size of the SDK's JSON-RPC reply, including its newline, with the
    widest integer id the host can send. *)

val structured_payload_limit : max_reply_bytes:int -> int
(** Space for the encoded structured content of a successful result with
    no other content or metadata. Negative if even the envelope exceeds
    the limit. *)
