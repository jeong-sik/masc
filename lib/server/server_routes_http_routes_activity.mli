(** Server_routes_http_routes_activity — HTTP routes for the activity
    graph dashboard surface.

    Wires operator-facing endpoints over the activity event stream.
    Daemon-side aggregation fibers are spawned under [~sw]; periodic
    rollups use [~clock]. *)

val add_routes :
  sw:Eio.Switch.t ->
  clock:float Eio.Time.clock_ty Eio.Resource.t ->
  Http_server_eio.Router.t -> Http_server_eio.Router.t

val http_keeper_caller : unit -> Keeper_access.caller
(** Who asks on the current request's fiber, for a Keeper tool the route runs:
    the caller its gate admitted, and {!Keeper_access.Unresolved_turn} when
    there is none in a server with accounts. *)

(** {1 Board reads shared with the multi-account server}

    A route decides who is reading, then answers with these, so the
    single-user server and {!Server_account_dashboard_bridge} give the same
    body for the same reader. *)

val respond_board_post_detail :
  reader:Masc_board_handlers.Board_access.reader ->
  reaction_actor:string option ->
  voter:string option ->
  config:Workspace.config ->
  post_id:string ->
  Httpun.Request.t ->
  Http_reqd.t ->
  unit
(** [GET /api/v1/board/<post_id>]: reads [format], [comment_offset],
    [comment_limit] and [comment_focus] from the request and answers
    {!Server_routes_http_runtime.board_post_detail_json}. *)

val respond_board_hearths :
  reader:Masc_board_handlers.Board_access.reader ->
  config:Workspace.config ->
  Httpun.Request.t ->
  Http_reqd.t ->
  unit
(** [GET /api/v1/board/hearths]. *)

val respond_board_sub_boards :
  Http_reqd.t -> reader:Masc_board_handlers.Board_access.reader -> unit
(** [GET /api/v1/board/sub-boards]. *)

val runtime_prompt_assets_json :
  prompts_dir:string -> embedded_files:string list -> Yojson.Safe.t list
(** Read-only managed [*.txt] prompt assets. [embedded_files] is the binary
    inventory; content is read from the synchronized runtime prompt directory
    so an absent projection remains observable to operator clients. *)

type board_context_inference_target_source =
  | Explicit_target
  | Post_author

type board_context_inference_request = {
  post_id : string;
  target_keeper : string option;
}

val parse_board_context_inference_request :
  Yojson.Safe.t -> (board_context_inference_request, string) result

val resolve_board_context_inference_target :
  config:Workspace.config ->
  Board.post ->
  string option ->
  (string * board_context_inference_target_source, [ `Bad_request of string | `Internal_server_error of string ]) result

val wake_keepers_after_runtime_param_change :
  base_path:string ->
  param_key:string ->
  previous_interval_s:int ->
  new_interval_s:int ->
  Yojson.Safe.t option
(** For the Keeper cadence parameter, signals exact admitted [Running]
    sleepers only when the effective interval decreases. Lengthened,
    unchanged, in-flight, and inactive lanes remain explicit in the returned
    operator-visible summary. Other runtime parameters return [None]. *)

val mutate_runtime_param_with_effects :
  base_path:string ->
  param_key:string ->
  (unit -> (Runtime_params.json_change, string) result) ->
  (Runtime_params.json_change * (string * Yojson.Safe.t) list, string) result
(** Run a string-keyed parameter mutation and derive its wake effects as one
    serialized operation for the Keeper cadence key. Other keys remain
    independent and do not contend on the cadence side-effect lock. *)

