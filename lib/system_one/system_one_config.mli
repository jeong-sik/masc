(** System One decision routes and independent content opt-ins.
    A named order reuses its provider accounts. A decision server obtains
    its bearer key from the variable named by the operator. *)

type destinations = System_one_client.destinations
(** The nonempty route selected for one job. *)

type unavailable_reason =
  | Lane_disabled  (** [\[system_one\] enabled = false] *)
  | Order_unavailable of string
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
(** Take one published policy for a decision or a batch. Server selection,
    exclusions and the Board confidence floor then belong to the same load. *)

val enabled_jobs : t -> Runtime_schema.system_one_job list
(** The independent job switches, before applying the lane switch and keys. *)

val configured_route :
  t -> Runtime_schema.system_one_job -> Runtime_schema.system_one_route
(** The route for this job, without credentials. A job that has no
    route uses the common list. An explicit route never appends that list. *)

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

val is_excluded : t -> keeper_id:string -> bool
(** The Keeper is excluded from all System One jobs. *)

val board_attention_confidence_floor : t -> float
(** Minimum server confidence for an eligible decision to settle. A
    relevant discovery comment still needs the full Board judgment. *)

val unknown_excluded_keepers : known:string list -> string list
(** The names in [\[system_one\].excluded_keepers] that are not in [known],
    the keepers of the base path: each excludes nobody and is reported at
    boot. *)
