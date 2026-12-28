open Board_types

(** The caller holds persistence. [Ok false] confirms the observed bytes.
    [Ok true] requires reobservation outside the lock. A refusal without
    evidence of changed bytes is an error, never a confirmed absence. *)
val check_posts : store -> (bool, board_error) result
val check_comments : store -> (bool, board_error) result
val check_policy : store -> sub_boards_source_observation -> (bool, board_error) result
