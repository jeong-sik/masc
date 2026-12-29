(** Projects the keeper chat store into the tool timeline's neutral chat
    lines, inverting the keeper -> tool dependency so the tool surface never
    references the keeper subsystem. *)

val lines_for :
  base_dir:string -> keeper_name:string -> Tool_agent_timeline.chat_reader
(** Read strictly decoded conversation pages, excluding internal rows and
    non-conversation roles before counting towards the requested limit.
    An unreadable older page leaves the newer pages explicitly partial. *)

val lines_for_self :
  base_dir:string ->
  caller_keeper_name:string ->
  agent_name:string ->
  Tool_agent_timeline.chat_reader
(** [lines_for_self ~base_dir ~caller_keeper_name ~agent_name] is the
    keeper-runtime scoped reader: it returns chat lines only when the queried
    [agent_name] resolves to the caller keeper. Operator/dashboard read paths
    that intentionally inspect arbitrary keepers should use [lines_for]. *)
