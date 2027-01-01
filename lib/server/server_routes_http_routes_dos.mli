(** Server_routes_http_routes_dos — a person's moves on the shared DOS machine.

    [POST /api/v1/dos/press], [/type], [/step] and [/pass] run the tool of the
    same name under the actor [with_tool_actor_auth] resolves, after checking
    the body against that tool's schema. A body the schema refuses is a 400
    naming the field, and nothing runs. A 200 returns [{ok, message, data}].
    Failures also carry [effect_disposition] from the worker or admission
    boundary. Only [proven_pre_effect] proves that nothing ran. A tool error
    may follow execution, even on HTTP 400. Missing shared installations
    return 503. *)

val moves : (string * Masc_domain.tool_schema) list
(** Every move route's path, with the schema of the tool whose arguments its
    body is: press, type, step and pass, in that order. *)

val press_into :
  config:Workspace.config ->
  who:string ->
  saves_name:string ->
  keys:string list ->
  [> `OK | `Bad_request | `Service_unavailable ] * Yojson.Safe.t
(** [POST /api/v1/dos/press] for a caller that chose [keys] from the layout
    of the program kept under [saves_name]: the same release, answer and
    wake, and the keys go in only while that program is loaded
    (checked by the worker). Another program loaded by then is a 400 and
    nothing is pressed. Credential transaction admission failure is a 503; no
    input is sent and no controller state is changed. *)

val add_routes : Http_server_eio.Router.t -> Http_server_eio.Router.t
