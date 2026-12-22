(** What a [tools/call] answers and how many bytes its reply line takes on
    the wire. The listing filter, the flow's frame check and the last guard
    of every reply all measure here, so each measures the line the stdio
    transport writes: [Yojson.Safe.to_string] of the JSON-RPC response and
    a newline. *)

val text_result :
  ?structured:Yojson.Safe.t -> is_error:bool -> string -> Mcp_protocol.Mcp_types.tool_result
(** One text content, with the output as structured content if given. *)

val listing : Yojson.Safe.t list -> Mcp_protocol.Mcp_types.tool_result
(** The answer of [lane_host_requests] for these requests:
    [{"requests": [...]}] with the text ["<n> host requests"]. *)

val bytes : Mcp_protocol.Mcp_types.tool_result -> int
(** The shared bound on a Lane worker's JSON-RPC reply line. *)

val listing_bytes : Yojson.Safe.t -> int
(** Bytes needed to list this request on its own. *)

val select : max_reply_bytes:int -> Yojson.Safe.t list -> Yojson.Safe.t list
(** Keep each request that fits alongside the preceding selections.
    A skipped request does not prevent a smaller one from being listed. *)
