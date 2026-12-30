val id : channel_id:string -> string
(** Transcript address. Threads belong to the parent channel. *)

val attention_key : channel_id:string -> ts:string -> string
(** Stable key of the original message. The timestamp belongs to the
    individual message, including when it is a thread reply. *)
