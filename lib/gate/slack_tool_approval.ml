type decision =
  | Approve
  | Deny

let decision_to_string = function
  | Approve -> "approve"
  | Deny -> "deny"

let decision_of_string = function
  | "approve" -> Some Approve
  | "deny" -> Some Deny
  | _ -> None

let approve_action_id = "masc_tool_approval_approve"
let deny_action_id = "masc_tool_approval_deny"

type button_kind =
  | Approve_button
  | Deny_button

let button_kind_of_action_id = function
  | id when String.equal id approve_action_id -> Some Approve_button
  | id when String.equal id deny_action_id -> Some Deny_button
  | _ -> None

type action =
  { keeper_name : string
  ; approval_id : string
  ; decision : decision
  }

(* Slack's hard limit on a Block Kit button's [value]. *)
let max_value_length = 2000

(* Slack's hard limit on a [section] block's mrkdwn [text]. *)
let max_section_text_codepoints = 3000

let max_tool_name_codepoints = 120
let max_question_codepoints = 400
let max_because_codepoints = 300
let max_args_preview_codepoints = 600
let max_actor_codepoints = 80
let max_fallback_codepoints = 300

let keeper_key = "keeper"
let approval_id_key = "approval_id"
let decision_key = "decision"

let encode_value ~keeper_name ~approval_id decision =
  Yojson.Safe.to_string
    (`Assoc
       [ keeper_key, `String keeper_name
       ; approval_id_key, `String approval_id
       ; decision_key, `String (decision_to_string decision)
       ])

let is_known_key key =
  String.equal key keeper_key
  || String.equal key approval_id_key
  || String.equal key decision_key

let exact_string_member key fields =
  match List.filter (fun (k, _) -> String.equal k key) fields with
  | [ (_, `String text) ] -> Ok text
  | [ (_, _) ] -> Error (Printf.sprintf "%s is not a string" key)
  | [] -> Error (Printf.sprintf "%s is missing" key)
  | _ :: _ :: _ -> Error (Printf.sprintf "%s is duplicated" key)

let ( let* ) = Result.bind

let of_value text =
  match Yojson.Safe.from_string text with
  | exception Yojson.Json_error detail -> Error ("value is not JSON: " ^ detail)
  | `Assoc fields ->
    (match List.find_opt (fun (k, _) -> not (is_known_key k)) fields with
     | Some (unknown, _) -> Error (Printf.sprintf "unexpected field %S" unknown)
     | None ->
       let* keeper_name = exact_string_member keeper_key fields in
       let* approval_id = exact_string_member approval_id_key fields in
       let* decision_text = exact_string_member decision_key fields in
       if String.equal (String.trim keeper_name) "" then
         Error "keeper is empty"
       else if String.equal (String.trim approval_id) "" then
         Error "approval_id is empty"
       else
         (match decision_of_string decision_text with
          | Some decision -> Ok { keeper_name; approval_id; decision }
          | None -> Error (Printf.sprintf "unknown decision %S" decision_text)))
  | _ -> Error "value is not a JSON object"

let escape_mrkdwn s =
  let buf = Buffer.create (String.length s) in
  String.iter
    (function
      | '&' -> Buffer.add_string buf "&amp;"
      | '<' -> Buffer.add_string buf "&lt;"
      | '>' -> Buffer.add_string buf "&gt;"
      | c -> Buffer.add_char buf c)
    s;
  Buffer.contents buf

let truncate_codepoints ~limit s =
  let len = String.length s in
  if limit <= 0 || len = 0 then ""
  else
    let rec walk pos count =
      if pos >= len then None
      else if count >= limit then Some pos
      else
        let dec = String.get_utf_8_uchar s pos in
        let step = min (max 1 (Uchar.utf_decode_length dec)) (len - pos) in
        walk (pos + step) (count + 1)
    in
    match walk 0 0 with
    | None -> s
    | Some _ ->
      let keep = max 0 (limit - 1) in
      (match walk 0 (limit - keep) with
       | Some cut -> String.sub s 0 cut ^ "…"
       | None -> s)

(* Redact JSON arguments structurally first when valid JSON so sensitive keys
   are masked leaf-by-leaf before any truncation, then pass through text
   pattern redaction. *)
let redact_args args =
  let trimmed = String.trim args in
  if String.equal trimmed "" then ""
  else
    match Yojson.Safe.from_string trimmed with
    | exception Yojson.Json_error _ -> Secret_patterns.redact_text trimmed
    | json ->
      Secret_patterns.redact_json_strings json
      |> Yojson.Safe.to_string
      |> Secret_patterns.redact_text

(* Prevent embedded triple-backticks (including runs of 5+ backticks) in tool
   args from breaking out of a fenced Slack mrkdwn code block and injecting
   links or mentions. Inserts a space before every third consecutive backtick
   so no run of 3 backticks can ever appear in the output. *)
let sanitize_code_preview s =
  let escaped = escape_mrkdwn s in
  let len = String.length escaped in
  let buf = Buffer.create len in
  let rec loop i backtick_run =
    if i >= len then ()
    else
      match escaped.[i] with
      | '`' ->
        if backtick_run = 2 then (
          Buffer.add_char buf ' ';
          Buffer.add_char buf '`';
          loop (i + 1) 1)
        else (
          Buffer.add_char buf '`';
          loop (i + 1) (backtick_run + 1))
      | ch ->
        Buffer.add_char buf ch;
        loop (i + 1) 0
  in
  loop 0 0;
  Buffer.contents buf

let section_block mrkdwn_text =
  `Assoc
    [ "type", `String "section"
    ; ( "text"
      , `Assoc
          [ "type", `String "mrkdwn"
          ; "text", `String (truncate_codepoints ~limit:max_section_text_codepoints mrkdwn_text)
          ] )
    ]

let button_element ~action_id ~label ~style ~value =
  `Assoc
    [ "type", `String "button"
    ; "action_id", `String action_id
    ; "text", `Assoc [ "type", `String "plain_text"; "text", `String label ]
    ; "style", `String style
    ; "value", `String value
    ]

let prompt_blocks ~keeper_name ~approval_id ~tool_call_name ~args ~question ~because =
  if
    String.equal (String.trim keeper_name) ""
    || String.equal (String.trim approval_id) ""
  then None
  else
    let approve_val = encode_value ~keeper_name ~approval_id Approve in
    let deny_val = encode_value ~keeper_name ~approval_id Deny in
    if
      String.length approve_val > max_value_length
      || String.length deny_val > max_value_length
    then None
    else
      let tool_clean =
        Secret_patterns.redact_text tool_call_name
        |> String.trim
        |> escape_mrkdwn
        |> truncate_codepoints ~limit:max_tool_name_codepoints
      in
      let question_clean =
        Secret_patterns.redact_text question
        |> String.trim
        |> escape_mrkdwn
        |> truncate_codepoints ~limit:max_question_codepoints
      in
      let because_clean =
        Secret_patterns.redact_text because
        |> String.trim
        |> escape_mrkdwn
        |> truncate_codepoints ~limit:max_because_codepoints
      in
      let args_clean =
        redact_args args
        |> sanitize_code_preview
        |> truncate_codepoints ~limit:max_args_preview_codepoints
      in
      let lines =
        [ Printf.sprintf ":lock: *도구 실행 승인 요청* — `%s`" tool_clean ]
        @ (if String.equal question_clean "" then [] else [ question_clean ])
        @ (if String.equal because_clean "" then [] else [ "_사유:_ " ^ because_clean ])
        @ (if String.equal args_clean "" then []
           else [ Printf.sprintf "```\n%s\n```" args_clean ])
      in
      let section = section_block (String.concat "\n" lines) in
      let actions =
        `Assoc
          [ "type", `String "actions"
          ; ( "elements"
            , `List
                [ button_element ~action_id:approve_action_id ~label:"승인"
                    ~style:"primary" ~value:approve_val
                ; button_element ~action_id:deny_action_id ~label:"거절"
                    ~style:"danger" ~value:deny_val
                ] )
          ]
      in
      Some [ section; actions ]

let prompt_fallback_text ~tool_call_name ~question =
  let tool_clean =
    Secret_patterns.redact_text tool_call_name
    |> String.trim
    |> truncate_codepoints ~limit:max_tool_name_codepoints
  in
  let question_clean =
    Secret_patterns.redact_text question
    |> String.trim
    |> truncate_codepoints ~limit:160
  in
  let raw =
    if String.equal question_clean "" then
      Printf.sprintf "도구 실행 승인 요청: %s" tool_clean
    else Printf.sprintf "도구 실행 승인 요청 (%s): %s" tool_clean question_clean
  in
  truncate_codepoints ~limit:max_fallback_codepoints raw

let is_slack_user_id s =
  let len = String.length s in
  len >= 2
  && (s.[0] = 'U' || s.[0] = 'W')
  &&
  let rec check i =
    if i >= len then true
    else
      match s.[i] with
      | 'A' .. 'Z' | '0' .. '9' -> check (i + 1)
      | _ -> false
  in
  check 1

let format_actor_mrkdwn = function
  | None -> ""
  | Some raw ->
    let trimmed = String.trim raw in
    if String.equal trimmed "" then ""
    else if is_slack_user_id trimmed then Printf.sprintf " (<@%s>)" trimmed
    else
      let safe =
        Secret_patterns.redact_text trimmed
        |> escape_mrkdwn
        |> truncate_codepoints ~limit:max_actor_codepoints
      in
      Printf.sprintf " (%s)" safe

let format_actor_plain = function
  | None -> ""
  | Some raw ->
    let trimmed = String.trim raw in
    if String.equal trimmed "" then ""
    else
      let safe =
        Secret_patterns.redact_text trimmed
        |> truncate_codepoints ~limit:max_actor_codepoints
      in
      Printf.sprintf " (%s)" safe

let settled_blocks ~tool_call_name ~outcome_label ~actor =
  let tool_clean =
    Secret_patterns.redact_text tool_call_name
    |> String.trim
    |> escape_mrkdwn
    |> truncate_codepoints ~limit:max_tool_name_codepoints
  in
  let outcome_clean =
    Secret_patterns.redact_text outcome_label
    |> String.trim
    |> escape_mrkdwn
    |> truncate_codepoints ~limit:120
  in
  let actor_suffix = format_actor_mrkdwn actor in
  let text =
    Printf.sprintf "`%s` — *%s*%s" tool_clean outcome_clean actor_suffix
  in
  [ section_block text ]

let settled_fallback_text ~tool_call_name ~outcome_label ~actor =
  let tool_clean =
    Secret_patterns.redact_text tool_call_name
    |> String.trim
    |> truncate_codepoints ~limit:max_tool_name_codepoints
  in
  let outcome_clean =
    Secret_patterns.redact_text outcome_label
    |> String.trim
    |> truncate_codepoints ~limit:120
  in
  let raw =
    Printf.sprintf "%s — %s%s" tool_clean outcome_clean (format_actor_plain actor)
  in
  truncate_codepoints ~limit:max_fallback_codepoints raw

(* ---- Authorization guard ---- *)

type refusal =
  | Not_an_operator_keeper
  | No_clicking_user
  | Presser_not_allowed of string
  | No_user_only_operator
  | Blank_user_only_operator
  | Not_the_user_only_operator of { clicking : string; operator_id : string }

type authorization =
  | Authorized
  | Unauthorized of refusal

let refusal_to_string = function
  | Not_an_operator_keeper -> "Slack tool approval is restricted to Operator Keepers"
  | No_clicking_user -> "missing clicking Slack user id"
  | Presser_not_allowed code -> "the presser's Slack link does not allow it: " ^ code
  | No_user_only_operator ->
    "Slack tool approval requires [slack] trigger_policy = user_only:<USER_ID>"
  | Blank_user_only_operator -> "configured user_only operator id is empty"
  | Not_the_user_only_operator { clicking; operator_id } ->
    Printf.sprintf "clicking user %s is not the configured user_only operator %s" clicking
      operator_id

type presser =
  | Links_not_in_force
  | Linked_and_allowed
  | Not_allowed of string

let authorize_actor ~presser ~only_user_id ~operator_keeper_authorized ~clicking_user_id =
  if not operator_keeper_authorized then Unauthorized Not_an_operator_keeper
  else
    let clicking = String.trim clicking_user_id in
    if String.equal clicking "" then Unauthorized No_clicking_user
    else
      match presser, only_user_id with
      | Linked_and_allowed, (Some _ | None) -> Authorized
      | Not_allowed code, (Some _ | None) -> Unauthorized (Presser_not_allowed code)
      | Links_not_in_force, None -> Unauthorized No_user_only_operator
      | Links_not_in_force, Some operator_id ->
        let operator_id = String.trim operator_id in
        if String.equal operator_id "" then Unauthorized Blank_user_only_operator
        else if String.equal clicking operator_id then Authorized
        else Unauthorized (Not_the_user_only_operator { clicking; operator_id })

(* ---- Active prompt registry ---- *)

module String_map = Map.Make (String)

type prompt_settlement =
  | Open
  | Timed_out_pending_late of { expires_at : float }
  | Settled_via_slack of
      { actor : string
      ; outcome_label : string
      }

type active_prompt =
  { approval_id : string
  ; tool_call_id : string
  ; keeper_name : string
  ; tool_call_name : string
  ; channel_id : string
  ; thread_ts : string option
  ; message_ts : string option
  ; settlement : prompt_settlement
  }

let prompts : active_prompt String_map.t Atomic.t = Atomic.make String_map.empty

let rec cas_update f =
  let current = Atomic.get prompts in
  let next, result = f current in
  if Atomic.compare_and_set prompts current next then result
  else cas_update f

let reap_expired ~now map =
  String_map.filter
    (fun _ entry ->
       match entry.settlement with
       | Timed_out_pending_late { expires_at } -> now <= expires_at
       | Open | Settled_via_slack _ -> true)
    map

let register_prompt ~approval_id ~tool_call_id ~keeper_name ~tool_call_name
    ~channel_id ?thread_ts ?message_ts ?now () =
  let entry =
    { approval_id
    ; tool_call_id
    ; keeper_name
    ; tool_call_name
    ; channel_id
    ; thread_ts
    ; message_ts
    ; settlement = Open
    }
  in
  cas_update (fun map ->
    let map =
      match now with
      | Some t -> reap_expired ~now:t map
      | None -> map
    in
    String_map.add approval_id entry map, ())

let attach_message_ts ~approval_id ~message_ts =
  cas_update (fun map ->
    match String_map.find_opt approval_id map with
    | None -> map, ()
    | Some entry ->
      String_map.add approval_id { entry with message_ts = Some message_ts } map, ())

let find_prompt ~now ~approval_id =
  match String_map.find_opt approval_id (Atomic.get prompts) with
  | None -> None
  | Some ({ settlement = Timed_out_pending_late { expires_at }; _ } as entry) ->
    if now <= expires_at then Some entry else None
  | Some ({ settlement = Open | Settled_via_slack _; _ } as entry) -> Some entry

let claim_slack_settlement ~approval_id ~actor ~outcome_label =
  cas_update (fun map ->
    match String_map.find_opt approval_id map with
    | Some ({ settlement = Open; _ } as entry) ->
      let updated =
        { entry with settlement = Settled_via_slack { actor; outcome_label } }
      in
      String_map.add approval_id updated map, true
    | None
    | Some { settlement = Timed_out_pending_late _ | Settled_via_slack _; _ } ->
      map, false)

let update_slack_settlement ~approval_id ~actor ~outcome_label =
  cas_update (fun map ->
    match String_map.find_opt approval_id map with
    | Some ({ settlement = Settled_via_slack _; _ } as entry) ->
      let updated =
        { entry with settlement = Settled_via_slack { actor; outcome_label } }
      in
      String_map.add approval_id updated map, ()
    | None | Some { settlement = Open | Timed_out_pending_late _; _ } ->
      map, ())

let mark_timed_out ~now ~ttl_sec ~approval_id =
  cas_update (fun map ->
    let map = reap_expired ~now map in
    match String_map.find_opt approval_id map with
    | None -> map, None
    | Some ({ settlement = Open; _ } as entry) ->
      if ttl_sec > 0.0 then
        let updated =
          { entry with
            settlement = Timed_out_pending_late { expires_at = now +. ttl_sec }
          }
        in
        String_map.add approval_id updated map, Some entry
      else String_map.remove approval_id map, Some entry
    | Some ({ settlement = Settled_via_slack _; _ } as entry) ->
      String_map.remove approval_id map, Some entry
    | Some ({ settlement = Timed_out_pending_late _; _ } as entry) ->
      map, Some entry)

let claim_late_settlement ~now ~approval_id =
  cas_update (fun map ->
    let map = reap_expired ~now map in
    match String_map.find_opt approval_id map with
    | Some { settlement = Timed_out_pending_late { expires_at }; _ }
      when now <= expires_at ->
      String_map.remove approval_id map, true
    | None
    | Some
        { settlement = Open | Timed_out_pending_late _ | Settled_via_slack _
        ; _ } ->
      map, false)

let take_prompt ~approval_id =
  cas_update (fun map ->
    match String_map.find_opt approval_id map with
    | None -> map, None
    | Some entry -> String_map.remove approval_id map, Some entry)

let remove_prompt ~approval_id =
  cas_update (fun map -> String_map.remove approval_id map, ())
