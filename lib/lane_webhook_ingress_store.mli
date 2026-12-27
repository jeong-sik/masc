(** Immutable, authenticated inbound observations. The database contains the
    exact signed bytes and the native FIFO handoff. Opening an empty workspace
    for recovery or evidence lookup does not create a store. *)
type origin = {
  run_id : string; installation_id : string; binding_id : string;
  output_id : string; identity : Lane_webhook_config.identity; protocol : Lane_webhook_config.protocol;
  principal_fingerprint : string; authority_revision : string; configuration_revision : string;
}
(** What named the arrival. A name is stored as its delivery and compared for
    repeats. An arrival without one stays without: masc makes none up. *)
type source =
  | Sender of Lane_webhook_wire.delivery
      (** An authenticated HTTP arrival. It is [Named] by the connection's
          [event_key] ({!Lane_webhook_event_key.name}), or else by the
          delivery ID it carried. *)
  | Test_signal  (** The operator's test signal from the Dashboard. *)

(** What makes a second arrival under a stored name a repeat of the first. A
    sender's own ID stands for one body, so it takes the [Same_bytes]. A name
    from [event_key] stands for the fields it was made from, so the
    [Same_name] is enough: a sender that tries again often writes a new time
    into the body. *)
type repeat = Same_bytes | Same_name
type row = private {
  context : Lane_webhook_wire.context;
  origin : origin; source : source; event_id : string; body_digest : string;
  revision : string; previous : string option; receipt : string; observed_at : float;
}
type acceptance =
  | Retained
  | Already_retained of { attempt : int }
      (** The number of this arrival. The one that was retained is 1. *)

(** Whether a new row waits for {!drain}. [Keep] retains the receipt as
    settled: the connection's [deliver_when] does not hold for its payload. *)
type handoff = Offer | Keep
type error =
  | Conflicting_delivery
  | Other_format of int64
      (** The file was written in a stored format this build does not read.
          Nothing reads or converts it; the operator deletes it. *)
  | Storage_error of string
val error_to_string : error -> string
val admit : config:Workspace.config -> origin:origin -> observed_at:float -> source:source ->
  repeat:repeat -> context:Lane_webhook_wire.context -> handoff:handoff -> body:string ->
  ((row * acceptance), error) result
(** A repeated [Sender (Named _)] in the same binding names the first row and
    records an attempt without publishing work. Another context or authority
    conflicts. Other bytes conflict too, unless [repeat] is [Same_name]: then
    the row keeps the first body, and the log names its event. An unnamed
    arrival and a test signal are always a new row with an event ID chosen
    once at admission. [handoff] is stored with a
    new row only: a repeat leaves the first decision as it was. Arrivals that
    come together are written one after another, and the wait for a turn has
    no time limit; outside an Eio fiber it ends with an error after five
    seconds. An arrival cancelled during that wait stores nothing;
    one cancelled after its turn came may still be stored. A sender that hangs
    up on HTTP/1.1 does not cancel its arrival. *)
val envelope : row -> (Patchbay_signal.trigger_envelope, string) result
val drain : config:Workspace.config -> accept:(row -> (unit, string) result) -> (unit, string) result
(** Offer the oldest pending row outside its writer transaction. Its chain
    digest and predecessor allow the engine to recognize a crash before ack. *)
type decode_payload = protocol:Lane_webhook_config.protocol -> body:string -> (Yojson.Safe.t, string) result
val source_event_ids : Patchbay_signal.trigger_envelope -> string list
(** The native webhook occurrence the event is. Ordinary Add-on events have
    none. *)
val grant_keeper : config:Workspace.config -> keeper:string -> principal_at_selection:string -> Patchbay_signal.trigger_envelope -> (unit, string) result
(** Register only real immutable webhook outputs offered to this concrete
    Keeper by the engine, under the identity the engine chose it by
    ({!Lane_webhook_binding.keeper_recipient_at_selection}). A Keeper whose
    owner is disabled gets the grant too. {!authorized_body} gives the body
    only to the Keeper's current active identity, so that Keeper reads it once
    its owner is active again. Other source kinds have no webhook grant. *)
val authorized_body : config:Workspace.config -> operator:bool -> can_read_keeper:(string -> bool) ->
  event_id:string -> ((row * string) option,string) result
type attempt = { number : int; at : float }
val recent_attempts : config:Workspace.config -> row:row -> limit:int -> (attempt list,string) result
(** Latest deliveries first, for an already authorized receipt. The
    immutable observation is attempt 1. *)

val recipient_delivery :
  config:Workspace.config -> principal:Lane_addon_call_context.principal ->
  input_schema:Yojson.Safe.t -> arguments:Yojson.Safe.t ->
  (row option, Lane_addon_call_context.host_refusal) result
(** The same admission as [recipient_admission] with the original route
    available to the host for a directed dispatch. *)

val recipient_admission :
  config:Workspace.config -> principal:Lane_addon_call_context.principal ->
  input_schema:Yojson.Safe.t -> arguments:Yojson.Safe.t ->
  (Lane_addon_call_context.admission option, Lane_addon_call_context.host_refusal) result
(** Only an opted-in export with a supplied event ID requests a check.
    Validate the concrete Keeper recipient of the retained installation
    event using its current principal. Never send signed bytes to a worker. *)
val evidence_json : decode:decode_payload -> row -> string -> (Yojson.Safe.t,string) result
type body_unread =
  | Reader_unread
      (** The authorization log cannot be trusted, so whether this Keeper may
          read is not known. It is the same whether or not the event is there. *)
  | Receipt_unread of string
val body_unread_to_string : body_unread -> string
val owned_body : config:Workspace.config -> access:Lane_addon_sources.access -> event_id:string ->
  ((row * string) option,body_unread) result
(** Owner, actual cable recipient or operator readback of the exact signed bytes. *)
val evidence : decode:decode_payload -> config:Workspace.config -> access:Lane_addon_sources.access -> event_id:string ->
  ((row * Yojson.Safe.t) option, body_unread) result
val read_event_ref : decode:decode_payload -> config:Workspace.config -> event:Patchbay_signal.trigger_envelope ->
  Patchbay_first_class.payload_ref -> (Yojson.Safe.t option,string) result
(** Resolves only a verified pointer that an original contributing webhook
    actually supplied to this delivery. *)
val is_event_id : string -> bool
(** The canonical wire identifier of a retained webhook source. *)
val database_filename : string
(** ["lane-webhook-inbound.sqlite3"], directly under [.masc]. *)
val database_path : Workspace.config -> string
val inspect :
  base_path:string -> init:'a -> f:('a -> (unit, string) result -> 'a) -> ('a, string) result
(** Folds [f] over every stored observation under [base_path], in the order they
    arrived, with the verdict of the reader admission and evidence use. A refusal
    names its row. A file in another stored format is one refusal naming the
    file, and no file is none. Opens read-only and lets go of the file after
    every row: a live server keeps storing arrivals, and [f] sees those that
    came meanwhile. *)

type unread = { events : string list; keepers : string list }
(** The webhooks that a Keeper still has to read, and the Keepers for whom
    that could not be told. *)

val prune_settled :
  config:Workspace.config -> retention_days:int ->
  unread:(unit -> (unread, string) result) -> (int, error) result
(** Removes the webhooks (with their [keeper_receivers] and [redeliveries]
    rows) that last arrived more than [retention_days] days ago. These stay
    whatever their age: a webhook that is not handed over yet ([accepted = 0])
    and the ones that came after it, the [events] of [unread], and every
    webhook given to one of its [keepers]. [unread] is asked once, after the
    prune has found the oldest webhook not handed over, so one that is handed
    over meanwhile stays as well. Nothing is removed when it is an [Error].

    Then runs [PRAGMA optimize] and, when [auto_vacuum] is [INCREMENTAL],
    reclaims freed pages in bounded [PRAGMA incremental_vacuum(1024)] chunks
    that yield to waiting arrivals between chunks. When
    [settled_observations_at] is present (created on new databases), expired
    rows are selected directly via that partial index; on existing format-4
    databases without it, pruning falls back to bounded sequence chunks without
    taking a live DDL lock. It removes only qualifying rows present when it
    starts, in steps that each commit, so arrivals are stored between them,
    concurrent arrivals are never removed by an in-flight prune, and an error
    keeps what earlier steps removed. Returns [Ok 0] without creating or
    modifying the database when [retention_days <= 0], the file is absent, or
    the file has version 0. *)
