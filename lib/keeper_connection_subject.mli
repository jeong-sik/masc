(** The same immutable principal for a Keeper's webhook receipts,
    external activity and live requests for operator input. *)
val principal_json : string -> (Yojson.Safe.t, string) result
val keeper_recipient_at_selection : string -> [ `Principal of string | `Unregistered | `Uncertain ]
(** The currently registered immutable subject a private delivery is granted
    to. A Keeper whose owner is disabled has one too: its grant is written
    under it, and reading the body checks the active [keeper_subject]. *)
val keeper_subject : string -> (string, string) result
val subject_in : state:Authz_state.t -> string -> string option
(** Resolve a Keeper already authorized by a reader, using the very same
    snapshot for its identity. [None] if the name has no registered owner. *)
val authorized_subject : caller:Keeper_access.caller -> keeper:string -> string option
(** [Private_mutate] permission and the corresponding principal are read
    from one snapshot. A shared Keeper reader cannot answer for its owner. *)
