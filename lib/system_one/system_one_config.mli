(** System One decision routes and independent content opt-ins.
    A named order reuses its provider accounts. A decision server obtains
    its bearer key from the variable named by the operator. *)

type destinations = System_one_client.destinations
(** The nonempty route selected for one job. *)

type unavailable_reason =
  | Lane_disabled  (** [\[system_one\] enabled = false] *)
  | Policy_changed  (** A save replaced the selected route or its permissions. *)
  | Order_unavailable of string
  | Route_unconfigured
      (** The workspace selected neither a job route nor a common route. *)
  | No_armed_destination
      (** none of the variables the destinations name holds a key *)
  | Board_attention_disabled  (** [\[system_one\] board_attention = false] *)
  | Context_review_disabled
  | Skill_applicability_disabled
  | Workspace_memory_selection_disabled
  | Keeper_excluded
      (** the keeper is named in [\[system_one\] excluded_keepers]: nothing of
          it reaches the vendor, whichever gate asks *)
  | Access_unpublished
      (** the process has not published its account access, so it cannot tell
          whether it may send with the keys of its host *)
  | Host_account_not_shared
      (** the host shares its accounts only with a call of its operator, and
          the key each destination names is one (plan D4c) *)

val unavailable_reason_to_string : unavailable_reason -> string

type t

val current : unit -> t
(** Take the policy from the same atomic publication as the runtime orders.
    One decision or batch keeps the same route, exclusions and Board threshold.
    Until a valid configuration has been loaded the embedded settings can
    be displayed, but no destination can be armed. *)

val is_current : t -> bool
(** Check again before asking after an intervening wait, e.g. a batch claim. *)

val enabled_jobs : t -> Runtime_schema.system_one_job list
(** The independent job switches, before applying the lane switch and keys. *)

val configured_route :
  t -> Runtime_schema.system_one_job -> Runtime_schema.system_one_route option
(** A job's explicit route, otherwise the workspace's common route.
    [None] leaves the job without a recipient. *)

val unarmed_destinations : unit -> Runtime_schema.system_one_destination list
(** Servers without a key among the enabled jobs, for boot diagnostics.
    Empty if the entire lane is off or has no keys. *)

val lane_destinations :
  account_request:Runtime_account_access.request ->
  t -> Runtime_schema.system_one_job -> (destinations, unavailable_reason) result
(** Check access to host accounts before reading any key. Settings and
    health use this to inspect one route as the operator. *)

val for_keeper :
  t -> Runtime_schema.system_one_job -> keeper_id:string ->
  (destinations, unavailable_reason) result
(** Also enforce the independent opt-in, Keeper exclusion and operator
    ownership before arming a route. Only Board attention defaults to on.
    Skill advice grants no execution permission. *)

val refresh_unsent :
  t -> Runtime_schema.system_one_job -> keeper_id:string ->
  destinations -> System_one_client.failure -> destinations option
(** After a withdrawal before the first dispatch, recheck this Keeper and
    the entire route under the new settings. Return fresh permissions only
    if the job still has precisely the same recipients. *)

val is_excluded : t -> keeper_id:string -> bool
(** The Keeper is excluded from all System One jobs. *)

val board_attention_confidence_floor : t -> float
(** Minimum server confidence for an eligible decision to settle. A
    relevant discovery comment still needs the full Board judgment. *)

val unknown_excluded_keepers : known:string list -> string list
(** The names in [\[system_one\].excluded_keepers] that are not in [known],
    the keepers of the base path: each excludes nobody and is reported at
    boot. *)
