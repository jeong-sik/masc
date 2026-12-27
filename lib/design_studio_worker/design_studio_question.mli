(** The question of a round as the host puts it before a person, and what the
    host says came of it. Both have the shapes of the host's requests
    ([docs/guides/lane-addon-toml.md]). *)

module Decides = Design_studio_decides
module Designs = Design_studio_designs
module Rounds = Design_studio_rounds
module Store = Design_studio_store

val request : Designs.t -> Rounds.t -> Yojson.Safe.t
(** It is kept with the round and listed as it was written then. The host takes
    other words under the same name for another question. *)

val above : Rounds.t -> (Decides.t * string) option
(** What the person decides, and what stands above the question: that, and what
    else was measured to differ or to be the same. *)

val label : int -> string
(** What the person sees at this place of the lot. The first one is 0. *)

type t
(** The questions of a store as the host hears of them. *)

val create : Store.t -> t

val listing : t -> after:string option -> (Yojson.Safe.t, string) result
(** What the host is to ask, and what it is to ask no longer: one page, in the
    order of the names. *)

val delivered : t -> now:float -> string -> Yojson.Safe.t -> (Yojson.Safe.t, string) result
(** What came of the request with this name. An answer is on the disk before it
    is accepted. With an [Error] the host keeps it and brings it again. *)
