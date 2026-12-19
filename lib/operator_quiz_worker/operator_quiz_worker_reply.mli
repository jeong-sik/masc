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
(** The reply line of this result with the largest JSON-RPC id the host
    sends, and its newline: an upper bound for the line that is written.

    The 0.6.x Python worker measured its own line, [json.dumps] with spaces
    after [,] and [:]. For the same value the compact Yojson line is shorter
    by those spaces, with two exceptions. U+007F (DEL) takes six bytes here
    ([\u007f]) and one byte in Python. A float can print longer here
    ([9.2] is [9.199999999999999]); the only float a listing holds is a
    read's [since], a session's opening time, and for every time from 2001
    to 2242 both print it alike. Every other code point, U+2028 and U+2029
    and the control characters included, takes the same bytes in both. A
    string that is not UTF-8 or a float that is not finite never reaches a
    listing: the log and the kept bodies refuse them first.

    So near the frame this worker lists a request the Python worker left
    for a later reply, and leaves for later, or records as too large, a
    request with many DEL characters that the Python worker listed. *)
