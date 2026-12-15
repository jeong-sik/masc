(** See keeper_oauth_registration.mli. *)

type error =
  | Transport of string
  | Refused of { status : int; body : string }
  | Malformed of string

let error_to_string = function
  | Transport detail ->
    Printf.sprintf "the registration request did not complete: %s" detail
  | Refused { status; body } ->
    Printf.sprintf "the server declined to register a client (HTTP %d): %s"
      status body
  | Malformed detail ->
    Printf.sprintf "the registration answer could not be read: %s" detail

type registered = {
  client_id : string;
  client_secret : string option;
  secret_expires_at : float option;
  issued_at : float;
}

type post =
  url:string -> headers:(string * string) list -> body:string ->
  (int * string, string) result

(* The production transport: one registration request bounded by
   [timeout_sec] on [clock]. No default, for the same reason as the other
   OAuth hops: the shared client's default arm is unbounded. *)
let http_post ~clock ~timeout_sec : post =
  fun ~url ~headers ~body ->
    Masc_http_client.post_sync ~clock ~timeout_sec ~url ~headers ~body ()

type application_type = Native | Web

module Provider = Keeper_oauth_provider

let client_metadata ~client_name ~redirect_uris =
  [ "client_name", `String client_name
  ; "redirect_uris", `List (List.map (fun uri -> `String uri) redirect_uris)
  ; "grant_types", `List [ `String "authorization_code"; `String "refresh_token" ]
  ; "response_types", `List [ `String "code" ]
  ]
;;

let request_body ~(oauth : Provider.oauth) ~application_type ~client_name ~redirect_uri =
  let auth_method =
    match oauth.token_endpoint_auth_method with
    | Provider.Public_client -> "none"
    | Provider.Client_secret_post -> "client_secret_post"
  in
  let scope =
    match oauth.scopes with
    | [] -> []
    | scopes -> [ "scope", `String (String.concat " " scopes) ]
  in
  Yojson.Safe.to_string
    (`Assoc
       (client_metadata ~client_name ~redirect_uris:[ redirect_uri ]
       @ [ "application_type", `String (match application_type with Native -> "native" | Web -> "web")
       ; "token_endpoint_auth_method", `String auth_method
       ] @ scope))

let register
      ~post
      ~oauth
      ~application_type
      ~registration_url
      ~client_name
      ~redirect_uri
      ()
  =
  match
    post ~url:registration_url
      ~headers:[ "Content-Type", "application/json"; "Accept", "application/json" ]
      ~body:(request_body ~oauth ~application_type ~client_name ~redirect_uri)
  with
  | Error detail -> Error (Transport detail)
  | Ok (status, body) when status < 200 || status >= 300 ->
    Error (Refused { status; body })
  | Ok (_, body) ->
    (match Yojson.Safe.from_string body with
     | exception Yojson.Json_error detail -> Error (Malformed detail)
     | `Assoc pairs ->
       (match List.assoc_opt "client_id" pairs with
        | Some (`String raw_client_id) when String.trim raw_client_id <> "" ->
          (* Trimmed once, here, so the code exchange and every later renewal
             present the same string the client record holds. *)
          let client_id = String.trim raw_client_id in
          let issued_at =
            match List.assoc_opt "client_id_issued_at" pairs with
            | Some (`Int seconds) -> float_of_int seconds
            | Some (`Float seconds) -> seconds
            | Some _ | None -> 0.0
          in
          (* A secret here is the server saying its token endpoint wants
             one. Metadata cannot be trusted for this either way: Vercel and
             Hugging Face both omit "none" from the methods they list and
             both register a public client. *)
          let client_secret =
            match List.assoc_opt "client_secret" pairs with
            | Some (`String value) when String.trim value <> "" -> Some (String.trim value)
            | Some _ | None -> None
          in
          (* RFC 7591 section 3.2.1 requires this beside an issued secret and
             gives 0 the meaning "will not expire". Reading it is what lets a
             renewal stop before presenting a secret the server has said it
             will forget. A server that issues a secret and omits the field
             has stated no deadline; that is recorded as [None] and the
             server's own answer decides. *)
          let secret_expires_at =
            match client_secret, List.assoc_opt "client_secret_expires_at" pairs with
            | None, _ -> None
            | Some _, Some (`Int seconds) -> Some (float_of_int seconds)
            | Some _, Some (`Float seconds) -> Some seconds
            | Some _, (Some _ | None) -> None
          in
          (match oauth.token_endpoint_auth_method, client_secret with
           | Provider.Client_secret_post, None ->
             Error (Malformed "registration requested client_secret_post but received no client secret")
           | Provider.Client_secret_post, Some _ | Provider.Public_client, _ ->
             Ok { client_id; client_secret; secret_expires_at; issued_at })
        | Some _ | None ->
          Error (Malformed "the answer carries no non-empty client_id"))
     | _ -> Error (Malformed "the answer is not an object"))
