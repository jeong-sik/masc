(** Gives a draft out: files under a version that need nothing of the studio.
    They are kept before the version is given out, so a call that fails uses
    none. The same draft is the same release, until somebody chooses it. *)

module Drafts = Design_studio_drafts
module Kit = Design_studio_kit
module Releases = Design_studio_releases
module Reply = Design_studio_reply
module Tools = Design_studio_tools

val next : Kit.t -> Drafts.t -> (Releases.next, Reply.refusal) result
(** What this draft would go out as. *)

val answer : Kit.t -> keeper:string -> Tools.release -> (Reply.answer, Reply.refusal) result
(** With the tar. *)
