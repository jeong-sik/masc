(** The output items of an OpenAI Responses stream, and the content blocks they
    become.

    An item arrives in pieces, then whole when it is done, and once more in the
    finished response. {!Responses_item} holds what is known of it, so a repeat
    adds nothing and a delivery that disagrees is refused.

    Every function gives the events it causes to [emit], in order. [Error] is
    the event that says why an item was refused; [raw] is the evidence it
    carries. *)

type state := Openai_stream_state.openai_stream_state
type emit := Types.sse_event -> unit
type outcome := (unit, Types.sse_event) result

(** Which item an event speaks of. A blank [item_id] says nothing. *)
type place =
  { output_index : int
  ; item_id : string option
  }

(** Records the item's id, and refuses an event that names another one. *)
val claim : state -> place -> outcome

(** {1 Pieces of an item} *)

(** A text delta or snapshot for one part of a message. *)
val text : state -> emit -> place -> content_index:int -> Types.content_delta -> outcome

type reasoning =
  | Piece of string
  | Whole_part of string

(** [None] says only that the item is reasoning. *)
val reasoning
  :  state
  -> emit
  -> place
  -> channel:Responses_reasoning.channel
  -> part:int
  -> reasoning option
  -> outcome

val open_tool
  :  state
  -> emit
  -> int
  -> kind:[ `Function | `Custom ]
  -> call_id:string option
  -> name:string option
  -> outcome

(** [call_id] names the call. The item's own id never stands in for it. *)
val tool_arguments
  :  state
  -> emit
  -> place
  -> call_id:string option
  -> string
  -> outcome

(** {1 Images} *)

type image =
  { base64 : string
  ; format_hint : string option
  }

(** The media type of the image, or why this client cannot show it. *)
val image_media_type : raw:string -> image -> (string, Types.sse_event) result

(** A finished image. It becomes one block however often it is delivered: a
    second delta would join two whole images into bytes that are neither. *)
val image : state -> emit -> raw:string -> int -> image -> outcome

(** {1 Whole items} *)

(** The item as the provider finished it. *)
val item_done : state -> emit -> int -> Yojson.Safe.t -> outcome

(** Emit the items of the finished response and return their block identities
    for the stop reason. [response_cut_off] means the stream itself ended
    early and [StreamIncomplete] will withdraw all calls. *)
val response_done :
  state -> emit -> response_cut_off:bool -> Yojson.Safe.t -> Types.response_output_item list
