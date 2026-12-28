
(** val negb : bool -> bool **)

let negb = function
| true -> false
| false -> true



module Nat =
 struct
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

(** val waits : signal -> bool **)

let waits s =
  match s.sg_state with
  | Waiting -> true
  | Stopped _ -> false
  | Delivered -> false

(** val highest : int **)

let highest =
  Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ 0)))))))))

(** val timely : int **)

let timely =
  Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ 0))))))))

(** val priority : kind -> int **)

let priority = function
| Script_review -> highest
| Script_changes -> highest
| Script_queued -> highest
| Break_due -> Stdlib.Int.succ 0
| Break_reminder -> timely
| Shift_prepare ->
  Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    0)))))))
| Shift_start -> timely
| Shift_closing -> timely
| Shift_invite ->
  Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ 0)))))
| Standby_offer -> highest
| Panel_ask -> highest
| Panel_reply -> highest
| Newsroom_brief ->
  Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ 0))))))
| Listener_request ->
  Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ 0))))

(** val live_call : kind -> bool **)

let live_call = function
| Script_review -> false
| Script_changes -> false
| Script_queued -> false
| Break_due -> true
| Break_reminder -> true
| Shift_prepare -> true
| Shift_start -> true
| Shift_closing -> true
| Shift_invite -> false
| Standby_offer -> true
| Panel_ask -> true
| Panel_reply -> true
| Newsroom_brief -> false
| Listener_request -> false

(** val live_only : kind -> bool **)

let live_only k = match k with
| Script_review -> true
| Script_changes -> live_call k
| Script_queued -> live_call k
| Break_due -> live_call k
| Break_reminder -> live_call k
| Shift_prepare -> live_call k
| Shift_start -> live_call k
| Shift_closing -> live_call k
| Shift_invite -> live_call k
| Standby_offer -> live_call k
| Panel_ask -> live_call k
| Panel_reply -> live_call k
| Newsroom_brief -> true
| Listener_request -> true

(** val urgent : kind -> bool **)

let urgent k =
  (<) (priority Shift_prepare) (priority k)

(** val resumable : call -> bool **)

let resumable c =
  match c.cl_reason with
  | Idle -> false
  | Station_fill -> true
  | Prepare_script ->
    (match c.cl_kind with
     | Script_review -> false
     | Script_changes -> false
     | Script_queued -> false
     | Break_due -> c.cl_in_voice
     | Break_reminder -> false
     | Shift_prepare -> false
     | Shift_start -> false
     | Shift_closing -> false
     | Shift_invite -> false
     | Standby_offer -> false
     | Panel_ask -> false
     | Panel_reply -> false
     | Newsroom_brief -> false
     | Listener_request -> false)
  | Pre_break -> false
  | Pre_break_reminder -> false
  | Panel_timeout -> false
  | Panel_unavailable -> false
  | Music_research -> false
  | Day_plan -> false
  | Reserve_needed -> false
  | Calendar_review -> false
  | Another_reason -> false

(** val restorable : bool -> call -> stop -> bool **)

let restorable again c why =
  match c.cl_kind with
  | Script_review ->
    (match why with
     | Superseded -> again
     | Primary_returned -> false
     | Out_of_attempts -> false
     | Closed -> false
     | In_flight -> false)
  | Script_changes ->
    (match why with
     | Superseded -> again
     | Primary_returned -> false
     | Out_of_attempts -> false
     | Closed -> false
     | In_flight -> false)
  | Script_queued ->
    (match why with
     | Superseded -> again
     | Primary_returned -> false
     | Out_of_attempts -> false
     | Closed -> false
     | In_flight -> false)
  | Break_due ->
    (match why with
     | Superseded -> false
     | Primary_returned -> true
     | Out_of_attempts -> false
     | Closed -> false
     | In_flight -> false)
  | Break_reminder ->
    (match why with
     | Superseded -> false
     | Primary_returned -> true
     | Out_of_attempts -> false
     | Closed -> false
     | In_flight -> false)
  | Shift_prepare ->
    (match why with
     | Superseded -> again
     | Primary_returned -> false
     | Out_of_attempts -> false
     | Closed -> false
     | In_flight -> false)
  | Shift_start ->
    (match why with
     | Superseded -> again
     | Primary_returned -> false
     | Out_of_attempts -> false
     | Closed -> false
     | In_flight -> false)
  | Shift_closing ->
    (match why with
     | Superseded -> again
     | Primary_returned -> false
     | Out_of_attempts -> false
     | Closed -> false
     | In_flight -> false)
  | Shift_invite ->
    (match why with
     | Superseded -> again
     | Primary_returned -> false
     | Out_of_attempts -> false
     | Closed -> false
     | In_flight -> false)
  | Standby_offer ->
    (match why with
     | Superseded -> again
     | Primary_returned -> false
     | Out_of_attempts -> false
     | Closed -> false
     | In_flight -> false)
  | Panel_ask ->
    (match why with
     | Superseded -> again
     | Primary_returned -> false
     | Out_of_attempts -> false
     | Closed -> false
     | In_flight -> false)
  | Panel_reply ->
    (match why with
     | Superseded -> again
     | Primary_returned -> false
     | Out_of_attempts -> false
     | Closed -> false
     | In_flight -> false)
  | Newsroom_brief ->
    (match why with
     | Superseded -> again
     | Primary_returned -> false
     | Out_of_attempts -> false
     | Closed -> false
     | In_flight -> false)
  | Listener_request ->
    (match why with
     | Superseded -> again
     | Primary_returned -> false
     | Out_of_attempts -> false
     | Closed -> false
     | In_flight -> false)

type request =
| Leaves
| Adds
| Restores of bool

(** val requested : bool -> signal option -> request **)

let requested again = function
| Some s ->
  (match s.sg_state with
   | Waiting -> Leaves
   | Stopped why ->
     if restorable again s.sg_call why
     then Restores (resumable s.sg_call)
     else Leaves
   | Delivered -> Leaves)
| None -> Adds

(** val private_ask : call -> bool **)

let private_ask c =
  match c.cl_kind with
  | Script_review -> false
  | Script_changes -> false
  | Script_queued -> false
  | Break_due -> false
  | Break_reminder -> false
  | Shift_prepare -> false
  | Shift_start -> false
  | Shift_closing -> false
  | Shift_invite -> false
  | Standby_offer -> false
  | Panel_ask -> negb c.cl_shared
  | Panel_reply -> false
  | Newsroom_brief -> false
  | Listener_request -> false

(** val story_cue : call -> bool **)

let story_cue c =
  match c.cl_kind with
  | Script_review -> false
  | Script_changes -> false
  | Script_queued -> false
  | Break_due -> c.cl_story
  | Break_reminder -> false
  | Shift_prepare -> false
  | Shift_start -> false
  | Shift_closing -> false
  | Shift_invite -> false
  | Standby_offer -> false
  | Panel_ask -> false
  | Panel_reply -> false
  | Newsroom_brief -> false
  | Listener_request -> false

(** val preparation : call -> bool **)

let preparation c =
  match c.cl_kind with
  | Script_review -> false
  | Script_changes -> false
  | Script_queued -> false
  | Break_due -> false
  | Break_reminder -> false
  | Shift_prepare -> true
  | Shift_start -> false
  | Shift_closing -> false
  | Shift_invite -> false
  | Standby_offer -> false
  | Panel_ask -> false
  | Panel_reply -> false
  | Newsroom_brief -> false
  | Listener_request -> false

(** val added : bool -> call -> signal **)

let added interruptible c =
  { sg_call = c; sg_state = Waiting; sg_attempts = 0; sg_live_from =
    (if (&&) (private_ask c) (negb c.cl_early) then Some 0 else None);
    sg_unsent =
    ((||) ((||) (private_ask c) (story_cue c))
      ((&&) interruptible (preparation c))) }

(** val on_the_return : call -> bool **)

let on_the_return c =
  match c.cl_kind with
  | Script_review -> false
  | Script_changes -> false
  | Script_queued -> false
  | Break_due ->
    (match c.cl_reason with
     | Idle -> false
     | Station_fill -> false
     | Prepare_script -> true
     | Pre_break -> true
     | Pre_break_reminder -> false
     | Panel_timeout -> true
     | Panel_unavailable -> true
     | Music_research -> false
     | Day_plan -> false
     | Reserve_needed -> false
     | Calendar_review -> false
     | Another_reason -> false)
  | Break_reminder -> true
  | Shift_prepare -> true
  | Shift_start -> true
  | Shift_closing -> true
  | Shift_invite -> false
  | Standby_offer -> false
  | Panel_ask -> true
  | Panel_reply -> true
  | Newsroom_brief -> false
  | Listener_request -> false

(** val needed : signal option -> bool **)

let needed = function
| Some s ->
  (match s.sg_state with
   | Waiting -> false
   | Stopped why ->
     (match why with
      | Superseded -> true
      | Primary_returned -> false
      | Out_of_attempts -> false
      | Closed -> false
      | In_flight -> false)
   | Delivered -> false)
| None -> true

(** val answered_by_speaking : call -> bool **)

let answered_by_speaking c =
  match c.cl_kind with
  | Script_review -> false
  | Script_changes -> false
  | Script_queued -> false
  | Break_due ->
    (match c.cl_reason with
     | Idle -> true
     | Station_fill -> true
     | Prepare_script -> true
     | Pre_break -> true
     | Pre_break_reminder -> true
     | Panel_timeout -> false
     | Panel_unavailable -> false
     | Music_research -> false
     | Day_plan -> false
     | Reserve_needed -> false
     | Calendar_review -> false
     | Another_reason -> false)
  | Break_reminder ->
    (match c.cl_reason with
     | Idle -> true
     | Station_fill -> true
     | Prepare_script -> true
     | Pre_break -> true
     | Pre_break_reminder -> true
     | Panel_timeout -> false
     | Panel_unavailable -> false
     | Music_research -> false
     | Day_plan -> false
     | Reserve_needed -> false
     | Calendar_review -> false
     | Another_reason -> false)
  | Shift_prepare -> false
  | Shift_start -> false
  | Shift_closing -> false
  | Shift_invite -> false
  | Standby_offer -> true
  | Panel_ask -> false
  | Panel_reply -> false
  | Newsroom_brief -> false
  | Listener_request -> false

(** val due : bool -> bool -> bool -> signal -> bool **)

let due on_air early queued s =
  (&&) ((&&) (waits s) ((||) on_air (negb (live_only s.sg_call.cl_kind))))
    (match s.sg_call.cl_kind with
     | Script_review -> true
     | Script_changes -> true
     | Script_queued -> true
     | Break_due -> true
     | Break_reminder -> true
     | Shift_prepare -> true
     | Shift_start -> true
     | Shift_closing -> true
     | Shift_invite -> true
     | Standby_offer -> true
     | Panel_ask -> (||) ((&&) early s.sg_call.cl_early) (negb queued)
     | Panel_reply -> true
     | Newsroom_brief -> true
     | Listener_request -> true)

(** val may_send : signal -> signal -> bool **)

let may_send seen s =
  (&&) (waits s)
    ((||) (negb seen.sg_unsent)
      ((&&) s.sg_unsent ((=) s.sg_attempts seen.sg_attempts)))

(** val settles : bool -> signal -> bool **)

let settles definitive s =
  match s.sg_state with
  | Waiting -> true
  | Stopped why ->
    (match why with
     | Superseded ->
       (&&) definitive
         (match s.sg_call.cl_kind with
          | Script_review -> false
          | Script_changes -> false
          | Script_queued -> false
          | Break_due -> false
          | Break_reminder -> false
          | Shift_prepare -> true
          | Shift_start -> false
          | Shift_closing -> false
          | Shift_invite -> false
          | Standby_offer -> false
          | Panel_ask -> false
          | Panel_reply -> false
          | Newsroom_brief ->
            (match s.sg_call.cl_reason with
             | Idle -> false
             | Station_fill -> false
             | Prepare_script -> false
             | Pre_break -> false
             | Pre_break_reminder -> false
             | Panel_timeout -> false
             | Panel_unavailable -> false
             | Music_research -> true
             | Day_plan -> true
             | Reserve_needed -> true
             | Calendar_review -> true
             | Another_reason -> false)
          | Listener_request -> false)
     | Primary_returned ->
       (match s.sg_call.cl_kind with
        | Script_review -> false
        | Script_changes -> false
        | Script_queued -> false
        | Break_due -> resumable s.sg_call
        | Break_reminder -> resumable s.sg_call
        | Shift_prepare -> false
        | Shift_start -> false
        | Shift_closing -> false
        | Shift_invite -> false
        | Standby_offer -> false
        | Panel_ask -> false
        | Panel_reply -> false
        | Newsroom_brief -> false
        | Listener_request -> false)
     | Out_of_attempts -> false
     | Closed -> false
     | In_flight -> (&&) definitive (preparation s.sg_call))
  | Delivered -> false

(** val most_failures : int **)

let most_failures =
  Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    0)))))))))))))))))))

(** val failures : signal -> int **)

let failures s =
  (fun a b -> if a <= b then 0 else a - b) (Stdlib.Int.succ s.sg_attempts)
    (match s.sg_live_from with
     | Some before -> before
     | None -> 0)

(** val doubled : int -> int **)

let rec doubled times =
  (fun z s n -> if n <= 0 then z () else s (n - 1))
    (fun _ -> Stdlib.Int.succ 0)
    (fun less ->
    ( * ) (Stdlib.Int.succ (Stdlib.Int.succ 0)) (doubled less))
    times

(** val longest_doubling : int **)

let longest_doubling =
  Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    0)))))))

type after_failure =
| Gives_up
| Again of int

(** val failed : bool -> signal -> after_failure **)

let failed reconnected s =
  if (<=) most_failures (failures s)
  then Gives_up
  else if (&&) reconnected (live_call s.sg_call.cl_kind)
       then Again 0
       else if (<=) (failures s) longest_doubling
            then Again (doubled (failures s))
            else Again (doubled longest_doubling)

(** val still_unsent : int option -> signal -> bool **)

let still_unsent before s =
  (||) s.sg_unsent
    (match before with
     | Some attempts -> (=) attempts s.sg_attempts
     | None -> false)

(** val retries_now : signal -> bool **)

let retries_now s =
  (&&) ((&&) (waits s) ((<) 0 s.sg_attempts)) (live_call s.sg_call.cl_kind)

type opening =
| Not_early
| Stays
| Goes_live

(** val opened : signal -> opening **)

let opened s =
  if s.sg_call.cl_early
  then (match s.sg_live_from with
        | Some _ -> Stays
        | None ->
          (match s.sg_state with
           | Waiting -> Goes_live
           | Stopped why ->
             (match why with
              | Superseded -> Goes_live
              | Primary_returned -> Stays
              | Out_of_attempts -> Goes_live
              | Closed -> Stays
              | In_flight -> Stays)
           | Delivered -> Stays))
  else Not_early

(** val live : signal -> signal **)

let live s =
  { sg_call = s.sg_call; sg_state = Waiting; sg_attempts = s.sg_attempts;
    sg_live_from = (Some s.sg_attempts); sg_unsent = s.sg_unsent }

(** val never_left : signal -> bool **)

let never_left s =
  (&&)
    ((&&) ((&&) (waits s) s.sg_unsent)
      (match s.sg_call.cl_kind with
       | Script_review -> false
       | Script_changes -> false
       | Script_queued -> false
       | Break_due -> false
       | Break_reminder -> false
       | Shift_prepare -> false
       | Shift_start -> false
       | Shift_closing -> false
       | Shift_invite -> false
       | Standby_offer -> false
       | Panel_ask -> true
       | Panel_reply -> false
       | Newsroom_brief -> false
       | Listener_request -> false))
    (match s.sg_live_from with
     | Some _ -> true
     | None -> false)

(** val moves_to_the_cue : bool -> bool -> bool option -> signal -> bool **)

let moves_to_the_cue cue own back s =
  (&&) ((&&) ((&&) (never_left s) cue) (negb own))
    (match back with
     | Some there -> negb there
     | None -> true)

(** val wakes : bool -> bool -> bool option -> signal -> bool **)

let wakes cue own back s =
  (||)
    ((&&) ((&&) (never_left s) ((=) s.sg_attempts 0))
      (match back with
       | Some there -> there
       | None -> own))
    (moves_to_the_cue cue own back s)

(** val cued : bool -> signal -> bool **)

let cued in_time s =
  (&&) s.sg_call.cl_early
    (match s.sg_state with
     | Waiting -> in_time
     | Stopped _ -> false
     | Delivered -> true)

type watch =
| Unconfirmed
| Paused
| Forgotten

(** val stands : bool -> kind -> bool **)

let stands holds = function
| Script_review -> true
| Script_changes -> true
| Script_queued -> true
| Break_due -> true
| Break_reminder -> true
| Shift_prepare -> true
| Shift_start -> true
| Shift_closing -> true
| Shift_invite -> true
| Standby_offer -> true
| Panel_ask -> holds
| Panel_reply -> holds
| Newsroom_brief -> true
| Listener_request -> true

(** val paused : signal -> stop -> bool **)

let paused s why =
  match s.sg_call.cl_kind with
  | Script_review -> false
  | Script_changes -> false
  | Script_queued -> false
  | Break_due ->
    (match why with
     | Superseded -> false
     | Primary_returned -> true
     | Out_of_attempts -> false
     | Closed -> false
     | In_flight -> false)
  | Break_reminder ->
    (match why with
     | Superseded -> false
     | Primary_returned -> true
     | Out_of_attempts -> false
     | Closed -> false
     | In_flight -> false)
  | Shift_prepare ->
    (match why with
     | Superseded -> true
     | Primary_returned -> false
     | Out_of_attempts -> false
     | Closed -> false
     | In_flight -> false)
  | Shift_start -> false
  | Shift_closing -> false
  | Shift_invite -> false
  | Standby_offer -> false
  | Panel_ask ->
    (match opened s with
     | Not_early -> false
     | Stays -> false
     | Goes_live -> true)
  | Panel_reply -> false
  | Newsroom_brief ->
    (match why with
     | Superseded -> true
     | Primary_returned -> false
     | Out_of_attempts -> false
     | Closed -> false
     | In_flight -> false)
  | Listener_request -> false

(** val watched : bool -> signal -> watch **)

let watched holds s =
  if stands holds s.sg_call.cl_kind
  then (match s.sg_state with
        | Waiting -> Unconfirmed
        | Stopped why ->
          if paused s why
          then Paused
          else if settles true s then Unconfirmed else Forgotten
        | Delivered -> Forgotten)
  else Forgotten

type interruption_of_preparation =
| No_interruption
| Never_sent
| Await_receipt

(** val interrupt : int -> signal -> interruption_of_preparation **)

let interrupt attempt s =
  if (&&) ((&&) (waits s) (preparation s.sg_call)) ((=) s.sg_attempts attempt)
  then if s.sg_unsent then Never_sent else Await_receipt
  else No_interruption

type notice =
| From_wire
| From_listener

(** val using_line : ('a1 -> bool) -> 'a1 -> 'a1 -> 'a1 **)

let using_line there candidate other =
  if there candidate then candidate else other

(** val presenter_line :
    ('a1 -> bool) -> notice -> 'a1 option -> 'a1 -> 'a1 -> 'a1 **)

let presenter_line there what mic requests cue =
  let shared =
    match what with
    | From_wire -> cue
    | From_listener -> using_line there requests cue
  in
  (match mic with
   | Some own -> using_line there own shared
   | None -> shared)

type interruption = { was_standby : bool; was_skipped : bool;
                      bulletin_at_cut : bool }

(** val reclaimed : interruption -> bool **)

let reclaimed edge =
  (&&) ((&&) edge.was_standby edge.was_skipped) edge.bulletin_at_cut

type history_step =
| Stop_here
| Look_earlier
| Before_bulletin
| Find_call

(** val trace :
    bool -> bool -> bool -> bool -> bool -> interruption -> history_step **)

let trace same aired fill automatic colleague edge =
  if (&&) same ((||) aired ((&&) fill (reclaimed edge)))
  then if fill
       then Find_call
       else if automatic
            then Look_earlier
            else if colleague then Before_bulletin else Stop_here
  else Stop_here

(** val waiting_since : int -> int -> int -> int **)

let waiting_since first sent claimed =
  if (&&) ((<=) first claimed) ((<=) claimed sent) then claimed else sent

(** val earlier_wait : int -> int -> state -> int option **)

let earlier_wait newest older = function
| Waiting -> None
| Stopped why ->
  (match why with
   | Superseded -> Some (if (<=) older newest then older else newest)
   | Primary_returned -> None
   | Out_of_attempts -> None
   | Closed -> None
   | In_flight -> None)
| Delivered -> None

(** val absence : call -> bool **)

let absence c =
  match c.cl_kind with
  | Script_review -> false
  | Script_changes -> false
  | Script_queued -> false
  | Break_due ->
    (match c.cl_reason with
     | Idle -> true
     | Station_fill -> true
     | Prepare_script -> false
     | Pre_break -> false
     | Pre_break_reminder -> false
     | Panel_timeout -> false
     | Panel_unavailable -> false
     | Music_research -> false
     | Day_plan -> false
     | Reserve_needed -> false
     | Calendar_review -> false
     | Another_reason -> false)
  | Break_reminder -> false
  | Shift_prepare -> false
  | Shift_start -> false
  | Shift_closing -> false
  | Shift_invite -> false
  | Standby_offer -> false
  | Panel_ask -> false
  | Panel_reply -> false
  | Newsroom_brief -> false
  | Listener_request -> false

type follow_up =
| Ignore_call
| Keep_call
| Resume_call

(** val reconcile : bool -> signal -> follow_up **)

let reconcile covered s =
  if (&&) (absence s.sg_call) (negb covered)
  then (match requested false (Some s) with
        | Leaves -> Keep_call
        | Adds -> Keep_call
        | Restores _ -> Resume_call)
  else Ignore_call

(** val reminder : int -> int -> int option -> bool **)

let reminder delay now = function
| Some sent ->
  (&&) ((<) 0 delay)
    ((<=) delay ((fun a b -> if a <= b then 0 else a - b) now sent))
| None -> false

type pursuit =
| Call_once
| Leave_alone
| Check_receipt

(** val pursue : bool -> bool -> bool -> state option -> pursuit **)

let pursue waiting after_song same = function
| Some s ->
  (match s with
   | Waiting -> Leave_alone
   | Stopped why ->
     (match why with
      | Superseded -> if same then Leave_alone else Call_once
      | Primary_returned -> Leave_alone
      | Out_of_attempts -> Leave_alone
      | Closed -> Leave_alone
      | In_flight -> Leave_alone)
   | Delivered -> Check_receipt)
| None -> if (&&) waiting (negb after_song) then Leave_alone else Call_once

(** val fresh_break : bool -> bool -> bool **)

let fresh_break after_song same_anchor =
  (&&) after_song (negb same_anchor)

type admission =
| Ordinary
| Attested of string
| Unverified
| Unasked

(** val verify : string option -> string option -> admission **)

let verify requested0 grant =
  match requested0 with
  | Some id ->
    (match grant with
     | Some given ->
       if (&&) (negb ((=) id "")) ((=) id given)
       then Attested given
       else Unverified
     | None -> Unverified)
  | None -> (match grant with
             | Some _ -> Unasked
             | None -> Ordinary)
