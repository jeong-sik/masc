type provider =
  | Cloudflare_r2
  | Aws_s3
  | S3_compatible

let provider_to_string = function
  | Cloudflare_r2 -> "r2"
  | Aws_s3 -> "s3"
  | S3_compatible -> "s3_compatible"
;;

let provider_of_string = function
  | "r2" -> Some Cloudflare_r2
  | "s3" -> Some Aws_s3
  | "s3_compatible" -> Some S3_compatible
  | _ -> None
;;

type addressing =
  | Path_style
  | Virtual_hosted

type endpoint_config =
  { provider : provider
  ; endpoint : string
  ; region : string
  ; bucket : string
  ; prefix : string option
  ; addressing : addressing
  }

type credentials =
  { access_key_id : string
  ; secret_access_key : string
  }

type config_error =
  | Invalid_endpoint
  | Invalid_bucket
  | Invalid_region
  | Invalid_prefix
  | Invalid_credentials

let config_error_to_string = function
  | Invalid_endpoint ->
      "Invalid S3 endpoint URL. Provide an HTTPS origin without userinfo, path, query, or fragment."
  | Invalid_bucket ->
      "Invalid S3 bucket name. Use 3-63 lowercase letters, digits, hyphens, or dots (no dots in virtual-hosted mode)."
  | Invalid_region ->
      "Invalid S3 region. Use lowercase letters, digits, and hyphens (for example: auto, us-east-1, ap-northeast-2)."
  | Invalid_prefix ->
      "Invalid S3 prefix. Use clean '/'-separated path segments without leading/trailing slashes, '.', '..', or control characters."
  | Invalid_credentials ->
      "Invalid S3 credentials. Access key ID and secret access key must be non-empty ASCII strings without control characters."
;;

let is_lower_alpha c = c >= 'a' && c <= 'z'

let is_lower_alnum c =
  is_lower_alpha c || (c >= '0' && c <= '9')
;;

let is_ascii_digit c = c >= '0' && c <= '9'

let is_access_key_char c =
  (c >= 'A' && c <= 'Z')
  || is_lower_alnum c
  || Char.equal c '.'
  || Char.equal c '_'
  || Char.equal c ':'
  || Char.equal c '+'
  || Char.equal c '-'
;;

let is_header_token_char c =
  (c >= 'A' && c <= 'Z')
  || is_lower_alnum c
  || String.contains "!#$%&'*+-.^_`|~" c
;;

let is_ascii_printable c =
  let code = Char.code c in
  code >= 32 && code <= 126
;;

let has_control_or_newline s =
  String.exists (fun c ->
    let code = Char.code c in
    code < 32 || code = 127) s
;;

let is_valid_tld label =
  let n = String.length label in
  if n >= 2 && String.for_all is_lower_alpha label then true
  else
    n >= 5
    && String.starts_with ~prefix:"xn--" label
    && is_lower_alnum label.[n - 1]
    && String.for_all (fun c -> is_lower_alnum c || Char.equal c '-') label
;;

let is_valid_hostname host =
  let len = String.length host in
  if len = 0 || len > 253 then false
  else if String.ends_with ~suffix:"." host || String.starts_with ~prefix:"." host then false
  else
    let lower = String.lowercase_ascii host in
    if String.equal lower "localhost" || String.ends_with ~suffix:".localhost" lower then false
    else
      let labels = String.split_on_char '.' lower in
      match List.rev labels with
      | tld :: _ :: _ ->
          is_valid_tld tld
          && List.for_all (fun label ->
               let n = String.length label in
               n >= 1 && n <= 63
               && is_lower_alnum label.[0]
               && is_lower_alnum label.[n - 1]
               && String.for_all (fun c -> is_lower_alnum c || Char.equal c '-') label) labels
      | [] | [ _ ] -> false
;;

let validate_endpoint raw =
  let trimmed = String.trim raw in
  if trimmed = "" || not (String.equal raw trimmed) || has_control_or_newline trimmed
     || String.exists (fun c -> Char.equal c ' ' || Char.equal c '\t' || Char.equal c '%') trimmed
  then Error Invalid_endpoint
  else
    let uri = Uri.of_string trimmed in
    let scheme = Option.map String.lowercase_ascii (Uri.scheme uri) in
    let path = Uri.path uri in
    let host = Option.map String.lowercase_ascii (Uri.host uri) in
    match scheme, host with
    | Some "https", Some host
      when Uri.userinfo uri = None
           && Uri.verbatim_query uri = None
           && Uri.fragment uri = None
           && (String.equal path "" || String.equal path "/") ->
        let lower_raw = String.lowercase_ascii trimmed in
        let canonical_input =
          if String.ends_with ~suffix:"/" lower_raw
          then String.sub lower_raw 0 (String.length lower_raw - 1)
          else lower_raw
        in
        let expected_input, port_suffix =
          match Uri.port uri with
          | None -> "https://" ^ host, ""
          | Some p when p >= 1 && p <= 65535 ->
              Printf.sprintf "https://%s:%d" host p,
              (if p = 443 then "" else Printf.sprintf ":%d" p)
          | Some _ -> "", ""
        in
        if expected_input = "" || not (String.equal canonical_input expected_input)
        then Error Invalid_endpoint
        else (
          match Ipaddr.of_string host with
          | Ok _ -> Error Invalid_endpoint
          | Error _ ->
              if not (is_valid_hostname host) then Error Invalid_endpoint
              else Ok ("https://" ^ host ^ port_suffix))
    | _ -> Error Invalid_endpoint
;;

let validate_bucket ~addressing raw =
  let len = String.length raw in
  if len < 3 || len > 63 then Error Invalid_bucket
  else if not (is_lower_alnum raw.[0] && is_lower_alnum raw.[len - 1]) then Error Invalid_bucket
  else if not (String.for_all (fun c -> is_lower_alnum c || Char.equal c '-' || Char.equal c '.') raw)
  then Error Invalid_bucket
  else if addressing = Virtual_hosted && String.contains raw '.' then Error Invalid_bucket
  else
    let rec has_adjacent_dots i =
      if i + 1 >= len then false
      else if Char.equal raw.[i] '.' && Char.equal raw.[i + 1] '.' then true
      else has_adjacent_dots (i + 1)
    in
    if has_adjacent_dots 0 then Error Invalid_bucket
    else
      match Ipaddr.V4.of_string raw with
      | Ok _ -> Error Invalid_bucket
      | Error _ -> Ok raw
;;

let validate_region raw =
  let len = String.length raw in
  if len < 1 || len > 64 then Error Invalid_region
  else if not (is_lower_alnum raw.[0] && is_lower_alnum raw.[len - 1]) then Error Invalid_region
  else if not (String.for_all (fun c -> is_lower_alnum c || Char.equal c '-') raw)
  then Error Invalid_region
  else Ok raw
;;

let valid_prefix_segment seg =
  let len = String.length seg in
  len >= 1 && len <= 255
  && not (String.equal seg ".")
  && not (String.equal seg "..")
  && String.is_valid_utf_8 seg
  && String.for_all (fun c ->
       let code = Char.code c in
       code >= 32 && code <> 127 && not (Char.equal c '\\')) seg
;;

let validate_prefix = function
  | None -> Ok None
  | Some "" -> Ok None
  | Some raw ->
      if String.length raw > 512
         || not (String.equal raw (String.trim raw))
         || String.starts_with ~prefix:"/" raw
         || String.ends_with ~suffix:"/" raw
      then Error Invalid_prefix
      else
        let segments = String.split_on_char '/' raw in
        if List.for_all valid_prefix_segment segments then Ok (Some raw)
        else Error Invalid_prefix
;;

let default_addressing = function
  | Cloudflare_r2 | S3_compatible -> Path_style
  | Aws_s3 -> Virtual_hosted
;;

let validate_config ~provider ~endpoint ~region ~bucket ?prefix ?addressing () =
  let addressing = Option.value ~default:(default_addressing provider) addressing in
  let ( let* ) = Result.bind in
  let* endpoint = validate_endpoint endpoint in
  let* bucket = validate_bucket ~addressing bucket in
  let* () =
    match addressing with
    | Path_style -> Ok ()
    | Virtual_hosted ->
        let base_host = Option.value ~default:"" (Uri.host (Uri.of_string endpoint)) in
        if String.length bucket + 1 + String.length base_host <= 253 then Ok ()
        else Error Invalid_bucket
  in
  let* region = validate_region region in
  let* prefix = validate_prefix prefix in
  Ok { provider; endpoint; region; bucket; prefix; addressing }
;;

let validate_credentials ~access_key_id ~secret_access_key =
  let ak_len = String.length access_key_id in
  let sk_len = String.length secret_access_key in
  if ak_len < 1 || ak_len > 128
     || not (String.for_all is_access_key_char access_key_id)
     || sk_len < 1 || sk_len > 256
     || not (String.for_all is_ascii_printable secret_access_key)
     || not (String.equal secret_access_key (String.trim secret_access_key))
  then Error Invalid_credentials
  else Ok { access_key_id; secret_access_key }
;;

let access_key_hint access_key_id =
  let len = String.length access_key_id in
  if len < 8 then "****"
  else "****" ^ String.sub access_key_id (len - 4) 4
;;

let display_uri (config : endpoint_config) =
  match config.prefix with
  | None -> "s3://" ^ config.bucket
  | Some p -> "s3://" ^ config.bucket ^ "/" ^ p
;;

let directory_prefix (config : endpoint_config) ~directory =
  let base_segments =
    match config.prefix with
    | None -> []
    | Some p -> String.split_on_char '/' p
  in
  match base_segments @ directory with
  | [] -> ""
  | segments -> String.concat "/" segments ^ "/"
;;

let object_key (config : endpoint_config) ~directory ~name =
  directory_prefix config ~directory ^ name
;;

let hex_upper = "0123456789ABCDEF"

let is_unreserved c =
  (c >= 'A' && c <= 'Z')
  || (c >= 'a' && c <= 'z')
  || (c >= '0' && c <= '9')
  || Char.equal c '-'
  || Char.equal c '_'
  || Char.equal c '.'
  || Char.equal c '~'
;;

let uri_encode ~encode_slash s =
  let len = String.length s in
  let buf = Buffer.create (len * 2) in
  for i = 0 to len - 1 do
    let c = s.[i] in
    if is_unreserved c || ((not encode_slash) && Char.equal c '/') then
      Buffer.add_char buf c
    else (
      let code = Char.code c in
      Buffer.add_char buf '%';
      Buffer.add_char buf hex_upper.[code lsr 4];
      Buffer.add_char buf hex_upper.[code land 0x0F])
  done;
  Buffer.contents buf
;;

type http_method =
  | GET
  | PUT
  | HEAD
  | DELETE

let http_method_to_string = function
  | GET -> "GET"
  | PUT -> "PUT"
  | HEAD -> "HEAD"
  | DELETE -> "DELETE"
;;

type signed_request =
  { method_ : http_method
  ; url : string
  ; host : string
  ; headers : (string * string) list
  ; body : string
  }

let normalize_header_value raw =
  let trimmed = String.trim raw in
  let len = String.length trimmed in
  let buf = Buffer.create len in
  let prev_space = ref false in
  for i = 0 to len - 1 do
    let c = trimmed.[i] in
    if Char.equal c ' ' || Char.equal c '\t' then (
      if not !prev_space then (
        Buffer.add_char buf ' ';
        prev_space := true))
    else (
      Buffer.add_char buf c;
      prev_space := false)
  done;
  Buffer.contents buf
;;

let format_amz_timestamps (now : Ptime.t) =
  let (year, month, day), ((hour, minute, second), _) = Ptime.to_date_time ~tz_offset_s:0 now in
  let date_stamp = Printf.sprintf "%04d%02d%02d" year month day in
  let amz_date = Printf.sprintf "%sT%02d%02d%02dZ" date_stamp hour minute second in
  date_stamp, amz_date
;;

let sha256_hex data = Digestif.SHA256.(to_hex (digest_string data))
let hmac_raw ~key msg = Digestif.SHA256.(to_raw_string (hmac_string ~key msg))
let hmac_hex ~key msg = Digestif.SHA256.(to_hex (hmac_string ~key msg))

let derive_signing_key ~secret_access_key ~date_stamp ~region =
  let k_date = hmac_raw ~key:("AWS4" ^ secret_access_key) date_stamp in
  let k_region = hmac_raw ~key:k_date region in
  let k_service = hmac_raw ~key:k_region "s3" in
  hmac_raw ~key:k_service "aws4_request"
;;

let target_host_and_uri (config : endpoint_config) ~key =
  let uri = Uri.of_string config.endpoint in
  let base_host = Option.value ~default:"" (Uri.host uri) in
  let port_suffix =
    match Uri.port uri with
    | None | Some 443 -> ""
    | Some p -> Printf.sprintf ":%d" p
  in
  let clean_key =
    if String.starts_with ~prefix:"/" key
    then String.sub key 1 (String.length key - 1)
    else key
  in
  match config.addressing with
  | Path_style ->
      let host = base_host ^ port_suffix in
      let bucket_part = "/" ^ uri_encode ~encode_slash:true config.bucket in
      let canonical_uri =
        if clean_key = "" then bucket_part
        else bucket_part ^ "/" ^ uri_encode ~encode_slash:false clean_key
      in
      host, canonical_uri
  | Virtual_hosted ->
      let host = config.bucket ^ "." ^ base_host ^ port_suffix in
      let canonical_uri =
        if clean_key = "" then "/"
        else "/" ^ uri_encode ~encode_slash:false clean_key
      in
      host, canonical_uri
;;

let canonical_query_string query =
  query
  |> List.map (fun (k, v) -> uri_encode ~encode_slash:true k, uri_encode ~encode_slash:true v)
  |> List.sort (fun (k1, v1) (k2, v2) ->
       match String.compare k1 k2 with
       | 0 -> String.compare v1 v2
       | order -> order)
  |> List.map (fun (k, v) -> k ^ "=" ^ v)
  |> String.concat "&"
;;

let merge_headers headers =
  let sorted =
    headers
    |> List.map (fun (k, v) -> String.lowercase_ascii (String.trim k), normalize_header_value v)
    |> List.filter (fun (k, _) -> k <> "")
    |> List.stable_sort (fun (k1, _) (k2, _) -> String.compare k1 k2)
  in
  let rec collapse acc = function
    | [] -> List.rev acc
    | (k, v) :: rest ->
        (match acc with
         | (prev_k, prev_v) :: tail when String.equal prev_k k ->
             collapse ((prev_k, prev_v ^ "," ^ v) :: tail) rest
         | _ -> collapse ((k, v) :: acc) rest)
  in
  collapse [] sorted
;;

let is_reserved_sig_header k =
  match String.lowercase_ascii (String.trim k) with
  | "host" | "x-amz-date" | "x-amz-content-sha256" | "authorization" -> true
  | _ -> false
;;

let sign_request ~now ~(config : endpoint_config) ~(credentials : credentials)
    ~method_ ~key ?(query = []) ?(extra_headers = []) ?(body = "") () =
  let date_stamp, amz_date = format_amz_timestamps now in
  let payload_hash = sha256_hex body in
  let host, canonical_uri = target_host_and_uri config ~key in
  let canon_query = canonical_query_string query in
  let filtered_extra =
    extra_headers
    |> List.filter (fun (k, v) ->
         let trimmed_k = String.trim k in
         trimmed_k <> ""
         && String.for_all is_header_token_char trimmed_k
         && not (is_reserved_sig_header trimmed_k)
         && not (has_control_or_newline v))
    |> merge_headers
  in
  let base_headers =
    [ "host", host
    ; "x-amz-content-sha256", payload_hash
    ; "x-amz-date", amz_date
    ]
    @ filtered_extra
  in
  let canon_headers_list = merge_headers base_headers in
  let canonical_headers =
    canon_headers_list
    |> List.map (fun (k, v) -> k ^ ":" ^ v ^ "\n")
    |> String.concat ""
  in
  let signed_headers =
    canon_headers_list |> List.map fst |> String.concat ";"
  in
  let method_str = http_method_to_string method_ in
  let canonical_request =
    String.concat "\n"
      [ method_str
      ; canonical_uri
      ; canon_query
      ; canonical_headers
      ; signed_headers
      ; payload_hash
      ]
  in
  let scope = Printf.sprintf "%s/%s/s3/aws4_request" date_stamp config.region in
  let string_to_sign =
    String.concat "\n"
      [ "AWS4-HMAC-SHA256"
      ; amz_date
      ; scope
      ; sha256_hex canonical_request
      ]
  in
  let signing_key =
    derive_signing_key
      ~secret_access_key:credentials.secret_access_key
      ~date_stamp
      ~region:config.region
  in
  let signature = hmac_hex ~key:signing_key string_to_sign in
  let authorization =
    Printf.sprintf "AWS4-HMAC-SHA256 Credential=%s/%s, SignedHeaders=%s, Signature=%s"
      credentials.access_key_id scope signed_headers signature
  in
  let url =
    let base = "https://" ^ host ^ canonical_uri in
    if canon_query = "" then base else base ^ "?" ^ canon_query
  in
  let headers =
    [ "Host", host
    ; "X-Amz-Date", amz_date
    ; "X-Amz-Content-Sha256", payload_hash
    ; "Authorization", authorization
    ]
    @ filtered_extra
  in
  { method_; url; host; headers; body }
;;

let build_list_objects_v2 ~now ~config ~credentials ~prefix ?delimiter ~max_keys
    ?continuation_token () =
  let max_keys = max 1 (min 1000 max_keys) in
  let query =
    [ "list-type", "2"; "max-keys", string_of_int max_keys ]
    @ (if prefix = "" then [] else [ "prefix", prefix ])
    @ (match delimiter with None | Some "" -> [] | Some d -> [ "delimiter", d ])
    @ (match continuation_token with
       | None | Some "" -> []
       | Some tok -> [ "continuation-token", tok ])
  in
  sign_request ~now ~config ~credentials ~method_:GET ~key:"" ~query ()
;;

let build_get_object ~now ~config ~credentials ~key () =
  sign_request ~now ~config ~credentials ~method_:GET ~key ()
;;

let build_put_object_exclusive ~now ~config ~credentials ~key ~body () =
  sign_request ~now ~config ~credentials ~method_:PUT ~key ~body
    ~extra_headers:
      [ "Content-Type", "application/octet-stream"
      ; "If-None-Match", "*"
      ]
    ()
;;

type list_entry =
  { key : string
  ; size : int
  }

type list_result =
  { objects : list_entry list
  ; common_prefixes : string list
  ; is_truncated : bool
  ; next_continuation_token : string option
  }

type s3_error =
  { code : string
  ; message : string
  }

let max_xml_depth = 32
let max_list_entries = 10_000
let max_list_leaf_bytes = 8192
let max_error_leaf_bytes = 1024

let truncate_utf8_bytes ~max_bytes s =
  let len = String.length s in
  if len <= max_bytes then s
  else if max_bytes <= 0 then ""
  else if (Char.code s.[max_bytes] land 0xC0) <> 0x80 then String.sub s 0 max_bytes
  else
    let i = ref (max_bytes - 1) in
    while !i > 0 && (Char.code s.[!i] land 0xC0) = 0x80 do
      decr i
    done;
    String.sub s 0 !i
;;

let sanitize_error_text raw =
  let trimmed = String.trim raw in
  let capped = truncate_utf8_bytes ~max_bytes:256 trimmed in
  String.map (fun c ->
    let code = Char.code c in
    if code < 32 || code = 127 then ' ' else c) capped
;;

let is_list_leaf = function
  | [ "Key"; "Contents"; "ListBucketResult" ]
  | [ "Size"; "Contents"; "ListBucketResult" ]
  | [ "Prefix"; "CommonPrefixes"; "ListBucketResult" ]
  | [ "IsTruncated"; "ListBucketResult" ]
  | [ "NextContinuationToken"; "ListBucketResult" ] -> true
  | _ -> false
;;

let parse_non_negative_decimal text =
  let trimmed = String.trim text in
  if trimmed = "" || not (String.for_all is_ascii_digit trimmed) then None
  else int_of_string_opt trimmed
;;

let parse_list_objects_v2 xml =
  let input = Xmlm.make_input ~strip:false (`String (0, xml)) in
  let objects = ref [] in
  let object_count = ref 0 in
  let common_prefixes = ref [] in
  let prefix_count = ref 0 in
  let is_truncated = ref false in
  let next_token = ref None in
  let saw_root = ref false in
  let cur_key = ref None in
  let cur_size = ref None in
  let cur_prefix = ref None in
  let buf = Buffer.create 128 in
  let rec loop path =
    if Xmlm.eoi input then
      if !saw_root && path = [] then
        Ok
          { objects = List.rev !objects
          ; common_prefixes = List.rev !common_prefixes
          ; is_truncated = !is_truncated
          ; next_continuation_token = !next_token
          }
      else Error "truncated or empty S3 XML response"
    else
      match Xmlm.input input with
      | `Dtd None -> loop path
      | `Dtd (Some _) -> Error "S3 XML response must not declare a DTD"
      | `Data text ->
          if is_list_leaf path then (
            if Buffer.length buf + String.length text > max_list_leaf_bytes then
              Error "S3 XML leaf text limit exceeded"
            else (
              Buffer.add_string buf text;
              loop path))
          else loop path
      | `El_start ((_, local), _) ->
          if is_list_leaf path then
            Error "unexpected nested element inside S3 XML leaf"
          else
            let next_path = local :: path in
            if List.length next_path > max_xml_depth then
              Error "S3 XML nesting depth exceeded"
            else if path = [] then (
              if !saw_root then Error "multiple root elements in S3 XML response"
              else if not (String.equal local "ListBucketResult") then
                Error ("unexpected S3 XML root element: " ^ sanitize_error_text local)
              else (
                saw_root := true;
                loop next_path))
            else (
              (match next_path with
               | [ "Contents"; "ListBucketResult" ] ->
                   cur_key := None;
                   cur_size := None
               | [ "CommonPrefixes"; "ListBucketResult" ] ->
                   cur_prefix := None
               | _ when is_list_leaf next_path ->
                   Buffer.clear buf
               | _ -> ());
              loop next_path)
      | `El_end ->
          (match path with
           | [] -> Error "unexpected XML closing tag"
           | _ :: parent ->
               let text = Buffer.contents buf in
               let step_ok =
                 match path with
                 | [ "Key"; "Contents"; "ListBucketResult" ] ->
                     if text = "" then Error "empty object key in S3 ListObjectsV2 response"
                     else if Option.is_some !cur_key then Error "duplicate Key in S3 Contents element"
                     else (
                       cur_key := Some text;
                       Ok ())
                 | [ "Size"; "Contents"; "ListBucketResult" ] ->
                     if Option.is_some !cur_size then Error "duplicate Size in S3 Contents element"
                     else
                       (match parse_non_negative_decimal text with
                        | Some n ->
                            cur_size := Some n;
                            Ok ()
                        | None -> Error "invalid object size in S3 ListObjectsV2 response")
                 | [ "Contents"; "ListBucketResult" ] ->
                     (match !cur_key, !cur_size with
                      | Some key, Some size ->
                          incr object_count;
                          if !object_count > max_list_entries then
                            Error "S3 ListObjectsV2 entry limit exceeded"
                          else (
                            objects := { key; size } :: !objects;
                            Ok ())
                      | _ -> Error "S3 Contents element missing Key or Size")
                 | [ "Prefix"; "CommonPrefixes"; "ListBucketResult" ] ->
                     if text = "" then Error "empty prefix in S3 CommonPrefixes element"
                     else if Option.is_some !cur_prefix then
                       Error "duplicate Prefix in S3 CommonPrefixes element"
                     else (
                       cur_prefix := Some text;
                       Ok ())
                 | [ "CommonPrefixes"; "ListBucketResult" ] ->
                     (match !cur_prefix with
                      | Some p ->
                          incr prefix_count;
                          if !prefix_count > max_list_entries then
                            Error "S3 CommonPrefixes entry limit exceeded"
                          else (
                            common_prefixes := p :: !common_prefixes;
                            Ok ())
                      | None -> Error "S3 CommonPrefixes element missing Prefix")
                 | [ "IsTruncated"; "ListBucketResult" ] ->
                     (match String.lowercase_ascii (String.trim text) with
                      | "true" -> is_truncated := true; Ok ()
                      | "false" -> is_truncated := false; Ok ()
                      | _ -> Error "invalid IsTruncated flag in S3 ListObjectsV2 response")
                 | [ "NextContinuationToken"; "ListBucketResult" ] ->
                     let tok = String.trim text in
                     if tok <> "" then next_token := Some tok;
                     Ok ()
                 | _ -> Ok ()
               in
               if is_list_leaf path then Buffer.clear buf;
               match step_ok with
               | Ok () -> loop parent
               | Error msg -> Error msg)
  in
  try loop []
  with Xmlm.Error ((line, col), err) ->
    Error (Printf.sprintf "S3 XML parse error at %d:%d: %s" line col (Xmlm.error_message err))
;;

let is_error_leaf = function
  | [ "Code"; "Error" ] | [ "Message"; "Error" ] -> true
  | _ -> false
;;

let parse_error xml =
  let input = Xmlm.make_input ~strip:false (`String (0, xml)) in
  let code = ref None in
  let message = ref None in
  let saw_root = ref false in
  let buf = Buffer.create 128 in
  let rec loop path =
    if Xmlm.eoi input then
      match !saw_root, !code with
      | true, Some raw_code ->
          let clean_code = sanitize_error_text raw_code in
          if clean_code = "" then None
          else
            Some
              { code = clean_code
              ; message = sanitize_error_text (Option.value ~default:"" !message)
              }
      | _ -> None
    else
      match Xmlm.input input with
      | `Dtd None -> loop path
      | `Dtd (Some _) -> None
      | `Data text ->
          if is_error_leaf path then (
            let remaining = max_error_leaf_bytes - Buffer.length buf in
            if remaining > 0 then
              Buffer.add_string buf (truncate_utf8_bytes ~max_bytes:remaining text));
          loop path
      | `El_start ((_, local), _) ->
          if is_error_leaf path then None
          else
            let next_path = local :: path in
            if List.length next_path > max_xml_depth then None
            else if path = [] then
              if !saw_root || not (String.equal local "Error") then None
              else (
                saw_root := true;
                loop next_path)
            else (
              if is_error_leaf next_path then Buffer.clear buf;
              loop next_path)
      | `El_end ->
          (match path with
           | [] -> None
           | _ :: parent ->
               (match path with
                | [ "Code"; "Error" ] -> code := Some (Buffer.contents buf)
                | [ "Message"; "Error" ] -> message := Some (Buffer.contents buf)
                | _ -> ());
               if is_error_leaf path then Buffer.clear buf;
               loop parent)
  in
  try loop []
  with Xmlm.Error _ -> None
;;
