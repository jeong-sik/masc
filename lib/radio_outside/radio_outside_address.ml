module Text = Radio_station.Text
module Web = Radio_outside_web

open Result.Syntax

type arrived = { address : string; reply : Masc_http_client.response }

(* A podcast's address often leads through the counters of several companies. *)
let most_redirections = 10

let location (reply : Masc_http_client.response) =
  List.find_map
    (fun (name, value) -> if String.equal (String.lowercase_ascii name) "location" then Some value else None)
    reply.headers

let readable address =
  Option.to_result ~none:("the server is not read as it is written: " ^ Url_text.readable_server) address

let follow ~admit ~send address =
  let rec from left address =
    let* address = Text.https_url address in
    let* uri = readable (Url_text.read_as_written address) in
    let* admitted = admit uri in
    let* reply = send admitted address in
    match reply.Masc_http_client.status, location reply with
    | (200 | 206), _ -> Ok { address; reply }
    | (301 | 302 | 303 | 307 | 308), Some next ->
      if left = 0 then Error "the address leads on and on"
      else
        (* [Uri] writes some characters anew, and a signature in the address
           would not match any more. *)
        let* next = match Text.https_url next with
          | Ok whole -> Ok whole
          | Error _ -> readable (Option.map Uri.to_string (Url_text.resolve ~base:uri (String.trim next))) in
        from (left - 1) next
    | status, (Some _ | None) -> Error (Printf.sprintf "the server answered with HTTP %d" status) in
  from most_redirections address

let ask ~net ~clock ~seconds ~most ~headers address =
  let admit uri =
    Result.map_error Outbound_address.host_refusal_to_string (Outbound_address.resolve_allowed_host ~net uri) in
  let send resolved_addresses url =
    Masc_http_client.request ~clock ~timeout_sec:seconds ~max_body_bytes:most ~resolved_addresses
      ~path_encoding:`Unreserved ~method_:`GET ~url ~headers:(("User-Agent", Web.station) :: headers) ()
    |> Result.map_error Masc_http_client.failure_to_string in
  follow ~admit ~send address

let whole ~net ~clock ~seconds ~most address =
  ask ~net ~clock ~seconds ~most ~headers:[ "Accept-Encoding", "gzip" ] address

let beginning ~net ~clock ~seconds ~bytes address =
  let headers = [ "Range", Printf.sprintf "bytes=0-%d" (bytes - 1); "Accept-Encoding", "identity" ] in
  let+ { reply; _ } = ask ~net ~clock ~seconds ~most:bytes ~headers address in
  reply.body
