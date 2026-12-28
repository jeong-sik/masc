
module Nat :
 sig
 end

type stage =
| Idle
| Recording
| Superseded

val reset : stage -> stage

val due : stage -> bool -> bool -> bool -> int -> int -> bool

val working : stage -> bool

val may_finish : stage -> bool -> bool

val failures : int -> int -> int

val pause : int -> int -> int -> int

val by_deadline : int -> int option -> bool

val room_to_speak : int -> int -> int option -> bool

type capacity =
| Fits
| Wait_for_room
| Too_long

val capacity_for : bool -> bool -> bool -> capacity

val displaces : int -> int -> int option -> bool

val reserve_guest : bool -> bool -> bool -> bool

type placement =
| In_place
| Wait_for_queue
| Cannot_finish
| Guest_booked
| Cuts_request

val place : bool -> bool -> capacity -> placement

type invitation =
| No_invitation
| On_start
| Prepare_now
| Missing_route

val announce : bool -> bool -> bool -> invitation

val note_return : bool -> bool -> bool -> bool

type release_action =
| Keep_recording
| Postpone_recording
| Withdraw_recording

val release_action_for : placement -> release_action

val check_booking : capacity -> bool

val check_requests : capacity -> bool -> bool -> bool

val song_fits : bool -> int -> int -> int option -> bool

val register_question : bool -> invitation -> bool

val with_selection : bool -> capacity
