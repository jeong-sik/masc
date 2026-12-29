(** Turn pulse wire codecs: a Keeper's turns of the last day in half-hour slots, and their sums. *)

(** One half-hour slot of a keeper's turn pulse. Each turn is counted twice:
    by outcome ([ok] [rested] [failed]) and by what started it. *)
type turn_slot = {
  starts_at : int;  (** Unix seconds, a multiple of {!turn_slot_seconds}. *)
  ok : int;
  rested : int;
  failed : int;
  scheduled : int;
  reacted : int;
  chat : int;
  own : int;
  unknown : int;
}

type turn_pulse = {
  known_since : float;
      (** The server knows every turn that ended at or after this Unix time. *)
  slots : turn_slot list;  (** Oldest first; a slot with no turn is absent. *)
}

val turn_slot_seconds : int
(** 1800, the server's slot width. *)

val pulse_window_slots_24h : int
(** 48 half-hour slots covering the last 24 hours. *)

val covers_window : now_unix:float -> turn_pulse -> bool
(** The history spans the first slot. Otherwise a sum is only a subtotal. *)

val sparkline_24h_of_pulse : now_unix:float -> turn_pulse -> float list
(** 48 half-hour slots ending at the slot holding [now_unix], oldest first.
    Each slot counts executed turns ([ok + failed]); quiet slots are [0.0],
    and slots older than 24h before [now_unix] are excluded. *)

val turns_24h_of_pulse : now_unix:float -> turn_pulse -> int
(** Sum of executed turns ([ok + failed]) in the 48 half-hour slots ending at
    the slot holding [now_unix], matching server
    [Keeper_turn_pulse.turns_in_window]. *)

val turn_outcome_breakdown_24h : now_unix:float -> turn_pulse -> int * int * int
(** [(ok, rested, failed)] sums across the 48 half-hour slots ending at
    [now_unix]. *)

val aligned_24h_slot_counts : now_unix:float -> turn_pulse -> int array

val decode_gql_turn_pulse : Keepers_roster_graphql_t.keeper_recent_turns option -> (turn_pulse option, string) result
