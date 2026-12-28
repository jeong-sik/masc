
val negb : bool -> bool



module Nat :
 sig
 end

type kind =
| Script_review
| Script_changes
| Script_queued
| Break_due
| Break_reminder
| Shift_prepare
| Shift_start
| Shift_closing
| Shift_invite
| Standby_offer
| Panel_ask
| Panel_reply
| Newsroom_brief
| Listener_request

type reason =
| Idle
| Station_fill
| Prepare_script
| Pre_break
| Pre_break_reminder
| Panel_timeout
| Panel_unavailable
| Music_research
| Day_plan
| Reserve_needed
| Calendar_review
| Another_reason

type call = { cl_kind : kind; cl_reason : reason; cl_in_voice : bool;
              cl_story : bool; cl_early : bool; cl_shared : bool }

type stop =
| Superseded
| Primary_returned
| Out_of_attempts
| Closed
| In_flight

type state =
| Waiting
| Stopped of stop
| Delivered

type signal = { sg_call : call; sg_state : state; sg_attempts : int;
                sg_live_from : int option; sg_unsent : bool }

val waits : signal -> bool

val highest : int

val timely : int

val priority : kind -> int

val live_call : kind -> bool

val live_only : kind -> bool

val urgent : kind -> bool

val resumable : call -> bool

val restorable : bool -> call -> stop -> bool

type request =
| Leaves
| Adds
| Restores of bool

val requested : bool -> signal option -> request

val private_ask : call -> bool

val story_cue : call -> bool

val preparation : call -> bool

val added : bool -> call -> signal

val on_the_return : call -> bool

val needed : signal option -> bool

val answered_by_speaking : call -> bool

val due : bool -> bool -> bool -> signal -> bool

val may_send : signal -> signal -> bool

val settles : bool -> signal -> bool

val most_failures : int

val failures : signal -> int

val doubled : int -> int

val longest_doubling : int

type after_failure =
| Gives_up
| Again of int

val failed : bool -> signal -> after_failure

val still_unsent : int option -> signal -> bool

val retries_now : signal -> bool

type opening =
| Not_early
| Stays
| Goes_live

val opened : signal -> opening

val live : signal -> signal

val never_left : signal -> bool

val moves_to_the_cue : bool -> bool -> bool option -> signal -> bool

val wakes : bool -> bool -> bool option -> signal -> bool

val cued : bool -> signal -> bool

type watch =
| Unconfirmed
| Paused
| Forgotten

val stands : bool -> kind -> bool

val paused : signal -> stop -> bool

val watched : bool -> signal -> watch

type interruption_of_preparation =
| No_interruption
| Never_sent
| Await_receipt

val interrupt : int -> signal -> interruption_of_preparation

type notice =
| From_wire
| From_listener

val using_line : ('a1 -> bool) -> 'a1 -> 'a1 -> 'a1

val presenter_line :
  ('a1 -> bool) -> notice -> 'a1 option -> 'a1 -> 'a1 -> 'a1

type interruption = { was_standby : bool; was_skipped : bool;
                      bulletin_at_cut : bool }

val reclaimed : interruption -> bool

type history_step =
| Stop_here
| Look_earlier
| Before_bulletin
| Find_call

val trace :
  bool -> bool -> bool -> bool -> bool -> interruption -> history_step

val waiting_since : int -> int -> int -> int

val earlier_wait : int -> int -> state -> int option

val absence : call -> bool

type follow_up =
| Ignore_call
| Keep_call
| Resume_call

val reconcile : bool -> signal -> follow_up

val reminder : int -> int -> int option -> bool

type pursuit =
| Call_once
| Leave_alone
| Check_receipt

val pursue : bool -> bool -> bool -> state option -> pursuit

val fresh_break : bool -> bool -> bool

type admission =
| Ordinary
| Attested of string
| Unverified
| Unasked

val verify : string option -> string option -> admission
