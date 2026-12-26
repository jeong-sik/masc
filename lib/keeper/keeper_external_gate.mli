(** Runs an effect outside masc only when the Gate allows it.

    Each caller says where its call leaves words, because a judge cannot read it
    off the arguments. {!Keeper_call_destination} has the places, and
    {!Keeper_call_destination.nowhere} for a call that leaves none or whose place
    the host knows nothing of. *)

open Keeper_meta_contract

val with_gate_execution :
  intent:Keeper_tool_execute_typed_input.intent ->
  config:Workspace.config ->
  meta:keeper_meta ->
  ?continuation_channel:Keeper_continuation_channel.t ->
  ?gate_context:(unit -> Keeper_gate.causal_context) ->
  ?gate_grant:Keeper_gate.cycle_grant ->
  operation:string ->
  effect_kind:Outside_text_laws.effect_kind ->
  destination:Keeper_gate.destination_look ->
  input:Yojson.Safe.t ->
  call_summary:string option ->
  (Keeper_gate.authorization_source -> Keeper_tool_execution.t) ->
  Keeper_tool_execution.t
(** [Auto] lets the Gate sort an observation before it pays the judge.
    [Request_effect] sends the call to the judge, or to the operator, as an
    effect. *)

val with_external_gate_execution :
  config:Workspace.config ->
  meta:keeper_meta ->
  ?continuation_channel:Keeper_continuation_channel.t ->
  ?gate_context:(unit -> Keeper_gate.causal_context) ->
  ?gate_grant:Keeper_gate.cycle_grant ->
  operation:string ->
  effect_kind:Outside_text_laws.effect_kind ->
  destination:Keeper_gate.destination_look ->
  input:Yojson.Safe.t ->
  call_summary:string option ->
  (Keeper_gate.authorization_source -> Keeper_tool_execution.t) ->
  Keeper_tool_execution.t
(** With the intent [Auto]. *)

val with_exempt_execution :
  config:Workspace.config ->
  ?gate_grant:Keeper_gate.cycle_grant ->
  (unit -> Keeper_tool_execution.t) ->
  Keeper_tool_execution.t
(** Runs an effect that needs no decision. An approval that the call brings is
    spent first ({!Keeper_gate.start_exempt}). *)

val with_prepared_gate_execution :
  config:Workspace.config ->
  meta:keeper_meta ->
  ?continuation_channel:Keeper_continuation_channel.t ->
  ?gate_context:(unit -> Keeper_gate.causal_context) ->
  ?gate_grant:Keeper_gate.cycle_grant ->
  operation:string ->
  effect_kind:Outside_text_laws.effect_kind ->
  destination:Keeper_gate.destination_look ->
  input:Yojson.Safe.t ->
  call_summary:string option ->
  (unit ->
   (Keeper_gate.authorization_source -> Keeper_tool_execution.t, Keeper_tool_execution.t)
   result) ->
  Keeper_tool_execution.t
(** For an effect that needs long work first. The work runs before an approval
    the call brings is spent, and after the Gate allowed any other call. *)

val with_external_gate_tool_result_option :
  config:Workspace.config ->
  meta:keeper_meta ->
  ?continuation_channel:Keeper_continuation_channel.t ->
  ?gate_context:(unit -> Keeper_gate.causal_context) ->
  ?gate_grant:Keeper_gate.cycle_grant ->
  operation:string ->
  effect_kind:Outside_text_laws.effect_kind ->
  destination:Keeper_gate.destination_look ->
  input:Yojson.Safe.t ->
  call_summary:string option ->
  (unit -> Tool_result.result option) ->
  Tool_result.result option
