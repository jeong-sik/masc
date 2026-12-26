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

let mask_json json = Command_secret_mask.mask_values ~names_secret:is_secret json

let masked_whole = "[REDACTED]"

(* The text as written when nothing in it was masked. [Yojson.Safe.equal] tells a NaN
   from itself, [compare] does not. Yojson reads a NaN and an infinity, as Python prints
   them, but refuses to print one. *)
let print_masked ~text ~json masked =
  if Stdlib.compare masked json = 0 then text
  else
    match Yojson.Safe.to_string masked with
    | printed -> printed
    | exception Yojson.Json_error _ -> masked_whole

let mask_json_text text =
  match Yojson.Safe.from_string text with
  | exception Yojson.Json_error _ -> text
  | json -> mask_json json |> Command_secret_mask.redact_json |> print_masked ~text ~json

let rec mask_strings = function
  | `String text -> `String (mask_every_json text)
  | `Assoc fields -> `Assoc (List.map (fun (name, value) -> name, mask_strings value) fields)
  | `List values -> `List (List.map mask_strings values)
  | (`Bool _ | `Float _ | `Int _ | `Intlit _ | `Null) as value -> value

and mask_every_json text =
  (* Only an object has names. *)
  if not (String.contains text '{') then text
  else
    match Yojson.Safe.from_string text with
    | exception Yojson.Json_error _ ->
      (match String.split_on_char '\n' text with
       | [] | [ _ ] -> text
       | lines -> List.map mask_every_json lines |> String.concat "\n")
    | json ->
      mask_json json |> Command_secret_mask.redact_json |> mask_strings
      |> print_masked ~text ~json

let mask_read_text text =
  match mask_every_json text with
  | masked -> masked
  | exception Stack_overflow -> masked_whole
