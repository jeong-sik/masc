(** What the board of the dashboard shows, in the shapes that it reads
    ([dashboard/src/workspaces/design-board/design-answers.ts]). It recommends
    nothing: what was measured belongs to a draft, and to no question. An
    [Error] is the trouble with the records. *)

module Designs = Design_studio_designs
module Kit = Design_studio_kit

val front : Kit.t -> from:int -> (Yojson.Safe.t, string) result
(** The questions that wait for a person, the oldest first, and all designs that
    have a draft, those with the newest first. [from] counts in both. *)

val design : Kit.t -> Designs.t -> from:int -> (Yojson.Safe.t, string) result
(** Its drafts and what people were asked, the newest first. [from] counts in
    both. *)
