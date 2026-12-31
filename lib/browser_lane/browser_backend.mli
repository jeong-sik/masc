(** Who owns the browser a connection reaches: the unit one browser worker
    serves. A failure stays
    with the one who owns the browser, so the worker boundary follows it.

    The transport stays on the client. A new source is a new constructor,
    and every reader matches on [t] without a catch-all. *)

(** [all] (derived) lists every source in constructor order, which is the
    order an automatic choice prefers them in: an operator who declared masc's
    own browser beside ego lite signed in there for the Keepers. *)
type t =
  | Masc
      (** a task space of the Chromium masc runs itself
          (RFC-browser-of-mascs-own). It answers the same SDK as ego lite. *)
  | Ego  (** the ego lite task space masc opens *)
[@@deriving enumerate]

(** The lane a Keeper names for this source. *)
val lane : t -> Browser_lane_name.t

(** The id of the one Profile of masc's own browser
    ([PROFILE] in tools/browser/src/space.ts). *)
val masc_profile : string

(** Whether a Space can be opened in the Profile of this id there. The Profiles
    of ego lite are the person's, and only ego lite knows which it has. *)
val may_have_profile : t -> string -> bool

val to_wire : t -> string

(** [None] for any string that is not exactly a source's wire name. *)
val of_wire : string -> t option

(** Every wire name, for the error text about a string that is no source. *)
val expected : string
