(** Shared source boundary for Task approval and rejection delivery. *)

val under_lock :
  Workspace_utils_backend_setup.config -> (unit -> ('a, string) result) ->
  ('a, string) result

val publish :
  Workspace_utils_backend_setup.config ->
  inspect:(unit -> ('a, string) result) ->
  commit:('a -> ('b, string) result) -> ('b, string) result
(** Keep the caller's intake and lease on the issuing fiber. The source
    inspection must only read the backlog and archive. It can run on
    a system thread for the file backend. [commit] always runs on the
    original fiber and only after a successful inspection. *)
