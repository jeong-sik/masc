(** Reads the items of a thread: messages, images, tool calls and their completion. *)

type message_phase =
  | Commentary
  | Partial_answer
  | Final_answer
  | Unrecognized_phase of string

type reply_candidacy =
  | Final_reply
  | Fallback_reply
  | Not_a_reply

val reply_candidacy : message_phase option -> reply_candidacy

val agent_message_phase_of_item : stage:string -> Yojson.Safe.t -> ((string option * message_phase option) option, Runtime_codex_error.error) result

type agent_message =
  { message_id : string option
  ; declared_phase : message_phase option
  ; message_text : string
  }

val agent_message_content_of_item : stage:string -> Yojson.Safe.t -> (agent_message option, Runtime_codex_error.error) result

val agent_messages_of_items : stage:string -> Yojson.Safe.t list -> (agent_message list, Runtime_codex_error.error) result

val reasoning_of_item
  :  stage:string
  -> Yojson.Safe.t
  -> (string * (Runtime_codex_turn.reasoning_part * string) list, Runtime_codex_error.error) result
(** The id of a completed reasoning item and its parts, each whole. *)

type item_kind =
  | Command_execution
  | File_change
  | Mcp_tool_call
  | Image_generation_item
  | Sleep
  | Model_item
  | Reasoning_item
  | Compaction_item
  | Dynamic_tool_item
  | Unclassified_item of string

val item_kind_of_item : stage:string -> Yojson.Safe.t -> (item_kind, Runtime_codex_error.error) result

type image

val image_of_item : Yojson.Safe.t -> image option
(** Decoded payload, before the turn assigns a name to an image without one. *)

val number_image : int -> image -> int * Runtime_codex_turn.media_output
(** The next index and the output. Only images without a provider id use an index. *)

val decode_image_generation_item : Yojson.Safe.t -> Runtime_codex_turn.media_output option
(** The image of a completed [imageGeneration] item, or [None] when it holds
    none that can be read. *)

val images_of_items : Yojson.Safe.t list -> Runtime_codex_turn.media_output list
(** Those of a list. One without an id is named by its place among such images. *)

type tool_item =
  { call_id : string
  ; observation : Runtime_native_tools.observation option
  }

val tool_item_of_item : stage:string -> Yojson.Safe.t -> (tool_item option, Runtime_codex_error.error) result

val native_completion_of_item : stage:string -> kind:item_kind -> Yojson.Safe.t -> (Runtime_native_tools.completion, Runtime_codex_error.error) result
