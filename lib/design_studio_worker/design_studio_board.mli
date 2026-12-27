(** What the board of the dashboard shows, in the shapes that it reads
    ([dashboard/src/workspaces/design-board/design-answers.ts]). The tests of
    both sides read [dashboard/src/api/fixtures/design-studio-answers.json]: a
    word that is new here has to stand there, too. It recommends nothing: what
    was measured belongs to a draft, and to no question. An [Error] is the
    trouble with the records. *)

module Designs = Design_studio_designs
module Engine = Design_studio_engine
module Kit = Design_studio_kit
module Lift = Design_studio_lift
module Pins = Design_studio_pins

val front : Kit.t -> from:int -> (Yojson.Safe.t, string) result
(** The questions that wait for a person, the oldest first, and all designs that
    have a draft, those with the newest first. [from] counts in both. *)

val design : Kit.t -> Designs.t -> from:int -> (Yojson.Safe.t, string) result
(** Its drafts, what people were asked, the words that they left at places of its
    pictures and what went out, the newest first. [from] counts in all four. *)

val pin : Pins.t -> Yojson.Safe.t

val why_not_read : Lift.source -> Engine.trouble -> string
(** Why nothing was read of what a person brought, for that person. *)
