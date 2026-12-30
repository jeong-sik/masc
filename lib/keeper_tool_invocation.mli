(** What MASC keeps beside one tool invocation while it is live: the identity
    of its execution, and what the side that ran the tool carries to the side
    that writes the row.

    An entry belongs to the invocation value itself. A provider's id can be
    blank or repeated, so it never picks an entry. The value is held weakly: a
    cancelled invocation takes its entry with it. *)

module Table : Ephemeron.S with type key = Agent_core.Tool_contract.Invocation.t

val execution_id : Agent_core.Tool_contract.Invocation.t -> Ids.Execution_id.t
(** Journalled invocations use the canonical Core node identity, including
    after reader reconstruction. Another one gets an identity the first time it
    is asked for, and keeps it while the invocation lives. *)

(** The tool's handler knows more about a call than the [tool_result] that
    Agent Core hands to the post-tool hook: that type has no [Deferred], its
    error class is another taxonomy, and its text may have been projected for
    the model. The handler leaves the rest here, and the hook writes it into
    the row. Nothing in it is read back out of the model's text. *)
type carried =
  { output_bytes : int option  (** Before any cut for the model. *)
  ; disposition :
      (unit, unit, Tool_result.tool_failure_class) Tool_result.disposition option
  ; board_action : (Board_tool_evidence.t, string) result option
      (** The Board write that was made. A projection that fails afterwards does
          not undo it, and invalid producer metadata stays an [Error]. *)
  ; execution_evidence : Yojson.Safe.t option
      (** Producer observations kept even if the model receives a projection
          error. Agent Core error replies have no metadata field. *)
  ; file_change : Keeper_file_change_evidence.t option
  ; file_snapshots : Tool_output.artifact_ref list
      (** The stored copies of the changed file that [file_change] is about. *)
  ; file_target : Keeper_file_target.t option
  ; artifacts : Tool_output.artifact_ref list
      (** Other stored artifacts that only the row names. The hook fails when
          it cannot write a row for them. *)
  ; mcp_view : Keeper_mcp_view.t option
  ; mcp_images : Tool_output.artifact_ref list
      (** What a connector call shared for the host's viewer. *)
  ; made_attachments : Agent_core_sha256.t list
      (** The attachments the call stored
          ({!Keeper_tool_execution.made_attachments}). *)
  }

val carried : Agent_core.Tool_contract.Invocation.t -> carried
(** What is there now. Every field is empty for a call that did not come
    through the MASC dispatch. *)

val carry : Agent_core.Tool_contract.Invocation.t -> (carried -> carried) -> unit
(** [carry invocation add] puts [add]'s answer in place of what is there. [add]
    runs under a lock, so it only builds the value. *)

val release : Agent_core.Tool_contract.Invocation.t -> unit
(** Forget what was carried. The hook calls it once the row is in the file; a
    row that could not be written leaves the entry for the next try. The
    execution id stays. *)

module For_testing : sig
  val reset : unit -> unit

  val carrying : unit -> int
  (** Live invocations that still carry something. *)
end
