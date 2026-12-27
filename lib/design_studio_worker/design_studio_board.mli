(** What the board of the dashboard shows, in the shapes that it reads
    ([dashboard/src/workspaces/design-board/design-answers.ts]). The tests of
    both sides read [dashboard/src/api/fixtures/design-studio-answers.json]: a
    word that is new here has to stand there, too. It recommends nothing: what
    was measured belongs to a draft, and to no question. An [Error] is the
    trouble with the records. *)

module Designs = Design_studio_designs
module Drafts = Design_studio_drafts
module Kit = Design_studio_kit
module Pins = Design_studio_pins

val front : Kit.t -> from:int -> (Yojson.Safe.t, string) result
(** The questions that wait for a person, the oldest first, and all designs that
    have a draft, those with the newest first. [from] counts in both. *)

val design : Kit.t -> Designs.t -> from:int -> (Yojson.Safe.t, string) result
(** Its drafts, what people were asked, the words that they left at places of its
    pictures and what went out, the newest first. [from] counts in all four. *)

val since : Kit.t -> Designs.t -> Drafts.t -> (Yojson.Safe.t, string) result
(** The places where a draft looks otherwise than the one that it was made
    from: where an edit is seen, and what nobody asked for. When the engine that
    answers now has to draw one of them first, nobody waits for that. This
    [Error] says to a person why nobody can tell, or that it takes a moment. *)

val pin : Pins.t -> Yojson.Safe.t
