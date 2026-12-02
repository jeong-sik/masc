(* This module decides the account mode a server boots in.
   Every workspace runs in Multi_account mode. *)

type requested =
  | Not_set
  | Requested of Masc_domain.account_mode
  | Unknown_value of string

type log_mode =
  | Log_unreadable of string
  | No_mode_event
  | Made_multi_account
  | Made_off of Authz_state.t

let of_state (state : Authz_state.t) =
  match state.Authz_state.mode with
  | Authz_mode_state.Not_bootstrapped -> No_mode_event
  | Authz_mode_state.Multi_account _ -> Made_multi_account
  | Authz_mode_state.Off _ -> Made_off state
;;

type high_water =
  | Store_unreadable of string
  | Judged of Authz_high_water.t

type settings =
  | Settings_read of
      { enabled : bool
      ; require_token : bool
      }
  | Settings_unreadable of string

type input =
  { requested : requested
  ; log_mode : log_mode
  ; high_water : high_water
  ; settings : settings
  ; anonymous_mutations : bool
  }

type mode =
  | Auto_bootstrap_ready
  | Multi_account
  | Multi_account_uncertain

type refusal =
  | Unknown_account_mode of string
  | Authorization_log_unreadable of string
  | Rewound_before_bootstrap
  | Accounts_turned_off
  | External_store_unreadable of string
  | Auth_disabled_in_multi_account
  | Token_not_required_in_multi_account
  | Anonymous_mutations_in_multi_account
  | Auth_settings_unreadable_in_multi_account of string

type high_water_column =
  | Absent
  | Matches
  | Mismatch_found
  | Unreadable of string

let column = function
  | Judged Authz_high_water.Absent -> Absent
  | Judged Authz_high_water.Matches -> Matches
  | Judged (Authz_high_water.Mismatch _) -> Mismatch_found
  | Store_unreadable detail -> Unreadable detail
;;

let check_requested = function
  | Not_set | Requested Masc_domain.Multi_account -> Ok ()
  | Unknown_value text -> Error (Unknown_account_mode text)
;;

type readable_log =
  | No_event
  | Made_multi of high_water_column

let readable_log log high_water : (readable_log, refusal) result =
  match log, high_water with
  | Log_unreadable detail, (Absent | Matches | Mismatch_found | Unreadable _) ->
    Error (Authorization_log_unreadable detail)
  | No_mode_event, Absent -> Ok No_event
  | No_mode_event, (Matches | Mismatch_found) -> Error Rewound_before_bootstrap
  | No_mode_event, Unreadable detail -> Error (External_store_unreadable detail)
  | Made_off (_ : Authz_state.t), (Absent | Matches | Mismatch_found | Unreadable _) ->
    Error Accounts_turned_off
  | Made_multi_account, high_water -> Ok (Made_multi high_water)
;;

let multi_account_row : readable_log -> mode = function
  | No_event -> Auto_bootstrap_ready
  | Made_multi Matches -> Multi_account
  | Made_multi (Absent | Mismatch_found | Unreadable _) -> Multi_account_uncertain
;;

let settings_reasons input =
  let settings =
    match input.settings with
    | Settings_unreadable detail -> [ Auth_settings_unreadable_in_multi_account detail ]
    | Settings_read { enabled; require_token } ->
      (if enabled then [] else [ Auth_disabled_in_multi_account ])
      @ if require_token then [] else [ Token_not_required_in_multi_account ]
  in
  settings
  @ if input.anonymous_mutations then [ Anonymous_mutations_in_multi_account ] else []
;;

let judge input =
  let config = check_requested input.requested in
  let high_water = column input.high_water in
  let by_table =
    match config, readable_log input.log_mode high_water with
    | Error unknown, Ok (No_event | Made_multi _) -> Error (unknown, [])
    | Error unknown, Error by_log -> Error (unknown, [ by_log ])
    | Ok (), Error by_log -> Error (by_log, [])
    | Ok (), Ok log -> Ok (multi_account_row log)
  in
  match by_table, settings_reasons input with
  | Ok mode, [] -> Ok mode
  | Ok (_ : mode), first :: rest -> Error (first, rest)
  | Error (first, rest), settings -> Error (first, rest @ settings)
;;

let mode_to_string = function
  | Auto_bootstrap_ready -> "auto_bootstrap_ready"
  | Multi_account -> "multi_account"
  | Multi_account_uncertain -> "multi_account_uncertain"
;;

let refusal_to_string = function
  | Unknown_account_mode text ->
    Printf.sprintf
      "config.json account_mode is %s; it must be the string \"Multi_account\""
      text
  | Authorization_log_unreadable detail ->
    "the authorization log cannot be read: " ^ detail
  | Rewound_before_bootstrap ->
    "the external store records a multi-account installation that the authorization log does not \
     hold; the base path was restored to before its bootstrap"
  | Accounts_turned_off ->
    "the last mode event in the authorization log is Off; single-user mode has been removed and \
     this workspace cannot boot until recovered"
  | External_store_unreadable detail ->
    "the install record or the external store cannot be read, so the boot cannot tell whether \
     the base path was restored to before its bootstrap: " ^ detail
  | Auth_disabled_in_multi_account -> "Multi_account needs auth enabled (config.json enabled=true)"
  | Token_not_required_in_multi_account ->
    "Multi_account needs require_token=true in config.json"
  | Anonymous_mutations_in_multi_account ->
    "Multi_account refuses MASC_ALLOW_ANONYMOUS_MUTATIONS=true"
  | Auth_settings_unreadable_in_multi_account detail ->
    "Multi_account needs a config.json that decodes: " ^ detail
;;
