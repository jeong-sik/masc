
val forallb : ('a1 -> bool) -> 'a1 list -> bool

val collect : ('a1 -> bool) -> 'a1 list -> bool -> 'a1 list -> bool * 'a1 list

val separate : ('a1 -> bool) -> 'a1 list -> bool * 'a1 list

type wake =
| Periodic
| Attention
| Deferred of bool

val at_boundary : wake -> bool

val deferred : wake -> bool

type inputs = { source : wake; paused : bool; reactive_enabled : bool;
                proactive_enabled : bool; queued_schedule : bool;
                observed_schedule : bool; approval_carried : bool }

val requested : inputs -> bool

type duty =
| Inspect_backlog
| Serve_schedule
| Carry_approval
| Resume_lane

val duties : bool -> bool -> bool -> bool -> duty list

type refusal =
| Reactions_disabled
| Autonomy_disabled
| No_boundary

type 'a choice =
| Paused of bool
| React of 'a * 'a list * duty list
| Autonomous of bool * duty list
| Skip of refusal

val reactive_work : inputs -> duty list

val autonomous_work : inputs -> duty list

val authorized : inputs -> bool

val fallback : inputs -> bool -> 'a1 choice

val pending : 'a1 list -> bool

val decide : inputs -> 'a1 list -> 'a1 choice

module Cadence :
 sig
  type status =
  | Succeeded
  | Failed
  | Without_turn
  | Blocked
  | Rejected
  | Interrupted
  | Crashed
  | Busy
  | Rested

  type channel =
  | Reactive
  | Scheduled
  | Undecided

  val served : status -> bool -> bool -> bool

  val ran : status -> bool

  val reaction : status -> channel -> bool

  val retry_at_boundary : status -> channel -> bool

  type action =
  | Keep
  | Pull_in
  | Reaction_at_boundary
  | Schedule_alone
  | Self_wake
  | Hold_stage

  val settle : bool -> bool -> wake -> status -> channel -> bool -> action

  type route =
  | Resume
  | Waiting
  | Ordinary

  type launch =
  | Immediately
  | Inspect_pending
  | Sleep

  val next_cycle : route -> bool -> bool -> launch

  type ('stage, 'activity) policy = { initial : 'stage; quiet : 'activity;
                                      reacted : 'activity;
                                      effective : (bool -> 'stage -> 'stage);
                                      next_stage : ('activity -> 'stage ->
                                                   'stage) }

  val initial : ('a1, 'a2) policy -> 'a1

  val quiet : ('a1, 'a2) policy -> 'a2

  val reacted : ('a1, 'a2) policy -> 'a2

  val effective : ('a1, 'a2) policy -> bool -> 'a1 -> 'a1

  val next_stage : ('a1, 'a2) policy -> 'a2 -> 'a1 -> 'a1

  type ('b, 't, 's, 'a) idle = { boundary : 'b; boundary_stage : 's;
                                 first_reaction_at : 't option;
                                 since_self_wake : 'a }

  val boundary : ('a1, 'a2, 'a3, 'a4) idle -> 'a1

  val boundary_stage : ('a1, 'a2, 'a3, 'a4) idle -> 'a3

  val first_reaction_at : ('a1, 'a2, 'a3, 'a4) idle -> 'a2 option

  val since_self_wake : ('a1, 'a2, 'a3, 'a4) idle -> 'a4

  val reset : 'a1 -> 'a3 -> 'a4 -> ('a1, 'a2, 'a3, 'a4) idle

  val stage : ('a3, 'a4) policy -> ('a1, 'a2, 'a3, 'a4) idle -> 'a3

  val advance :
    ('a3, 'a4) policy -> 'a2 -> 'a1 -> action -> ('a1, 'a2, 'a3, 'a4) idle ->
    ('a1, 'a2, 'a3, 'a4) idle
 end

module Receipt :
 sig
  type terminal =
  | Retained
  | Withdrawn
  | Followup_failed
  | Confirmed

  val resolved : terminal -> bool

  val confirmed : terminal -> bool

  type batch =
  | Incomplete
  | Released
  | Delivered

  val summarize : terminal list -> batch

  val settled : batch -> bool

  val complete : batch -> bool
 end

module Checkpoint :
 sig
  type source =
  | Attention_delivered
  | Preserve_and_rotate

  type action =
  | Attempt_ack
  | Keep_pending
  | Release_withdrawn

  val may_ack : source -> bool

  val decide : source -> bool -> action
 end
