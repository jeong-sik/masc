
(** val negb : bool -> bool **)

let negb = function
| true -> false
| false -> true



(** val forallb : ('a1 -> bool) -> 'a1 list -> bool **)

let forallb f =
  let rec forallb0 = function
  | [] -> true
  | a :: l0 -> (&&) (f a) (forallb0 l0)
  in forallb0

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

module Turn_rows =
 struct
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

  (** val scope_of : ('a1 -> place) -> 'a1 row -> 'a1 scope **)

  let scope_of place_of = function
  | News from ->
    (match from with
     | Some c ->
       (match place_of c with
        | Nowhere -> Routed_attention
        | Home -> Routed_attention
        | Apart -> Conversation_attention c
        | Shared -> Routed_attention)
     | None -> General_sources)
  | Decision c ->
    (match place_of c with
     | Nowhere -> Routed_attention
     | Home -> Routed_attention
     | Apart -> Conversation_approval c
     | Shared -> Conversation_approval c)
  | Fork _ -> Fork_delivery
  | Due deliver ->
    (match deliver with
     | Some c -> Scheduled_delivery c
     | None -> Unrouted_scheduled_work)

  (** val merge :
      ('a1 -> 'a1 -> bool) -> ('a1 -> 'a1 -> bool) -> 'a1 scope -> 'a1 scope
      -> 'a1 scope option **)

  let merge same_talk same_route turn next =
    match turn with
    | General_sources ->
      (match next with
       | General_sources -> Some General_sources
       | Routed_attention -> Some Routed_attention
       | Conversation_attention _ -> None
       | Conversation_approval _ -> None
       | Fork_delivery -> None
       | Unrouted_scheduled_work -> Some Unrouted_scheduled_work
       | Scheduled_delivery _ -> None)
    | Routed_attention ->
      (match next with
       | General_sources -> Some Routed_attention
       | Routed_attention -> Some Routed_attention
       | Conversation_attention _ -> None
       | Conversation_approval _ -> None
       | Fork_delivery -> None
       | Unrouted_scheduled_work -> None
       | Scheduled_delivery _ -> None)
    | Conversation_attention a ->
      (match next with
       | General_sources -> None
       | Routed_attention -> None
       | Conversation_attention b -> if same_talk a b then Some turn else None
       | Conversation_approval _ -> None
       | Fork_delivery -> None
       | Unrouted_scheduled_work -> None
       | Scheduled_delivery _ -> None)
    | Conversation_approval a ->
      (match next with
       | General_sources -> None
       | Routed_attention -> None
       | Conversation_attention _ -> None
       | Conversation_approval b -> if same_route a b then Some turn else None
       | Fork_delivery -> None
       | Unrouted_scheduled_work -> None
       | Scheduled_delivery _ -> None)
    | Fork_delivery -> None
    | Unrouted_scheduled_work ->
      (match next with
       | General_sources -> Some Unrouted_scheduled_work
       | Routed_attention -> None
       | Conversation_attention _ -> None
       | Conversation_approval _ -> None
       | Fork_delivery -> None
       | Unrouted_scheduled_work -> Some Unrouted_scheduled_work
       | Scheduled_delivery _ -> None)
    | Scheduled_delivery a ->
      (match next with
       | General_sources -> None
       | Routed_attention -> None
       | Conversation_attention _ -> None
       | Conversation_approval _ -> None
       | Fork_delivery -> None
       | Unrouted_scheduled_work -> None
       | Scheduled_delivery b -> if same_route a b then Some turn else None)

  (** val conversation :
      ('a1 -> 'a1 -> bool) -> 'a1 option list -> 'a1 option **)

  let conversation same_talk = function
  | [] -> None
  | o :: older ->
    (match o with
     | Some newest ->
       if forallb (fun place0 ->
            match place0 with
            | Some c -> same_talk c newest
            | None -> false) older
       then Some newest
       else None
     | None -> None)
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
