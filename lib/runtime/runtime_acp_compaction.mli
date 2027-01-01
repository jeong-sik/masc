(** The lifecycle of ACP v1 compactions in one session on one connection.
    This is a projection of session/update, including replay. Summary content
    never enters the conversation, the log or the evidence for a held row. *)

type t
val empty : t

type event
val decode : kind:string option -> Yojson.Safe.t -> event option
(** Decode either v1 compaction update. [None] is an unrelated update. *)

val observe : t -> event -> t
(** Apply a session update in wire order. The caller has matched sessionId. *)

val since : unconfirmed:'a -> previous:t -> t -> 'a Runtime_context_laws.compaction
(** A completed compaction replaces the window. Without a usable terminal
    status, the client cannot attest continuity. No change is not a positive
    attestation of a memory row. *)
