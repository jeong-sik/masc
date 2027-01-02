(** What the board of the dashboard shows, in the shapes that it reads
    ([dashboard/src/workspaces/design-board/design-answers.ts]). The tests of
    both sides read [dashboard/src/api/fixtures/design-studio-answers.json]: a
    word that is new here has to stand there, too. It recommends nothing: what
    was measured belongs to a draft, and to no question. An [Error] is the
    trouble with the records.

    A draft that is shown here without a drawing gets one: it is told as being
    drawn, and is drawn when it is its turn. Nobody has to ask for it. *)

module Designs = Design_studio_designs
module Kit = Design_studio_kit
module Pins = Design_studio_pins

val of_the_engine : Design_studio_engine.trouble -> string
(** Why it drew nothing, for a person to read. *)

val why_not : Design_studio_drawings.trouble -> string
(** Why a draft has no drawing, in the same way. *)

val at_once : int
(** Maximum number of entries from one list per board read. *)

val front : Kit.t -> from:int -> (Yojson.Safe.t, string) result
(** The questions that wait for a person, the oldest first, and all designs that
    have a draft, those with the newest first. [from] counts in both. *)

val project : Kit.t -> string -> (Yojson.Safe.t, string) result
(** What the designs of the project have in common ({!Design_studio_in_common}):
    each foundation with a specimen, the parts, and the draft that stands for
    each design, with its pictures. [keepers] come into all of them. All else
    about the designs comes with {!front}. A project that is not there has
    nothing. *)

val design : Kit.t -> Designs.t -> from:int -> (Yojson.Safe.t, string) result
(** Its drafts, what people were asked, the words that they left at places of its
    pictures and what went out, the newest first. [from] counts in all four. *)

val pin : Pins.t -> Yojson.Safe.t
