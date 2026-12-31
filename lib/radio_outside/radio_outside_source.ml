module Address = Radio_outside_address

open Result.Syntax

(* As for the page of a publisher in [Radio_outside_pages]. *)
let seconds = 10.
let most = 2 * 1024 * 1024

let header name (reply : Masc_http_client.response) =
  Radio_outside_web.header name { status = reply.status; headers = reply.headers; body = reply.body }

(* What the server wrote about its answer is not repeated to anybody. *)
let of_reply ({ address; reply } : Address.arrived) =
  let content_type = header "Content-Type" reply in
  let* kind =
    Result.map_error (Fun.const "the address holds something else than a page of text")
      (Page_text.kind_of_content_type content_type) in
  let* page =
    Result.map_error (Fun.const "the page is in an encoding that the station cannot read")
      (Page_text.of_body ~mode:Markdown ~kind ~content_type ~url:address reply.body) in
  (* Plain text comes as it was sent, also under a wrong name or none. *)
  if not (String.is_valid_utf_8 page.text) then Error "the page does not say in which encoding it is"
  else if Addon_records.Json.is_blank page.text then Error "the page has no text of its own"
  else Ok page

let read ~net ~clock ~domain_mgr address =
  let* arrived = Address.whole ~net ~clock ~seconds ~most address in
  (* Markup that is nested without an end takes seconds, and nothing can
     interrupt the parser. The station goes on meanwhile. *)
  Eio.Domain_manager.run_raw domain_mgr (fun () -> of_reply arrived)
