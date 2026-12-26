(** Splitting reasoning a provider embeds in the content channel.

    Some models answer on two channels at once: part of the reasoning arrives
    in the response's own reasoning field, and part arrives inside the reply
    text wrapped in [<think>...</think>]. Nothing read the second kind, so it
    reached the chat pane as speech. Measured on the live fleet: of 85 text
    blocks carrying this model's replies, 46 opened with reasoning, and
    stripping it left a real answer of 338 characters at the median.

    This is declared per model through [content_inline_reasoning], never
    applied to text on suspicion. A model that does not declare it keeps every
    byte of its content channel. *)

(** Nonempty text of one channel. *)
type segment =
  | Text of string
  | Reasoning of string

(** The segments of a whole text, in order. *)
val segments : string -> segment list

(** {1 Text that arrives in pieces} *)

(** How far the text was read: the channel it is in, and the last bytes when
    they may be the start of a tag. *)
type t

val start : t

(** The segments that a piece adds. How the text was cut into pieces changes
    neither the bytes nor the order of the channels. *)
val feed : t -> string -> t * segment list

(** Gives up the bytes held for a tag that never came, in the channel they
    arrived in. *)
val flush : t -> t * segment list
