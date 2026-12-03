type preview_extract = {
  title : string option;
  description : string option;
  site_name : string option;
  image_url : string option;
  image_alt : string option;
  canonical_url : string option;
  favicon_url : string option;
}

type cache_payload = {
  preview : Yojson.Safe.t;
  expires_at : float;
}

type preview_result =
  | Preview of Yojson.Safe.t
  | Preview_error of string

let cache_ttl_sec = Masc_time_constants.hour
let error_ttl_sec = 300.0
let max_preview_urls = 4
let preview_timeout_sec = 2.0
let max_html_chars = 262_144
let max_thumbnail_bytes = 1_048_576

let max_preview_cache_entries = 1024
let preview_cache_mu = Stdlib.Mutex.create ()
let preview_cache : (string * string, cache_payload) Hashtbl.t = Hashtbl.create 128


let lower_trim value = String.lowercase_ascii (String.trim value)

let cache_lookup key =
  Stdlib.Mutex.protect preview_cache_mu (fun () ->
      match Hashtbl.find_opt preview_cache key with
      | Some entry when entry.expires_at > Time_compat.now () -> Some entry.preview
      | Some _ ->
          Hashtbl.remove preview_cache key;
          None
      | None -> None)

let cache_store ~ttl key preview =
  Stdlib.Mutex.protect preview_cache_mu (fun () ->
      if not (Hashtbl.mem preview_cache key) then
        Server_utils.evict_oldest_if_full
          ~max_entries:max_preview_cache_entries
          ~age_of:(fun entry -> entry.expires_at)
          preview_cache;
      Hashtbl.replace preview_cache key
        { preview; expires_at = Time_compat.now () +. ttl })

let error_reason_of_json = function
  | `Assoc _ as json -> Json_util.assoc_string_opt "error" json
  | _ -> None

let assoc_upsert fields key value =
  (key, value) :: List.remove_assoc key fields

let with_cache_state preview cache_state =
  match preview with
  | `Assoc fields -> `Assoc (assoc_upsert fields "cache_state" (`String cache_state))
  | _ -> preview

(* Static whitespace-collapse PCRE, hoisted out of the per-call hot
   path that runs once per normalised meta value. *)
let whitespace_collapse_re =
  Re.Pcre.re "[ \t\r\n]+" |> Re.compile

let collapse_whitespace value =
  value
  |> Re.replace_string whitespace_collapse_re ~all:true ~by:" "
  |> String.trim

let normalize_text value =
  value |> collapse_whitespace |> String_util.trim_nonempty

let preview_id url = Agent_core_sha256.(to_hex (digest_string url))

let is_http_scheme = function
  | Some "http" | Some "https" -> true
  | _ -> false

let normalize_request_url raw =
  let trimmed = String.trim raw in
  if trimmed = "" then Error "url is empty"
  else
    let uri = Uri.of_string trimmed in
    if not (is_http_scheme (Uri.scheme uri)) then
      Error "only http/https URLs are allowed"
    else if Uri.userinfo uri <> None then
      Error "userinfo in URL is not allowed"
    else if Uri.host uri = None then
      Error "missing host"
    else
      Ok (Uri.with_fragment uri None |> Uri.to_string)

let image_extensions =
  [ ".png"; ".jpg"; ".jpeg"; ".gif"; ".webp"; ".svg"; ".avif"; ".bmp" ]

let infer_image_url url =
  let lower = Uri.of_string url |> Uri.path |> String.lowercase_ascii in
  List.exists (fun ext -> Filename.check_suffix lower ext) image_extensions

let meta_content nodes attr key =
  Markup_document.elements_named "meta" nodes
  |> List.find_map (fun node ->
         match
           Markup_document.attribute attr node,
           Markup_document.attribute "content" node
         with
         | Some actual, Some content when String.equal (lower_trim actual) key ->
           normalize_text content
         | _ -> None)

let link_href nodes rel_value =
  Markup_document.elements_named "link" nodes
  |> List.find_map (fun node ->
         match
           Markup_document.attribute "rel" node,
           Markup_document.attribute "href" node
         with
         | Some rel, Some href
           when rel |> Markup_document.html_space_tokens
                |> List.exists (fun value -> String.equal (lower_trim value) rel_value) ->
           normalize_text href
         | _ -> None)

let title_tag nodes =
  let title =
    Markup_document.first_element_named "title" nodes
    |> Option.map Markup_document.text_content
  in
  Option.bind title normalize_text

let resolve_relative_url ~base_url value =
  let base_uri = Uri.of_string base_url in
  Uri.resolve "" base_uri (Uri.of_string value) |> Uri.to_string

let resolve_http_url ~base_url value =
  let base_uri = Uri.of_string base_url in
  let resolved = Uri.resolve "" base_uri (Uri.of_string value) in
  if is_http_scheme (Uri.scheme resolved) && Option.is_some (Uri.host resolved)
     && Uri.userinfo resolved = None
  then Some (Uri.to_string resolved)
  else None

let default_favicon_url url =
  let uri = Uri.of_string url in
  Uri.make ?scheme:(Uri.scheme uri) ?host:(Uri.host uri) ?port:(Uri.port uri)
    ~path:"/favicon.ico" ()
  |> Uri.to_string

let extract_html_preview_fields ~url body =
  (* Byte slicing here splits multibyte characters at max_html_chars —
     the #7690 shape. utf8_prefix clamps to the previous character
     boundary instead; parsing tolerates the shortened tail. *)
  let document =
    String_util.utf8_prefix ~max_bytes:max_html_chars body
    |> Markup_document.parse_html
  in
  let head =
    match Markup_document.first_element_named "head" document with
    | Some (Markup_document.Element { children; _ }) -> children
    | Some (Markup_document.Text _) | None -> document
  in
  let title =
    match meta_content head "property" "og:title" with
    | Some _ as value -> value
    | None -> (
        match meta_content head "name" "twitter:title" with
        | Some _ as value -> value
        | None -> title_tag head)
  in
  let description =
    match meta_content head "property" "og:description" with
    | Some _ as value -> value
    | None -> (
        match meta_content head "name" "twitter:description" with
        | Some _ as value -> value
        | None -> meta_content head "name" "description")
  in
  let site_name =
    match meta_content head "property" "og:site_name" with
    | Some _ as value -> value
    | None -> Uri.host (Uri.of_string url)
  in
  let resolve value = Option.bind value (resolve_http_url ~base_url:url) in
  let metadata_text value = Option.map (String_util.utf8_prefix ~max_bytes:1024) value in
  let image_url =
    [ "property", "og:image"; "property", "og:image:url"; "property", "og:image:secure_url"
    ; "name", "twitter:image"; "property", "twitter:image"; "name", "twitter:image:src" ]
    |> List.find_map (fun (attr, key) -> resolve (meta_content head attr key))
  in
  let image_alt =
    [ "property", "og:image:alt"; "name", "twitter:image:alt" ]
    |> List.find_map (fun (attr, key) -> meta_content head attr key)
    |> metadata_text
  in
  let canonical_url =
    match resolve (meta_content head "property" "og:url") with
    | Some _ as result -> result
    | None -> resolve (link_href head "canonical")
  in
  let favicon_url =
    match resolve (link_href head "icon") with
    | Some _ as value -> value
    | None -> Some (default_favicon_url url)
  in
  { title = metadata_text title; description = metadata_text description;
    site_name = metadata_text site_name; image_url; image_alt; canonical_url; favicon_url }

let list_header_ci headers name =
  let target = String.lowercase_ascii name in
  headers
  |> List.find_map (fun (key, value) ->
         if String.equal (String.lowercase_ascii key) target then Some value
         else None)

let media_type value = lower_trim (String.sub value 0 (Option.value ~default:(String.length value) (String.index_opt value ';')))

let is_success_status code = code >= 200 && code < 300

let is_redirect_status code =
  code = 301 || code = 302 || code = 303 || code = 307 || code = 308

let fetch_response ~clock ~net ~url ~max_body_bytes ~accept =
  match normalize_request_url url with
  | Error _ as error -> error
  | Ok url -> (
      match Outbound_address.resolve_allowed_host ~net (Uri.of_string url) with
      | Error refusal -> Error (Outbound_address.host_refusal_to_string refusal)
      | Ok resolved_addresses ->
          Masc_http_client.get_response_sync
            ~clock ~timeout_sec:preview_timeout_sec ~max_body_bytes ~resolved_addresses ~url
            ~headers:
              [ "Accept", accept; "Accept-Encoding", "identity";
                "User-Agent", "MASC-Dashboard-LinkPreview/1.0" ]
            ())

let rec fetch_response_following_redirects ~clock ~net ~url ~max_body_bytes ~accept ~remaining_redirects =
  match fetch_response ~clock ~net ~url ~max_body_bytes ~accept with
  | Error _ as error -> error
  | Ok response when is_redirect_status response.status && remaining_redirects > 0
    ->
      (match list_header_ci response.headers "location" with
       | Some location when Option.is_some (String_util.trim_nonempty location) ->
           let next_url = resolve_relative_url ~base_url:url location in
           fetch_response_following_redirects ~clock ~net ~url:next_url ~max_body_bytes ~accept
             ~remaining_redirects:(remaining_redirects - 1)
       | _ -> Ok (url, response))
  | Ok response -> Ok (url, response)

let build_preview_json ~url ~kind ?canonical_url ?title ?description ?site_name
    ?image_url ?image_alt ?favicon_url ?content_type ~cache_state () =
  let fields =
    [
      ("url", `String url);
      ("kind", `String kind);
      ("canonical_url", Json_util.string_opt_to_json canonical_url);
      ("title", Json_util.string_opt_to_json title);
      ("description", Json_util.string_opt_to_json description);
      ("site_name", Json_util.string_opt_to_json site_name);
      ("image_url", Json_util.string_opt_to_json image_url);
      ("image_alt", Json_util.string_opt_to_json image_alt);
      ("image_preview_id", Json_util.string_opt_to_json (Option.map (fun _ -> preview_id url) image_url));
      ("favicon_url", Json_util.string_opt_to_json favicon_url);
      ("content_type", Json_util.string_opt_to_json content_type);
      ("fetched_at", `String (Masc_domain.now_iso ()));
      ("cache_state", `String cache_state);
    ]
  in
  `Assoc fields

let error_json ~url ~reason ~cache_state () =
  `Assoc
    [
      ("url", `String url);
      ("error", `String reason);
      ("cache_state", `String cache_state);
    ]

let within_preview_timeout ~clock run =
  (* When the work completes as its window closes, use its result. *)
  try
    Watched_work.run
      ~watcher:(fun () ->
        Eio.Time.sleep clock preview_timeout_sec;
        Error (Printexc.to_string Eio.Time.Timeout))
      run
  with Eio.Cancel.Cancelled _ as e -> raise e
     | exn -> Error (Printexc.to_string exn)

let fetch_preview ~clock ~net url =
  match normalize_request_url url with
  | Error reason -> Error reason
  | Ok normalized_url ->
      within_preview_timeout ~clock (fun () ->
          if infer_image_url normalized_url then (
            match Outbound_address.resolve_allowed_host ~net (Uri.of_string normalized_url) with
            | Error refusal -> Error (Outbound_address.host_refusal_to_string refusal)
            | Ok _ ->
                Ok
                  (build_preview_json ~url:normalized_url ~kind:"image"
                     ~image_url:normalized_url
                     ~favicon_url:(default_favicon_url normalized_url)
                     ~cache_state:"miss" ()))
          else
              match
                fetch_response_following_redirects ~clock ~net ~url:normalized_url
                  ~max_body_bytes:(max_html_chars * 2)
                  ~accept:"text/html,application/xhtml+xml,image/*;q=0.9"
                  ~remaining_redirects:2
              with
              | Error message -> Error message
              | Ok (final_url, response) ->
                  if not (is_success_status response.status) then
                    Error (Printf.sprintf "HTTP %d" response.status)
                  else
                    let content_type = list_header_ci response.headers "content-type" in
                    if
                      Option.value ~default:false
                        (Option.map
                           (fun value -> String.starts_with ~prefix:"image/" (media_type value))
                           content_type)
                    then
                      Ok
                        (build_preview_json ~url:normalized_url ~kind:"image"
                           ~image_url:final_url
                           ?content_type
                           ~favicon_url:(default_favicon_url normalized_url)
                           ~cache_state:"miss" ())
                    else
                      (* Byte slicing a UTF-8 body can split a multibyte
                         character at max_html_chars, and the partial byte
                         kills downstream decoding (#7690 shape). utf8_prefix
                         clamps to the previous character boundary and passes
                         shorter bodies through unchanged. *)
                      let body =
                        String_util.utf8_prefix ~max_bytes:max_html_chars
                          response.body
                      in
                      let extracted =
                        extract_html_preview_fields ~url:final_url body
                      in
                      let canonical_url =
                        match extracted.canonical_url with
                        | Some value -> Some value
                        | None -> Some final_url
                      in
                      Ok
                        (build_preview_json ~url:normalized_url ~kind:"link"
                           ?canonical_url
                           ?title:extracted.title
                           ?description:extracted.description
                           ?site_name:extracted.site_name
                           ?image_url:extracted.image_url
                           ?image_alt:extracted.image_alt
                           ?favicon_url:extracted.favicon_url
                           ?content_type
                           ~cache_state:"miss" ()))

let urls_of_request args =
  match Json_util.assoc_member_opt "urls" args with
  | Some (`List items) ->
      let urls =
        items
        |> List.filter_map (function
             | `String value ->
                 let trimmed = String.trim value in
                 if trimmed = "" then None else Some trimmed
             | _ -> None)
        |> List.sort_uniq String.compare
      in
      if urls = [] then Error "urls must contain at least one non-empty string"
      else Ok (List.take max_preview_urls urls)
  | _ -> Error "urls must be an array of strings"

let network_handles state =
  let clock_opt =
    match state.Mcp_server.clock with
    | Some _ as clock -> clock
    | None -> Eio_context.get_clock_opt ()
  in
  let net_opt =
    match state.Mcp_server.net with
    | Some _ as net -> net
    | None -> Eio_context.get_net_opt ()
  in
  clock_opt, net_opt

let dashboard_link_previews_http_json ~state ~(args : Yojson.Safe.t) :
    (Yojson.Safe.t, string) result =
  let clock_opt, net_opt = network_handles state in
  let base_path = (Mcp_server.workspace_config state).base_path in
  match clock_opt, net_opt, urls_of_request args with
  | None, _, _ -> Error "dashboard link preview clock unavailable"
  | _, None, _ -> Error "dashboard link preview net unavailable"
  | _, _, (Error _ as error) -> error
  | Some clock, Some net, Ok urls ->
      let preview_for_url requested_url =
        match normalize_request_url requested_url with
        | Error reason -> Preview_error reason
        | Ok url ->
        let key = base_path, preview_id url in
        try
          match cache_lookup key with
          | Some cached -> (
            match error_reason_of_json cached with
            | Some reason -> Preview_error reason
            | None -> Preview (with_cache_state cached "hit"))
          | None -> (
            match fetch_preview ~clock ~net url with
            | Ok preview ->
              let persisted = with_cache_state preview "miss" in
              cache_store ~ttl:cache_ttl_sec key persisted;
              Preview persisted
            | Error reason ->
              let error_preview = error_json ~url ~reason ~cache_state:"miss" () in
              cache_store ~ttl:error_ttl_sec key error_preview;
              Preview_error reason)
        with
        | Eio.Cancel.Cancelled _ as exn -> raise exn
        | exn -> Preview_error (Printexc.to_string exn)
      in
      let results =
        Eio.Fiber.List.map
          ~max_fibers:(min max_preview_urls (List.length urls))
          (fun url -> url, preview_for_url url)
          urls
      in
      let preview_fields, error_fields =
        List.fold_left
          (fun (previews, errors) (url, result) ->
             match result with
             | Preview preview -> (url, preview) :: previews, errors
             | Preview_error reason -> previews, (url, `String reason) :: errors)
          ([], [])
          results
      in
      Ok
        (`Assoc
          [
            ("previews", `Assoc (List.rev preview_fields));
            ("errors", `Assoc (List.rev error_fields));
          ])

let raster_media_types = [ "image/avif"; "image/gif"; "image/jpeg"; "image/png"; "image/webp" ]

let dashboard_link_preview_thumbnail ~state ~id =
  let base_path = (Mcp_server.workspace_config state).base_path in
  let image_url = Option.bind (cache_lookup (base_path, id)) (Json_util.assoc_string_opt "image_url") in
  let clock_opt, net_opt = network_handles state in
  match clock_opt, net_opt, image_url with
  | Some clock, Some net, Some url ->
      within_preview_timeout ~clock (fun () ->
          match fetch_response_following_redirects ~clock ~net ~url
                  ~max_body_bytes:max_thumbnail_bytes ~accept:(String.concat "," raster_media_types)
                  ~remaining_redirects:2 with
          | Ok (_, response) when is_success_status response.status -> (
              match Option.map media_type (list_header_ci response.headers "content-type") with
              | Some mime when List.mem mime raster_media_types && response.body <> "" ->
                  Ok (mime, response.body)
              | _ -> Error "expected raster image")
          | Ok _ -> Error "thumbnail unavailable"
          | Error _ as error -> error)
      |> Result.to_option
  | _ -> None
