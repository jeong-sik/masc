(** The check a history passes before a provider is sent it. *)

val admit :
  checkpoint:Agent_core.Checkpoint.t option ->
  Agent_core.Types.message list ->
  ( Agent_core.Checkpoint.t option * Agent_core.Types.message list
  , Agent_core.Error.t )
  result
(** The history with every tool request answered. A request that an
    interrupted turn left open gets the result
    {!Keeper_transcript_unit.interrupted_tool_result_content} states, wherever
    it sits. [checkpoint] comes back holding the same messages, because Agent
    Core resumes from the checkpoint and not from the list.

    [Error] is {!Keeper_internal_error.Incomplete_tool_transcript}, for a
    history that no added result can repair. *)
