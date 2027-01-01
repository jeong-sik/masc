(** Common evidence for a question no Exact slot answered. Retain only
    the declared slot IDs and closed outcomes. Model text, schema errors
    and the question must not appear in diagnostics. *)
type rejection = Unfinished | Not_json | Invalid
type t

val collect
  :  (Exact_lane_slots.t, (rejection, 'error) Exact_lane_slots.failure) Exact_lane_walk.ruled_out list
  -> t

val input_too_large : t -> bool
(** True only for a nonempty walk of explicit input size refusals. *)

val describe : invalid:string -> t -> string
(** The caller supplies a constant description of an invalid answer. *)
