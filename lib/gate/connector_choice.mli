(** The only identity carried on a native choice is the recorded question
    and a one-based position. The actor, Keeper, choice IDs and routing
    coordinates are established separately, from trusted records. *)
type selection = private { position : int; label : string }

val pick : value:string -> label:string -> selection option
val matches : multiple:bool -> labels:string list -> selection list -> bool
val distinct : string list -> bool

(** Read exactly one field, rejecting missing and ambiguous wire values.
    [optional] also accepts an absent or null field. *)
module Wire : sig
  val field : string -> Yojson.Safe.t -> Yojson.Safe.t option
  val string : string -> Yojson.Safe.t -> string option
  val optional : string -> Yojson.Safe.t -> string option option
  val items : string -> Yojson.Safe.t -> Yojson.Safe.t list option
  val traverse : ('a -> 'b option) -> 'a list -> 'b list option
end
