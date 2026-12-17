
module Nat =
 struct
 end

type regime =
| RG_live
| RG_held
| RG_off

type minute_due =
| MD_none
| MD_notice
| MD_paid

type slot =
| SL_hosted
| SL_reading
| SL_hostless

type head =
| HD_none
| HD_ready
| HD_continues

type panel =
| PA_none
| PA_waiting
| PA_answer_ready
| PA_pickup

type playing =
| PL_nothing
| PL_ambience
| PL_opening
| PL_queue
| PL_panel
| PL_song
| PL_timed
| PL_news
| PL_reading
| PL_report

type state = { regime_of : regime; minute : minute_due; slot_of : slot;
               head_of : head; turn_running : bool; panel_of : panel;
               on_air : playing; opening_fits : bool; song_fits : bool;
               news_fits : bool; report_fits : bool; part_fits : bool;
               ambience_ready : bool; listener_first : bool }

type action =
| A_continue
| A_stop
| A_silence
| A_ambience
| A_opening
| A_timed
| A_queue
| A_panel
| A_report
| A_song
| A_news
| A_read

(** val hold : state -> action **)

let hold s =
  if s.ambience_ready then A_ambience else A_silence

(** val quiet_fill : state -> action **)

let quiet_fill s =
  if s.listener_first
  then hold s
  else if s.report_fits
       then A_report
       else if s.song_fits
            then A_song
            else if s.news_fits
                 then A_news
                 else if s.part_fits then A_read else hold s

(** val due : state -> bool **)

let due s =
  match s.minute with
  | MD_none -> false
  | MD_notice -> true
  | MD_paid -> true

(** val bound_speech : state -> action option **)

let bound_speech s =
  match s.panel_of with
  | PA_none ->
    (match s.head_of with
     | HD_none -> None
     | HD_ready -> None
     | HD_continues -> Some A_queue)
  | PA_waiting ->
    (match s.head_of with
     | HD_none -> None
     | HD_ready -> None
     | HD_continues -> Some A_queue)
  | PA_answer_ready -> Some A_panel
  | PA_pickup ->
    (match s.head_of with
     | HD_none -> None
     | HD_ready -> None
     | HD_continues -> Some A_queue)

(** val head_ready : state -> bool **)

let head_ready s =
  match s.head_of with
  | HD_none -> false
  | HD_ready -> true
  | HD_continues -> true

(** val choose_live : state -> action **)

let choose_live s =
  match bound_speech s with
  | Some a -> a
  | None ->
    (match s.panel_of with
     | PA_none ->
       if due s
       then A_timed
       else if s.opening_fits
            then A_opening
            else if head_ready s
                 then A_queue
                 else (match s.slot_of with
                       | SL_hosted -> quiet_fill s
                       | SL_reading -> if s.part_fits then A_read else hold s
                       | SL_hostless -> quiet_fill s)
     | PA_waiting ->
       if head_ready s then A_queue else if due s then A_timed else hold s
     | PA_answer_ready ->
       if head_ready s then A_queue else if due s then A_timed else hold s
     | PA_pickup ->
       if head_ready s then A_queue else if due s then A_timed else hold s)

(** val choose : state -> action **)

let choose s =
  match s.regime_of with
  | RG_live -> choose_live s
  | RG_held ->
    (match bound_speech s with
     | Some a -> a
     | None -> if head_ready s then A_queue else A_silence)
  | RG_off -> A_silence

(** val decide : state -> action **)

let decide s =
  match s.on_air with
  | PL_nothing -> choose s
  | PL_ambience ->
    (match choose s with
     | A_continue -> A_continue
     | A_stop -> A_stop
     | A_silence -> A_stop
     | A_ambience -> A_continue
     | A_opening -> A_opening
     | A_timed -> A_timed
     | A_queue -> A_queue
     | A_panel -> A_panel
     | A_report -> A_report
     | A_song -> A_song
     | A_news -> A_news
     | A_read -> A_read)
  | PL_opening ->
    (match s.regime_of with
     | RG_live -> A_continue
     | RG_held -> A_continue
     | RG_off -> A_stop)
  | PL_queue ->
    (match s.regime_of with
     | RG_live -> A_continue
     | RG_held -> A_continue
     | RG_off -> A_stop)
  | PL_panel ->
    (match s.regime_of with
     | RG_live -> A_continue
     | RG_held -> A_continue
     | RG_off -> A_stop)
  | PL_song ->
    (match s.regime_of with
     | RG_live -> A_continue
     | RG_held -> A_continue
     | RG_off -> A_stop)
  | PL_timed ->
    (match s.regime_of with
     | RG_live -> A_continue
     | RG_held -> A_continue
     | RG_off -> A_stop)
  | PL_news ->
    (match s.regime_of with
     | RG_live -> A_continue
     | RG_held -> A_continue
     | RG_off -> A_stop)
  | PL_reading ->
    (match s.regime_of with
     | RG_live -> A_continue
     | RG_held -> A_continue
     | RG_off -> A_stop)
  | PL_report ->
    (match s.regime_of with
     | RG_live -> A_continue
     | RG_held -> A_continue
     | RG_off -> A_stop)

type occurrence = { oc_slot : int; oc_paid : bool }

type world = { w_regime : regime; w_occurrence : occurrence option;
               w_slot : slot; w_head : head; w_turn : bool; w_panel : 
               panel; w_air : playing; w_left : int; w_opening : int option;
               w_song : int option; w_news : int option;
               w_report : int option; w_part : int option; w_ambience : 
               bool; w_listener : bool }

(** val fits : int -> int option -> bool **)

let fits left = function
| Some seconds -> (<=) seconds left
| None -> false

(** val due_of : int -> occurrence option -> minute_due **)

let due_of served = function
| Some oc ->
  if (<=) oc.oc_slot served
  then MD_none
  else if oc.oc_paid then MD_paid else MD_notice
| None -> MD_none

(** val abstract : int -> world -> state **)

let abstract served w =
  { regime_of = w.w_regime; minute = (due_of served w.w_occurrence);
    slot_of = w.w_slot; head_of = w.w_head; turn_running = w.w_turn;
    panel_of = w.w_panel; on_air = w.w_air; opening_fits =
    (fits w.w_left w.w_opening); song_fits = (fits w.w_left w.w_song);
    news_fits = (fits w.w_left w.w_news); report_fits =
    (fits w.w_left w.w_report); part_fits = (fits w.w_left w.w_part);
    ambience_ready = w.w_ambience; listener_first = w.w_listener }

(** val clock : int -> world -> action **)

let clock served w =
  decide (abstract served w)

(** val timed_slot : int -> world -> int option **)

let timed_slot served w =
  match clock served w with
  | A_continue -> None
  | A_stop -> None
  | A_silence -> None
  | A_ambience -> None
  | A_opening -> None
  | A_timed ->
    (match w.w_occurrence with
     | Some oc -> Some oc.oc_slot
     | None -> None)
  | A_queue -> None
  | A_panel -> None
  | A_report -> None
  | A_song -> None
  | A_news -> None
  | A_read -> None
