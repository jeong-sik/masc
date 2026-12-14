(** A workspace's read-only view of external traffic. The projection contains
    routing labels and outcomes only. It is never a source of work or a reason
    to acknowledge, retry, or fail an external effect. *)

type owner = Installation | Keeper of { name : string; principal : string }

(** Only the provider's server or workspace id at observation time. [None]
    means the source gave no tenant, including posts with no such address.
    This label neither grants read access nor identifies a DM recipient. *)
type channel =
  | Discord of { guild_id : string option }
  | Slack of { team_id : string option }
  | Telegram
  | Imessage
type outcome = Confirmed | Not_sent | Unconfirmed
type interaction = Message | Ambient | Reply of outcome | Post of outcome
type detail_code =
  | Signature_invalid
  | Missing_credential
  | Payload_invalid
  | Delivery_conflict
  | Dns_failed
  | Connect_failed
  | Timeout
  | Http_error
  | Authority_changed
  | Transport_unavailable
val detail_code_to_string : detail_code -> string
type webhook =
  | Received
  | Rejected of int
  | Acknowledged of int
  | Not_dispatched
  | Unknown of int option
type event =
  | Chat of { channel : channel; room : string option; interaction : interaction }
  | Webhook of { installation : string; binding : string; delivery : webhook }

val keeper : string -> owner option
(** Freeze the active private owner before an asynchronous effect. Missing or
    uncertain principals are omitted, never promoted to installation access. *)

val observe :
  base_path:string -> owner:owner -> key:string -> at:float ->
  ?receipt_id:string -> ?detail:detail_code -> event -> unit
(** Best effort after admission or an actual transport result. The key is
    hashed with its scope and direction, and retries retain the first row.
    [receipt_id] is accepted only on inbound webhook receipts and names the
    RBAC-protected receipt event ID, never payload bytes or secrets. *)

type error = Invalid_cursor | Unavailable
type webhook_visibility = All | Problems | Hidden

val page_with_visibility :
  webhooks:webhook_visibility -> base_path:string -> readers:owner list -> before:string option ->
  (Yojson.Safe.t, error) result
(** Filter before pagination so a burst of successful Webhooks cannot displace
    chat. [Problems] keeps rejections and unsuccessful or unconfirmed sends.
    A cursor must itself be visible in the requested view. *)

val page :
  base_path:string -> readers:owner list -> before:string option ->
  (Yojson.Safe.t, error) result
(** Newest first. Callers supply only currently authorized scopes. A cursor
    from a different workspace or a revoked scope cannot select a page.
    Reading a workspace with no traffic does not create the database. *)
