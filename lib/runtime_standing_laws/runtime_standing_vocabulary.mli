(** The words GraphQL spells a standing with. The server names its enum values
    with them and the terminal UI reads them back. A [_named] function answers
    [None] for a word that names no value. *)

val state : Runtime_standing_laws.state -> string
val cause : Runtime_standing_laws.cause -> string
val until_by : Runtime_standing_laws.until_by -> string
val state_named : string -> Runtime_standing_laws.state option
val cause_named : string -> Runtime_standing_laws.cause option
val until_by_named : string -> Runtime_standing_laws.until_by option
