(** The page an invite link opens, and the seat it reads.

    [GET /play] is public: the page carries no data. It takes the bearer from
    the link's fragment, drops it from the address bar, and keeps it in
    the tab session for reload recovery. It loads nothing from elsewhere; a CSP with a fresh nonce
    lets only its own inline script and style run.

    [GET /api/v1/play/seat] answers who the bearer is and who holds the DOS
    controller; [GET /api/v1/play/participants] answers whom the controller
    can be handed to. Both need [CanPlayMachine] from a bearer. *)

open Server_auth
module Http = Http_server_eio

let seat_path = "/api/v1/play/seat"
let participants_path = "/api/v1/play/participants"
let session_path = "/api/v1/play/session"

(* The page holds a bearer, so the nonce that lets its
   script run comes from the CSPRNG draw of {!Csp_nonce}, the only maker of
   one. *)
let csp_header nonce =
  let source = Csp_nonce.source nonce in
  Printf.sprintf
    "default-src 'none'; script-src %s; style-src %s; connect-src 'self'; \
     img-src 'self' data:; base-uri 'none'; form-action 'none'; frame-ancestors 'none'"
    source source

let page_head =
  {play|<!doctype html>
<html lang="ko">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="referrer" content="no-referrer">
<title>masc · 같이 하기</title>
<style |play}

(* An agent that fetches the link reads this page without running its script.
   The line points it at the guide ([Server_routes_http_routes_play_guide]). *)
let agent_note =
  String.concat ""
    [ {play|  <p id="agent" lang="en">An AI agent handed this link joins by reading <a href="|play}
    ; Play_invite.agent_guide_path
    ; {play|">|play}
    ; Play_invite.agent_guide_path
    ; {play|</a>.</p>
</main>
<script |play}
    ]

let page ~nonce =
  let attribute = Csp_nonce.attribute nonce in
  String.concat ""
    [ page_head; attribute; ">\n"; Play_page_source.css; "</style>\n</head>\n<body>\n"
    ; Play_page_source.body; agent_note; attribute
    ; " data-retry-ms=\""; string_of_int Server_mcp_transport_http_headers.sse_retry_ms
    ; "\" id=\"play-client\" type=\"module\">\n"; Play_page_source.client
    ; "</script>\n</body>\n</html>\n"
    ]

let serve_page _request reqd =
  let nonce = Csp_nonce.draw () in
  Http.Response.html
    ~headers:
      ([ ("referrer-policy", "no-referrer"); ("x-content-type-options", "nosniff") ]
      @ Csp_nonce.html_headers ~policy:(csp_header nonce))
    (page ~nonce) reqd


let turn_name : Machine_pad_laws.whose -> string = function
  | Nobodys -> "nobody"
  | Yours -> "you"
  | Left_behind -> "departed"
  | Anothers -> "another"

let refuse code message =
  Server_refusal.to_status_and_json (Server_refusal.make code message)

(* The gate admits every caller of these routes before the handler runs, so
   a missing caller is answered as a missing bearer. *)
let bearer_required () =
  refuse Server_refusal.Code.(Auth Masc_domain.Auth_error_code.Missing_token) "a bearer is required"

(* Every guest page reads the seat every few seconds and again on each
   machine activity, so it reads only the caller's participation and the
   observed holder. The handoff roster reads every seat and each one's
   participation; it has its own route, read when a page opens and when a
   player opens the handoff selector. *)
let seat_response ~config ~name =
  match Server_play_seat_observation.read ~config with
  | Error detail -> refuse Server_refusal.Code.(Play Machine_unavailable) detail
  | Ok observation ->
    (match Server_auth_context.current () with
     | None -> bearer_required ()
     | Some { Server_auth_context.caller; _ } ->
       (* As [POST /api/v1/dos/press] admits the same credential. *)
       let standing : Machine_pad_laws.standing =
         match Auth_gate.tool_role caller with
         | Masc_domain.Admin | Masc_domain.Player -> Checked_seat
         | Masc_domain.Worker -> Named_only in
       let game, saves_name = match observation with
         | Server_play_seat_observation.Seat_no_machine -> None, None
         | Server_play_seat_observation.Seat_machine { controller; saves_name } ->
           Some controller, saves_name in
       let answer = Play_participation.with_lock ~base_path:config.Workspace.base_path (fun lock ->
         Machine_pad_laws.screen_for
           (Keeper_machine_controller_authority.eyes ~lock ~config) standing name game) in
       (match answer with
        | Error detail | Ok (Machine_pad_laws.Not_shown detail) ->
          refuse Server_refusal.Code.(Play Keepers_unreadable) detail
        | Ok (Machine_pad_laws.Shown { here; turn_now; can_move }) ->
          `OK
          , `Assoc
              [ "name", `String name
              (* Named credentials can observe without joining a browser seat.
                 [can_move] still follows the named actor's participation. *)
              ; "connected", `Bool (match standing with Named_only -> true | Checked_seat -> here)
              ; "machine", `Bool (Option.is_some game)
              ; "controller", Json_encode.string_opt (Option.join game)
              ; "turn", Json_encode.string_opt (Option.map turn_name turn_now)
              ; "can_move", `Bool can_move
              ; "saves_name", Json_encode.string_opt saves_name ]))

let participants_response ~config =
  match Play_seat.hand_to config with
  | Error detail -> refuse Server_refusal.Code.(Play Keepers_unreadable) detail
  | Ok participants ->
    `OK, `Assoc [ ("participants", `List (List.map (fun p -> `String p) participants)) ]

let decode_session_connected body =
  try match Yojson.Safe.from_string body with
    | `Assoc ["connected", `Bool connected] -> Ok connected
    | _ -> Error "expected exactly {connected: boolean}"
  with Yojson.Json_error _ -> Error "session body is not JSON"

let session_result_response ~connected = function
  | Ok () -> `OK, `Assoc ["ok", `Bool true; "connected", `Bool connected]
  | Error Keeper_dos_controller.Not_a_seat ->
    refuse Server_refusal.Code.(Play Not_a_seat)
      "a Worker credential is an agent's MCP client, not a play seat"
  | Error (Keeper_dos_controller.Participation_unavailable detail) ->
    refuse Server_refusal.Code.(Play Participation_unavailable) detail

let session_response ~config ~name ~role body =
  match decode_session_connected body with
  | Error detail -> refuse Server_refusal.Code.Invalid_request detail
  | Ok connected ->
    let participation = if connected then Play_participation.Connected else Departed in
    session_result_response ~connected
      (Keeper_dos_controller.set_participation_for_seat ~config ~who:name ~role participation)

let add_routes router =
  router
  |> Server_routes_http_routes_play_events.add_routes
  |> Server_route.get Server_route.Always_public play_page_path serve_page
  |> Server_route.get (Server_route.Token_permission Masc_domain.CanPlayMachine) seat_path (fun state name request reqd ->
           let status, json = seat_response ~config:(Mcp_server.workspace_config state) ~name in
           respond_json_value_with_cors ~status request reqd json)
  |> Server_route.get (Server_route.Token_permission Masc_domain.CanPlayMachine) participants_path (fun state _name request reqd ->
           let status, json = participants_response ~config:(Mcp_server.workspace_config state) in
           respond_json_value_with_cors ~status request reqd json)
  |> Server_route.post (Server_route.Token_permission Masc_domain.CanPlayMachine) session_path (fun state name request reqd ->
           Http.Request.read_body_async reqd (fun body ->
             let status, json =
               match Server_auth_context.current () with
               | Some { Server_auth_context.caller; _ } ->
                 session_response
                   ~config:(Mcp_server.workspace_config state)
                   ~name
                   ~role:(Auth_gate.tool_role caller)
                   body
               | None -> bearer_required ()
             in
             respond_json_value_with_cors ~status request reqd json))
