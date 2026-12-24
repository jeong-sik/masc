(** [POST /api/v1/msx/press], the keys a person presses on the shared MSX
    machine. Its picture comes from
    [GET /api/v1/lane-addons/live?source_kind=msx_capture]; every other operation
    goes through the Add-on's own tools. *)

val press_default_step_frames : int
(** Frames a press advances in all when the body names none. *)

val unanswered :
  Lane_addon_exports.tool_call_error ->
  [> `Conflict | `Bad_request | `Service_unavailable ] * string
(** The status and message of a press the worker gave no result for. A worker
    that was not reached and one whose answer was lost are both a 503; only the
    second says to look at the machine first, since the keys may have landed. *)

val press_response :
  config:Workspace.config -> who:string -> body:string ->
  [ `OK | `Conflict | `Bad_request | `Service_unavailable | `Internal_server_error ] * Yojson.Safe.t
(** The status and [{ok, message}] of one press by [who]. A field the tool does
    not take is a 400, a machine switched off is a 409, and a worker that was not
    reached or whose answer was lost is a 503. *)

val add_routes : Http_server_eio.Router.t -> Http_server_eio.Router.t
