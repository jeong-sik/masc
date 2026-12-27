(** What one output item of an OpenAI Responses stream has become so far. *)

open Types

type disposition =
  | Pending
  | Open_call
      (** A function call started but no finished item has arrived. *)
  | Replay of Response_replay.kind * int list
  | Unfinished_call of string option
      (** The provider's call id, if supplied. A withdrawn item may never
          open a block, yet appear again at another position in the output. *)

type t =
  { id : string option  (** the first id that is not blank *)
  ; kind : Response_replay.kind option
  ; text_blocks : int Map.Make(Int).t  (** content index to block index *)
  ; thinking_block : int option
  ; image_block : int option
  ; reasoning : Responses_reasoning_stream.t
  ; disposition : disposition
  }

(** An item no event has described. *)
val unseen : t

(** Each supplied item id and each function call id may name one position.
    The two namespaces are independent. Include withdrawn calls in this check. *)
val distinct_ids
  :  identify:('a -> string option * string option)
  -> 'a list
  -> bool

(** [join_kind held incoming] is the kind of an item that [held] was said of
    before. A message keeps the phase an earlier event gave it when a later one
    gives none. [None] when the two disagree. *)
val join_kind
  :  Response_replay.kind option
  -> Response_replay.kind
  -> Response_replay.kind option
