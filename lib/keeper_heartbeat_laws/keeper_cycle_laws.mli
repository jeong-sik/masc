
val collect :
  ('a1 -> bool) -> 'a1 list -> bool -> 'a1 list -> bool * 'a1 list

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
