type t =
  url:string -> headers:(string * string) list -> body:string ->
  (int * string, string) result

let with_user_agent user_agent headers =
  match user_agent with
  | Some ua when String.trim ua <> "" ->
    let has_ua =
      List.exists (fun (k, _) -> String.equal (String.lowercase_ascii k) "user-agent") headers
    in
    if has_ua then headers else ("User-Agent", String.trim ua) :: headers
  | Some _ | None -> headers

(* There is no default for [timeout_sec], because the shared client's default
   arm is unbounded and an endpoint that never answers would hold whichever
   turn was asking. *)
let over_http ?user_agent ~clock ~timeout_sec () : t =
  fun ~url ~headers ~body ->
    let headers = with_user_agent user_agent headers in
    Masc_http_client.post_sync ~clock ~timeout_sec ~url ~headers ~body ()
