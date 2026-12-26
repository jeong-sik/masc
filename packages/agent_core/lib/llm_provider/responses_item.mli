(** What one output item of an OpenAI Responses stream has become so far. *)

open Types

type t =
  { id : string option  (** the first id that is not blank *)
  ; kind : Response_replay.kind option
  ; text_blocks : int Map.Make(Int).t  (** content index to block index *)
  ; thinking_block : int option
  ; image_block : int option
  ; reasoning : Responses_reasoning_stream.t
  ; replayed : (Response_replay.kind * int list) option
      (** the blocks the item holds when the answer is sent back later *)
  }

(** An item no event has described. *)
val unseen : t

(** [join_kind held incoming] is the kind of an item that [held] was said of
    before. A message keeps the phase an earlier event gave it when a later one
    gives none. [None] when the two disagree. *)
val join_kind
  :  Response_replay.kind option
  -> Response_replay.kind
  -> Response_replay.kind option
