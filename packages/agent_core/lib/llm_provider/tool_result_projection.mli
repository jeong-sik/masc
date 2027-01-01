(** Immutable, occurrence-scoped ToolResult correlation.

    A canonical assistant ToolUse batch owns only the following Tool result
    batch. Provider IDs may therefore be reused by later turns without becoming
    a global history identity. The projection annotates each ToolResult with
    its exact ToolUse name for provider wires that require that name. *)

type 'media projection
type 'media occurrence
type t = Types.media_source projection
type resolved_message = Types.media_source occurrence

type error =
  | Duplicate_tool_use_id of
      { tool_use_id : string
      ; tool_name : string
      }
  | Conflicting_tool_use_id of
      { tool_use_id : string
      ; first_name : string
      ; conflicting_name : string
      }
  | Duplicate_tool_result_id of { tool_use_id : string }
  | Missing_tool_use_id of { tool_use_id : string }
  | Invalid_tool_use_role of
      { tool_use_id : string
      ; role : Types.role
      }
  | Invalid_tool_result_role of
      { tool_use_id : string
      ; role : Types.role
      }

(** [of_messages messages] resolves ToolResult names by canonical message
    occurrence. A duplicated ToolUse ID is rejected only within one active
    assistant batch; a later assistant batch may reuse that provider ID. *)
val of_messages : 'media Types.message_with list -> ('media projection, error) result

val messages : 'media projection -> 'media occurrence list
val original_message : 'media occurrence -> 'media Types.message_with

(** Original content blocks in order. [Some tool_name] occurs exactly on a
    correlated {!Types.ToolResult}; every other block carries [None]. *)
val content : 'media occurrence -> ('media Types.content_block_with * string option) list

val error_to_string : error -> string

(** Request-only projection for wires whose tool response is text-only. Image
    results keep their text/outcome in the tool response and place the original
    image blocks in a labelled user-media message after the contiguous tool
    result batch. Canonical messages and checkpoints remain unchanged. *)
val with_image_followups : Types.message list -> Types.message list

type expansion = Original_slots | Added_media

val project_image_followups : Types.message list -> Types.message list * expansion
(** The same projection with the producer's account of whether it inserted
    a synthetic message. Only [Original_slots] keeps the source positions. *)
