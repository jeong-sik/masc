(** What every shared route has in common (RFC
    accounts-read-a-running-installation 3.1 and 3.2). *)

type response = Httpun.Status.t * Yojson.Safe.t

val permission : Server_route.token_handler Server_route.auth
(** [Token_permission CanReadShared]: a bearer with the permission a Reader
    has, whatever the strict setting is. *)

val respond : Httpun.Request.t -> Http_reqd.t -> response -> unit
(** A JSON answer of a shared route: [private, no-store] and without a CORS
    header. *)

val with_settings :
  Mcp_server.server_state ->
  Httpun.Request.t ->
  Http_reqd.t ->
  unreadable_settings:response ->
  (Share_config.t -> unit) ->
  unit
(** Reads the [share] settings of this installation and hands them to the
    function, which answers the request. When the settings cannot be read the
    answer is [unreadable_settings] and the cause goes to the log. *)

val answer :
  Mcp_server.server_state ->
  Httpun.Request.t ->
  Http_reqd.t ->
  unreadable_settings:response ->
  (Share_config.t -> response) ->
  unit
(** Reads the [share] settings of this installation and answers with what the
    function makes of them, [private, no-store] and without a CORS header.
    When the settings cannot be read the answer is [unreadable_settings] and
    the cause goes to the log. *)
