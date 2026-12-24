
(** val negb : bool -> bool **)

let negb = function
| true -> false
| false -> true



type slot_line =
| Sl_chat
| Sl_autonomous

(** val all_slot_lines : slot_line list **)

let all_slot_lines =
  Sl_chat :: (Sl_autonomous :: [])

type contended_slot =
| Cs_lines_alternate
| Cs_operator_chose_chat

(** val all_contended_slots : contended_slot list **)

let all_contended_slots =
  Cs_lines_alternate :: (Cs_operator_chose_chat :: [])

(** val pick_slot_line :
    contended_slot -> slot_line option -> bool -> bool -> slot_line option **)

let pick_slot_line contended last_line chat_waiting event_waiting =
  if chat_waiting
  then if event_waiting
       then (match contended with
             | Cs_lines_alternate ->
               (match last_line with
                | Some s ->
                  (match s with
                   | Sl_chat -> Some Sl_autonomous
                   | Sl_autonomous -> Some Sl_chat)
                | None -> Some Sl_chat)
             | Cs_operator_chose_chat -> Some Sl_chat)
       else Some Sl_chat
  else if event_waiting then Some Sl_autonomous else None

type ('c, 'e) slot_selection =
| Ss_none
| Ss_chat of 'c
| Ss_autonomous of 'e

(** val all_slot_selections_unit : (unit, unit) slot_selection list **)

let all_slot_selections_unit =
  Ss_none :: ((Ss_chat ()) :: ((Ss_autonomous ()) :: []))

(** val select_slot_winner :
    contended_slot -> slot_line option -> 'a1 option -> 'a2 option -> ('a1,
    'a2) slot_selection **)

let select_slot_winner contended last_line chat event =
  match chat with
  | Some runner ->
    (match event with
     | Some parked ->
       (match contended with
        | Cs_lines_alternate ->
          (match last_line with
           | Some s ->
             (match s with
              | Sl_chat -> Ss_autonomous parked
              | Sl_autonomous -> Ss_chat runner)
           | None -> Ss_chat runner)
        | Cs_operator_chose_chat -> Ss_chat runner)
     | None -> Ss_chat runner)
  | None ->
    (match event with
     | Some parked -> Ss_autonomous parked
     | None -> Ss_none)

(** val line_of_selection : ('a1, 'a2) slot_selection -> slot_line option **)

let line_of_selection = function
| Ss_none -> None
| Ss_chat _ -> Some Sl_chat
| Ss_autonomous _ -> Some Sl_autonomous

type carrier_form =
| Cf_inline
| Cf_by_address

(** val all_carrier_forms : carrier_form list **)

let all_carrier_forms =
  Cf_inline :: (Cf_by_address :: [])

type initial_carrier_action =
| Ica_keep_inline
| Ica_switch_to_address

(** val all_initial_carrier_actions : initial_carrier_action list **)

let all_initial_carrier_actions =
  Ica_keep_inline :: (Ica_switch_to_address :: [])

(** val decide_initial_carrier_action : bool -> initial_carrier_action **)

let decide_initial_carrier_action = function
| true -> Ica_switch_to_address
| false -> Ica_keep_inline

type carrier_switch_decision =
| Csd_unchanged
| Csd_reproject_to_address

(** val all_carrier_switch_decisions : carrier_switch_decision list **)

let all_carrier_switch_decisions =
  Csd_unchanged :: (Csd_reproject_to_address :: [])

(** val decide_carrier_switch :
    carrier_form -> bool -> bool -> carrier_switch_decision **)

let decide_carrier_switch cur_form has_entries address_strictly_shorter =
  match cur_form with
  | Cf_inline ->
    if (&&) has_entries address_strictly_shorter
    then Csd_reproject_to_address
    else Csd_unchanged
  | Cf_by_address -> Csd_unchanged

module Decision_line =
 struct
  type stage =
  | Stands
  | Runs
  | Ended
  | Called_off

  type run = { at_stage : stage; names : bool }

  (** val at_stage : run -> stage **)

  let at_stage r =
    r.at_stage

  (** val names : run -> bool **)

  let names r =
    r.names

  type owner =
  | A_turn
  | Nobody
  | Not_yet

  (** val whose : run option -> owner **)

  let whose = function
  | Some one ->
    (match one.at_stage with
     | Stands -> if one.names then Not_yet else A_turn
     | Runs -> Not_yet
     | Ended -> A_turn
     | Called_off -> if one.names then Nobody else A_turn)
  | None -> A_turn
 end

module Permit =
 struct
  type 'token holder =
  | Free
  | Reserved of 'token
  | Busy

  (** val during : 'a1 -> bool -> bool -> 'a1 holder **)

  let during who active spent =
    if (&&) active (negb spent) then Reserved who else Busy

  (** val access :
      ('a1 -> 'a1 -> bool) -> 'a1 holder -> 'a1 option -> bool **)

  let access same slot caller =
    match slot with
    | Free -> (match caller with
               | Some _ -> false
               | None -> true)
    | Reserved current ->
      (match caller with
       | Some supplied -> same current supplied
       | None -> false)
    | Busy -> false
 end
