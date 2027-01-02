(** The drafts. A draft stays as it is: whatever is changed makes another one,
    and a number never means two of them. *)

module Foundation = Design_studio_foundation
module Imports = Design_studio_imports
module Laws = Design_records_laws
module Names = Design_studio_names
module Store = Design_studio_store

(** What was done to the draft that this one came from. *)
type change = {
  marks : (string * string) list option;
      (** The elements that are in both, before and after. [None] when no edit says which they are. *)
  edited : string list;  (** Names of the foundation, marks of elements, and [<page>] for all of it. *)
  stayed : string list;  (** Names under a taken facet that kept their value. *)
}

type t = {
  design : string;
  n : int;
  parent : int option;  (** The draft of the same design that it came from. *)
  took : (Foundation.facet * string) list;  (** The draft that each of these facets came from. *)
  wears : string option;  (** The draft whose whole foundation it was given. *)
  words : string;  (** The name of its {!Design_studio_words}. *)
  frames : string list;
  note : string;
  who : string;
  at : float;
}

val took_json : (Foundation.facet * string) list -> Yojson.Safe.t

(** The same Keeper with the same arguments. *)
type call = { who : string; hash : string }

type fresh = {
  came_from : (int * change) option;
  took : (Foundation.facet * string) list;
  wears : string option;
  words : string;
  frames : string list;
  note : string;
  read_off : Imports.t option;  (** When it was made elsewhere. *)
}

val made_before : Store.db -> Names.t -> design:string -> call -> (int option, string) result
(** The draft that this call made when it came the first time. *)

val keep : Store.db -> Names.t -> design:string -> now:float -> call -> fresh -> (Laws.numbered, string) result
(** [Next] is the number of the draft that is kept now, and [Already] of one
    that the same call made before. *)

val find : Store.db -> design:string -> int -> (t option, string) result
val change : Store.db -> design:string -> int -> (change option, string) result

val of_design : Store.db -> string -> (t list, string) result
(** The newest first. *)

val newest_of : Store.db -> string -> (int option, string) result
(** The number of the newest draft of a design. *)

val standing :
  Store.db -> design:string -> chosen:(int * float) option -> turned_down:int list -> (t option, string) result
(** The draft that stands for a design. [chosen] is the one that a person chose
    last, and when they were asked: the newest of those that go on from it since
    then stands for the design. Of the others that were there already the person
    passed some over, and those can go on from the same draft. One that they
    turned down when they saw it later does not stand for it, either. Without a
    choice it is the newest of all. *)

val newest : Store.db -> most:int -> (t list, string) result
(** Of all designs, the newest first. *)

val newest_of_each : Store.db -> ((t * int) list, string) result
(** Of each design that has a draft, with how many it has. The newest first. *)

val worn_by_each : Store.db -> ((string * string) list, string) result
(** The designs of which a draft was given the whole foundation of another
    design, and that other one: the last, whatever became of it since. *)

val also_from : Store.db -> design:string -> parent:int -> int -> (int list, string) result
(** The other drafts that came from the same one. *)

val wearing : Store.db -> string -> (t list, string) result
(** Those that were given the whole foundation of the draft with this address. *)
