
module Nat :
 sig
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

val by_default : choice option -> reader list

type 'a turn =
| T_reads of 'a * 'a list
| T_withdrawn
| T_nobody

val first_awake : ('a1 -> bool) -> 'a1 list -> 'a1 turn

val next : bool -> ('a1 -> bool) -> 'a1 list -> 'a1 turn

type trouble =
| N_closed
| N_told of int
| N_line
| N_silent
| N_slow
| N_program
| N_here

val within : int -> int -> int -> int

val rest : int -> int -> int -> int -> trouble -> int option

type speech =
| Personal
| Conversation of choice
| Ordinary

val route : bool -> bool -> choice option -> speech

val numbered : reader -> bool

val selected : bool -> bool -> bool -> bool

val audible : bool -> bool -> bool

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

val presenter : bool -> bool -> bool -> role * timing
