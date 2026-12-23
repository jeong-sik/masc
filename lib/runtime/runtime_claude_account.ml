type authentication = Claude_ai | Api_key | OAuth_token | Third_party

type api_provider = First_party | Bedrock | Vertex | Foundry | Mantle

type subscription =
  { authentication : authentication
  ; subscription_type : string option
  ; api_provider : api_provider
  }

let authentication_to_string = function
  | Claude_ai -> "claude.ai" | Api_key -> "api_key"
  | OAuth_token -> "oauth_token" | Third_party -> "third_party"

let api_provider_to_string = function
  | First_party -> "firstParty" | Bedrock -> "bedrock" | Vertex -> "vertex"
  | Foundry -> "foundry" | Mantle -> "mantle"

type account = Runtime_official_account.claude_code Runtime_official_account.selection
type authorized_account = Runtime_official_account.claude_code Runtime_account_access.authorized

let selected_account = function
  | Runtime_official_account.Current declaration ->
    Runtime_official_account.capture ~client:Claude_code ~declaration
  | Captured selected -> Ok selected
;;

let account_file account =
  match selected_account account with
  | Error _ -> None
  | Ok selected ->
    let home = Runtime_official_account.home selected in
    let legacy = Filename.concat home ".config.json" in
    if Sys.file_exists legacy then Some legacy
    else match Runtime_official_account.source selected with
      | Declared_directory | Inherited_directory ->
        Some (Filename.concat home ".claude.json")
      | Inherited_user_home ->
        Option.map (fun home -> Filename.concat home ".claude.json")
          (Runtime_official_account.environment_value selected "HOME")
;;

(* Claude Code uses a cloud provider selection, ANTHROPIC_AUTH_TOKEN,
   ANTHROPIC_API_KEY or CLAUDE_CODE_OAUTH_TOKEN before the /login account, and
   a non-interactive session always uses ANTHROPIC_API_KEY when it is set
   (code.claude.com/docs/en/iam, "Authentication precedence", read
   2026-09-28). [client_environment] passes all of these to a child on the
   inherited home and none to a selected home. *)
let provider_switches =
  [ "CLAUDE_CODE_USE_BEDROCK"; "CLAUDE_CODE_USE_VERTEX"; "CLAUDE_CODE_USE_FOUNDRY"
  ; "CLAUDE_CODE_USE_MANTLE"
  ]

let credentials_before_login =
  [ "ANTHROPIC_AUTH_TOKEN"; "ANTHROPIC_API_KEY"; "CLAUDE_CODE_OAUTH_TOKEN" ]

let environment_credential_names = provider_switches @ credentials_before_login

(* The 2.1.283 bundle reads a provider switch as on only for "1", "true",
   "yes" or "on", ignoring case and surrounding space. *)
let switch_on value =
  List.mem (String.lowercase_ascii (String.trim value)) [ "1"; "true"; "yes"; "on" ]

let environment_credential account =
  match selected_account account with
  | Error _ -> None
  | Ok selected ->
    let set test name = match Runtime_official_account.environment_value selected name with
      | Some value -> test value | None -> false in
    (match List.find_opt (set switch_on) provider_switches with
     | Some _ as switch -> switch
     | None -> List.find_opt (set (fun value -> value <> "")) credentials_before_login)
;;

let runs_on_environment_credential account = Option.is_some (environment_credential account)

(* HTTP 401 is the provider not taking the credential of a request. A child
   of an account that runs on a key of a file has that key as its one
   credential ([Runtime_official_account.capture_on_key] keeps no other
   beside it), so on such an account the status says the key was refused. A
   403 says the request was not allowed, which a key that was taken can be
   told too. *)
let key_refused (account : authorized_account) ~api_error_status =
  match
    api_error_status, Runtime_official_account.key_file (Runtime_account_access.account account)
  with
  | Some 401, Some (_ : string) -> true
  | Some _, (Some _ | None) | None, (Some _ | None) -> false
;;
