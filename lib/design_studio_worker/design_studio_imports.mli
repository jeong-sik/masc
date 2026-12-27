(** What was read off something that was made elsewhere, such as a page or
    design tokens. The draft that it became is kept as any other. Here stands
    beside it what did not come along. *)

module Loss = Design_studio_loss
module Protocol = Design_studio_protocol
module Store = Design_studio_store

type t = {
  source : Protocol.source;
  bytes : string;  (** The SHA-256 of what was read, which is kept as it came. *)
  told : string list;  (** What the engine says of it, for one answer. *)
  lost : Loss.t list;  (** All of it. *)
}

val called : Protocol.source -> string
(** [a page], [design tokens]. *)

val keep : Store.db -> design:string -> int -> t -> (unit, string) result
(** For the draft with this number. *)

val of_draft : Store.db -> design:string -> int -> (t option, string) result
(** [None] when a Keeper wrote it. *)
