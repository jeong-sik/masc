(** One retained tool usage observation. The dispatch registry supplies
    the current inventory. The call counts and timings in this report come
    from one immutable {!Tool_metrics} snapshot. *)

type named = { name : string; public_names : string list }
type measured = { stats : Tool_metrics.tool_stats; public_names : string list }
type observation = Called of measured | Never_called of named

type distribution = { total : int; public : int; visible : int }
type coverage = { visible_called : int; hidden_called : int; outside_catalog_called : int }

type t = private
  { by_tool : measured list
  ; never_called : named list
  ; total_calls : int
  ; registered_count : int
  ; distribution : distribution
  ; coverage : coverage
  ; index : observation Set_util.StringMap.t
  }

val read :
  ?inventory:Tool_dispatch.Snapshot.t ->
  ?public_names:(string -> string list) ->
  unit -> t

val lookup : t -> string -> observation option
(** Look up the internal tool name. Public names annotate an observation.
    An explicit zero is only available for a visible tool in [never_called].
    A missing name has no observation. *)

val measurement : observation -> measured
(** An explicit [Never_called] projects to zero outcomes with no latency. *)

val to_json : t -> Yojson.Safe.t
val of_json : Yojson.Safe.t -> (t, string) result
(** Restore the complete usage index from a published report. Repeated
    identities, contradictory counts and invalid latency populations fail.
    Public names and the top-20 projection never contribute observations. *)

val summary_report :
  ?inventory:Tool_dispatch.Snapshot.t ->
  ?public_names:(string -> string list) ->
  unit ->
  Yojson.Safe.t
(** [summary_report] encodes one [read]. The optional [inventory] pins
    the registry publication. The caller supplies the public projections
    of each internal tool. One tool can have several public names.

    [by_tool] contains every observed internal name. [top_20] selects its
    first twenty rows. [never_called] covers visible tools only. *)
