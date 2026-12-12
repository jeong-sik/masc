(** A workspace's read-only view of external traffic. The projection contains
    routing labels and outcomes only. It is never a source of work or a reason
    to acknowledge, retry, or fail an external effect. *)

type owner = Installation | Keeper of { name : string; principal : string }
type channel = Discord | Slack | Telegram | Imessage
type outcome = Confirmed | Not_sent | Unconfirmed
type interaction = Message | Ambient | Reply of outcome | Post of outcome
type webhook = Received | Acknowledged of int | Not_dispatched | Unknown of int option
type event =
  | Chat of { channel : channel; room : string option; interaction : interaction }
  | Webhook of { installation : string; binding : string; delivery : webhook }

val keeper : string -> owner option
(** Freeze the active private owner before an asynchronous effect. Missing or
    uncertain principals are omitted, never promoted to installation access. *)

val observe :
  base_path:string -> owner:owner -> key:string -> at:float -> event -> unit
(** Best effort after admission or an actual transport result. The key is
    hashed with its scope and direction, and retries retain the first row. *)

type error = Invalid_cursor | Unavailable
val page :
  base_path:string -> readers:owner list -> before:string option ->
  (Yojson.Safe.t, error) result
(** Newest first. Callers supply only currently authorized scopes. A cursor
    from a different workspace or a revoked scope cannot select a page.
    Reading a workspace with no traffic does not create the database. *)
