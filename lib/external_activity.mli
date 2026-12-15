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

val page_size : int
(** Maximum number of records in an activity page. *)

val page_with_visibility :
  webhooks:webhook_visibility -> base_path:string -> readers:owner list -> before:string option ->
  (Yojson.Safe.t, error) result
(** Filter before pagination so a burst of successful Webhooks cannot displace
    chat. [Problems] keeps rejections and unsuccessful or unconfirmed sends.
    A cursor must itself be visible in the requested view. *)

val from_receipt :
  id:string -> base_path:string -> readers:owner list -> before:string option ->
  (Yojson.Safe.t, error) result
(** Start with this authorized activity row and read older records from its
    original Keeper, service, tenant and room, or its Webhook installation
    and binding. A continuation must be inside that window. Missing and
    inaccessible ids both yield [Invalid_cursor]. *)

val page :
  base_path:string -> readers:owner list -> before:string option ->
  (Yojson.Safe.t, error) result
(** Newest first. Callers supply only currently authorized scopes. A cursor
    from a different workspace or a revoked scope cannot select a page.
    Reading a workspace with no traffic does not create the database. *)

val latest : base_path:string -> readers:owner list -> (Yojson.Safe.t, error) result
(** Last receipt for each (service, kind, state) across the authorized
    principals, newest first. Includes separate message, passive observation,
    reply and post records. Independent of the visible timeline page.
    This is historical evidence, never a test of today's configuration. *)

val observe_settlement :
  base_path:string -> owner:owner -> approval_id:string -> tool:string ->
  asked_at:float -> at:float -> Keeper_chat_events.approval_settlement -> unit
(** Best effort after a tool approval has settled. The observer never
    retains arguments, user text, execution authority or effect results. *)

val settlements :
  base_path:string -> readers:owner list -> before:string option ->
  (Yojson.Safe.t, error) result
(** Newest tool decisions for the supplied private principals, using a
    cursor independent of incoming and outgoing receipts. *)

val gate_identity :
  keeper:string -> approval_id:string -> provider_id:string -> remote_name:string ->
  Yojson.Safe.t option
(** The identity operation of one visible pending entry. Excludes arguments,
    schema, account, authorization material and unrecognized labels. *)

val observe_gate_identity :
  base_path:string -> owner:owner -> approval_id:string -> provider_id:string ->
  remote_name:string -> bool
(** Return [true] only after inserting a new identity label for a deferred Gate
    request. Duplicate and unavailable observations need no invalidation. *)

val gate_identities : base_path:string -> (owner * string) list -> Yojson.Safe.t list
(** Read labels only for the supplied authorized Gate IDs and private owners.
    Older entries with no corresponding observation have no labels. *)
