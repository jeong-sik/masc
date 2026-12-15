
(** val negb : bool -> bool **)

let negb = function
| true -> false
| false -> true



(** val existsb : ('a1 -> bool) -> 'a1 list -> bool **)

let existsb f =
  let rec existsb0 = function
  | [] -> false
  | a :: l0 -> (||) (f a) (existsb0 l0)
  in existsb0

(** val filter : ('a1 -> bool) -> 'a1 list -> 'a1 list **)

let filter f =
  let rec filter0 = function
  | [] -> []
  | x :: l0 -> if f x then x :: (filter0 l0) else filter0 l0
  in filter0

type lifecycle_phase =
| Lp_booting
| Lp_serving
| Lp_draining
| Lp_stopped

(** val all_lifecycle_phases : lifecycle_phase list **)

let all_lifecycle_phases =
  Lp_booting :: (Lp_serving :: (Lp_draining :: (Lp_stopped :: [])))

type lifecycle_event =
| Le_boot_complete
| Le_start_draining
| Le_stop

(** val all_lifecycle_events : lifecycle_event list **)

let all_lifecycle_events =
  Le_boot_complete :: (Le_start_draining :: (Le_stop :: []))

type lifecycle_transition =
| Lt_applied of lifecycle_phase
| Lt_ignored of lifecycle_phase * lifecycle_event

(** val lifecycle_apply_event :
    lifecycle_phase -> lifecycle_event -> lifecycle_transition **)

let lifecycle_apply_event cur ev =
  match cur with
  | Lp_booting ->
    (match ev with
     | Le_boot_complete -> Lt_applied Lp_serving
     | Le_start_draining -> Lt_ignored (Lp_booting, Le_start_draining)
     | Le_stop -> Lt_ignored (Lp_booting, Le_stop))
  | Lp_serving ->
    (match ev with
     | Le_boot_complete -> Lt_ignored (Lp_serving, Le_boot_complete)
     | Le_start_draining -> Lt_applied Lp_draining
     | Le_stop -> Lt_ignored (Lp_serving, Le_stop))
  | Lp_draining ->
    (match ev with
     | Le_boot_complete -> Lt_ignored (Lp_draining, Le_boot_complete)
     | Le_start_draining -> Lt_ignored (Lp_draining, Le_start_draining)
     | Le_stop -> Lt_applied Lp_stopped)
  | Lp_stopped ->
    (match ev with
     | Le_boot_complete -> Lt_ignored (Lp_stopped, Le_boot_complete)
     | Le_start_draining -> Lt_ignored (Lp_stopped, Le_start_draining)
     | Le_stop -> Lt_ignored (Lp_stopped, Le_stop))

(** val lifecycle_apply_event_lossy :
    lifecycle_phase -> lifecycle_event -> lifecycle_phase **)

let lifecycle_apply_event_lossy cur ev =
  match lifecycle_apply_event cur ev with
  | Lt_applied p -> p
  | Lt_ignored (p, _) -> p

type readiness_phase =
| Rp_not_ready
| Rp_ready

(** val all_readiness_phases : readiness_phase list **)

let all_readiness_phases =
  Rp_not_ready :: (Rp_ready :: [])

type readiness_event =
| Re_set_ready
| Re_set_not_ready

(** val all_readiness_events : readiness_event list **)

let all_readiness_events =
  Re_set_ready :: (Re_set_not_ready :: [])

type readiness_transition =
| Rt_applied of readiness_phase
| Rt_ignored of readiness_phase * readiness_event

(** val readiness_apply_event :
    readiness_phase -> readiness_event -> readiness_transition **)

let readiness_apply_event cur ev =
  match cur with
  | Rp_not_ready ->
    (match ev with
     | Re_set_ready -> Rt_applied Rp_ready
     | Re_set_not_ready -> Rt_ignored (Rp_not_ready, Re_set_not_ready))
  | Rp_ready ->
    (match ev with
     | Re_set_ready -> Rt_ignored (Rp_ready, Re_set_ready)
     | Re_set_not_ready -> Rt_applied Rp_not_ready)

(** val readiness_apply_event_lossy :
    readiness_phase -> readiness_event -> readiness_phase **)

let readiness_apply_event_lossy cur ev =
  match readiness_apply_event cur ev with
  | Rt_applied p -> p
  | Rt_ignored (p, _) -> p

type invariant_violation =
| Iv_ready_while_booting
| Iv_stopped_while_ready
| Iv_pending_while_stopped

(** val all_invariant_violations : invariant_violation list **)

let all_invariant_violations =
  Iv_ready_while_booting :: (Iv_stopped_while_ready :: (Iv_pending_while_stopped :: []))

type product_core = { pc_lifecycle : lifecycle_phase; pc_has_pending : 
                      bool; pc_readiness : readiness_phase;
                      pc_has_error : bool }

(** val initial_product_core : product_core **)

let initial_product_core =
  { pc_lifecycle = Lp_booting; pc_has_pending = false; pc_readiness =
    Rp_not_ready; pc_has_error = false }

(** val check_product_violations :
    product_core -> invariant_violation list **)

let check_product_violations s =
  let v3 =
    if s.pc_has_pending
    then (match s.pc_lifecycle with
          | Lp_booting -> []
          | Lp_serving -> []
          | Lp_draining -> []
          | Lp_stopped -> Iv_pending_while_stopped :: [])
    else []
  in
  let v2 =
    match s.pc_lifecycle with
    | Lp_booting -> v3
    | Lp_serving -> v3
    | Lp_draining -> v3
    | Lp_stopped ->
      (match s.pc_readiness with
       | Rp_not_ready -> v3
       | Rp_ready -> Iv_stopped_while_ready :: v3)
  in
  (match s.pc_readiness with
   | Rp_not_ready -> v2
   | Rp_ready ->
     (match s.pc_lifecycle with
      | Lp_booting -> Iv_ready_while_booting :: v2
      | Lp_serving -> v2
      | Lp_draining -> v2
      | Lp_stopped -> v2))

(** val product_invariants_ok : product_core -> bool **)

let product_invariants_ok s =
  match check_product_violations s with
  | [] -> true
  | _ :: _ -> false

type core_step_result =
| Csr_ok of product_core
| Csr_err of invariant_violation list

(** val core_step_is_ok : core_step_result -> bool **)

let core_step_is_ok = function
| Csr_ok _ -> true
| Csr_err _ -> false

(** val validate_product_core : product_core -> core_step_result **)

let validate_product_core cand =
  match check_product_violations cand with
  | [] -> Csr_ok cand
  | v :: vs -> Csr_err (v :: vs)

(** val step_lifecycle_core :
    product_core -> lifecycle_event -> core_step_result **)

let step_lifecycle_core s ev =
  let new_lc = lifecycle_apply_event_lossy s.pc_lifecycle ev in
  validate_product_core { pc_lifecycle = new_lc; pc_has_pending =
    s.pc_has_pending; pc_readiness = s.pc_readiness; pc_has_error =
    s.pc_has_error }

(** val step_lazy_core : product_core -> bool -> core_step_result **)

let step_lazy_core s new_has_pending =
  validate_product_core { pc_lifecycle = s.pc_lifecycle; pc_has_pending =
    new_has_pending; pc_readiness = s.pc_readiness; pc_has_error =
    s.pc_has_error }

(** val step_readiness_core :
    product_core -> readiness_event -> core_step_result **)

let step_readiness_core s ev =
  let new_rd = readiness_apply_event_lossy s.pc_readiness ev in
  validate_product_core { pc_lifecycle = s.pc_lifecycle; pc_has_pending =
    s.pc_has_pending; pc_readiness = new_rd; pc_has_error = s.pc_has_error }

type startup_phase =
| Sp_blocking
| Sp_lazy
| Sp_ready
| Sp_degraded

(** val all_startup_phases : startup_phase list **)

let all_startup_phases =
  Sp_blocking :: (Sp_lazy :: (Sp_ready :: (Sp_degraded :: [])))

(** val derive_startup_phase : product_core -> startup_phase **)

let derive_startup_phase s =
  match s.pc_lifecycle with
  | Lp_booting -> Sp_blocking
  | Lp_serving ->
    (match s.pc_readiness with
     | Rp_not_ready -> Sp_blocking
     | Rp_ready ->
       if s.pc_has_error
       then Sp_degraded
       else if s.pc_has_pending then Sp_lazy else Sp_ready)
  | Lp_draining ->
    (match s.pc_readiness with
     | Rp_not_ready -> Sp_blocking
     | Rp_ready -> Sp_ready)
  | Lp_stopped -> Sp_blocking

module Inventory =
 struct
  (** val outstanding : ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 list -> bool **)

  let outstanding eqb name tasks =
    existsb (eqb name) tasks

  (** val unique : ('a1 -> 'a1 -> bool) -> 'a1 list -> bool **)

  let unique eqb =
    let rec unique0 = function
    | [] -> true
    | task :: rest -> (&&) (negb (outstanding eqb task rest)) (unique0 rest)
    in unique0

  (** val may_start : ('a1 -> 'a1 -> bool) -> 'a1 list -> 'a1 list -> bool **)

  let may_start eqb pending incoming =
    match pending with
    | [] -> unique eqb incoming
    | _ :: _ -> false

  (** val remove : ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 list -> 'a1 list **)

  let remove eqb name tasks =
    filter (fun task -> negb (eqb name task)) tasks
 end
