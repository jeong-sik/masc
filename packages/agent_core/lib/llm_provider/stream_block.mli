(** One content block of a streamed answer, from the event that announces it to
    what it becomes in the response.

    A block holds only what its kind can carry, so a delta of another kind has
    nowhere to go and is refused.

    Every refusal is the [reason] of a {!Types.Stream_parse_failed}. [index] is
    the block's place on the wire and is used only to name it there. *)

type t

(** The open, empty block a start event announces. A kind this client does not
    read is refused, and so is a tool call without an id or a name. *)
val start
  :  index:int
  -> content_type:string
  -> tool_id:string option
  -> tool_name:string option
  -> (t, string) result

(** [announced_again ~index block again] accepts a repeated start event:
    [again] says what [block] was announced as, and [block] is still open and
    empty, so keeping it and starting over are the same. *)
val announced_again : index:int -> t -> t -> (unit, string) result

(** [add ~index block delta] is the block with [delta] in it, and the delta
    that says what was new. They differ for a {!Types.TextSnapshot}, which
    repeats the whole text so far: only its unseen end is new, as a
    {!Types.TextDelta}. [None] when the snapshot holds nothing new.

    Any other delta is appended or replaces as its constructor says. Repeated
    text is never guessed to be a replay. *)
val add
  :  index:int
  -> t
  -> Types.content_delta
  -> ((t * Types.content_delta) option, string) result

(** A closed block takes no more deltas. *)
val close : t -> t

val is_tool_use : t -> bool

type content =
  | Block of Types.content_block
  | Tool_call of
      { id : string
      ; name : string
      ; input : Yojson.Safe.t
      }
  | Unreadable_tool_call of Types.unreadable_tool_use
  (** The model sent an id and a name, and argument text that is not one JSON
      object. That is the model's answer, not a broken stream, so the rest of
      the response stands. *)

(** What the block becomes in the response; [None] when it carried nothing.

    [tool_calls_are_whole] is [false] when the answer was cut off. A tool call
    of such an answer is dropped even when its arguments happen to parse: what
    was not received could have changed them. [tool_use_ordinal] is the place
    of this call among the calls of the response. *)
val content
  :  index:int
  -> tool_calls_are_whole:bool
  -> tool_use_ordinal:int
  -> t
  -> (content option, string) result
