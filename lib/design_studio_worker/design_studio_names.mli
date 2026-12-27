(** The last draft and the last version that were given out under the name of
    each design, a file for each name. They lie beside the tables and outlive a
    change of them, so that [slow-bread/4] never means two things. *)

type t

val create : string -> t
(** In this folder. *)

type last = { draft : int; version : Design_records_laws.version option }

type claim =
  | Ours  (** Nothing was given out under it yet. *)
  | Used of last

val claim : t -> string -> (claim, string) result
(** Takes a name for a new design. When it is stopped before the design is
    written down, the same name can be taken again. *)

val first_free : t -> string -> (string, string) result
(** Takes this name for a new design, or the first of [house-2], [house-3] and
    so on that nothing was given out under. *)

val last : t -> string -> (last, string) result
(** [Error] for a name that was never taken: nobody can tell then which numbers
    are free. *)

val give_out : t -> string -> last -> (unit, string) result
(** To be written before the draft or the release that has the number is kept. A
    stop in between passes over a number. *)
