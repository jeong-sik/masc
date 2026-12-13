
type wake_mode =
| Wake_steer
| Wake_now
| Wake_at_tick
| Wake_carry

val all_wake_modes : wake_mode list

type target_kind =
| Turn_bearing
| Turnless

val all_target_kinds : target_kind list

type hold =
| No_hold
| Held_same of bool
| Held_other

val all_holds : hold list

type decision =
| Deliver
| Coalesce
| Block_announce
| Block_quiet

val all_decisions : decision list

type hold_update =
| Store_new_value
| Keep_hold
| Mark_announced

val all_hold_updates : hold_update list

type content_seen =
| Content_unseen
| Content_same
| Content_changed

val all_content_seen : content_seen list

type progress_step =
| Count_progress
| Skip_progress

val all_progress_steps : progress_step list

val decide : wake_mode -> target_kind -> bool -> hold -> decision

val hold_update_of : decision -> hold_update

val pending_after : wake_mode -> target_kind -> decision -> bool -> bool

val progress_of : content_seen -> progress_step

module Selection :
 sig
  val active : wake_mode -> bool

  val outranks : wake_mode -> wake_mode -> bool

  val order : ('a1 -> wake_mode) -> 'a1 -> 'a1 -> 'a1 * 'a1

  val combine :
    wake_mode -> 'a1 -> 'a1 list -> 'a1 list -> 'a1 list -> 'a1 list -> 'a1
    list * 'a1 list
 end

module Delivery :
 sig
  val cue : wake_mode -> bool

  val bound :
    ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a1 * 'a2) option -> 'a1
    option -> 'a2 -> bool

  type 't offer =
  | Carried
  | Scheduled of 't * bool

  val plan : wake_mode -> 'a1 -> (unit -> 'a1) -> 'a1 option

  val replay :
    ('a1 -> bool) -> ('a1 -> 'a1 -> bool) -> ('a1 -> 'a1 -> bool) ->
    wake_mode -> bool -> bool -> 'a1 -> 'a1 option -> 'a1 offer option
 end

module Occurrence :
 sig
  val accepts : ('a1 -> bool) -> ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 -> bool
 end

module Cue :
 sig
  type 'r admission =
  | Detached
  | Attached of 'r
  | Wrong_cable
  | Wrong_schedule

  val intake :
    ('a2 -> 'a2 -> bool) -> ('a1 -> 'a2) -> ('a1 -> bool) -> bool -> bool ->
    'a2 -> 'a1 option -> 'a1 admission

  val current : ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 -> 'a1 -> bool

  val marked : bool -> 'a1 option -> 'a1 option

  val notice : bool -> (unit -> bool) -> 'a1 option -> 'a1 option

  val arrival : 'a1 option -> 'a2 option -> 'a2 -> 'a2
 end

module Issuance :
 sig
  val original :
    ('a1 -> bool) -> ('a1 -> 'a1 -> bool) -> bool -> bool -> 'a1 -> 'a1 ->
    bool
 end

module History :
 sig
  type 'a evidence =
  | Legacy
  | Issued of 'a

  val original : bool -> 'a1 option -> 'a1 evidence option

  val queued :
    ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a3 -> 'a3 -> bool) ->
    'a1 evidence -> 'a2 -> 'a3 -> 'a3 -> 'a1 option -> 'a2 -> 'a3 -> 'a3 ->
    'a3 -> bool
 end
