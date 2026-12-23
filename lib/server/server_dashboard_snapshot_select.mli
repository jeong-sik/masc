(** The Tools answer: the built snapshot when it covers the request, and a read
    of its own when there is none yet or the request names a Keeper. *)

type tools_response =
  | Tools_json of Yojson.Safe.t
  | Tools_prepared of Dashboard_snapshot.tools_projection

val select_tools_response :
  ?keeper:string -> ?timing:Server_timing.t -> Workspace.config -> tools_response
