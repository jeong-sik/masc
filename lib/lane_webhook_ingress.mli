(** Host ingress. A caller selects only an existing installation and binding.
    Signature verification precedes any persistence or Patchbay publication. *)
type error =
  | Binding_not_found | Authentication_failed | Invalid_payload of string
  | Delivery_conflict | Declaration_changed | Service_unavailable

type receipt = {
  event_id : string;
  acceptance : Lane_webhook_ingress_store.acceptance;
  handoff : Lane_webhook_ingress_store.handoff;
      (** What the connection's [deliver_when] says of this arrival's payload. *)
}
type http_receipt =
  | Event_retained of receipt
  | Slack_acknowledged of receipt
  | Slack_ssl_check
  | Challenge_response of Yojson.Safe.t
val accept : config:Workspace.config -> installation_id:string -> binding_id:string ->
  headers:(string * string) list -> body:string -> (receipt,error) result
val accept_http : config:Workspace.config -> installation_id:string -> binding_id:string ->
  headers:(string * string) list -> body:string -> (http_receipt,error) result
(** Like [accept], and responds to authenticated Slack [url_verification]
    challenges without writing a source receipt to the inbox. *)
val poke : config:Workspace.config -> installation_id:string -> binding_id:string ->
  expected_source_revision:Agent_core_sha256.t option -> can_trigger_keeper:(string -> bool) ->
  payload:Yojson.Safe.t -> (receipt, error) result
(** Operator-authorized direct trigger for a ready inbound binding. Checks
    [can_trigger_keeper] for personal Keeper bindings, admits a durable receipt
    matching the binding's wire payload format, and immediately offers it to
    Patchbay without exposing signing key bytes. The receipt is stored as a
    test signal, which keeps no delivery ID. The connection's [deliver_when]
    reads [payload] as it reads a sender's. *)
val read_evidence : config:Workspace.config -> access:Lane_addon_sources.access -> event_id:string ->
  (Yojson.Safe.t option,string) result
module For_testing : sig
  val accept : resolve:(unit -> (Lane_webhook_binding.inbound,Lane_webhook_binding.error) result) ->
    after_commit:(Lane_webhook_ingress_store.row -> unit) ->
    config:Workspace.config -> now:float -> headers:(string * string) list -> body:string ->
    (receipt,error) result
end
