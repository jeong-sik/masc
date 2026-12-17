
type ('h, 'e) phase =
| Prepared
| Create_requested
| Created of 'h
| Start_requested of 'h
| Running of 'h
| Exited of 'h * 'e
| Cancelled_before_start of 'h option
| Cancelled_unconfirmed_launch

type outputs =
| No_outputs
| Complete_outputs
| Unavailable_outputs

type start_decision =
| Launch_prepared
| Reconcile_existing

val phase_equal :
  ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a1, 'a2) phase -> ('a1,
  'a2) phase -> bool

val phase_transition :
  ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a1, 'a2) phase -> ('a1,
  'a2) phase -> bool

val result_ready : ('a1, 'a2) phase -> outputs -> bool

val decide_start : ('a1, 'a2) phase -> bool -> start_decision
