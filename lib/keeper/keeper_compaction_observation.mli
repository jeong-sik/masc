(** Transcript evidence retained in an anchor. A result records the ToolResult
    outcome. File contents, execution receipts and other effect evidence remain
    in the archived turn. Tool names on results require occurrence correlation.

    When the history correlates, a call answered by a result of its own batch
    keeps only a failed result, which names the tool; a succeeded call keeps
    nothing, and its request and receipt stay in the archived turn. A request
    with no result stays a request. When it does not correlate, every request
    and result stays, since none can be paired. *)
type t =
  | Tool_requested of { call_id : string; name : string }
  | Tool_result_recorded of
      { call_id : string
      ; name : string option
      ; outcome : Llm_provider.Types.tool_result_outcome
      }
  | Assistant_said of string
[@@deriving yojson]

val of_messages : Agent_core.Types.message list -> t list
val redact : (string -> string) -> t -> t
val render : t -> string
