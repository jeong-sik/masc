(** Provider-reported usage in Exact run and individual attempt records. *)
type t = Agent_core.Types.api_usage

val to_yojson : t -> Yojson.Safe.t
val of_yojson : Yojson.Safe.t -> (t, string) result
