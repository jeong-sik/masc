(** Installed by the native Patchbay runtime. [receive] returns true only
    once routing and all staged receiver ACKs are durable. [forget] is called
    only after the producer's own Emitted receipt is durable. *)
val install_terminal_receiver :
  receive:(config:Workspace.config -> subject_inputs:Patchbay_frozen_input.t list ->
           Patchbay_signal.trigger_envelope -> (bool,string) result) ->
  forget:(config:Workspace.config -> event_id:string -> (unit,string) result) ->
  after_release:(config:Workspace.config -> event_id:string -> (unit,string) result) -> unit

val acknowledge_terminal : config:Workspace.config -> Patchbay_signal.trigger_envelope ->
  (unit,string) result
(** Called after the engine has durably acknowledged the complete receiver set.
    Validates the exact terminal/evidence identity and only writes the producer
    ACK and releases custody. Never starts a model, routes, or dispatches work.
    A receiver callback never waits for a publisher. The publisher checks its
    exact durable engine ACK once after releasing its execution claim. *)

type compute = base_dir:string -> sw:Eio.Switch.t -> net:Eio_context.eio_net ->
  policy:Fusion_policy.t -> invocation:Patchbay_fusion_receipt.patchbay_fusion_invocation -> Fusion_orchestrator.compute_outcome

type graph_compute = base_dir:string -> sw:Eio.Switch.t -> net:Eio_context.eio_net ->
  policy:Fusion_policy.t -> graph:Fusion_seat_graph.t -> invocation:Patchbay_fusion_receipt.patchbay_fusion_invocation ->
  (Fusion_orchestrator.compute_outcome, Fusion_seat_graph.error) result

type delivery = Pending of string | Terminal of string

val offer : ?graph:Fusion_seat_graph.t -> config:Workspace.config -> patch_id:string -> cable_id:string -> preset_slug:string ->
  revision_digest:string -> inputs:Patchbay_frozen_input.t list -> Patchbay_signal.trigger_envelope ->
  (delivery, string) result
val recover : config:Workspace.config -> (unit, string) result

module For_testing : sig
  val with_terminal_ack : (bool -> (unit,string) result) -> (unit -> 'a) -> 'a
  (** Cut after the actual engine/receiver acknowledgement, before producer ACK. *)
  val with_compute : compute -> (unit -> 'a) -> 'a
  val with_graph_compute : graph_compute -> (unit -> 'a) -> 'a

  val run_once : config:Workspace.config -> sw:Eio.Switch.t -> net:Eio_context.eio_net ->
    compute:compute -> request_id:string -> (unit, string) result
  (** One worker pass over the request, in the caller's fiber. [Error] leaves
      the request as it was. *)
end
