(** A workspace's read-only view of external traffic. The projection contains
    routing labels and outcomes. A Keeper's Discord or Slack row may also keep
    the address of the Keeper's own record of the message ({!chat_source}),
    never its text. It is never a source of work or a reason to acknowledge,
    retry, or fail an external effect. *)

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

val status : outcome -> string
(** The transport verdict as recorded in the [state] of a reply or post. *)

val outcome_of_status : string -> outcome option

type reservation = Bot_thread_reserved of Slack_ts.t
type interaction =
  | Message
  | Ambient
  | Not_taken of reservation
      (** A listed Slack bot called an already reserved thread. A passive
          receipt for this timestamp with no message source or uploads. *)
  | Reply of outcome
  | Post of outcome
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
  | Kept  (** Received, and never offered: the connection's condition did not hold. *)
  | Rejected of int
  | Acknowledged of int
  | Not_dispatched
  | Unknown of int option
type event =
  | Chat of { channel : channel; room : string option; interaction : interaction }
  | Webhook of { installation : string; binding : string; delivery : webhook }

(** Where the message behind a Keeper's Discord or Slack row can be read
    again; see {!External_activity_chat_source}. *)
type chat_source = External_activity_chat_source.t =
  | Attention of { event_id : string }
  | Operation_reply of { operation_id : string; turn_ref : string }
  | Posted_message of { message_id : string }

val origin : channel -> string * string option
(** The [service] and [tenant_id] a row of this channel is stored with. *)

val keeper : string -> owner option
(** Freeze the active private owner before an asynchronous effect. Missing or
    uncertain principals are omitted, never promoted to installation access. *)

val observe :
  base_path:string -> owner:owner -> key:string -> at:float ->
  ?receipt_id:string -> ?arrival:External_activity_arrival.t -> ?detail:detail_code ->
  ?source:chat_source -> ?uploads:Connector_upload.t list -> ?webhook_run:string -> event -> unit
(** Best effort after admission or an actual transport result. The key is
    hashed with its scope and direction, and retries retain the first row.
    [receipt_id] is accepted only on inbound webhook receipts and names the
    RBAC-protected receipt event ID, never payload bytes or secrets.
    [arrival] belongs to a row with a [receipt_id]. Unlike the rest of the row
    it follows a retry, so a page shows as ["delivery"] how often the webhook
    has come and when it last did.
    [uploads] belongs only on outbound Slack and Discord rows of the
    matching service. It retains typed outcomes and opaque references even
    when a partial send has no readable text.
    [source] belongs only on a Keeper's Discord or Slack row of the matching
    kind: [Attention] for a message or ambient observation, [Operation_reply]
    for a reply that a turn answered, and [Posted_message] for a post or for
    a reply whose text has its own conversation row, such as a fork's answer.
    Any other source is logged and left out, and the row is still recorded.
    A source is stored only with a new row, so a retry never rebinds it.
    A [Kept] arrival is a received row that a page marks ["kept": true]. The
    mark too is stored only with a new row. *)

type error = Invalid_cursor | Unavailable
type webhook_visibility = All | Problems | Hidden

type webhook_receipt = {
  observed_at : float;
  direction : string;
  status : string;
  http_status : int option;
}

val webhook_receipts :
  base_path:string -> installation_id:string -> run_id:string -> readers:owner list ->
  (webhook_receipt list, error) result
(** At most 50 host receipts for the exact run and installation in this workspace.
    Rows recorded without a run are deliberately excluded. *)

val page_size : int
(** Maximum number of records in an activity page. *)

val page_with_visibility :
  webhooks:webhook_visibility -> base_path:string -> readers:owner list -> before:string option ->
  (Yojson.Safe.t, error) result
(** Filter before pagination so a burst of successful Webhooks cannot displace
    chat. [Problems] keeps rejections and unsuccessful or unconfirmed sends.
    A cursor must itself be visible in the requested view. *)

type period = { from : float; until : float option }
(** Unix seconds, [from] inclusive and [until] exclusive. *)

val page_in_period :
  webhooks:webhook_visibility -> period:period -> base_path:string -> readers:owner list ->
  before:string option -> (Yojson.Safe.t, error) result
(** {!page_with_visibility} for the records of one period. The cursor may stand
    after the period: it is where another page of the same view ended. *)

val longest_count : float
(** The longest period, in seconds, that a reader may ask to have counted. New
    receipts wait while a count reads. *)

val counts :
  webhooks:webhook_visibility -> from:float -> until:float -> base_path:string -> readers:owner list ->
  before:string option -> (Yojson.Safe.t, error) result
(** How many records {!page_in_period} would go through, without reading them:
    one entry per five minutes, principal, service, kind and state. ["at"] is
    the Unix second a group starts at, and ["step"] is its length. *)

val from_receipt :
  id:string -> base_path:string -> readers:owner list -> before:string option ->
  (Yojson.Safe.t, error) result
(** Start with this authorized activity row and read older records from its
    original Keeper, service, tenant and room, or its Webhook installation
    and binding. A continuation must be inside that window. Missing and
    inaccessible ids both yield [Invalid_cursor]. *)

val chat_receipt :
  id:string -> base_path:string -> readers:owner list -> (Yojson.Safe.t, error) result
(** One authorized Keeper Slack/Discord row, in the same page format with
    no continuation. Reject invisible, missing and non-chat IDs alike.
    Never selects a neighbouring event by label or timestamp. *)

val page :
  base_path:string -> readers:owner list -> before:string option ->
  (Yojson.Safe.t, error) result
(** Newest first. Callers supply only currently authorized scopes. A cursor
    from a different workspace or a revoked scope cannot select a page.
    Reading a workspace with no traffic does not create the database. *)

val chat_sources :
  base_path:string -> string list -> ((string * chat_source) list, error) result
(** The sources kept for these activity ids. The ids must come from a page the
    reader was allowed to see; this read checks no scope of its own. A row
    without a source, and a store without the table, have no entry. *)

val latest : base_path:string -> readers:owner list -> (Yojson.Safe.t, error) result
(** Last receipt for each (service, kind, state) across the authorized
    principals, newest first. Includes separate message, passive observation,
    reply and post records. Independent of the visible timeline page.
    This is historical evidence, never a test of today's configuration. *)

val observe_settlement :
  base_path:string -> owner:owner -> approval_id:string -> tool:string ->
  asked_at:float -> at:float -> Keeper_chat_events.approval_settlement -> unit
(** Best effort after a tool approval has settled. A stop may refine the
    corresponding approval in place, preserving the cursor. A replay cannot
    turn a stop back into an approval. The observer never retains arguments,
    user text, execution authority or effect results. *)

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

val prune : base_path:string -> retention_days:int -> (int, error) result
(** Removes [activity] rows older than [retention_days] days, with what the
    tables beside it keep about them, commits, then runs
    [PRAGMA optimize] and, when [auto_vacuum] is [INCREMENTAL],
    [PRAGMA incremental_vacuum(64)]. Returns [Ok 0] without creating or
    modifying the database when [retention_days <= 0] or the database file
    does not exist. *)
