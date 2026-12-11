type compute = base_dir:string -> sw:Eio.Switch.t -> net:Eio_context.eio_net ->
  policy:Fusion_policy.t -> invocation:Patchbay_fusion_receipt.patchbay_fusion_invocation -> Fusion_orchestrator.compute_outcome

type delivery = Pending of string | Terminal of string

val offer : config:Workspace.config -> patch_id:string -> cable_id:string -> preset_slug:string ->
  revision_digest:string -> ?goal_inputs:Patchbay_goal_input.t list -> Patchbay_signal.trigger_envelope ->
  (delivery, string) result
val recover : config:Workspace.config -> (unit, string) result

module For_testing : sig
  val with_compute : compute -> (unit -> 'a) -> 'a

  val run_once : config:Workspace.config -> sw:Eio.Switch.t -> net:Eio_context.eio_net ->
    compute:compute -> request_id:string -> (unit, string) result
  (** One worker pass over the request, in the caller's fiber. [Error] leaves
      the request as it was. *)
end
