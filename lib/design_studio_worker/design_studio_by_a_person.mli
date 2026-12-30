(** A draft that the operator makes at the board out of another one. *)

module Designs = Design_studio_designs
module Drafts = Design_studio_drafts
module Kit = Design_studio_kit

type state =
  | Drawn
  | Drawing  (** It takes longer than the call. *)
  | Not_drawn

type t = { draft : Drafts.t; state : state }

val keep : Kit.t -> Designs.t -> call:(string * Yojson.Safe.t) list -> Drafts.fresh -> (t, string) result
(** Keeps it once, however often the same call comes, and draws it. *)

val state_text : state -> string
