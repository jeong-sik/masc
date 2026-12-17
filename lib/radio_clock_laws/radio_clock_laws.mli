
module Nat :
 sig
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

val hold : state -> action

val quiet_fill : state -> action

val due : state -> bool

val bound_speech : state -> action option

val head_ready : state -> bool

val choose_live : state -> action

val choose : state -> action

val decide : state -> action

type occurrence = { oc_slot : int; oc_paid : bool }

type world = { w_regime : regime; w_occurrence : occurrence option;
               w_slot : slot; w_head : head; w_turn : bool; w_panel : 
               panel; w_air : playing; w_left : int; w_opening : int option;
               w_song : int option; w_news : int option;
               w_report : int option; w_part : int option; w_ambience : 
               bool; w_listener : bool }

val fits : int -> int option -> bool

val due_of : int -> occurrence option -> minute_due

val abstract : int -> world -> state

val clock : int -> world -> action

val timed_slot : int -> world -> int option
