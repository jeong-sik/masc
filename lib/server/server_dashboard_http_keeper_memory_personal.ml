(* See server_dashboard_http_keeper_memory_personal.mli. *)

module Http = Http_server_eio

let prefix = Server_dashboard_http_keeper_api_types.keeper_api_prefix

let route path =
  if not (String.starts_with ~prefix path)
  then None
  else
    match
      String.sub path (String.length prefix) (String.length path - String.length prefix)
      |> String.split_on_char '/'
    with
    | [ keeper_name; "memory"; "personal" ] when keeper_name <> "" -> Some keeper_name
    | _ -> None
;;

(* Written as bytes: the JSON responders add an ETag and [no-cache] to a
   successful GET, which would let a client keep these rows. *)
let respond reqd ~status json =
  Http.Response.bytes
    ~status
    ~headers:
      [ "cache-control", "no-store"
      ; "referrer-policy", "no-referrer"
      ; "x-content-type-options", "nosniff"
      ]
    ~content_type:"application/json; charset=utf-8"
    (Yojson.Safe.to_string json)
    reqd
;;

let handle_get state ~actor reqd keeper_name =
  if not (Keeper_config.validate_name keeper_name)
  then
    respond reqd ~status:`Bad_request
      (`Assoc [ "error", `String "invalid keeper name" ])
  else
    let config = Mcp_server.workspace_config state in
    match Keeper_personal_memory.read ~config ~keeper:keeper_name ~actor with
    | Ok inventory ->
      respond reqd ~status:`OK (Keeper_personal_memory.to_json ~keeper:keeper_name inventory)
    | Error detail ->
      respond reqd ~status:`Internal_server_error
        (`Assoc [ "keeper", `String keeper_name; "read_error", `String detail ])
;;
