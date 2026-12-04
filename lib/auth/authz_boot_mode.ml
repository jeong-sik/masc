(* This module decides the account mode a server boots in.
   Every workspace runs in Multi_account mode. *)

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

type config =
  | Decoded
  | Not_decoded of string

type input =
  { config : config
  ; log_mode : log_mode
  ; high_water : high_water
  ; anonymous_mutations : bool
  }

type mode =
  | Auto_bootstrap_ready
  | Multi_account
  | Multi_account_uncertain

type refusal =
  | Authorization_log_unreadable of string
  | Rewound_before_bootstrap
  | Accounts_turned_off
  | External_store_unreadable of string
  | Anonymous_mutations_in_multi_account
  | Config_unreadable of string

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

let check_config = function
  | Decoded -> Ok ()
  | Not_decoded detail -> Error (Config_unreadable detail)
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

let other_reasons input =
  (match check_config input.config with
   | Ok () -> []
   | Error refusal -> [ refusal ])
  @ if input.anonymous_mutations then [ Anonymous_mutations_in_multi_account ] else []
;;

let judge input =
  let by_table =
    match readable_log input.log_mode (column input.high_water) with
    | Error by_log -> Error (by_log, [])
    | Ok log -> Ok (multi_account_row log)
  in
  match by_table, other_reasons input with
  | Ok mode, [] -> Ok mode
  | Ok (_ : mode), first :: rest -> Error (first, rest)
  | Error (first, rest), others -> Error (first, rest @ others)
;;

let mode_to_string = function
  | Auto_bootstrap_ready -> "auto_bootstrap_ready"
  | Multi_account -> "multi_account"
  | Multi_account_uncertain -> "multi_account_uncertain"
;;

let refusal_to_string = function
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
  | Anonymous_mutations_in_multi_account ->
    "Multi_account refuses MASC_ALLOW_ANONYMOUS_MUTATIONS=true"
  | Config_unreadable detail -> "Multi_account needs a config.json that decodes: " ^ detail
;;
