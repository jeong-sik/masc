(** What the designs of a project have in common: the foundations that they wear
    and their parts. Nobody writes that down. It is read off one draft of each
    design, so it is as new as the drafts are. *)

module Designs = Design_studio_designs
module Drafts = Design_studio_drafts
module Foundation = Design_studio_foundation
module Store = Design_studio_store
module Words = Design_studio_words

type stands = { draft : Drafts.t; chosen : int option }
(** The draft that stands for a design ({!Design_studio_drafts.standing}), and
    the one that a person chose last. *)

val stands : Store.db -> Designs.t -> (stands option, string) result

type one = {
  design : Designs.t;
  draft : Drafts.t;
  address : string;  (** As whoever reads this may ask for it: the draft, or a release of it. *)
  words : Words.t;
}

(** What several designs have. *)
type 'what shared = {
  what : 'what;
  first : one;  (** The oldest design that has it. *)
  others : one list;
}

val all_of : 'what shared -> one list

val foundations : one list -> Foundation.t shared list
(** What most designs wear stands first. A foundation that says anything else is
    another one. *)

val parts : one list -> string shared list
(** By their names. What most designs have stands first. *)

val is_written_alike : string shared -> bool
(** The part has the same markup in all of them. *)
