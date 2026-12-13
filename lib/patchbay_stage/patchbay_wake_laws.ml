
type wake_mode =
| Wake_steer
| Wake_now
| Wake_at_tick
| Wake_carry

(** val all_wake_modes : wake_mode list **)

let all_wake_modes =
  Wake_steer :: (Wake_now :: (Wake_at_tick :: (Wake_carry :: [])))

type target_kind =
| Turn_bearing
| Turnless

(** val all_target_kinds : target_kind list **)

let all_target_kinds =
  Turn_bearing :: (Turnless :: [])

type hold =
| No_hold
| Held_same of bool
| Held_other

(** val all_holds : hold list **)

let all_holds =
  No_hold :: ((Held_same false) :: ((Held_same true) :: (Held_other :: [])))

type decision =
| Deliver
| Coalesce
| Block_announce
| Block_quiet

(** val all_decisions : decision list **)

let all_decisions =
  Deliver :: (Coalesce :: (Block_announce :: (Block_quiet :: [])))

type hold_update =
| Store_new_value
| Keep_hold
| Mark_announced

(** val all_hold_updates : hold_update list **)

let all_hold_updates =
  Store_new_value :: (Keep_hold :: (Mark_announced :: []))

type content_seen =
| Content_unseen
| Content_same
| Content_changed

(** val all_content_seen : content_seen list **)

let all_content_seen =
  Content_unseen :: (Content_same :: (Content_changed :: []))

type progress_step =
| Count_progress
| Skip_progress

(** val all_progress_steps : progress_step list **)

let all_progress_steps =
  Count_progress :: (Skip_progress :: [])

(** val decide : wake_mode -> target_kind -> bool -> hold -> decision **)

let decide w t pending h =
  match t with
  | Turn_bearing ->
    (match w with
     | Wake_steer ->
       if pending
       then Coalesce
       else (match h with
             | No_hold -> Deliver
             | Held_same announced ->
               if announced then Block_quiet else Block_announce
             | Held_other -> Deliver)
     | Wake_now ->
       if pending
       then Coalesce
       else (match h with
             | No_hold -> Deliver
             | Held_same announced ->
               if announced then Block_quiet else Block_announce
             | Held_other -> Deliver)
     | Wake_at_tick ->
       if pending
       then Coalesce
       else (match h with
             | No_hold -> Deliver
             | Held_same announced ->
               if announced then Block_quiet else Block_announce
             | Held_other -> Deliver)
     | Wake_carry ->
       (match h with
        | No_hold -> Deliver
        | Held_same _ -> Block_quiet
        | Held_other -> Deliver))
  | Turnless ->
    (match h with
     | No_hold -> Deliver
     | Held_same announced ->
       if announced then Block_quiet else Block_announce
     | Held_other -> Deliver)

(** val hold_update_of : decision -> hold_update **)

let hold_update_of = function
| Deliver -> Store_new_value
| Coalesce -> Keep_hold
| Block_announce -> Mark_announced
| Block_quiet -> Keep_hold

(** val pending_after :
    wake_mode -> target_kind -> decision -> bool -> bool **)

let pending_after w t d pending =
  match d with
  | Deliver ->
    (match t with
     | Turn_bearing ->
       (match w with
        | Wake_steer -> true
        | Wake_now -> true
        | Wake_at_tick -> true
        | Wake_carry -> pending)
     | Turnless -> pending)
  | Coalesce -> pending
  | Block_announce -> pending
  | Block_quiet -> pending

(** val progress_of : content_seen -> progress_step **)

let progress_of = function
| Content_unseen -> Count_progress
| Content_same -> Skip_progress
| Content_changed -> Count_progress

module Selection =
 struct
  (** val active : wake_mode -> bool **)

  let active = function
  | Wake_steer -> true
  | Wake_now -> true
  | Wake_at_tick -> true
  | Wake_carry -> false

  (** val outranks : wake_mode -> wake_mode -> bool **)

  let outranks incoming current =
    match incoming with
    | Wake_steer ->
      (match current with
       | Wake_steer -> false
       | Wake_now -> true
       | Wake_at_tick -> true
       | Wake_carry -> true)
    | Wake_now ->
      (match current with
       | Wake_steer -> false
       | Wake_now -> false
       | Wake_at_tick -> true
       | Wake_carry -> true)
    | Wake_at_tick ->
      (match current with
       | Wake_steer -> false
       | Wake_now -> false
       | Wake_at_tick -> false
       | Wake_carry -> true)
    | Wake_carry -> false

  (** val order : ('a1 -> wake_mode) -> 'a1 -> 'a1 -> 'a1 * 'a1 **)

  let order mode previous next =
    if outranks (mode next) (mode previous)
    then (next, previous)
    else (previous, next)

  (** val combine :
      wake_mode -> 'a1 -> 'a1 list -> 'a1 list -> 'a1 list -> 'a1 list -> 'a1
      list * 'a1 list **)

  let combine secondary_mode secondary others visits primary_others primary_visits =
    ((secondary :: (Stdlib.List.rev_append others primary_others)),
      (Stdlib.List.append
        (if active secondary_mode then secondary :: visits else visits)
        primary_visits))
 end
