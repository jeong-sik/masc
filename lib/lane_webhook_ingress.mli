(** Host ingress. A caller selects only an existing installation and binding.
    Signature verification precedes any persistence or Patchbay publication. *)
type error =
  | Binding_not_found | Authentication_failed | Invalid_payload of string
  | Delivery_conflict | Service_unavailable

type receipt = { event_id : string; acceptance : Lane_webhook_ingress_store.acceptance }
type http_receipt =
  | Event_retained of receipt
  | Challenge_response of Yojson.Safe.t
val accept : config:Workspace.config -> installation_id:string -> binding_id:string ->
  headers:(string * string) list -> body:string -> (receipt,error) result
val accept_http : config:Workspace.config -> installation_id:string -> binding_id:string ->
  headers:(string * string) list -> body:string -> (http_receipt,error) result
(** Like [accept], and responds to authenticated Slack [url_verification]
    challenges without writing a source receipt to the inbox. *)
val read_evidence : config:Workspace.config -> access:Lane_addon_sources.access -> event_id:string ->
  (Yojson.Safe.t option,string) result
module For_testing : sig
  val accept : resolve:(unit -> (Lane_webhook_binding.inbound,Lane_webhook_binding.error) result) ->
    after_commit:(Lane_webhook_ingress_store.row -> unit) ->
    config:Workspace.config -> now:float -> headers:(string * string) list -> body:string ->
    (receipt,error) result
end
