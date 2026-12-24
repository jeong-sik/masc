(** Reads the items of a thread: messages, images, tool calls and their completion. *)

val decode_image_generation_item_for_tests : Yojson.Safe.t -> Runtime_codex_turn.media_output option
(** Pure decoder for a Codex [imageGeneration] item (exposed for unit tests). *)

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

val decode_image_generation_item : ?fallback_idx:int -> Yojson.Safe.t -> Runtime_codex_turn.media_output option

type tool_item =
  { call_id : string
  ; observation : Runtime_native_tools.observation option
  }

val tool_item_of_item : stage:string -> Yojson.Safe.t -> (tool_item option, Runtime_codex_error.error) result

val active_turn_item : stage:string -> thread_id:string -> turn_id:string -> Yojson.Safe.t -> (Yojson.Safe.t, Runtime_codex_error.error) result

val native_completion_of_item : stage:string -> kind:item_kind -> Yojson.Safe.t -> (Runtime_native_tools.completion, Runtime_codex_error.error) result

val messages_of_items : stage:string -> notified:(string, 'a) Hashtbl.t -> [> `List of Yojson.Safe.t list ] -> (string option * string option * bool * bool, Runtime_codex_error.error) result
