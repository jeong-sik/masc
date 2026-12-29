(** Syntax of Slack identifiers. A prefix alone does not establish the
    kind of a conversation, the sender's identity, or any permissions. *)

val max_length : int
(** MASC's limit in bytes for Slack IDs in account and access records. *)

val within_limit : string -> bool
val first_invalid_byte : string -> int option
(** Index of the first byte outside ASCII uppercase letters and digits. *)

(** The following predicates check wire syntax only. Rendering an existing
    message or reading a stored patch does not apply the account limit. *)
val token : string -> bool
val member : string -> bool
val subteam : string -> bool
val conversation : string -> bool
val channel : string -> bool
(** A candidate channel ID for Patchbay. Excludes DMs. The event still
    needs a channel type check to exclude multi-person DMs. *)
