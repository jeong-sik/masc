(** An additional way into a guest's connector_message cable. Both sets
    must be explicit. Slack's [user] is the member id for a human or an
    installed bot user. Display names and app ids never identify writers. *)
type t

val separator : string
val of_value : string -> (t, string) result
(** [C1,G2:U1,W2] selects two channels and two Slack members. *)

val to_value : t -> string
val within_id_limit : t -> bool
(** Check new selections before saving. Older patches remain readable. *)

val channels : t -> string list
val members : t -> string list
(** The Slack ids of either set, in order. *)

val allows : t -> channel_id:string -> user_id:string -> bool

val generation : t -> string option
(** Identity issued by the patch store. Drafts and unregistered lists
    have none. A saved request must always carry an issued identity. *)

val restore_generation : t -> string -> (t, string) result
(** Read the generation on the stored cable. *)

val selection : t -> t
(** The channel and member sets alone, for comparing routing policy. *)
