(** Shows in a turn's preview the calls that never reach an after-tool hook:
    the ones a [pre_tool_use] hook blocks and the ones an approval settles. *)

val pre_tool_use :
  writer:Keeper_turn_preview.writer option -> Agent_core.Hooks.hook -> Agent_core.Hooks.hook
(** The hook, with a call it blocks shown as finished. *)

val tool_approval :
  writer:Keeper_turn_preview.writer option ->
  reach:(string -> Keeper_tool_reach.t option) ->
  Agent_core.Hooks.tool_approval_callback ->
  Agent_core.Hooks.tool_approval_callback
(** The callback, with an approved call shown as running and a refused one as
    finished. *)
