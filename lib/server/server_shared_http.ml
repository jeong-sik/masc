(* What the shared routes have in common. See server_shared_http.mli. *)

type response = Httpun.Status.t * Yojson.Safe.t

let permission = Server_route.Token_permission Masc_domain.CanReadShared

let respond request reqd ((status, json) : response) =
  Server_auth.respond_no_store_json_value ~cors:[] ~status request reqd json
;;

(* The settings are read once for each base path. When they cannot be read
   nothing is shown, and the cause goes to the log rather than the caller. *)
let with_settings state request reqd ~unreadable_settings handle =
  let base_path = (Mcp_server.workspace_config state).base_path in
  match Share_config.cached ~base_path with
  | Ok config -> handle config
  | Error message ->
    Log.Server.warn "shared routes: %s" message;
    respond request reqd unreadable_settings
;;

let answer state request reqd ~unreadable_settings handle =
  with_settings state request reqd ~unreadable_settings (fun config ->
    respond request reqd (handle config))
;;
