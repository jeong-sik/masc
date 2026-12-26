type t

type durable_invocation = private
  { authority : t
  ; run_id : Execution_event.Run_id.t
  ; invocation : Tool_contract.Invocation.t
  ; tool_name : string
  ; input : Yojson.Safe.t
  }

type error =
  | Authority_unavailable of Execution_lane_writer.read_error
  | Invocation_not_found
  | Invocation_identity_mismatch
  | Effect_outcome_unknown
  | Attempt_admission_failed of Execution_lane_writer.submit_error
  | Attempt_commit_failed of Execution_lane_writer.ticket_error
  | Receipt_admission_outcome_unknown of Execution_lane_writer.submit_error
  | Receipt_settlement_outcome_unknown of Execution_lane_writer.ticket_error

type execution =
  | Executed of Llm_provider.Types.content_block * Execution_journal.cursor * int
  | Replayed of Llm_provider.Types.content_block

type phased_effect = private
  { result : Llm_provider.Types.content_block
  ; after_settle : unit -> unit
  }

val phased_effect
  :  result:Llm_provider.Types.content_block
  -> after_settle:(unit -> unit)
  -> phased_effect

(** Reconstruct one executable command from the journal's exact topology. *)
val rebind
  :  writer:Execution_lane_writer.t
  -> invocation_node:Execution_event.Node_id.t
  -> (durable_invocation, error) result

val execute
  :  t
  -> invoke:(unit -> Llm_provider.Types.content_block)
  -> (execution, error) result

(** What to do with an attempt whose handler never returned. *)
type unreturned_attempt =
  | Fail_closed
  | Invoke_again
      (** The handler runs once more under the same attempt. Only for a handler
          whose effect another party performs once per invocation. *)

val execute_with_attempt_phased
  :  t
  -> unreturned:unreturned_attempt
  -> invoke:(Execution_event.Node_id.t -> phased_effect)
  -> (execution, error) result

type unreturned_settlement =
  | Not_unreturned
      (** The invocation has no attempt or is settled, or its shape is not one
          open attempt under an open invocation (closed without a result, or
          more than one attempt). Nothing was written. *)
  | Unreturned_settled
      (** The invocation was open and its one attempt was open, so the handler
          never returned in the writer that admitted it. This call settled the
          attempt with [result] and [terminal]. *)

(** Settle an attempt whose handler never returned, with a result the caller
    writes in the handler's place. The handler is not called. Only the caller
    knows that no code the handler started can still run; this function does
    not check it. [terminal] must be failed or cancelled. After
    [Unreturned_settled], {!execute} returns [Replayed result]. *)
val settle_unreturned
  :  t
  -> result:Llm_provider.Types.content_block
  -> Execution_event.terminal
  -> (unreturned_settlement, error) result

module For_testing : sig
  val execute_with_attempt_after_attempt_committed
    :  t
    -> after_attempt_committed:(unit -> unit)
    -> invoke:(Execution_event.Node_id.t -> Llm_provider.Types.content_block)
    -> (execution, error) result
end
