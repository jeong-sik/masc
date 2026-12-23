(** Reads the JSON answer out of a provider response. *)

open Types

type response_outcome =
  | Ready of Yojson.Safe.t
  | Awaiting_tool_results
  | Refused of Error.structured_refusal
  | Truncated of Error.structured_truncation
  | Interrupted of Error.structured_interruption
  | Invalid of Error.t

(** Inspect the authoritative stop reason before parsing. Actual tool calls
    are intermediate turns, even with text present. Refusal and truncation
    cannot be accepted as JSON success. A terminal payload requires exactly
    one [Text] block, including when an extra block contains only whitespace;
    thinking and tool-result blocks are excluded. No tool is executed here. *)
val inspect_response_json : api_response -> response_outcome
