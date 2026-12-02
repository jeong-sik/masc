(** Declarative external vendor API error wire-signal catalog. *)

module String_set = Set.Make (String)
module String_map = Map.Make (String)

module Key_value_set = Set.Make (struct
    type t = string * string

    let compare (k1, v1) (k2, v2) =
      match String.compare k1 k2 with
      | 0 -> String.compare v1 v2
      | c -> c
    ;;
  end)

let ( let* ) = Result.bind

type glm_code_class =
  | Glm_auth_error
  | Glm_rate_limited
  | Glm_quota_exceeded
  | Glm_server_error
  | Glm_invalid_request
  | Glm_context_overflow

type t =
  { http_context_overflow_codes : String_set.t
  ; http_context_overflow_types : String_set.t
  ; http_context_overflow_reasons : String_set.t
  ; http_quota_codes : String_set.t
  ; http_quota_types : String_set.t
  ; http_quota_reasons : String_set.t
  ; structured_context_overflow_codes : String_set.t
  ; structured_context_overflow_types : String_set.t
  ; structured_context_overflow_reasons : String_set.t
  ; structured_quota_codes : String_set.t
  ; structured_quota_types : String_set.t
  ; structured_quota_reasons : String_set.t
  ; structured_rate_limit_tokens : String_set.t
  ; structured_auth_tokens : String_set.t
  ; structured_authorization_tokens : String_set.t
  ; structured_unavailable_tokens : String_set.t
  ; exact_machine_wire_tokens : String_set.t
  ; account_quota_key_value_reasons : Key_value_set.t
  ; glm_codes : glm_code_class String_map.t
  ; gemini_cached_content_markers : string list
  }

let normalize_lower s = String.lowercase_ascii (String.trim s)
let normalize_upper s = String.uppercase_ascii (String.trim s)

let is_ascii_ident_char = function
  | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' -> true
  | _ -> false
;;

let expected_sections =
  [ "context_overflow"
  ; "account_quota"
  ; "rate_limit"
  ; "auth_error"
  ; "authorization_error"
  ; "provider_unavailable"
  ; "glm"
  ; "gemini_cached_content"
  ]
;;

let validate_top_level_sections toml =
  let* keys =
    match Otoml.list_table_keys_result toml with
    | Ok ks -> Ok ks
    | Error msg -> Error ("vendor error catalog root must be a TOML table: " ^ msg)
  in
  let unknown = List.filter (fun k -> not (List.mem k expected_sections)) keys in
  if unknown <> []
  then
    Error
      (Printf.sprintf
         "vendor error catalog contains unknown section(s): %s"
         (String.concat ", " unknown))
  else (
    let missing = List.filter (fun k -> not (List.mem k keys)) expected_sections in
    if missing <> []
    then
      Error
        (Printf.sprintf
           "vendor error catalog missing required section(s): %s"
           (String.concat ", " missing))
    else Ok ())
;;

let require_section_table toml ~section ~allowed_keys =
  let* section_toml =
    match Otoml.find_result toml Otoml.get_value [ section ] with
    | Ok v -> Ok v
    | Error msg ->
      Error (Printf.sprintf "vendor error catalog missing section [%s]: %s" section msg)
  in
  let* keys =
    match Otoml.list_table_keys_result section_toml with
    | Ok ks -> Ok ks
    | Error msg ->
      Error (Printf.sprintf "vendor error catalog [%s] must be a table: %s" section msg)
  in
  let unknown = List.filter (fun k -> not (List.mem k allowed_keys)) keys in
  if unknown <> []
  then
    Error
      (Printf.sprintf
         "vendor error catalog [%s] contains unknown key(s): %s"
         section
         (String.concat ", " unknown))
  else Ok section_toml
;;

let parse_non_empty_string_array ~section ~field section_toml =
  match Otoml.find_result section_toml (Otoml.get_array Otoml.get_string) [ field ] with
  | Error msg ->
    Error
      (Printf.sprintf
         "vendor error catalog [%s].%s expected string array: %s"
         section
         field
         msg)
  | Ok [] ->
    Error
      (Printf.sprintf
         "vendor error catalog [%s].%s must contain at least one entry"
         section
         field)
  | Ok items -> Ok items
;;

let parse_string_set ~section ~field ~normalize section_toml =
  let* items = parse_non_empty_string_array ~section ~field section_toml in
  let rec loop seen = function
    | [] -> Ok seen
    | raw :: rest ->
      let trimmed = String.trim raw in
      if trimmed = ""
      then
        Error
          (Printf.sprintf
             "vendor error catalog [%s].%s entries must not be empty"
             section
             field)
      else if not (String.equal raw trimmed)
      then
        Error
          (Printf.sprintf
             "vendor error catalog [%s].%s entry %S must not have leading or trailing \
              whitespace"
             section
             field
             raw)
      else (
        let canonical = normalize raw in
        if String_set.mem canonical seen
        then
          Error
            (Printf.sprintf
               "vendor error catalog [%s].%s contains duplicate entry %S"
               section
               field
               raw)
        else loop (String_set.add canonical seen) rest)
  in
  loop String_set.empty items
;;

let parse_lowercase_markers ~section ~field section_toml =
  let* items = parse_non_empty_string_array ~section ~field section_toml in
  let rec loop seen acc = function
    | [] -> Ok (List.rev acc)
    | raw :: rest ->
      let trimmed = String.trim raw in
      if trimmed = ""
      then
        Error
          (Printf.sprintf
             "vendor error catalog [%s].%s entries must not be empty"
             section
             field)
      else if not (String.equal raw trimmed)
      then
        Error
          (Printf.sprintf
             "vendor error catalog [%s].%s entry %S must not have leading or trailing \
              whitespace"
             section
             field
             raw)
      else if not (String.equal raw (String.lowercase_ascii raw))
      then
        Error
          (Printf.sprintf
             "vendor error catalog [%s].%s entry %S must be lowercase"
             section
             field
             raw)
      else if String_set.mem raw seen
      then
        Error
          (Printf.sprintf
             "vendor error catalog [%s].%s contains duplicate entry %S"
             section
             field
             raw)
      else loop (String_set.add raw seen) (raw :: acc) rest
  in
  loop String_set.empty [] items
;;

let parse_key_value_reason ~section ~field raw =
  match String.split_on_char '=' raw with
  | [ key; value ] ->
    if String.length key > 0
       && String.length value > 0
       && String.for_all is_ascii_ident_char key
       && String.for_all is_ascii_ident_char value
    then Ok (String.lowercase_ascii key, value)
    else
      Error
        (Printf.sprintf
           "vendor error catalog [%s].%s entry %S must have exact ASCII identifier \
            \"key=VALUE\" format"
           section
           field
           raw)
  | [] | [ _ ] | _ :: _ :: _ :: _ ->
    Error
      (Printf.sprintf
         "vendor error catalog [%s].%s entry %S must have exact ASCII identifier \
          \"key=VALUE\" format"
         section
         field
         raw)
;;

let parse_key_value_reasons ~section ~field section_toml =
  let* items = parse_non_empty_string_array ~section ~field section_toml in
  let rec loop seen = function
    | [] -> Ok seen
    | raw :: rest ->
      let* pair = parse_key_value_reason ~section ~field raw in
      if Key_value_set.mem pair seen
      then
        Error
          (Printf.sprintf
             "vendor error catalog [%s].%s contains duplicate entry %S"
             section
             field
             raw)
      else loop (Key_value_set.add pair seen) rest
  in
  loop Key_value_set.empty items
;;

let lowercase_set set =
  String_set.fold
    (fun elt acc -> String_set.add (String.lowercase_ascii elt) acc)
    set
    String_set.empty
;;

let check_disjoint_sets ~label_a ~set_a ~label_b ~set_b =
  match String_set.min_elt_opt (String_set.inter set_a set_b) with
  | None -> Ok ()
  | Some dup ->
    Error
      (Printf.sprintf
         "vendor error catalog conflict: %S appears in both %s and %s"
         dup
         label_a
         label_b)
;;

let rec check_pairwise_disjoint = function
  | [] | [ _ ] -> Ok ()
  | (label_a, set_a) :: rest ->
    let rec check_against = function
      | [] -> Ok ()
      | (label_b, set_b) :: tl ->
        let* () = check_disjoint_sets ~label_a ~set_a ~label_b ~set_b in
        check_against tl
    in
    let* () = check_against rest in
    check_pairwise_disjoint rest
;;

let check_machine_tokens_backed ~section ~machine_tokens ~structured_lower =
  let unbacked =
    String_set.fold
      (fun tok acc ->
         if String_set.mem (String.lowercase_ascii tok) structured_lower
         then acc
         else tok :: acc)
      machine_tokens
      []
  in
  match List.rev unbacked with
  | [] -> Ok ()
  | first :: _ ->
    Error
      (Printf.sprintf
         "vendor error catalog [%s].machine_wire_tokens entry %S is not matched by any \
          structured [%s] table"
         section
         first
         section)
;;

let check_key_value_reasons_backed ~section ~kv_reasons ~structured_reasons =
  let unbacked =
    Key_value_set.fold
      (fun (k, v) acc ->
         if String_set.mem (String.uppercase_ascii v) structured_reasons
         then acc
         else (k ^ "=" ^ v) :: acc)
      kv_reasons
      []
  in
  match List.rev unbacked with
  | [] -> Ok ()
  | first :: _ ->
    Error
      (Printf.sprintf
         "vendor error catalog [%s].key_value_reasons entry %S value is not present in \
          [%s].structured_reasons"
         section
         first
         section)
;;

let build_glm_code_map class_sets =
  let rec add_all acc = function
    | [] -> Ok acc
    | (label, cls, codes) :: rest ->
      let* next =
        String_set.fold
          (fun code acc_res ->
             let* map = acc_res in
             if String_map.mem code map
             then
               Error
                 (Printf.sprintf
                    "vendor error catalog [glm] conflict: code %S declared in multiple \
                     classes including %s"
                    code
                    label)
             else Ok (String_map.add code cls map))
          codes
          (Ok acc)
      in
      add_all next rest
  in
  add_all String_map.empty class_sets
;;

let parse_toml (contents : string) : (t, string) result =
  let* toml =
    match Otoml.Parser.from_string_result contents with
    | Ok t -> Ok t
    | Error msg -> Error ("vendor error catalog TOML parse error: " ^ msg)
  in
  let* () = validate_top_level_sections toml in
  (* [context_overflow] *)
  let* co_tbl =
    require_section_table
      toml
      ~section:"context_overflow"
      ~allowed_keys:
        [ "http_codes"
        ; "http_types"
        ; "http_reasons"
        ; "structured_codes"
        ; "structured_types"
        ; "structured_reasons"
        ; "machine_wire_tokens"
        ]
  in
  let* http_context_overflow_codes =
    parse_string_set ~section:"context_overflow" ~field:"http_codes" ~normalize:Fun.id co_tbl
  in
  let* http_context_overflow_types =
    parse_string_set ~section:"context_overflow" ~field:"http_types" ~normalize:Fun.id co_tbl
  in
  let* http_context_overflow_reasons =
    parse_string_set
      ~section:"context_overflow"
      ~field:"http_reasons"
      ~normalize:Fun.id
      co_tbl
  in
  let* structured_context_overflow_codes =
    parse_string_set
      ~section:"context_overflow"
      ~field:"structured_codes"
      ~normalize:String.lowercase_ascii
      co_tbl
  in
  let* structured_context_overflow_types =
    parse_string_set
      ~section:"context_overflow"
      ~field:"structured_types"
      ~normalize:String.lowercase_ascii
      co_tbl
  in
  let* structured_context_overflow_reasons =
    parse_string_set
      ~section:"context_overflow"
      ~field:"structured_reasons"
      ~normalize:String.uppercase_ascii
      co_tbl
  in
  let* co_machine_tokens =
    parse_string_set
      ~section:"context_overflow"
      ~field:"machine_wire_tokens"
      ~normalize:Fun.id
      co_tbl
  in
  (* [account_quota] *)
  let* aq_tbl =
    require_section_table
      toml
      ~section:"account_quota"
      ~allowed_keys:
        [ "http_codes"
        ; "http_types"
        ; "http_reasons"
        ; "structured_codes"
        ; "structured_types"
        ; "structured_reasons"
        ; "machine_wire_tokens"
        ; "key_value_reasons"
        ]
  in
  let* http_quota_codes =
    parse_string_set ~section:"account_quota" ~field:"http_codes" ~normalize:Fun.id aq_tbl
  in
  let* http_quota_types =
    parse_string_set ~section:"account_quota" ~field:"http_types" ~normalize:Fun.id aq_tbl
  in
  let* http_quota_reasons =
    parse_string_set ~section:"account_quota" ~field:"http_reasons" ~normalize:Fun.id aq_tbl
  in
  let* structured_quota_codes =
    parse_string_set
      ~section:"account_quota"
      ~field:"structured_codes"
      ~normalize:String.lowercase_ascii
      aq_tbl
  in
  let* structured_quota_types =
    parse_string_set
      ~section:"account_quota"
      ~field:"structured_types"
      ~normalize:String.lowercase_ascii
      aq_tbl
  in
  let* structured_quota_reasons =
    parse_string_set
      ~section:"account_quota"
      ~field:"structured_reasons"
      ~normalize:String.uppercase_ascii
      aq_tbl
  in
  let* aq_machine_tokens =
    parse_string_set
      ~section:"account_quota"
      ~field:"machine_wire_tokens"
      ~normalize:Fun.id
      aq_tbl
  in
  let* account_quota_key_value_reasons =
    parse_key_value_reasons ~section:"account_quota" ~field:"key_value_reasons" aq_tbl
  in
  (* [rate_limit], [auth_error], [authorization_error], [provider_unavailable] *)
  let parse_token_section section =
    let* tbl =
      require_section_table
        toml
        ~section
        ~allowed_keys:[ "structured_tokens"; "machine_wire_tokens" ]
    in
    let* structured =
      parse_string_set
        ~section
        ~field:"structured_tokens"
        ~normalize:String.lowercase_ascii
        tbl
    in
    let* machine =
      parse_string_set ~section ~field:"machine_wire_tokens" ~normalize:Fun.id tbl
    in
    Ok (structured, machine)
  in
  let* structured_rate_limit_tokens, rl_machine_tokens = parse_token_section "rate_limit" in
  let* structured_auth_tokens, auth_machine_tokens = parse_token_section "auth_error" in
  let* structured_authorization_tokens, authz_machine_tokens =
    parse_token_section "authorization_error"
  in
  let* structured_unavailable_tokens, unavail_machine_tokens =
    parse_token_section "provider_unavailable"
  in
  (* [glm] *)
  let* glm_tbl =
    require_section_table
      toml
      ~section:"glm"
      ~allowed_keys:
        [ "auth_error"
        ; "rate_limited"
        ; "quota_exceeded"
        ; "server_error"
        ; "invalid_request"
        ; "context_overflow"
        ]
  in
  let* glm_auth =
    parse_string_set ~section:"glm" ~field:"auth_error" ~normalize:Fun.id glm_tbl
  in
  let* glm_rate =
    parse_string_set ~section:"glm" ~field:"rate_limited" ~normalize:Fun.id glm_tbl
  in
  let* glm_quota =
    parse_string_set ~section:"glm" ~field:"quota_exceeded" ~normalize:Fun.id glm_tbl
  in
  let* glm_server =
    parse_string_set ~section:"glm" ~field:"server_error" ~normalize:Fun.id glm_tbl
  in
  let* glm_invalid =
    parse_string_set ~section:"glm" ~field:"invalid_request" ~normalize:Fun.id glm_tbl
  in
  let* glm_overflow =
    parse_string_set ~section:"glm" ~field:"context_overflow" ~normalize:Fun.id glm_tbl
  in
  let* glm_codes =
    build_glm_code_map
      [ "auth_error", Glm_auth_error, glm_auth
      ; "rate_limited", Glm_rate_limited, glm_rate
      ; "quota_exceeded", Glm_quota_exceeded, glm_quota
      ; "server_error", Glm_server_error, glm_server
      ; "invalid_request", Glm_invalid_request, glm_invalid
      ; "context_overflow", Glm_context_overflow, glm_overflow
      ]
  in
  (* [gemini_cached_content] *)
  let* gemini_tbl =
    require_section_table
      toml
      ~section:"gemini_cached_content"
      ~allowed_keys:[ "markers" ]
  in
  let* gemini_cached_content_markers =
    parse_lowercase_markers ~section:"gemini_cached_content" ~field:"markers" gemini_tbl
  in
  (* Cross-class disjointness invariants *)
  let* () =
    check_disjoint_sets
      ~label_a:"context_overflow.http_codes"
      ~set_a:http_context_overflow_codes
      ~label_b:"account_quota.http_codes"
      ~set_b:http_quota_codes
  in
  let* () =
    check_disjoint_sets
      ~label_a:"context_overflow.http_types"
      ~set_a:http_context_overflow_types
      ~label_b:"account_quota.http_types"
      ~set_b:http_quota_types
  in
  let* () =
    check_disjoint_sets
      ~label_a:"context_overflow.http_reasons"
      ~set_a:http_context_overflow_reasons
      ~label_b:"account_quota.http_reasons"
      ~set_b:http_quota_reasons
  in
  let co_structured_lower =
    String_set.union
      structured_context_overflow_codes
      (String_set.union
         structured_context_overflow_types
         (lowercase_set structured_context_overflow_reasons))
  in
  let aq_structured_lower =
    String_set.union
      structured_quota_codes
      (String_set.union
         structured_quota_types
         (lowercase_set structured_quota_reasons))
  in
  let* () =
    check_pairwise_disjoint
      [ "context_overflow", co_structured_lower
      ; "account_quota", aq_structured_lower
      ; "rate_limit", structured_rate_limit_tokens
      ; "auth_error", structured_auth_tokens
      ; "authorization_error", structured_authorization_tokens
      ; "provider_unavailable", structured_unavailable_tokens
      ]
  in
  let* () =
    check_pairwise_disjoint
      [ "context_overflow.machine_wire_tokens", lowercase_set co_machine_tokens
      ; "account_quota.machine_wire_tokens", lowercase_set aq_machine_tokens
      ; "rate_limit.machine_wire_tokens", lowercase_set rl_machine_tokens
      ; "auth_error.machine_wire_tokens", lowercase_set auth_machine_tokens
      ; "authorization_error.machine_wire_tokens", lowercase_set authz_machine_tokens
      ; "provider_unavailable.machine_wire_tokens", lowercase_set unavail_machine_tokens
      ]
  in
  let* () =
    check_machine_tokens_backed
      ~section:"context_overflow"
      ~machine_tokens:co_machine_tokens
      ~structured_lower:co_structured_lower
  in
  let* () =
    check_machine_tokens_backed
      ~section:"account_quota"
      ~machine_tokens:aq_machine_tokens
      ~structured_lower:aq_structured_lower
  in
  let* () =
    check_machine_tokens_backed
      ~section:"rate_limit"
      ~machine_tokens:rl_machine_tokens
      ~structured_lower:structured_rate_limit_tokens
  in
  let* () =
    check_machine_tokens_backed
      ~section:"auth_error"
      ~machine_tokens:auth_machine_tokens
      ~structured_lower:structured_auth_tokens
  in
  let* () =
    check_machine_tokens_backed
      ~section:"authorization_error"
      ~machine_tokens:authz_machine_tokens
      ~structured_lower:structured_authorization_tokens
  in
  let* () =
    check_machine_tokens_backed
      ~section:"provider_unavailable"
      ~machine_tokens:unavail_machine_tokens
      ~structured_lower:structured_unavailable_tokens
  in
  let* () =
    check_key_value_reasons_backed
      ~section:"account_quota"
      ~kv_reasons:account_quota_key_value_reasons
      ~structured_reasons:structured_quota_reasons
  in
  let exact_machine_wire_tokens =
    List.fold_left
      String_set.union
      String_set.empty
      [ co_machine_tokens
      ; aq_machine_tokens
      ; rl_machine_tokens
      ; auth_machine_tokens
      ; authz_machine_tokens
      ; unavail_machine_tokens
      ]
  in
  Ok
    { http_context_overflow_codes
    ; http_context_overflow_types
    ; http_context_overflow_reasons
    ; http_quota_codes
    ; http_quota_types
    ; http_quota_reasons
    ; structured_context_overflow_codes
    ; structured_context_overflow_types
    ; structured_context_overflow_reasons
    ; structured_quota_codes
    ; structured_quota_types
    ; structured_quota_reasons
    ; structured_rate_limit_tokens
    ; structured_auth_tokens
    ; structured_authorization_tokens
    ; structured_unavailable_tokens
    ; exact_machine_wire_tokens
    ; account_quota_key_value_reasons
    ; glm_codes
    ; gemini_cached_content_markers
    }
;;

let embedded_toml = Vendor_error_catalog_embedded.contents

let default =
  match parse_toml embedded_toml with
  | Ok catalog -> catalog
  | Error msg ->
    invalid_arg ("Vendor_error_catalog: invalid embedded vendor_errors.toml: " ^ msg)
;;

let is_http_context_overflow_code ?(catalog = default) code =
  String_set.mem code catalog.http_context_overflow_codes
;;

let is_http_context_overflow_type ?(catalog = default) t =
  String_set.mem t catalog.http_context_overflow_types
;;

let is_http_context_overflow_reason ?(catalog = default) reason =
  String_set.mem reason catalog.http_context_overflow_reasons
;;

let is_http_quota_code ?(catalog = default) code =
  String_set.mem code catalog.http_quota_codes
;;

let is_http_quota_type ?(catalog = default) t =
  String_set.mem t catalog.http_quota_types
;;

let is_http_quota_reason ?(catalog = default) reason =
  String_set.mem reason catalog.http_quota_reasons
;;

let is_structured_context_overflow_code ?(catalog = default) code =
  String_set.mem (normalize_lower code) catalog.structured_context_overflow_codes
;;

let is_structured_context_overflow_type ?(catalog = default) t =
  String_set.mem (normalize_lower t) catalog.structured_context_overflow_types
;;

let is_structured_context_overflow_reason ?(catalog = default) reason =
  String_set.mem (normalize_upper reason) catalog.structured_context_overflow_reasons
;;

let is_structured_quota_code ?(catalog = default) code =
  String_set.mem (normalize_lower code) catalog.structured_quota_codes
;;

let is_structured_quota_type ?(catalog = default) t =
  String_set.mem (normalize_lower t) catalog.structured_quota_types
;;

let is_structured_quota_reason ?(catalog = default) reason =
  String_set.mem (normalize_upper reason) catalog.structured_quota_reasons
;;

let is_structured_rate_limit_token ?(catalog = default) value =
  String_set.mem (normalize_lower value) catalog.structured_rate_limit_tokens
;;

let is_structured_auth_token ?(catalog = default) value =
  String_set.mem (normalize_lower value) catalog.structured_auth_tokens
;;

let is_structured_authorization_token ?(catalog = default) value =
  String_set.mem (normalize_lower value) catalog.structured_authorization_tokens
;;

let is_structured_unavailable_token ?(catalog = default) value =
  String_set.mem (normalize_lower value) catalog.structured_unavailable_tokens
;;

let is_exact_machine_wire_token ?(catalog = default) token =
  String_set.mem token catalog.exact_machine_wire_tokens
;;

let is_account_quota_key_value_reason ?(catalog = default) key value =
  Key_value_set.mem (String.lowercase_ascii key, value) catalog.account_quota_key_value_reasons
;;

let classify_glm_code ?(catalog = default) code =
  String_map.find_opt code catalog.glm_codes
;;

let gemini_cached_content_markers ?(catalog = default) () =
  catalog.gemini_cached_content_markers
;;
