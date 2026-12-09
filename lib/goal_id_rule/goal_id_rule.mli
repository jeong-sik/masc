(** The rule every Goal id follows. {!Goal_store} re-exports it. *)

type error = Goal_id_blank | Goal_id_padded of string

val error_to_string : error -> string

val validate : string -> (unit, error) result
(** Require a nonblank Goal ID without leading or trailing space, tab, line
    feed, carriage return or form feed (the [String.trim] characters). This
    validates the supplied identifier only; it does not prove Goal membership
    or that historical stored IDs follow this rule. *)
