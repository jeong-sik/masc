(** Transcript evidence retained in an anchor. A result records the ToolResult
    outcome. File contents, execution receipts and other effect evidence remain
    in the archived turn. Tool names on results require occurrence correlation.

    For a correlated batch, a failed call keeps its named result. A delegation
    receipt keeps only the reference needed to check the operation after
    resuming. All other successes stay in the archive. An unanswered request
    stays a request. Ambiguous history keeps every request and result without
    attributing any result to a handler. *)
type t =
  | Tool_requested of { call_id : string; name : string }
  | Tool_result_recorded of
      { call_id : string
      ; name : string option
      ; outcome : Llm_provider.Types.tool_result_outcome
      }
  | Delegation_reference of { call_id : string; target : string; operation_id : string }
  | Assistant_said of string
[@@deriving yojson]

val of_messages : Agent_core.Types.message list -> t list
val redact : (string -> string) -> t -> t
val render : t -> string
