(** The requests for phrases, from the musician's selection to the song. Every
    choice about one is {!Studio_arrangement_laws}. *)

module Request = Music_studio_request
module Reply = Music_studio_reply

type t

val create :
  beside:string -> a_keeper_can_read:(Music_studio_pages.t -> bool) ->
  ask:((string * Yojson.Safe.t) list -> Reply.heard) -> t
(** The records lie beside this folder, the one of the songs. [ask] is
    {!Music_studio_companion.ask}. *)

type key = { project : string; request : string }

(** {1 The musician} *)

val request : t -> Request.selection -> Reply.heard
val get : t -> key -> Reply.heard
val list : t -> project:string -> offset:int -> Reply.heard
val save : t -> key -> Reply.heard
val let_go : t -> key -> Reply.heard

(** {1 The Keeper that was asked} *)

val source : t -> keeper:string -> key -> (string * Yojson.Safe.t) list -> Reply.heard
(** The request and what the song plays in the selected bars. The fields say
    from which row on each list goes. *)

val hand_in : t -> keeper:string -> key -> Request.phrase -> Reply.heard
