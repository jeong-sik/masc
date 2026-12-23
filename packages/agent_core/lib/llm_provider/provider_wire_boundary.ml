(** Quarantine boundary for raw external provider JSON. *)

type error_signals =
  { codes : string list
  ; types : string list
  ; statuses : string list
  ; detail_reasons : string list
  ; messages : string list
  ; n_ctx : int option
  ; quota_resets_at : float option
  }

let empty_signals =
  { codes = []
  ; types = []
  ; statuses = []
  ; detail_reasons = []
  ; messages = []
  ; n_ctx = None
  ; quota_resets_at = None
  }
;;

let merge_signals a b =
  { codes = a.codes @ b.codes
  ; types = a.types @ b.types
  ; statuses = a.statuses @ b.statuses
  ; detail_reasons = a.detail_reasons @ b.detail_reasons
  ; messages = a.messages @ b.messages
  ; n_ctx = (match a.n_ctx with Some _ as v -> v | None -> b.n_ctx)
  ; quota_resets_at =
      (match a.quota_resets_at with Some _ as v -> v | None -> b.quota_resets_at)
  }
;;

let message_of_signals ?(fallback_message = "") (signals : error_signals) =
  match signals.messages with
  | m :: _ -> m
  | [] -> fallback_message
;;

let extract_error_message (body : string) : string =
  Option.value (Api_common.error_message_of_body body) ~default:body
;;

(** A retry_after delay is usable only when it is finite and non-negative:
    those are the values that can feed a sleep/backoff computation without
    producing a nonsensical or unbounded wait. Yojson parses JSON number
    tokens (and its [NaN]/[Infinity]/[-Infinity] extensions, plus overflowing
    exponents like [1e400]) into non-finite floats, and a hostile body may
    carry a negative value; reject all of them here so the value produced at
    the parse boundary is always safe for downstream. [Float.is_finite] is
    load-bearing on its own: [Float.infinity >= 0.0] is [true], so the
    non-negativity check alone would admit [+inf]. *)
let usable_retry_after (seconds : float) : float option =
  if Float.is_finite seconds && seconds >= 0.0 then Some seconds else None
;;

let json_string_opt = function
  | `String s ->
    let trimmed = String.trim s in
    if String.length trimmed > 0 then Some trimmed else None
  | `Assoc _ | `List _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null -> None
;;

let json_code_string_opt = function
  | `String s ->
    let trimmed = String.trim s in
    if String.length trimmed > 0 then Some trimmed else None
  | `Int n -> Some (string_of_int n)
  | `Intlit s -> Some s
  | `Assoc _ | `List _ | `Float _ | `Bool _ | `Null -> None
;;

let json_positive_int_opt = function
  | `Int n when n > 0 -> Some n
  | `Int _ | `Assoc _ | `List _ | `String _ | `Intlit _ | `Float _ | `Bool _ | `Null ->
    None
;;

let json_number_opt = function
  | `Float f -> usable_retry_after f
  | `Int n -> usable_retry_after (float_of_int n)
  | `Intlit s -> Option.bind (float_of_string_opt s) usable_retry_after
  | `Assoc _ | `List _ | `String _ | `Bool _ | `Null -> None
;;

(* Strict protobuf Duration string: "<digits>[.<digits>]s" (e.g. "39s", "39.5s").
   Rejects signs, unit-less numbers ("39"), non-numeric suffixes, and non-finite
   values instead of defaulting to 0.0. *)
let parse_protobuf_duration_seconds (raw : string) : float option =
  let s = String.trim raw in
  let len = String.length s in
  if len < 2 || s.[len - 1] <> 's'
  then None
  else (
    let body_len = len - 1 in
    let is_digit c = c >= '0' && c <= '9' in
    let rec check_digits idx saw_dot digits_before digits_after =
      if idx >= body_len
      then digits_before > 0 && ((not saw_dot) || digits_after > 0)
      else (
        let c = s.[idx] in
        if is_digit c
        then
          if saw_dot
          then check_digits (idx + 1) true digits_before (digits_after + 1)
          else check_digits (idx + 1) false (digits_before + 1) digits_after
        else if c = '.' && not saw_dot
        then check_digits (idx + 1) true digits_before digits_after
        else false)
    in
    if check_digits 0 false 0 0
    then Option.bind (float_of_string_opt (String.sub s 0 body_len)) usable_retry_after
    else None)
;;

let retry_info_delay fields =
  match Option.bind (List.assoc_opt "@type" fields) json_string_opt with
  | Some ("type.googleapis.com/google.rpc.RetryInfo" | "google.rpc.RetryInfo") ->
    Option.bind (List.assoc_opt "retryDelay" fields) (function
      | `String raw -> parse_protobuf_duration_seconds raw
      | `Assoc _ | `List _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null -> None)
  | Some _ | None -> None
;;

let retry_info_in_details fields =
  match List.assoc_opt "details" fields with
  | Some (`List items) ->
    List.find_map
      (function
        | `Assoc df -> retry_info_delay df
        | `List _ | `String _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null -> None)
      items
  | Some (`Assoc _ | `String _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null)
  | None -> None
;;

(* Precedence within an object: numeric retry_after -> numeric retryAfter ->
   google.rpc.RetryInfo retryDelay. *)
let retry_after_in_fields fields =
  match Option.bind (List.assoc_opt "retry_after" fields) json_number_opt with
  | Some _ as v -> v
  | None ->
    (match Option.bind (List.assoc_opt "retryAfter" fields) json_number_opt with
     | Some _ as v -> v
     | None ->
       (match retry_info_delay fields with
        | Some _ as delay -> delay
        | None -> retry_info_in_details fields))
;;

let metadata_raw_of_fields fields =
  match List.assoc_opt "metadata" fields with
  | Some (`Assoc mf) -> Option.bind (List.assoc_opt "raw" mf) json_string_opt
  | Some (`List _ | `String _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null)
  | None -> None
;;

let metadata_raw_in_envelope ~err_fields ~outer_fields =
  match Option.bind err_fields metadata_raw_of_fields with
  | Some _ as raw -> raw
  | None -> metadata_raw_of_fields outer_fields
;;

let rec retry_after_of_json_depth ~depth (json : Yojson.Safe.t) : float option =
  if depth > 2
  then None
  else
    match json with
    | `Assoc fields ->
      let err_fields =
        match List.assoc_opt "error" fields with
        | Some (`Assoc ef) -> Some ef
        | Some (`List _ | `String _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null)
        | None -> None
      in
      let direct =
        match Option.bind err_fields retry_after_in_fields with
        | Some _ as v -> v
        | None -> retry_after_in_fields fields
      in
      (match direct with
       | Some _ as v -> v
       | None ->
         (match metadata_raw_in_envelope ~err_fields ~outer_fields:fields with
          | None -> None
          | Some raw ->
            (match Json_util.from_string_bounded raw with
             | Ok raw_json -> retry_after_of_json_depth ~depth:(depth + 1) raw_json
             | Error _ -> None)))
    | `List items ->
      List.find_map (retry_after_of_json_depth ~depth:(depth + 1)) (List.take 8 items)
    | `String _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null -> None
;;

let retry_after_of_json (json : Yojson.Safe.t) : float option =
  retry_after_of_json_depth ~depth:0 json
;;

let resolve_retry_after ~body ~header : float option =
  let from_body =
    match Json_util.from_string_bounded body with
    | Ok json -> retry_after_of_json json
    | Error _ -> None
  in
  match from_body, Option.bind header usable_retry_after with
  | Some 0., Some seconds when seconds > 0. -> Some seconds
  | Some _, _ -> from_body
  | None, from_header -> from_header
;;

let json_http_status_opt = function
  | `Int n when n >= 400 && n <= 599 -> Some n
  | `Int _ | `Assoc _ | `List _ | `String _ | `Intlit _ | `Float _ | `Bool _ | `Null ->
    None
;;

let http_status_in_fields fields =
  let first_status keys =
    List.find_map
      (fun key -> Option.bind (List.assoc_opt key fields) json_http_status_opt)
      keys
  in
  first_status [ "http_status"; "httpStatus"; "status_code"; "statusCode"; "status"; "code" ]
;;

let rec http_status_of_json_depth ~depth (json : Yojson.Safe.t) : int option =
  if depth > 2
  then None
  else
    match json with
    | `Assoc fields ->
      let err_fields =
        match List.assoc_opt "error" fields with
        | Some (`Assoc ef) -> Some ef
        | Some (`List _ | `String _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null)
        | None -> None
      in
      let direct =
        match Option.bind err_fields http_status_in_fields with
        | Some _ as v -> v
        | None -> http_status_in_fields fields
      in
      (match direct with
       | Some _ as v -> v
       | None ->
         (match metadata_raw_in_envelope ~err_fields ~outer_fields:fields with
          | None -> None
          | Some raw ->
            (match Json_util.from_string_bounded raw with
             | Ok raw_json -> http_status_of_json_depth ~depth:(depth + 1) raw_json
             | Error _ -> None)))
    | `List _ | `String _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null -> None
;;

let http_status_of_json (json : Yojson.Safe.t) : int option =
  http_status_of_json_depth ~depth:0 json
;;

(* [error.details] comes in two shapes. Google sends a list of ErrorInfo
   objects whose [reason] names the refusal. Anthropic sends one object whose
   string [error_code] names it, e.g. [enforced_spend_limit_reached] on the 429
   for the monthly spend cap
   (https://platform.claude.com/docs/en/api/errors#error-codes).
   Returns the codes and the reasons. *)
let detail_codes_and_reasons (details : Yojson.Safe.t option) : string list * string list =
  match details with
  | Some (`List items) ->
    ( []
    , List.filter_map
        (function
          | `Assoc df -> Option.bind (List.assoc_opt "reason" df) json_string_opt
          | `List _ | `String _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null -> None)
        items )
  | Some (`Assoc df) ->
    Option.to_list (Option.bind (List.assoc_opt "error_code" df) json_string_opt), []
  | Some (`String _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null) | None -> [], []
;;

(* Muse ACP states a spent subscription as an object of its own,
   [error.data.error.quota = {"limitKind":"tierLimit","resetsAtMs":1798416000000}]:
   the MSP [QuotaDetail] ([muse schema generate-json-schema], Muse Code 1.5.1).
   The object is the refusal. [limitKind] is an open list, so its value is not
   matched. The result is in Unix seconds. *)
let quota_reset_in_fields fields =
  match List.assoc_opt "quota" fields with
  | Some (`Assoc quota) ->
    let limit_kind = Option.bind (List.assoc_opt "limitKind" quota) json_string_opt in
    let resets_at_ms =
      Option.bind (List.assoc_opt "resetsAtMs" quota) json_positive_int_opt
    in
    (match limit_kind, resets_at_ms with
     | Some _, Some ms -> Some (float_of_int ms /. 1000.)
     | None, (Some _ | None) | Some _, None -> None)
  | Some (`List _ | `String _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null)
  | None -> None
;;

let signals_of_object_fields fields : error_signals =
  let detail_codes, detail_reasons =
    detail_codes_and_reasons (List.assoc_opt "details" fields)
  in
  let codes =
    List.filter_map
      (fun key -> Option.bind (List.assoc_opt key fields) json_code_string_opt)
      [ "code"; "error_code" ]
    @ detail_codes
  in
  let top_type = Option.bind (List.assoc_opt "type" fields) json_string_opt in
  let err_type = Option.bind (List.assoc_opt "error_type" fields) json_string_opt in
  (* Muse ACP puts its turn failure class in [error.data.error.kind], one of
     the MSP [TurnErrorKind] values ([muse schema generate-json-schema]),
     e.g. ["contextOverflow"] or ["modelError"]. It is a typed field, read the
     same way as [type]. *)
  let kind_type = Option.bind (List.assoc_opt "kind" fields) json_string_opt in
  let metadata_fields =
    match List.assoc_opt "metadata" fields with
    | Some (`Assoc mf) -> Some mf
    | Some (`List _ | `String _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null)
    | None -> None
  in
  let meta_type =
    Option.bind metadata_fields (fun mf ->
      Option.bind (List.assoc_opt "error_type" mf) json_string_opt)
  in
  let types = List.filter_map Fun.id [ top_type; err_type; kind_type; meta_type ] in
  let statuses =
    match Option.bind (List.assoc_opt "status" fields) json_string_opt with
    | Some s -> [ s ]
    | None -> []
  in
  let direct_message = Option.bind (List.assoc_opt "message" fields) json_string_opt in
  let flat_error_message =
    match List.assoc_opt "error" fields with
    | Some (`String _ as s) -> json_string_opt s
    | Some (`Assoc _ | `List _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null)
    | None -> None
  in
  let messages = List.filter_map Fun.id [ direct_message; flat_error_message ] in
  let n_ctx = Option.bind (List.assoc_opt "n_ctx" fields) json_positive_int_opt in
  let quota_resets_at = quota_reset_in_fields fields in
  { codes; types; statuses; detail_reasons; messages; n_ctx; quota_resets_at }
;;

let rec extract_signals_from_json ~depth (json : Yojson.Safe.t) : error_signals =
  if depth > 2
  then empty_signals
  else
    match json with
    | `Assoc fields ->
      let err_fields =
        match List.assoc_opt "error" fields with
        | Some (`Assoc ef) -> Some ef
        | Some (`List _ | `String _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null)
        | None -> None
      in
      let outer = signals_of_object_fields fields in
      let base =
        match err_fields with
        | Some ef -> merge_signals (signals_of_object_fields ef) outer
        | None -> outer
      in
      (* OpenRouter embeds the upstream provider's structured JSON error object
         as a string inside [error.metadata.raw]. Parse it as JSON with the same
         structured extractor so upstream error codes/types survive proxying. *)
      let nested =
        match metadata_raw_in_envelope ~err_fields ~outer_fields:fields with
        | None -> empty_signals
        | Some raw ->
          (match Json_util.from_string_bounded raw with
           | Ok raw_json -> extract_signals_from_json ~depth:(depth + 1) raw_json
           | Error _ -> empty_signals)
      in
      merge_signals base nested
    | `List _ | `String _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null ->
      empty_signals
;;

let signals_of_json (json : Yojson.Safe.t) : error_signals =
  extract_signals_from_json ~depth:0 json
;;

(* The HTTP JSON signal extractor for {!Retry.classify_structured_refusal} /
   {!Retry.classify_error}. It reads one object -- [error], or the top level
   when there is none -- and its [metadata.raw]. The non-HTTP / ACP helpers use
   the wider {!signals_of_json}, which also merges the outer object and reads
   [error_code], [error_type] and [kind]. *)
let rec extract_http_signals_from_json ~depth (json : Yojson.Safe.t) : error_signals =
  if depth > 2
  then empty_signals
  else
    match json with
    | `Assoc fields ->
      let err_obj =
        match List.assoc_opt "error" fields with
        | Some (`Assoc err_fields) -> err_fields
        | Some (`List _ | `String _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null)
        | None -> fields
      in
      let detail_codes, detail_reasons =
        detail_codes_and_reasons (List.assoc_opt "details" err_obj)
      in
      let codes =
        Option.to_list (Option.bind (List.assoc_opt "code" err_obj) json_code_string_opt)
        @ detail_codes
      in
      let top_type = Option.bind (List.assoc_opt "type" err_obj) json_string_opt in
      let metadata_fields =
        match List.assoc_opt "metadata" err_obj with
        | Some (`Assoc mf) -> Some mf
        | Some (`List _ | `String _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null)
        | None -> None
      in
      let meta_type =
        Option.bind metadata_fields (fun mf ->
          Option.bind (List.assoc_opt "error_type" mf) json_string_opt)
      in
      let types = List.filter_map Fun.id [ top_type; meta_type ] in
      let statuses =
        match Option.bind (List.assoc_opt "status" err_obj) json_string_opt with
        | Some s -> [ s ]
        | None -> []
      in
      let messages =
        match Option.bind (List.assoc_opt "message" err_obj) json_string_opt with
        | Some m -> [ m ]
        | None -> []
      in
      let n_ctx = Option.bind (List.assoc_opt "n_ctx" err_obj) json_positive_int_opt in
      let base =
        { codes
        ; types
        ; statuses
        ; detail_reasons
        ; messages
        ; n_ctx
        ; quota_resets_at = None
        }
      in
      let nested =
        match
          Option.bind metadata_fields (fun mf ->
            Option.bind (List.assoc_opt "raw" mf) json_string_opt)
        with
        | None -> empty_signals
        | Some raw ->
          (match Json_util.from_string_bounded raw with
           | Ok raw_json -> extract_http_signals_from_json ~depth:(depth + 1) raw_json
           | Error _ -> empty_signals)
      in
      merge_signals base nested
    | `List _ | `String _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null ->
      empty_signals
;;

let http_signals_of_body (body : string) : error_signals =
  match Json_util.from_string_bounded body with
  | Ok json -> extract_http_signals_from_json ~depth:0 json
  | Error _ -> empty_signals
;;
