(** The content blocks of an answer that is still arriving, and the events that
    build them.

    OpenAI-compatible, Ollama, Gemini and Responses streams say what an answer
    gained, not which block it goes to. This module opens the blocks, numbers
    them and keeps the events until they are taken.

    Nothing is changed in place. A chunk that is refused half-way leaves no
    trace, because the value from before it still stands. *)

open Types

type t

(** [inline_reasoning]: the content channel also carries reasoning between
    [<think>] tags, which goes to blocks of its own. [preserve_inline_content]
    keeps the content as it came for {!replay_inline_content}. *)
val create : inline_reasoning:bool -> preserve_inline_content:bool -> t

(** {1 Events} *)

val emit : sse_event -> t -> t

(** Whether events wait to be taken. *)
val has_events : t -> bool

(** The events so far, oldest first, and a value that holds none. *)
val take_events : t -> sse_event list * t

(** {1 The running text and reasoning}

    A piece goes to the block its kind has open, or opens one. *)

val text : string -> t -> t
val thinking : string -> t -> t
val reasoning_details : content_delta -> t -> t

(** A piece of the content channel: text, and reasoning when
    [inline_reasoning] was asked for. *)
val content : string -> t -> t

(** The next piece opens a new block. *)
val end_text : t -> t

val end_thinking : t -> t

(** {1 Blocks of their own} *)

val open_block : ?tool_id:string -> content_type:string -> t -> t * int
val delta : int -> content_delta -> t -> t
val stop : int -> t -> t

(** A new block that holds one delta. It stays open. *)
val add_block : content_type:string -> content_delta -> t -> t * int

(** {1 Tool calls} *)

(** The call that a piece belongs to. A new call opens a block. [carrier] gives
    the text of a sealed block to put before it, from the id of the call. *)
val tool_call
  :  ?carrier:(string -> string)
  -> protocol:string
  -> wire_index:int
  -> id:string option
  -> name:string option
  -> unnamed:Stream_tool_calls.unnamed
  -> t
  -> (t * Stream_tool_calls.call, sse_event) result

val tool_arguments
  :  Stream_tool_calls.call
  -> Openai_wire.tool_call_arguments option
  -> t
  -> t

val tool_calls : t -> Stream_tool_calls.t

(** {1 The end} *)

(** Stops every block that is open, after the content held back for a tag that
    never came.

    These streams have no [content_block_stop] of their own. Consumers need
    one: the next answer numbers its blocks from 0 again, and a tool call is
    over when its block stops. *)
val finish : t -> t

(** The content as it came, for a model that wants it back in that form. *)
val replay_inline_content : t -> t
