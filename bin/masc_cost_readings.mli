(** Recorded cost readings selected within a report's time window. An
    automatic identity claimed more than once never contributes to a
    subtotal, even when only one claim passes the Task or agent filter. *)

type 'a t

val empty : 'a t

val add :
  window:(float * float) option ->
  include_manual:bool ->
  select:(Cost_ledger.t -> Cost_ledger.observed_usage -> 'a option) ->
  'a t -> Yojson.Safe.t -> ('a t, string) result
(** Ignores raw observations. Applies the inclusive window before checking
    claims. Manual rows lack an automatic identity and are kept separately.
    A rejected row can only be excluded by a unique, readable timestamp. *)

val selected : 'a t -> 'a list * int
(** Unambiguous selected readings and the count of conflicting identities
    touching the selection. *)
