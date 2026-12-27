(** What a host said of one tool call. It says it in parts, over the frames it
    sends for the call, and {!merge} puts them together. *)

type checkpoint =
  | Compaction_checkpoint
  | Other_checkpoint of string
[@@deriving eq]

type t =
  { tool_call_id : string
  ; title : string option
  ; name : string option
  ; kind : Runtime_acp_protocol.tool_kind option
  ; meta_server_name : string option
  ; meta_tool_name : string option
  ; checkpoint : checkpoint option
  ; raw_input : Yojson.Safe.t option
  ; locations : string list
  }

val parse : Yojson.Safe.t -> t

val merge : prior:t -> incoming:t -> t
(** What the first frame said stays. Two frames that disagree on which tool
    runs leave a [kind] of {!Runtime_acp_protocol.Tool_unknown}, which only a
    policy that allows everything admits. *)

(** {1 The kind of a call} *)

val is_read_only_kind : Runtime_acp_protocol.tool_kind option -> bool
(** True for read-only local ACP tool kinds ({!Runtime_acp_protocol.Tool_read}, {!Runtime_acp_protocol.Tool_search},
    {!Runtime_acp_protocol.Tool_think}). Network {!Runtime_acp_protocol.Tool_fetch}, {!Runtime_acp_protocol.Tool_switch_mode},
    {!Runtime_acp_protocol.Tool_unknown}, and [None] are excluded so [Native_read] cannot bypass
    egress/SSRF or mode-switch boundaries. *)

val kind_may_wrap_mcp_call : Runtime_acp_protocol.tool_kind option -> bool
(** Whether a host's own tool of this kind may be the one through which it
    calls an MCP tool: no kind, {!Runtime_acp_protocol.Tool_vendor_mcp},
    {!Runtime_acp_protocol.Tool_other} or {!Runtime_acp_protocol.Tool_execute}. *)

val merge_kind :
  prior:Runtime_acp_protocol.tool_kind option ->
  incoming:Runtime_acp_protocol.tool_kind option -> Runtime_acp_protocol.tool_kind option
(** The stricter of the two. Whatever policy admits the result admits both. *)

(** {1 The words of a call} *)

val one_word : string option -> string option
(** The text when it holds no ASCII whitespace. A name does not; a title that
    does was written for a person to read. *)
