(** An additional way into a guest's connector_message cable. Both sets
    must be explicit. Slack's [user] is the member id for a human or an
    installed bot user. Display names and app ids never identify writers. *)
type t

val separator : string
val of_value : string -> (t, string) result
(** [C1,G2:U1,W2] selects two channels and two Slack members. *)

val to_value : t -> string
val allows : t -> channel_id:string -> user_id:string -> bool
