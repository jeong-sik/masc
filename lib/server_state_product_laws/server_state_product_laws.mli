
val negb : bool -> bool



val existsb : ('a1 -> bool) -> 'a1 list -> bool

val filter : ('a1 -> bool) -> 'a1 list -> 'a1 list

type lifecycle_phase =
| Lp_booting
| Lp_serving
| Lp_draining
| Lp_stopped

val all_lifecycle_phases : lifecycle_phase list

type lifecycle_event =
| Le_boot_complete
| Le_start_draining
| Le_stop

val all_lifecycle_events : lifecycle_event list

type lifecycle_transition =
| Lt_applied of lifecycle_phase
| Lt_ignored of lifecycle_phase * lifecycle_event

val lifecycle_apply_event :
  lifecycle_phase -> lifecycle_event -> lifecycle_transition

val lifecycle_apply_event_lossy :
  lifecycle_phase -> lifecycle_event -> lifecycle_phase

type readiness_phase =
| Rp_not_ready
| Rp_ready

val all_readiness_phases : readiness_phase list

type readiness_event =
| Re_set_ready
| Re_set_not_ready

val all_readiness_events : readiness_event list

type readiness_transition =
| Rt_applied of readiness_phase
| Rt_ignored of readiness_phase * readiness_event

val readiness_apply_event :
  readiness_phase -> readiness_event -> readiness_transition

val readiness_apply_event_lossy :
  readiness_phase -> readiness_event -> readiness_phase

type invariant_violation =
| Iv_ready_while_booting
| Iv_stopped_while_ready
| Iv_pending_while_stopped

val all_invariant_violations : invariant_violation list

type product_core = { pc_lifecycle : lifecycle_phase; pc_has_pending : 
                      bool; pc_readiness : readiness_phase;
                      pc_has_error : bool }

val initial_product_core : product_core

val check_product_violations : product_core -> invariant_violation list

val product_invariants_ok : product_core -> bool

type core_step_result =
| Csr_ok of product_core
| Csr_err of invariant_violation list

val core_step_is_ok : core_step_result -> bool

val validate_product_core : product_core -> core_step_result

val step_lifecycle_core : product_core -> lifecycle_event -> core_step_result

val step_lazy_core : product_core -> bool -> core_step_result

val step_readiness_core : product_core -> readiness_event -> core_step_result

type startup_phase =
| Sp_blocking
| Sp_lazy
| Sp_ready
| Sp_degraded

val all_startup_phases : startup_phase list

val derive_startup_phase : product_core -> startup_phase

module Inventory :
 sig
  val outstanding : ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 list -> bool

  val unique : ('a1 -> 'a1 -> bool) -> 'a1 list -> bool

  val may_start : ('a1 -> 'a1 -> bool) -> 'a1 list -> 'a1 list -> bool

  val remove : ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 list -> 'a1 list
 end
