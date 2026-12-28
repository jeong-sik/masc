(** MCP reply limits shared by the Lane host and stdio workers. *)

val text :
  ?structured:Yojson.Safe.t -> ?meta:Yojson.Safe.t -> is_error:bool -> string ->
  Mcp_protocol.Mcp_types.tool_result
(** A result whose content is this one text. *)

val widest_host_id : int
(** An integer whose JSON representation reserves the largest id the
    host's OCaml client can issue. *)

val bytes : ?id:Mcp_protocol.Jsonrpc.id -> Mcp_protocol.Mcp_types.tool_result -> int
(** Size of the SDK's JSON-RPC reply with this request id, including
    its newline. Without [id], reserve the widest integer id the host
    can send, for example before recording a request for a future call. *)

val structured_payload_limit : max_reply_bytes:int -> int
(** Space for the encoded structured content of a successful result with
    no other content or metadata. Negative if even the envelope exceeds
    the limit. *)

val lane_prefix : instance_id:string -> string
val observation_prefix : instance_id:string -> int -> string

val observation_bytes :
  instance_id:string -> seq:int -> encoded_bytes:int -> related_ids:('row -> string list) ->
  'row list -> (int64, string) result
(** Add the host prefixes for every lane, row and relation to the size of
    the encoded output after artifact references have been resolved.
    A worker which does not know the next sequence can reserve [max_int]. *)
