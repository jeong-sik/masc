(** The designs, and who comes into them: the Keeper that made one, and those
    that it or the operator let in ({!Studio_arrangement_laws.enters}). *)

module Names = Design_studio_names
module Store = Design_studio_store

type t = {
  name : string;
  brief : string;
  lang : string;
  frames : string list;
  owner : string;
  at : float;
}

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
(** Whom somebody let in, by name. *)

val let_in : Store.db -> design:string -> keeper:string -> now:float -> bool -> (unit, string) result
(** The operator says so, or that this Keeper is no longer in. *)

val enter_all : Store.db -> t list -> (string list, string) result
(** The Keepers that come into every one of these, by name. *)

val let_in_to_all : Store.db -> t list -> string -> now:float -> (unit, string) result
(** The operator lets this Keeper in to those of them that it does not come into yet. *)

type invited =
  | Comes_in_now
  | Came_in_before
  | Taken_out  (** By the operator, and nobody else lets this Keeper in again. *)

val invite : Store.db -> t -> string -> now:float -> (invited, string) result
(** The Keeper whose design it is lets another one in. *)
