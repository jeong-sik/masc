(** Images the provider-bound copy carries as a short text that names their
    bytes, in place of their pixels (RFC-tool-results-age-out-of-context,
    section on the images of ended turns, #48999).

    A handle is made from the block's [Stored] source alone: the SHA-256 and
    the length of the raw bytes, and the block's media type. The same image is
    the same text on every request, so a message changed once keeps its bytes
    on every later request. Nothing here reads or writes a store, and the
    checkpoint and the ledger keep the original blocks: only the copy a
    request sends is changed.

    The handle names [keeper_image_read] and its [artifact] argument, which
    reads the bytes back from the Agent Core media store by that SHA-256
    ({!Keeper_image_read}). *)

(** Why an image goes as a handle. *)
type reason =
  | Ended_turn  (** The image is in an atom of a turn that ended. *)
  | Same_as of { tool_use_id : string option }
      (** An earlier message of the request carries the same image as pixels:
          in the result of this tool call, or in a message body ([None]). *)

val handle_text : reason -> media_type:string -> Agent_core.History.stored -> string
(** [[image sha256=<hex> media_type=<type> bytes=<n> ended_turn; keeper_image_read
    artifact=<hex>]]: the facts of the image, why it is not pixels, and the
    call that opens it again. {!Same_as} writes [same_as], followed by
    [tool_use_id=<id>] when it names a result. *)

(** Whether the tools a turn can run include [keeper_image_read], the reader a
    handle names. A tool loaded on demand counts: the model can load it. *)
type image_reader =
  | Image_reader_offered
  | No_image_reader

val image_reader_of_tools : Agent_core.Tool.t list -> image_reader
(** [Image_reader_offered] when a tool of [tools] has the name of
    [keeper_image_read]'s declaration ({!Keeper_runtime_schemas_toml.keeper_image_read}).
    The caller passes every tool the turn can run, the ones behind a listing
    included. *)

(** What a request does with the images of the history it carries. *)
type policy =
  | Every_image_as_pixels
  | Images_as_handles
      (** The images of turns that ended go as handles ({!ended_turns}), and
          then an image already carried as pixels goes as a handle where it
          comes again ({!repeats}). Chosen only when the request's runtime
          takes its images as pixels and the turn offers [keeper_image_read]. *)

val ended_turns : before:int -> Agent_core.Types.message list -> Agent_core.Types.message list
(** Every [Image] block with a [Stored] source in an atom below [before], in a
    message's content and in a [ToolResult]'s [content_blocks], becomes a
    [Text] block holding its {!handle_text} with {!Ended_turn}. [before] is an
    atom index into this same list ({!Runtime_model_input_tail_window.annotate}).
    No size limit applies. Pinned messages are not atoms and keep their
    images. A [Url] or [File_id] source names no bytes and stays an image.
    Messages and blocks with nothing to replace are returned physically
    unchanged, so a bound [ToolUse] occurrence keeps its identity. Pure. *)

val repeats :
  is_transmitted:(int -> bool) -> Agent_core.Types.message list -> Agent_core.Types.message list
(** Walk the messages the request transmits ([is_transmitted] of a message's
    index in this list) from the front. An [Image] block with a [Stored]
    source whose SHA-256 and media type an earlier transmitted block already
    carries as pixels becomes a [Text] block holding its {!handle_text} with
    {!Same_as}, naming the tool result of those first pixels. Each decision
    reads only earlier messages, so a message appended later changes none
    before it. Run after {!ended_turns}: an image that went as a handle is not
    pixels, so an image of a turn that ended counts for nothing and its first
    return in the running turn goes as pixels. A message that is not
    transmitted is left as it is and counts for nothing. Physically unchanged
    when nothing repeats. Pure. *)
