(** The immutable MASC request of the HITL judgment and the walk prepared from
    it: lane id, system prompt, output requirement, the slots resolved from
    the runtime registry, and the readiness snapshot of that topology.
    [Hitl_summary_worker] includes this module. *)

open Keeper_approval_queue_rules_types

module Registry = Runtime_exact_output_registry

val lane_id : string

val system_prompt :
  tells_place:bool ->
  tells_instructions:bool ->
  tells_results:bool ->
  (string, string) result

val output_requirement : Agent_core.Exact_output.output_requirement

val messages_for_summary :
  system_prompt:string -> context_bundle:Yojson.Safe.t -> Llm_provider.Types.message list
(** The three messages an HTTP slot is sent. *)

type prepared_flow =
  { entry : pending_approval
  ; generated_at : float
  ; slots : Exact_lane_slots.t list
        (** The lane's slots in the order the walk is given them
            ({!Exact_lane_slots.of_resolved_lane}). Never empty. *)
  ; system_prompt : string
  ; context_bundle : Yojson.Safe.t
  }

val cli_prompt : context_bundle:Yojson.Safe.t -> string
(** The one prompt a CLI slot is asked. A CLI one-shot has no request body,
    so the sha256 of this prompt fills both exactness fingerprints of its
    durable identity. *)

val prepare_flow :
  entry:pending_approval ->
  (prepared_flow, string) result

val snapshot_topology_readiness : unit -> (unit, string) result
