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

let case_boundaries =
  let open Re in
  let upper = rg 'A' 'Z' and lower = rg 'a' 'z' in
  [ compile (seq [ group upper; group (seq [ upper; lower ]) ])
  ; compile (seq [ group (alt [ lower; digit ]); group upper ])
  ]

(* [accessToken] and [service.access.token] as [access_token] is written. *)
let snake_case key =
  List.fold_left
    (fun text pattern ->
      Re.replace pattern text ~f:(fun groups ->
        Re.Group.get groups 1 ^ "_" ^ Re.Group.get groups 2))
    key case_boundaries
  |> String.lowercase_ascii
  |> String.map (function '-' | '.' -> '_' | c -> c)

let names_a_secret key =
  let ends_with suffix = String.ends_with ~suffix key in
  (not (List.mem key exact_non_secret_keys))
  && (not (List.exists ends_with safe_metadata_suffixes))
  && (Secret_patterns.is_sensitive_key key
      || Re.execp secret_word_re key
      || ends_with "_token"
      || ends_with "-token"
      || List.mem "pat" (Re.split segment_end_re key))

let is_secret_as_written key = names_a_secret (String.lowercase_ascii (String.trim key))

(* As it is spelled too, so that finding the words of a name never shows what was hidden
   without them: [passwordHash] ends like a name that points at something else. *)
let is_secret key = is_secret_as_written key || names_a_secret (snake_case (String.trim key))

let mask_json json = Command_secret_mask.mask_values ~names_secret:is_secret json

let masked_whole = "[REDACTED]"

(* To [Yojson.Safe.equal] a NaN is another value than itself. *)
let rec same_json (a : Yojson.Safe.t) (b : Yojson.Safe.t) =
  match a, b with
  | `Float a, `Float b -> Float.equal a b
  | `List a, `List b -> List.equal same_json a b
  | `Assoc a, `Assoc b ->
    List.equal (fun (name, a) (other, b) -> String.equal name other && same_json a b) a b
  | a, b -> Yojson.Safe.equal a b

(* The text as written when nothing in it was masked. Yojson reads a NaN and an infinity,
   as Python prints them, but refuses to print one. *)
let print_masked ~text ~json masked =
  if same_json masked json then text
  else
    match Yojson.Safe.to_string masked with
    | printed -> printed
    | exception Yojson.Json_error _ -> masked_whole

let mask_json_text text =
  match Yojson.Safe.from_string text with
  | exception Yojson.Json_error _ -> text
  | json -> mask_json json |> Command_secret_mask.redact_json |> print_masked ~text ~json

(* Only an object has names. *)
let read_object text =
  if not (String.contains text '{') then None
  else
    match Yojson.Safe.from_string text with
    | json -> Some json
    | exception Yojson.Json_error _ -> None

let mask_words = Prose_text_mask.redact_named ~names_secret:is_secret

let rec mask_json_and_words ~redact text =
  match read_object text with
  | Some json -> mask_tree ~redact ~text json
  | None ->
    (match String.split_on_char '\n' (redact text) with
     | [ line ] -> mask_words line
     | lines -> List.map (mask_line ~redact) lines |> String.concat "\n")

and mask_line ~redact line =
  match read_object line with
  | Some json -> mask_tree ~redact ~text:line json
  | None -> mask_words line

and mask_tree ~redact ~text json =
  let rec mask_strings = function
    | `String text -> `String (mask_json_and_words ~redact text)
    | `Assoc fields -> `Assoc (List.map (fun (name, value) -> name, mask_strings value) fields)
    | `List values -> `List (List.map mask_strings values)
    | (`Bool _ | `Float _ | `Int _ | `Intlit _ | `Null) as value -> value
  in
  mask_json json |> Command_secret_mask.redact_json |> mask_strings |> print_masked ~text ~json

let mask_read_text ~redact text =
  match mask_json_and_words ~redact text with
  | masked -> masked
  | exception Stack_overflow -> masked_whole
