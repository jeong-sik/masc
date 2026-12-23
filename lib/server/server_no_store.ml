let json request reqd ?(status = `OK) body =
  Http_server_eio.Response.json_value ~status ~request
    ~extra_headers:[ "cache-control", "no-store" ] body reqd
;;

let json_with_cors ?(status = `OK) request reqd body =
  Server_auth.respond_no_store_json_value
    ~cors:(Server_auth.admitted_cors_headers request) ~status request reqd body
;;
