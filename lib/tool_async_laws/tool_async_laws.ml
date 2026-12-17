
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

(** val phase_equal :
    ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a1, 'a2) phase -> ('a1,
    'a2) phase -> bool **)

let phase_equal eq_handle eq_exit before after =
  match before with
  | Prepared ->
    (match after with
     | Prepared -> true
     | Create_requested -> false
     | Created _ -> false
     | Start_requested _ -> false
     | Running _ -> false
     | Exited (_, _) -> false
     | Cancelled_before_start _ -> false
     | Cancelled_unconfirmed_launch -> false)
  | Create_requested ->
    (match after with
     | Prepared -> false
     | Create_requested -> true
     | Created _ -> false
     | Start_requested _ -> false
     | Running _ -> false
     | Exited (_, _) -> false
     | Cancelled_before_start _ -> false
     | Cancelled_unconfirmed_launch -> false)
  | Created lhs ->
    (match after with
     | Prepared -> false
     | Create_requested -> false
     | Created rhs -> eq_handle lhs rhs
     | Start_requested _ -> false
     | Running _ -> false
     | Exited (_, _) -> false
     | Cancelled_before_start _ -> false
     | Cancelled_unconfirmed_launch -> false)
  | Start_requested lhs ->
    (match after with
     | Prepared -> false
     | Create_requested -> false
     | Created _ -> false
     | Start_requested rhs -> eq_handle lhs rhs
     | Running _ -> false
     | Exited (_, _) -> false
     | Cancelled_before_start _ -> false
     | Cancelled_unconfirmed_launch -> false)
  | Running lhs ->
    (match after with
     | Prepared -> false
     | Create_requested -> false
     | Created _ -> false
     | Start_requested _ -> false
     | Running rhs -> eq_handle lhs rhs
     | Exited (_, _) -> false
     | Cancelled_before_start _ -> false
     | Cancelled_unconfirmed_launch -> false)
  | Exited (lhs_handle, lhs_exit) ->
    (match after with
     | Prepared -> false
     | Create_requested -> false
     | Created _ -> false
     | Start_requested _ -> false
     | Running _ -> false
     | Exited (rhs_handle, rhs_exit) ->
       (&&) (eq_handle lhs_handle rhs_handle) (eq_exit lhs_exit rhs_exit)
     | Cancelled_before_start _ -> false
     | Cancelled_unconfirmed_launch -> false)
  | Cancelled_before_start handle ->
    (match handle with
     | Some lhs ->
       (match after with
        | Prepared -> false
        | Create_requested -> false
        | Created _ -> false
        | Start_requested _ -> false
        | Running _ -> false
        | Exited (_, _) -> false
        | Cancelled_before_start handle0 ->
          (match handle0 with
           | Some rhs -> eq_handle lhs rhs
           | None -> false)
        | Cancelled_unconfirmed_launch -> false)
     | None ->
       (match after with
        | Prepared -> false
        | Create_requested -> false
        | Created _ -> false
        | Start_requested _ -> false
        | Running _ -> false
        | Exited (_, _) -> false
        | Cancelled_before_start handle0 ->
          (match handle0 with
           | Some _ -> false
           | None -> true)
        | Cancelled_unconfirmed_launch -> false))
  | Cancelled_unconfirmed_launch ->
    (match after with
     | Prepared -> false
     | Create_requested -> false
     | Created _ -> false
     | Start_requested _ -> false
     | Running _ -> false
     | Exited (_, _) -> false
     | Cancelled_before_start _ -> false
     | Cancelled_unconfirmed_launch -> true)

(** val phase_transition :
    ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a1, 'a2) phase -> ('a1,
    'a2) phase -> bool **)

let phase_transition eq_handle eq_exit before after =
  if phase_equal eq_handle eq_exit before after
  then true
  else (match before with
        | Prepared ->
          (match after with
           | Prepared -> false
           | Create_requested -> true
           | Created _ -> false
           | Start_requested _ -> false
           | Running _ -> false
           | Exited (_, _) -> false
           | Cancelled_before_start handle ->
             (match handle with
              | Some _ -> false
              | None -> true)
           | Cancelled_unconfirmed_launch -> false)
        | Create_requested ->
          (match after with
           | Prepared -> false
           | Create_requested -> false
           | Created _ -> true
           | Start_requested _ -> false
           | Running _ -> false
           | Exited (_, _) -> false
           | Cancelled_before_start _ -> false
           | Cancelled_unconfirmed_launch -> true)
        | Created handle ->
          (match after with
           | Prepared -> false
           | Create_requested -> false
           | Created _ -> false
           | Start_requested next -> eq_handle handle next
           | Running _ -> false
           | Exited (_, _) -> false
           | Cancelled_before_start handle0 ->
             (match handle0 with
              | Some next -> eq_handle handle next
              | None -> false)
           | Cancelled_unconfirmed_launch -> true)
        | Start_requested handle ->
          (match after with
           | Prepared -> false
           | Create_requested -> false
           | Created _ -> false
           | Start_requested _ -> false
           | Running next -> eq_handle handle next
           | Exited (next, _) -> eq_handle handle next
           | Cancelled_before_start _ -> false
           | Cancelled_unconfirmed_launch -> true)
        | Running handle ->
          (match after with
           | Prepared -> false
           | Create_requested -> false
           | Created _ -> false
           | Start_requested _ -> false
           | Running _ -> false
           | Exited (next, _) -> eq_handle handle next
           | Cancelled_before_start _ -> false
           | Cancelled_unconfirmed_launch -> true)
        | Exited (_, _) -> false
        | Cancelled_before_start _ -> false
        | Cancelled_unconfirmed_launch -> false)

(** val result_ready : ('a1, 'a2) phase -> outputs -> bool **)

let result_ready current result =
  match current with
  | Prepared ->
    (match result with
     | No_outputs -> false
     | Complete_outputs -> false
     | Unavailable_outputs -> false)
  | Create_requested ->
    (match result with
     | No_outputs -> false
     | Complete_outputs -> false
     | Unavailable_outputs -> false)
  | Created _ ->
    (match result with
     | No_outputs -> false
     | Complete_outputs -> false
     | Unavailable_outputs -> false)
  | Start_requested _ ->
    (match result with
     | No_outputs -> false
     | Complete_outputs -> false
     | Unavailable_outputs -> false)
  | Running _ ->
    (match result with
     | No_outputs -> false
     | Complete_outputs -> false
     | Unavailable_outputs -> true)
  | Exited (_, _) ->
    (match result with
     | No_outputs -> false
     | Complete_outputs -> true
     | Unavailable_outputs -> true)
  | Cancelled_before_start _ ->
    (match result with
     | No_outputs -> true
     | Complete_outputs -> false
     | Unavailable_outputs -> false)
  | Cancelled_unconfirmed_launch ->
    (match result with
     | No_outputs -> true
     | Complete_outputs -> false
     | Unavailable_outputs -> false)

(** val decide_start : ('a1, 'a2) phase -> bool -> start_decision **)

let decide_start current cancel_requested =
  match current with
  | Prepared ->
    if cancel_requested then Reconcile_existing else Launch_prepared
  | Create_requested -> Reconcile_existing
  | Created _ -> Reconcile_existing
  | Start_requested _ -> Reconcile_existing
  | Running _ -> Reconcile_existing
  | Exited (_, _) -> Reconcile_existing
  | Cancelled_before_start _ -> Reconcile_existing
  | Cancelled_unconfirmed_launch -> Reconcile_existing
