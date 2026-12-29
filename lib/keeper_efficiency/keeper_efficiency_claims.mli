(** Resolved automatic observations in a monthly window. The journal of a
    day is most recent first. An immutable tail is shared across appends. *)

type reading = {
  key : Cost_ledger.inference_key;
  keeper : string;
  measured : Cost_ledger.observed_usage;
  cache_read : int option;
  cache_creation : int option;
}

val to_json : reading -> Yojson.Safe.t
val of_json : Yojson.Safe.t -> (reading, string) result

type 'a index

val update :
  empty:'a ->
  credit:('a -> reading -> 'a) ->
  previous:'a index option ->
  (string * reading list) list -> 'a index
(** Each date occurs once and each list contains only its automatic
    settlements. Read only the appended entries when the prefix is intact.
    Replacing or dropping a day rebuilds from the remaining observations.
    A second claim removes the first contribution without subtracting from
    a rounded, saturated or already incomplete sum. *)

val visible :
  reads_keeper:(string -> bool) ->
  credit:('a -> reading -> 'a) ->
  reject:('a -> string -> 'a) ->
  'a index -> 'a * int
(** Start with the per-owner subtotals of globally unique keys. Resolve
    shared keys within the reader's scope, returning the number of visible
    rows rejected for conflicts. Filter the resulting totals by owner before
    presenting them. *)
