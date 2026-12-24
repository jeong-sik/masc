
(** val negb : bool -> bool **)

let negb = function
| true -> false
| false -> true

module Nat =
 struct
 end

type kind =
| Studio_cue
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
| Human_request
| Human_reply
| External_agent_request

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
| Another_reason

type call = { cl_kind : kind; cl_reason : reason; cl_in_voice : bool;
              cl_story : bool; cl_early : bool; cl_shared : bool }

type stop =
| Superseded
| Primary_returned
| Out_of_attempts
| Closed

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
  | _ -> false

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
| Studio_cue -> Stdlib.Int.succ 0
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
| Newsroom_brief ->
  Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ 0))))))
| Listener_request ->
  Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ 0))))
| External_agent_request ->
  Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ 0))))
| _ -> highest

(** val live_call : kind -> bool **)

let live_call = function
| Break_due -> true
| Break_reminder -> true
| Shift_prepare -> true
| Shift_start -> true
| Shift_closing -> true
| Standby_offer -> true
| Panel_ask -> true
| Panel_reply -> true
| _ -> false

(** val live_only : kind -> bool **)

let live_only k = match k with
| Script_review -> true
| Newsroom_brief -> true
| Listener_request -> true
| _ -> live_call k

(** val urgent : kind -> bool **)

let urgent k =
  (<) (priority Shift_prepare) (priority k)

(** val resumable : call -> bool **)

let resumable c =
  match c.cl_reason with
  | Station_fill -> true
  | Prepare_script ->
    (match c.cl_kind with
     | Break_due -> c.cl_in_voice
     | _ -> false)
  | _ -> false

(** val restorable : bool -> call -> stop -> bool **)

let restorable again c why =
  match c.cl_kind with
  | Break_due -> (match why with
                  | Primary_returned -> true
                  | _ -> false)
  | Break_reminder -> (match why with
                       | Primary_returned -> true
                       | _ -> false)
  | _ -> (match why with
          | Superseded -> again
          | _ -> false)

type request =
| Leaves
| Adds
| Restores of bool

(** val requested : bool -> signal option -> request **)

let requested again = function
| Some s ->
  (match s.sg_state with
   | Stopped why ->
     if restorable again s.sg_call why
     then Restores (resumable s.sg_call)
     else Leaves
   | _ -> Leaves)
| None -> Adds

(** val private_ask : call -> bool **)

let private_ask c =
  match c.cl_kind with
  | Panel_ask -> negb c.cl_shared
  | _ -> false

(** val story_cue : call -> bool **)

let story_cue c =
  match c.cl_kind with
  | Break_due -> c.cl_story
  | _ -> false

(** val added : call -> signal **)

let added c =
  { sg_call = c; sg_state = Waiting; sg_attempts = 0; sg_live_from =
    (if (&&) (private_ask c) (negb c.cl_early) then Some 0 else None);
    sg_unsent = ((||) (private_ask c) (story_cue c)) }

(** val on_the_return : call -> bool **)

let on_the_return c =
  match c.cl_kind with
  | Break_due ->
    (match c.cl_reason with
     | Prepare_script -> true
     | Pre_break -> true
     | Panel_timeout -> true
     | Panel_unavailable -> true
     | _ -> false)
  | Break_reminder -> true
  | Shift_prepare -> true
  | Shift_start -> true
  | Shift_closing -> true
  | Panel_ask -> true
  | Panel_reply -> true
  | _ -> false

(** val needed : signal option -> bool **)

let needed = function
| Some s ->
  (match s.sg_state with
   | Stopped why -> (match why with
                     | Superseded -> true
                     | _ -> false)
   | _ -> false)
| None -> true

(** val answered_by_speaking : call -> bool **)

let answered_by_speaking c =
  match c.cl_kind with
  | Break_due ->
    (match c.cl_reason with
     | Idle -> true
     | Station_fill -> true
     | Prepare_script -> true
     | Pre_break -> true
     | Pre_break_reminder -> true
     | _ -> false)
  | Break_reminder ->
    (match c.cl_reason with
     | Idle -> true
     | Station_fill -> true
     | Prepare_script -> true
     | Pre_break -> true
     | Pre_break_reminder -> true
     | _ -> false)
  | Standby_offer -> true
  | _ -> false

(** val due : bool -> bool -> bool -> signal -> bool **)

let due on_air early queued s =
  (&&)
    ((&&) (waits s) ((||) on_air (negb (live_only s.sg_call.cl_kind))))
    (match s.sg_call.cl_kind with
     | Panel_ask -> (||) ((&&) early s.sg_call.cl_early) (negb queued)
     | _ -> true)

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
          | Shift_prepare -> true
          | Newsroom_brief ->
            (match s.sg_call.cl_reason with
             | Music_research -> true
             | Day_plan -> true
             | Reserve_needed -> true
             | _ -> false)
          | _ -> false)
     | Primary_returned ->
       (match s.sg_call.cl_kind with
        | Break_due -> resumable s.sg_call
        | Break_reminder -> resumable s.sg_call
        | _ -> false)
     | _ -> false)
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
              | Out_of_attempts -> Goes_live
              | _ -> Stays)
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
       | Panel_ask -> true
       | _ -> false))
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
       | None -> own)) (moves_to_the_cue cue own back s)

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
| Panel_ask -> holds
| Panel_reply -> holds
| _ -> true

(** val paused : signal -> stop -> bool **)

let paused s why =
  match s.sg_call.cl_kind with
  | Break_due -> (match why with
                  | Primary_returned -> true
                  | _ -> false)
  | Break_reminder -> (match why with
                       | Primary_returned -> true
                       | _ -> false)
  | Shift_prepare -> (match why with
                      | Superseded -> true
                      | _ -> false)
  | Panel_ask ->
    (match opened s with
     | Goes_live -> true
     | _ -> false)
  | Newsroom_brief -> (match why with
                       | Superseded -> true
                       | _ -> false)
  | _ -> false

(** val watched : bool -> signal -> watch **)

let watched holds s =
  if stands holds s.sg_call.cl_kind
  then (match s.sg_state with
        | Waiting -> Unconfirmed
        | Stopped why -> if paused s why then Paused else Forgotten
        | Delivered -> Forgotten)
  else Forgotten
