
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

  let outranks incoming current0 =
    match incoming with
    | Wake_steer ->
      (match current0 with
       | Wake_steer -> false
       | Wake_now -> true
       | Wake_at_tick -> true
       | Wake_carry -> true)
    | Wake_now ->
      (match current0 with
       | Wake_steer -> false
       | Wake_now -> false
       | Wake_at_tick -> true
       | Wake_carry -> true)
    | Wake_at_tick ->
      (match current0 with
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

module Delivery =
 struct
  (** val cue : wake_mode -> bool **)

  let cue = function
  | Wake_steer -> true
  | Wake_now -> false
  | Wake_at_tick -> false
  | Wake_carry -> false

  (** val bound :
      ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a1 * 'a2) option ->
      'a1 option -> 'a2 -> bool **)

  let bound same_source same_keeper selected output recipient =
    match selected with
    | Some p ->
      let (s, k) = p in
      (match output with
       | Some o -> (&&) (same_source s o) (same_keeper k recipient)
       | None -> false)
    | None -> false

  type 't offer =
  | Carried
  | Scheduled of 't * bool

  (** val plan : wake_mode -> 'a1 -> (unit -> 'a1) -> 'a1 option **)

  let plan w now next_tick =
    match w with
    | Wake_steer -> Some now
    | Wake_now -> Some now
    | Wake_at_tick -> Some (next_tick ())
    | Wake_carry -> None

  (** val replay :
      ('a1 -> bool) -> ('a1 -> 'a1 -> bool) -> ('a1 -> 'a1 -> bool) ->
      wake_mode -> bool -> bool -> 'a1 -> 'a1 option -> 'a1 offer option **)

  let replay finite same no_later w direct has_active now due =
    if finite now
    then (match w with
          | Wake_steer ->
            (match due with
             | Some t ->
               if (&&) ((&&) direct (finite t)) (same now t)
               then Some (Scheduled (t, true))
               else None
             | None -> None)
          | Wake_now ->
            (match due with
             | Some t ->
               if (&&) (finite t) (same now t)
               then Some (Scheduled (t, false))
               else None
             | None -> None)
          | Wake_at_tick ->
            (match due with
             | Some t ->
               if (&&) (finite t) (no_later now t)
               then Some (Scheduled (t, false))
               else None
             | None -> None)
          | Wake_carry ->
            (match due with
             | Some _ -> None
             | None -> if has_active then None else Some Carried))
    else None
 end

module Occurrence =
 struct
  (** val accepts :
      ('a1 -> bool) -> ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 -> bool **)

  let accepts valid no_later start wake =
    (&&) ((&&) (valid start) (valid wake)) (no_later start wake)
 end

module Cue =
 struct
  type 'r admission =
  | Detached
  | Attached of 'r
  | Wrong_cable
  | Wrong_schedule

  (** val intake :
      ('a2 -> 'a2 -> bool) -> ('a1 -> 'a2) -> ('a1 -> bool) -> bool -> bool
      -> 'a2 -> 'a1 option -> 'a1 admission **)

  let intake same primary matches system actor requester raw =
    if (&&) system actor
    then (match raw with
          | Some row ->
            if same requester (primary row)
            then if matches row then Attached row else Wrong_schedule
            else Wrong_cable
          | None -> Detached)
    else Detached

  (** val current : ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 -> 'a1 -> bool **)

  let current same post recorded expected =
    (&&) (same post recorded) (same recorded expected)

  (** val marked : bool -> 'a1 option -> 'a1 option **)

  let marked steer committed =
    if steer then committed else None

  (** val notice : bool -> (unit -> bool) -> 'a1 option -> 'a1 option **)

  let notice immediate exact = function
  | Some o -> if (&&) immediate (exact ()) then Some o else None
  | None -> None

  (** val arrival : 'a1 option -> 'a2 option -> 'a2 -> 'a2 **)

  let arrival cue0 observed original0 =
    match cue0 with
    | Some _ -> (match observed with
                 | Some t -> t
                 | None -> original0)
    | None -> original0
 end

module Issuance =
 struct
  (** val original :
      ('a1 -> bool) -> ('a1 -> 'a1 -> bool) -> bool -> bool -> 'a1 -> 'a1 ->
      bool **)

  let original valid same once matched planned due =
    (&&) ((&&) ((&&) ((&&) once matched) (valid planned)) (valid due))
      (same planned due)
 end

module History =
 struct
  type 'a evidence =
  | Legacy
  | Issued of 'a

  (** val original : bool -> 'a1 option -> 'a1 evidence option **)

  let original edited = function
  | Some row -> Some (Issued row)
  | None -> if edited then None else Some Legacy

  (** val queued :
      ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a3 -> 'a3 -> bool) ->
      'a1 evidence -> 'a2 -> 'a3 -> 'a3 -> 'a1 option -> 'a2 -> 'a3 -> 'a3 ->
      'a3 -> bool **)

  let queued same_receipt same_time same_id origin due digest expected row at_time payload post occurrence =
    match origin with
    | Legacy -> (match row with
                 | Some _ -> false
                 | None -> true)
    | Issued r ->
      (match row with
       | Some x ->
         (&&)
           ((&&) ((&&) (same_time due at_time) (same_id digest payload))
             (Cue.current same_id post occurrence expected))
           (same_receipt r x)
       | None -> false)
 end
