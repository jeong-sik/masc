let safe_metadata_suffixes =
  [
    "_env"; "-env"; "_file"; "-file"; "_path"; "-path"; "_count"; "-count";
    "_counts"; "_limit"; "-limit"; "_budget"; "_rate"; "_per_sec"; "_usage";
    "-usage"; "_tokens"; "-tokens"; "_len"; "_length"; "_size"; "_hash";
    "_sha256"; "_id"; "_ids"; "_name"; "_names"; "_type"; "_kind"; "_mode";
    "_source"; "_header"; "_prefix"; "_set"; "_present"; "_configured";
  ]

let exact_non_secret_keys =
  [
    "tokens"; "token_usage"; "token_count"; "tokens_per_sec";
    "input_tokens"; "output_tokens"; "cache_read_tokens"; "cache_write_tokens";
    "max_tokens"; "total_tokens"; "prompt_tokens"; "completion_tokens";
    "context_tokens";
  ]

let secret_word_re =
  Re.compile
    (Re.alt
       (List.map Re.str
          [
            "secret"; "password"; "passwd"; "passphrase"; "credential";
            "api_key"; "api-key"; "apikey"; "access_key"; "access-key";
            "private_key"; "private-key"; "signing_key"; "signing-key";
            "encryption_key"; "encryption-key"; "authorization"; "bearer";
          ]))

let segment_end_re = Re.compile (Re.rep1 (Re.set "_-. /:\t\r\n"))

let is_secret key =
  let lower = String.lowercase_ascii (String.trim key) in
  let ends_with suffix = String.ends_with ~suffix lower in
  (not (List.mem lower exact_non_secret_keys))
  && (not (List.exists ends_with safe_metadata_suffixes))
  && (Secret_patterns.is_sensitive_key lower
      || Re.execp secret_word_re lower
      || ends_with "_token"
      || ends_with "-token"
      || List.mem "pat" (Re.split segment_end_re lower))

let rec mask_json ~under_secret = function
  | `Assoc fields ->
    `Assoc
      (List.map
         (fun (key, value) ->
            let mask = mask_json ~under_secret:(under_secret || is_secret key) in
            (* Only a text, alone or in a list, is what runs. *)
            let mask_argument = function
              | `String _ as text -> text
              | other -> mask other
            in
            ( key
            , match Command_secret_mask.names_command key, value with
              | true, `List arguments -> `List (List.map mask_argument arguments)
              | true, value -> mask_argument value
              | false, value -> mask value ))
         fields)
  | `List items -> `List (List.map (mask_json ~under_secret) items)
  | (`String _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null) as leaf ->
    if under_secret then `String "[REDACTED]" else leaf

let mask_json json = mask_json ~under_secret:false json

let mask_json_text text =
  match Yojson.Safe.from_string text with
  | exception Yojson.Json_error _ -> text
  | json ->
    let masked = mask_json json in
    if Yojson.Safe.equal masked json then text else Yojson.Safe.to_string masked
