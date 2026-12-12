(** The host-owned sender for a Lane installation's declared Patchbay Act port.
    One POST carries the original occurrence, public references and delivery ID.
    The existing Lane action receipt owns dispatch and terminal recovery. *)

type terminal
val terminal_of_event : Patchbay_signal.trigger_envelope -> terminal option

type error = Binding of Lane_webhook_binding.error | Fusion_evidence of string
val error_to_string : error -> string

val prepare :
  config:Workspace.config -> executor:Patchbay_engine.addon_executor ->
  ?terminal:terminal -> Patchbay_addon_driver.request ->
  (Lane_addon_runtime.patchbay_host_action Lane_addon_runtime.patchbay_executor, error) result
(** Verify the frozen executor against the applied connection before Act
    custody. The Lane worker must still own the returned revision. *)

module For_testing : sig
  type transport = {
    resolve : Uri.t -> (Eio.Net.Ipaddr.v4v6 list, Outbound_address.host_refusal) result;
    post : resolved_addresses:Eio.Net.Ipaddr.v4v6 list -> url:string ->
      headers:(string * string) list -> body:string -> max_reply_bytes:int ->
      (Masc_http_client.response, Masc_http_client.failure) result;
  }
  val with_resolver :
    (Uri.t -> (Eio.Net.Ipaddr.v4v6 list, Outbound_address.host_refusal) result) ->
    (unit -> 'a) -> 'a
  (** Keep the production TLS/HTTP request and substitute only address resolution
      for an isolated receiver. *)

  val with_transport : transport -> (unit -> 'a) -> 'a
  (** Substitutes only DNS and the HTTP exchange in the calling fiber and its
      children. Production binding resolution, signing, receipt state and routing
      run normally. *)
end
