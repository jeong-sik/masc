
type comparison =
| Eq
| Lt
| Gt

module Pos :
 sig
  val succ : int -> int

  val add : int -> int -> int

  val add_carry : int -> int -> int

  val pred_double : int -> int

  type mask =
  | IsNul
  | IsPos of int
  | IsNeg

  val succ_double_mask : mask -> mask

  val double_mask : mask -> mask

  val double_pred_mask : int -> mask

  val sub_mask : int -> int -> mask

  val sub_mask_carry : int -> int -> mask

  val mul : int -> int -> int

  val compare_cont : comparison -> int -> int -> comparison

  val compare : int -> int -> comparison

  val eqb : int -> int -> bool
 end

module Coq_Pos :
 sig
  val succ : int -> int

  val add : int -> int -> int

  val add_carry : int -> int -> int

  val mul : int -> int -> int

  val iter : ('a1 -> 'a1) -> 'a1 -> int -> 'a1

  val pow : int -> int -> int
 end

module N :
 sig
  val succ_double : int -> int

  val double : int -> int

  val sub : int -> int -> int

  val compare : int -> int -> comparison

  val leb : int -> int -> bool

  val pos_div_eucl : int -> int -> int * int

  val add : int -> int -> int

  val mul : int -> int -> int

  val eqb : int -> int -> bool

  val min : int -> int -> int

  val max : int -> int -> int

  val pow : int -> int -> int

  val div_eucl : int -> int -> int * int

  val div : int -> int -> int

  val modulo : int -> int -> int
 end

module Z :
 sig
  val double : int -> int

  val succ_double : int -> int

  val pred_double : int -> int

  val pos_sub : int -> int -> int

  val add : int -> int -> int

  val opp : int -> int

  val sub : int -> int -> int

  val mul : int -> int -> int

  val compare : int -> int -> comparison

  val max : int -> int -> int

  val min : int -> int -> int

  val of_N : int -> int

  val to_N : int -> int
 end

val semitones : int list

val hundredths : int list

val entry : int list -> int -> int

val inside : int -> int

val shortest : int

val longest : int

val steps : int -> int

val octave : int

val block : int

val most_rate : int

val half_blocks : int -> int -> int

val whole : int -> int -> int

val nearest : int -> int -> int

type shape = { delay : int; attack : int; hold : int; decay : int;
               loses : int; release : int; hold_by_key : int;
               decay_by_key : int }

type lengths = { waits : int; rises : int; holds : int; falls : int;
                 lost : int; sinks : int; fades : int }

val thousand : int

val middle : int

val fade : int -> int -> int

val lengths_of : int -> int -> shape -> lengths

val shortest_fade : int

val volume_lengths : int -> int -> shape -> lengths

val cut_time : int

val cut_blocks : int -> int
