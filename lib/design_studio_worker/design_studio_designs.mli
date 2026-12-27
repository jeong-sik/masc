(** The designs, and who comes into them: the Keeper that made one, and those
    that the operator let in ({!Studio_arrangement_laws.enters}). Into one that
    the operator began, only those come. *)

module Names = Design_studio_names
module Store = Design_studio_store

type t = {
  name : string;
  brief : string;
  lang : string;
  frames : string list;
  owner : string option;  (** The Keeper that made it. [None]: the operator did, at the board. *)
  at : float;
}

val whose : t -> string
(** Of whom a Keeper hears that it is: the name of the owner, or [the operator]. *)

type made =
  | Made
  | Used_before of Names.last
      (** Drafts were given out under this name that these records do not know. *)

val make : Store.db -> Names.t -> t -> (made, string) result
(** A design without a draft. The name is not in the records yet, and is free
    again when this is undone before a number was given out under it. *)

val find : Store.db -> string -> (t option, string) result

type door =
  | Open of t
  | Closed of t  (** It belongs to somebody else. *)
  | Nothing_there

val door : Store.db -> keeper:string -> string -> (door, string) result

val open_to : Store.db -> keeper:string -> (t list, string) result
(** Those that this Keeper comes into, the newest first. *)

val readers : Store.db -> string -> (string list, string) result
(** Whom the operator let in, by name. *)

val let_in : Store.db -> design:string -> keeper:string -> now:float -> bool -> (unit, string) result
(** Or no longer in. *)
