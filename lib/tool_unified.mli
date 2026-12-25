(** One retained tool usage observation. The dispatch registry supplies
    the current inventory. The call counts and timings in this report come
    from one immutable {!Tool_metrics} snapshot. *)

type named = { name : string; public_names : string list }
type measured = { stats : Tool_metrics.tool_stats; public_names : string list }
type observation = Called of measured | Never_called of named

type t = private
  { tools_called : int  (** Names with a call, whether the catalog lists them or not. *)
  ; total_calls : int
  ; registered_count : int
  ; index : observation Set_util.StringMap.t
  }

val read :
  ?inventory:Tool_dispatch.Snapshot.t ->
  ?public_names:(string -> string list) ->
  unit -> t

val lookup : t -> string -> observation option
(** Look up the internal tool name. Public names annotate an observation.
    A visible tool nobody called is [Never_called]. A hidden one and an
    unknown name have no observation. *)

val measurement : observation -> measured
(** An explicit [Never_called] projects to zero outcomes with no latency. *)
