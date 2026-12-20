(** A fleet sees the whole retained series. A Keeper or SSH pool can
    only see calls attributed to its members. *)

type coverage = All_recorded | Attributed_only [@@deriving enumerate]

type measurement =
  { coverage : coverage
  ; stats : Tool_metrics_series.stat
  }

type absence = Not_requested | Read_failed | Caller_omitted [@@deriving enumerate]

val coverage_code : coverage -> string
val absence_code : absence -> string

type t = Measured of measurement | Unobserved of absence

type source

val source : (Tool_metrics_series.t, string) result option -> source
(** Index the caller rows once. Missing caller identities and a truncated
    caller table are independent facts. *)

val fleet : source -> t
val keeper : source -> string -> t
val pool : source -> string list -> t
(** An omitted member makes the aggregate unobserved. Repeated declarations
    of the same member contribute at most once. Percentiles are unavailable
    when combining two or more nonempty disjoint groups. An overflow in
    the combined observation yields [Unobserved Read_failed] for that pool. *)
