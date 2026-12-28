
module Nat =
 struct
 end

type reader =
| R_paid
| R_flash
| R_turbo
| R_masc
| R_preset
| R_engine
| R_system

type choice =
| C_flash
| C_turbo
| C_masc
| C_preset

(** val by_default : choice option -> reader list **)

let by_default = function
| Some c ->
  (match c with
   | C_flash -> R_flash :: (R_masc :: (R_preset :: (R_system :: [])))
   | C_turbo -> R_turbo :: (R_masc :: (R_preset :: (R_system :: [])))
   | C_masc -> R_masc :: (R_preset :: (R_system :: []))
   | C_preset -> R_preset :: [])
| None -> R_paid :: (R_masc :: (R_preset :: (R_system :: [])))

type 'a turn =
| T_reads of 'a * 'a list
| T_withdrawn
| T_nobody

(** val first_awake : ('a1 -> bool) -> 'a1 list -> 'a1 turn **)

let rec first_awake rests = function
| [] -> T_nobody
| one :: later ->
  if rests one then first_awake rests later else T_reads (one, later)

(** val next : bool -> ('a1 -> bool) -> 'a1 list -> 'a1 turn **)

let next wanted rests left =
  if wanted then first_awake rests left else T_withdrawn

type trouble =
| N_closed
| N_told of int
| N_line
| N_silent
| N_slow
| N_program
| N_here

(** val within : int -> int -> int -> int **)

let within shortest longest wait =
  Stdlib.Int.max shortest (Stdlib.Int.min longest wait)

(** val rest : int -> int -> int -> int -> trouble -> int option **)

let rest shortest longest usual again = function
| N_closed -> Some usual
| N_told wait -> Some (within shortest longest wait)
| N_line -> None
| N_silent -> Some usual
| N_slow -> None
| N_program -> Some again
| N_here -> None

type speech =
| Personal
| Conversation of choice
| Ordinary

(** val route : bool -> bool -> choice option -> speech **)

let route personal conversation live =
  if personal
  then Personal
  else (match live with
        | Some model -> if conversation then Conversation model else Ordinary
        | None -> Ordinary)

(** val numbered : reader -> bool **)

let numbered = function
| R_paid -> true
| R_flash -> true
| R_turbo -> true
| R_masc -> false
| R_preset -> false
| R_engine -> false
| R_system -> false

(** val selected : bool -> bool -> bool -> bool **)

let selected language profile numbers =
  (&&) ((&&) language profile) numbers

(** val audible : bool -> bool -> bool **)

let audible =
  (&&)

type role =
| Announcer
| Solo
| Dialogue

type timing =
| Normal
| Question
| Reply
| Backchannel
| Pickup
| Closing

(** val presenter : bool -> bool -> bool -> role * timing **)

let presenter ongoing asks adjacent =
  if ongoing
  then if adjacent
       then (Dialogue, (if asks then Pickup else Closing))
       else (Dialogue, (if asks then Question else Normal))
  else if asks then (Dialogue, Question) else (Solo, Normal)
