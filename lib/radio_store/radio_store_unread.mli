(** Unopened editor invitations observed on this station connection. *)

type t
type invitation = private {
  script : string;
  channel : string;
  revision : int;
  message : string;
  event : string;
  retained_by : int option;
}

val empty : t
val controller : t -> int
(** Which controller can still receive a reply on this connection. *)

val clear : t -> t
val attach : int -> t -> t
val remove : string -> t -> t
val offer :
  enabled:bool -> live:bool -> original:bool -> channel:string -> message:string -> event:string ->
  Radio_scripts_laws.script -> t -> t
val retain : message:string -> receipt:string -> t -> t
val opened : generation:int -> script:string -> revision:int -> event:string -> t -> t
val take :
  channel:string -> enabled:bool -> pending:(invitation -> bool) -> t -> t * invitation list
