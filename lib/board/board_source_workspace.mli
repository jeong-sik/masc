(** What every Board source asks of its store's workspace around one use of
    its file. A check that raised answers [Raised], with the exception and its
    backtrace, so a source keeps it as a failure of its own. *)
open Board_types

val protected :
  (unit -> ('a, Board_workspace_binding.rejection) result) ->
  ('a, Board_workspace_binding.rejection) result

val observe :
  store -> (Board_workspace_binding.observation, Board_workspace_binding.rejection) result
(** {!Board_paths.observe_workspace}, {!protected}. *)

val finish :
  store ->
  Board_workspace_binding.observation ->
  (Board_workspace_binding.observation, Board_workspace_binding.rejection) result
(** After a read: the workspace is still the one observed before it, or, when
    its directory was missing then, the one the read created. Raises what
    revalidating raises. *)
