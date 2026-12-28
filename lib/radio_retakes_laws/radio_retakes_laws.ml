
module Nat =
 struct
 end

type stage =
| Idle
| Recording
| Superseded

(** val reset : stage -> stage **)

let reset = function
| Idle -> Idle
| Recording -> Superseded
| Superseded -> Superseded

(** val due : stage -> bool -> bool -> bool -> int -> int -> bool **)

let due s live first approved at_or_after now =
  match s with
  | Idle -> (&&) ((&&) ((&&) live first) approved) ((<=) at_or_after now)
  | Recording -> false
  | Superseded -> false

(** val working : stage -> bool **)

let working = function
| Idle -> false
| Recording -> true
| Superseded -> false

(** val may_finish : stage -> bool -> bool **)

let may_finish s same =
  (&&) (working s) same

(** val failures : int -> int -> int **)

let failures limit previous =
  Stdlib.Int.min limit (Stdlib.Int.succ previous)

(** val pause : int -> int -> int -> int **)

let pause base limit count =
  Stdlib.Int.min limit (( * ) count base)

(** val by_deadline : int -> int option -> bool **)

let by_deadline finish = function
| Some t -> (<=) finish t
| None -> true

(** val room_to_speak : int -> int -> int option -> bool **)

let room_to_speak after_tick song_end = function
| Some t -> (&&) ((<) after_tick t) ((<=) song_end t)
| None -> true

type capacity =
| Fits
| Wait_for_room
| Too_long

(** val capacity_for : bool -> bool -> bool -> capacity **)

let capacity_for measured immediately = function
| true -> Fits
| false ->
  if measured
  then if immediately then Wait_for_room else Too_long
  else Wait_for_room

(** val displaces : int -> int -> int option -> bool **)

let displaces without with_reply = function
| Some stop -> (&&) ((<=) without stop) ((<) stop with_reply)
| None -> false

(** val reserve_guest : bool -> bool -> bool -> bool **)

let reserve_guest answer buffer followup =
  (&&) answer ((||) buffer followup)

type placement =
| In_place
| Wait_for_queue
| Cannot_finish
| Guest_booked
| Cuts_request

(** val place : bool -> bool -> capacity -> placement **)

let place booked cuts = function
| Fits ->
  if booked then Guest_booked else if cuts then Cuts_request else In_place
| Wait_for_room -> Wait_for_queue
| Too_long -> Cannot_finish

type invitation =
| No_invitation
| On_start
| Prepare_now
| Missing_route

(** val announce : bool -> bool -> bool -> invitation **)

let announce asks review wired =
  if asks
  then if wired
       then Prepare_now
       else if review then Missing_route else On_start
  else No_invitation

(** val note_return : bool -> bool -> bool -> bool **)

let note_return later buffer after_song =
  (&&) ((&&) later buffer) after_song

type release_action =
| Keep_recording
| Postpone_recording
| Withdraw_recording

(** val release_action_for : placement -> release_action **)

let release_action_for = function
| In_place -> Keep_recording
| Wait_for_queue -> Postpone_recording
| Cannot_finish -> Withdraw_recording
| Guest_booked -> Postpone_recording
| Cuts_request -> Postpone_recording

(** val check_booking : capacity -> bool **)

let check_booking = function
| Fits -> true
| Wait_for_room -> false
| Too_long -> false

(** val check_requests : capacity -> bool -> bool -> bool **)

let check_requests room busy panel =
  if busy then false else (&&) (check_booking room) panel

(** val song_fits : bool -> int -> int -> int option -> bool **)

let song_fits requested start finish limit =
  room_to_speak start (if requested then finish else start) limit

(** val register_question : bool -> invitation -> bool **)

let register_question scripted = function
| No_invitation -> false
| On_start -> if scripted then false else true
| Prepare_now -> true
| Missing_route -> false

(** val with_selection : bool -> capacity **)

let with_selection reachable =
  capacity_for true true reachable
