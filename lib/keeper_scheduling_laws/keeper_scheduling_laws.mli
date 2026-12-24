
val negb : bool -> bool



val forallb : ('a1 -> bool) -> 'a1 list -> bool

type slot_line =
| Sl_chat
| Sl_autonomous

val all_slot_lines : slot_line list

type contended_slot =
| Cs_lines_alternate
| Cs_operator_chose_chat

val all_contended_slots : contended_slot list

val pick_slot_line :
  contended_slot -> slot_line option -> bool -> bool -> slot_line option

type ('c, 'e) slot_selection =
| Ss_none
| Ss_chat of 'c
| Ss_autonomous of 'e

val all_slot_selections_unit : (unit, unit) slot_selection list

val select_slot_winner :
  contended_slot -> slot_line option -> 'a1 option -> 'a2 option -> ('a1,
  'a2) slot_selection

val line_of_selection : ('a1, 'a2) slot_selection -> slot_line option

type carrier_form =
| Cf_inline
| Cf_by_address

val all_carrier_forms : carrier_form list

type initial_carrier_action =
| Ica_keep_inline
| Ica_switch_to_address

val all_initial_carrier_actions : initial_carrier_action list

val decide_initial_carrier_action : bool -> initial_carrier_action

type carrier_switch_decision =
| Csd_unchanged
| Csd_reproject_to_address

val all_carrier_switch_decisions : carrier_switch_decision list

val decide_carrier_switch :
  carrier_form -> bool -> bool -> carrier_switch_decision

module Decision_line :
 sig
  type stage =
  | Stands
  | Runs
  | Ended
  | Called_off

  type run = { at_stage : stage; names : bool }

  val at_stage : run -> stage

  val names : run -> bool

  type owner =
  | A_turn
  | Nobody
  | Not_yet

  val whose : run option -> owner
 end

module Turn_rows :
 sig
  type place =
  | Nowhere
  | Home
  | Apart
  | Shared

  type 'channel row =
  | News of 'channel option
  | Decision of 'channel
  | Fork of 'channel option
  | Due of 'channel option

  type 'channel scope =
  | General_sources
  | Routed_attention
  | Conversation_attention of 'channel
  | Conversation_approval of 'channel
  | Fork_delivery
  | Unrouted_scheduled_work
  | Scheduled_delivery of 'channel

  val scope_of : ('a1 -> place) -> 'a1 row -> 'a1 scope

  val merge :
    ('a1 -> 'a1 -> bool) -> ('a1 -> 'a1 -> bool) -> 'a1 scope -> 'a1 scope ->
    'a1 scope option

  val conversation : ('a1 -> 'a1 -> bool) -> 'a1 option list -> 'a1 option
 end

module Permit :
 sig
  type 'token holder =
  | Free
  | Reserved of 'token
  | Busy

  val during : 'a1 -> bool -> bool -> 'a1 holder

  val access : ('a1 -> 'a1 -> bool) -> 'a1 holder -> 'a1 option -> bool
 end
