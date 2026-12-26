(* See the interface. *)

module Ps = Authz_principal_state
module Layout = Runtime_account_home_layout

type 'client person_sealed =
  { person_client : 'client Runtime_official_account.client
  ; provider_account_id : Authz_types.Provider_account_id.t
  ; integration_id : Authz_types.Integration_id.t
  ; account_home : string
  }

type 'client unread_sealed =
  { unread_client : 'client Runtime_official_account.client
  ; provider_id : string
  ; unread_home : string
  ; home_is_declared : bool
  ; unread_key_file : string option
  ; why : Runtime_account_fault.unread
  }

type 'client sealed =
  | Captured of 'client Runtime_official_account.t
  | Person_account of 'client person_sealed
  | Unread of 'client unread_sealed

(* An unnamed call and a known person differ in a single-caller process.
   The host client only names a refusal. It cannot change this decision. *)
type host_caller =
  | Unnamed
  | Personal
  | Operator
  | Operator_keeper of { keeper_name : string; runtime_id : string option }

type 'client authorized =
  { account : 'client Runtime_official_account.t
  ; caller : host_caller
  }

let seal account = Captured account

let seal_person ~client ~provider_account_id ~integration_id ~account_home =
  Person_account { person_client = client; provider_account_id; integration_id; account_home }
;;

let seal_unread ~client ~provider_id ~home ~home_is_declared ~key_file why =
  Unread
    { unread_client = client
    ; provider_id
    ; unread_home = home
    ; home_is_declared
    ; unread_key_file = key_file
    ; why
    }
;;

let unread = function
  | Unread { why; _ } -> Some why
  | Captured _ | Person_account _ -> None
;;

let home = function
  | Captured sealed -> Runtime_official_account.home sealed
  | Person_account person -> person.account_home
  | Unread unread -> unread.unread_home
;;

(* Read only routing inputs frozen into the child environment. The same
   directory selected explicitly and by inheritance can have different
   projections. Never include tokens, custom headers, keys or arbitrary
   names requested by a home. *)
let prompt_route_fingerprint (type c) (sealed : c sealed) =
  let module Account = Runtime_official_account in
  let text s = `String s in
  let route =
    match sealed with
    | Person_account p ->
      `List
        [ text "person"
        ; text (Authz_types.Provider_account_id.to_string p.provider_account_id)
        ; text (Authz_types.Integration_id.to_string p.integration_id)
        ; text p.account_home
        ]
    | Unread u -> `List [ text "unread"; text u.provider_id; text u.unread_home ]
    | Captured account ->
      let source =
        match Account.source account with
        | Declared_directory -> "declared"
        | Inherited_directory -> "inherited"
        | Inherited_user_home -> "user"
      in
      let aws = [ "AWS_REGION"; "AWS_DEFAULT_REGION"; "AWS_PROFILE"; "AWS_CONFIG_FILE" ] in
      let client, names =
        match Account.client account with
        | Claude_code ->
          ( "claude"
          , [ "ANTHROPIC_BASE_URL"; "ANTHROPIC_MODEL"; "ANTHROPIC_SMALL_FAST_MODEL"
            ; "ANTHROPIC_DEFAULT_OPUS_MODEL"; "ANTHROPIC_DEFAULT_SONNET_MODEL"
            ; "ANTHROPIC_DEFAULT_HAIKU_MODEL"; "CLAUDE_CODE_USE_BEDROCK"
            ; "CLAUDE_CODE_USE_VERTEX"; "CLAUDE_CODE_USE_FOUNDRY"; "CLAUDE_CODE_USE_MANTLE"
            ; "ANTHROPIC_BEDROCK_BASE_URL"; "ANTHROPIC_VERTEX_BASE_URL"
            ; "ANTHROPIC_VERTEX_PROJECT_ID"; "CLOUD_ML_REGION"; "GOOGLE_CLOUD_PROJECT"
            ; "ANTHROPIC_FOUNDRY_RESOURCE"; "ANTHROPIC_FOUNDRY_BASE_URL"
            ] @ aws )
        | Codex -> "codex", "OPENAI_BASE_URL" :: aws
      in
      let reserved = Account.names_asked_by_the_home account in
      let values =
        List.filter_map
          (fun name ->
            if List.mem name reserved
            then None
            else Option.map (fun value -> name, text value) (Account.environment_value account name))
          names
      in
      `List [ text client; text source; text (Account.home account); `Assoc values ]
  in
  Agent_core_sha256.hex (Yojson.Safe.to_string route)
;;

let same_client
    (type a b)
    (left : a Runtime_official_account.client)
    (right : b Runtime_official_account.client)
  =
  match left, right with
  | Runtime_official_account.Claude_code, Runtime_official_account.Claude_code
  | Runtime_official_account.Codex, Runtime_official_account.Codex -> true
  | ( Runtime_official_account.Claude_code, Runtime_official_account.Codex
    | Runtime_official_account.Codex, Runtime_official_account.Claude_code ) -> false
;;

let same left right =
  match left, right with
  | Captured a, Captured b -> Runtime_official_account.same a b
  | Person_account a, Person_account b ->
    same_client a.person_client b.person_client
    && Authz_types.Provider_account_id.equal a.provider_account_id b.provider_account_id
    && Authz_types.Integration_id.equal a.integration_id b.integration_id
    && String.equal a.account_home b.account_home
  | Unread a, Unread b ->
    same_client a.unread_client b.unread_client
    && String.equal a.provider_id b.provider_id
    && String.equal a.unread_home b.unread_home
    && Bool.equal a.home_is_declared b.home_is_declared
    && Option.equal String.equal a.unread_key_file b.unread_key_file
    && a.why = b.why
  | Captured _, (Person_account _ | Unread _)
  | Person_account _, (Captured _ | Unread _)
  | Unread _, (Captured _ | Person_account _) -> false
;;

let account authorized = authorized.account

type host_client =
  | Acp_client of Runtime_acp_driver.driver
  | Api_provider
  | Files_api
  | Web_search
  | Voice_endpoint

type host_account = Shared_by_host of host_caller

let host_client_name = function
  | Acp_client driver -> "ACP (" ^ Runtime_acp_driver.driver_to_string driver ^ ")"
  | Api_provider -> "An API provider of the runtime table"
  | Files_api -> "The Files API of masc_file_list"
  | Web_search -> "A web search provider that masc_web_search calls with its key"
  | Voice_endpoint -> "A voice endpoint that names a key"
;;

type t =
  | Host_tool of { base_path : string }
  | Operator_keeper_process of
      { base_path : string
      ; keeper_name : string
      ; person_runtimes : unit -> Authz_types.Runtime_id.t list
      }
  | Multi_account of
      { zone : Authz_zone.t
      ; base_path : string
      ; now : unit -> float
      }

type publish_error = Already_published

let publish_error_to_string Already_published =
  "this process published whether a CLI may start on an account before, and publishes it once"
;;

type state =
  | Unpublished
  | Published of t
  | Test_operator of { base_path : string }

let state = Atomic.make Unpublished

type published = t

let publish access =
  let observed = Atomic.get state in
  match observed with
  | Published (_ : t) | Test_operator _ -> Error Already_published
  | Unpublished ->
    (* A failed exchange means another call published in between. *)
    if Atomic.compare_and_set state observed (Published access)
    then Ok access
    else Error Already_published
;;

let published_access (published : published) : t = published

let published_base_path = function
  | Host_tool { base_path }
  | Operator_keeper_process { base_path; keeper_name = _; person_runtimes = _ }
  | Multi_account { zone = _; base_path; now = _ } -> base_path
;;

let current () =
  match Atomic.get state with
  | Unpublished | Test_operator _ -> None
  | Published access -> Some access
;;

let is_multi_account () =
  match Atomic.get state with
  | Published (Multi_account _) -> true
  | Unpublished | Published (Host_tool _ | Operator_keeper_process _) | Test_operator _ -> false
;;

let current_multi_account_zone () =
  match Atomic.get state with
  | Published (Multi_account { zone; base_path = _; now }) ->
    Some (zone, fun () -> int_of_float (now () *. 1000.0))
  | Unpublished | Published (Host_tool _ | Operator_keeper_process _) | Test_operator _ -> None
;;

type keeper_access_environment =
  | Multi_account_zone of Authz_zone.t
  | Test_operator_access
  | No_keeper_access

let keeper_access_environment () =
  match Atomic.get state with
  | Published (Multi_account { zone; base_path = _; now = _ }) -> Multi_account_zone zone
  | Test_operator _ -> Test_operator_access
  | Unpublished | Published (Host_tool _ | Operator_keeper_process _) -> No_keeper_access
;;

let is_own_operator_keeper engine_name =
  match Atomic.get state with
  | Published (Operator_keeper_process { keeper_name; base_path = _; person_runtimes = _ }) ->
    String.equal keeper_name engine_name
  | Unpublished | Published (Host_tool _ | Multi_account _) | Test_operator _ -> false
;;

let is_person_home path =
  match Atomic.get state with
  | Unpublished -> false
  | Test_operator { base_path } -> Layout.under_persons ~base_path path
  | Published access -> Layout.under_persons ~base_path:(published_base_path access) path
;;

let claude_quota_scope_of_location ~home ~key_file =
  match key_file with
  | Some path when not (is_person_home home) ->
    Runtime_quota_window.scope_of_key_file path
  | None | Some _ -> Runtime_quota_window.scope_of_claude_code_home (Some home)
;;

let claude_quota_scope (sealed : Runtime_official_account.claude_code sealed) =
  match sealed with
  | Captured account ->
    claude_quota_scope_of_location ~home:(Runtime_official_account.home account)
      ~key_file:(Runtime_official_account.key_file account)
  | Person_account person ->
    Runtime_quota_window.scope_of_claude_code_home (Some person.account_home)
  | Unread { unread_home; unread_key_file; _ } ->
    claude_quota_scope_of_location ~home:unread_home ~key_file:unread_key_file
;;

let person_provider_account_id = function
  | Person_account person -> Some person.provider_account_id
  | Captured _ | Unread _ -> None
;;

let publish_host_tool ~base_path ~config_dir =
  match Authz_boot_mode_read.tool ~base_path ~config_dir with
  | Error _ as refused -> refused
  | Ok resolved_base_path ->
    publish (Host_tool { base_path = resolved_base_path })
    |> Result.map (fun (_ : published) -> ())
    |> Result.map_error (fun error -> publish_error_to_string error, [])
;;

type request =
  | Keeper_turn of
      { owner : Authz_types.User_id.t
      ; keeper_id : Authz_types.Keeper_id.t
      ; channel : Authz_types.Channel.t
      ; stored_scope : Authz_types.Authorization_scope.t
      ; pat : Authz_types.Pat_binding.t
      ; runtime_id : string
      }
  | Guest_turn of
      { owner : Authz_types.User_id.t
      ; keeper_id : Authz_types.Keeper_id.t
      ; runtime_id : string
      }
  | Operator_keeper_turn of
      { keeper_name : string
      ; runtime_id : string option
      }
  | Own_account of
      { user_id : Authz_types.User_id.t
      ; provider_account_id : Authz_types.Provider_account_id.t
      }
  | Operator_call

type refusal =
  | Not_published
  | No_operator
  | No_operator_keeper of string
  | Operator_cannot_use_person_home
  | Operator_cannot_use_person_runtime of Authz_types.Runtime_id.t
  | Zone_uncertain of Authz_zone.uncertain
  | Turn_refused of Authz_keeper_turn.refusal
  | Not_the_assigned_runtime of
      { requested : string
      ; assigned : Authz_types.Runtime_id.t
      }
  | Runtime_lent
  | Not_active of Authz_types.User_id.t
  | No_membership of Authz_types.User_id.t
  | Home_unresolved of string
  | Not_a_declared_home
  | Not_the_account_home of Authz_types.Provider_account_id.t
  | Not_the_account_integration of
      { provider_account_id : Authz_types.Provider_account_id.t
      ; expected : Authz_types.Integration_id.t
      ; claimed : Authz_types.Integration_id.t
      }
  | Not_the_account_key of Authz_types.Provider_account_id.t
  | Account_key_unusable of
      { provider_account_id : Authz_types.Provider_account_id.t
      ; reason : Runtime_api_key_file.read_error
      }
  | Home_asks_for_environment of Authz_types.Provider_account_id.t
  | Account_unavailable of
      { provider_account_id : Authz_types.Provider_account_id.t
      ; reason : Authz_provider_account.unavailable
      }
  | Account_unread of
      { provider_id : string
      ; why : Runtime_account_fault.unread
      }
  | Host_account of host_client

let refusal_to_string = function
  | Not_published -> "this process has not published whether a CLI may start on an account"
  | No_operator -> "in multi-account mode no operator owns the account of a person"
  | Zone_uncertain uncertain ->
    "the authorization log cannot be trusted now, so no client starts on an account: "
    ^ Authz_zone.uncertain_to_string uncertain
  | No_operator_keeper name ->
    Printf.sprintf
      "in multi-account mode a Keeper must be registered in authz.jsonl, and %S is not a \
       registered Operator Keeper"
      name
  | Operator_cannot_use_person_home ->
    "an operator Keeper or operator call cannot start on a home under .masc/accounts"
  | Operator_cannot_use_person_runtime runtime_id ->
    Printf.sprintf
      "an operator Keeper cannot run on the person Runtime %s"
      (Authz_types.Runtime_id.to_string runtime_id)
  | Turn_refused refusal -> "the turn is refused: " ^ Authz_keeper_turn.refusal_to_string refusal
  | Not_the_assigned_runtime { requested; assigned } ->
    Printf.sprintf
      "the turn asks for the Runtime %s, and its owner gave the Keeper %s"
      requested
      (Authz_types.Runtime_id.to_string assigned)
  | Runtime_lent ->
    "the Keeper runs on a Runtime another person lent its owner, and a guest's turn runs \
     only on the owner's own Runtime"
  | Not_active user_id ->
    Printf.sprintf "%s is not an active person of the log" (Authz_types.User_id.to_string user_id)
  | No_membership user_id ->
    Printf.sprintf "%s has no membership" (Authz_types.User_id.to_string user_id)
  | Home_unresolved detail -> "the home of the account could not be spelled: " ^ detail
  | Not_a_declared_home ->
    "the account was captured from an inherited home"
  | Not_the_account_home provider_account_id ->
    Printf.sprintf
      "the account was captured from another home than the one of %s"
      (Authz_types.Provider_account_id.to_string provider_account_id)
  | Not_the_account_integration { provider_account_id; expected; claimed } ->
    Printf.sprintf
      "the sealed account of %s names integration %s, not %s"
      (Authz_types.Provider_account_id.to_string provider_account_id)
      (Authz_types.Integration_id.to_string claimed)
      (Authz_types.Integration_id.to_string expected)
  | Not_the_account_key provider_account_id ->
    Printf.sprintf
      "the account was not captured on the key the log gives %s"
      (Authz_types.Provider_account_id.to_string provider_account_id)
  | Account_key_unusable { provider_account_id; reason } ->
    Printf.sprintf
      "the key file of %s could not be read: %s"
      (Authz_types.Provider_account_id.to_string provider_account_id)
      (Runtime_api_key_file.read_error_to_string reason)
  | Home_asks_for_environment provider_account_id ->
    Printf.sprintf
      "the configuration of the home of %s names variables of the environment of the server, \
       and no client starts on the home of a person that does"
      (Authz_types.Provider_account_id.to_string provider_account_id)
  | Account_unavailable { provider_account_id; reason } ->
    Printf.sprintf
      "the account %s is not read: %s"
      (Authz_types.Provider_account_id.to_string provider_account_id)
      (Authz_provider_account.unavailable_to_string reason)
  | Account_unread { provider_id; why } ->
    Printf.sprintf
      "nothing can call the account %S: %s"
      provider_id
      (Runtime_account_fault.unread_to_string why)
  | Host_account
      (( Api_provider
       | Files_api
       | Web_search
       | Voice_endpoint ) as client) ->
    Printf.sprintf
      "%s sends with the credential its operator declared, which is an account of the \
       host, and the host shares it only with a call of its operator"
      (host_client_name client)
  | Host_account (Acp_client _ as client) ->
    Printf.sprintf
      "%s starts on an account of the host, and the host shares it only with a call of \
       its operator"
      (host_client_name client)
;;

let layout_client (type client) (client : client Runtime_official_account.client) =
  match client with
  | Runtime_official_account.Claude_code -> Layout.Claude_home
  | Runtime_official_account.Codex -> Layout.Codex_home
;;

(* What a start claims, whichever client it is for: the client whose login
   keeps the home, the home when a declaration chose it, and the file its API
   key was read from. [None] of the home is a home the environment of the
   process chose. [None] of the file is an account that carries no key of a
   file. *)
type claim =
  { client : Layout.client
  ; declared_home : string option
  ; key_file : string option
  ; asked_names : string list
  }

(* The runtime root of the namespace the admission of [user_id] fixed. *)
let person_root ~base_path (state : Authz_state.t) user_id =
  match Ps.find_membership state.Authz_state.principals user_id with
  | None -> Error (No_membership user_id)
  | Some membership ->
    Ok (Layout.person_runtime_root ~base_path ~namespace:membership.Ps.account_home_namespace)
;;

(* The home of [provider_account_id] under the runtime root of the person is
   the one home a CLI for that person starts on. *)
let own_home ~runtime_root provider_account_id claim =
  match
    Layout.home
      ~runtime_root
      claim.client
      ~account_id:(Authz_types.Provider_account_id.to_string provider_account_id)
  with
  | Error detail -> Error (Home_unresolved detail)
  | Ok expected ->
    (match claim.declared_home with
     | None -> Error Not_a_declared_home
     | Some home ->
       if String.equal expected home
       then Ok ()
       else Error (Not_the_account_home provider_account_id))
;;

(* The environment of the process is the operator's.
   The configuration of a Codex home names variables its client takes from
   it ([Runtime_official_account.names_asked_by_the_home]), and the home of a
   person is written by the client that person drives. So the judgment
   authorizes a client on the home of a person only when the home asks for
   none. The client of a login does not pass here. *)
let asks_for_nothing provider_account_id claim =
  match claim.asked_names with
  | [] -> Ok ()
  | (_ : string) :: (_ : string list) -> Error (Home_asks_for_environment provider_account_id)
;;

(* The key a child is handed is the one the log gives
   the account, and no other. A key account carries the key of the file of
   the generation its records say, spelled under the runtime root of the
   person the request is for, so no request reaches a file of another
   person. An account that is not a key account, a login account or one no
   record links yet, carries no key of a file. The runtime root is the one
   [own_home] spelled the home from. The layout resolves it once more for
   the file, so a root that changed between the two is refused as a home
   that could not be spelled. The file is compared by its spelling: what the
   name leads to is read by [Runtime_api_key_file.read], which takes a
   private regular file of this user and refuses a link in its place. A link
   in the place of one of its folders is followed: only a writer with the
   uid of the server makes one. *)
let own_key ~runtime_root (state : Authz_state.t) provider_account_id claim =
  let expected =
    match Authz_provider_account_state.find state.Authz_state.provider_accounts provider_account_id with
    | None
    | Some
        { Authz_provider_account_state.kind = Authz_provider_account_state.Login { integration_id = _ }
        ; owner = _
        } -> Ok None
    | Some
        { Authz_provider_account_state.kind =
            Authz_provider_account_state.Key { integration_id = _; generation }
        ; owner = _
        } ->
      Layout.key_file ~runtime_root ~account_id:provider_account_id ~generation
      |> Result.map Option.some
  in
  match expected with
  | Error detail -> Error (Home_unresolved detail)
  | Ok expected ->
    if Option.equal String.equal expected claim.key_file
    then Ok ()
    else Error (Not_the_account_key provider_account_id)
;;

(* One request is judged on one snapshot, and only on one the zone could be
   trusted for. *)
let on_trusted zone judge =
  match Authz_zone.read zone with
  | Error uncertain -> Error (Zone_uncertain uncertain)
  | Ok trusted -> judge trusted (trusted :> Authz_zone.snapshot).Authz_zone.state
;;

(* The turn the log gives a request of a person's Keeper. It reads nothing
   of the account the request was captured on. *)
let decided_turn trusted ~owner ~keeper_id ~channel ~stored_scope ~pat ~runtime_id ~now =
  match
    Authz_keeper_turn.decide
      trusted
      ~owner
      ~keeper_id
      ~channel
      ~stored_scope
      ~pat
      ~now:(now ())
  with
  | Error refusal -> Error (Turn_refused refusal)
  | Ok turn ->
    if String.equal (Authz_types.Runtime_id.to_string turn.Authz_keeper_turn.runtime_id) runtime_id
    then Ok turn
    else
      Error
        (Not_the_assigned_runtime
           { requested = runtime_id; assigned = turn.Authz_keeper_turn.runtime_id })
;;

(* The turn the log gives a guest of a person's Keeper. It is judged as a
   Slack turn of that Keeper is: a direct turn with no token. A guest
   borrows the Keeper and its Runtime, so the Runtime must be the owner's own:
   one another person lent the owner serves the owner, not their guests. *)
let decided_guest_turn trusted ~owner ~keeper_id ~runtime_id ~now =
  let pat = Authz_types.Pat_binding.Not_pat in
  match
    decided_turn
      trusted
      ~owner
      ~keeper_id
      ~channel:Authz_types.Channel.Direct
      ~stored_scope:(Authz_types.Pat_binding.scope pat)
      ~pat
      ~runtime_id
      ~now
  with
  | Error _ as refused -> refused
  | Ok turn ->
    if Authz_types.User_id.equal turn.Authz_keeper_turn.runtime_owner owner
    then Ok turn
    else Error Runtime_lent
;;

let admit_by_engine_name ~engine_name ~owner ~channel ~pat =
  match Atomic.get state with
  | Unpublished -> Error Not_published
  | Published (Host_tool _ | Operator_keeper_process _) | Test_operator _ -> Error No_operator
  | Published (Multi_account { zone; base_path = _; now }) ->
    on_trusted zone (fun trusted authz_state ->
      match Authz_keeper_state.find_by_engine_name authz_state.Authz_state.keepers engine_name with
      | None -> Error (No_operator_keeper engine_name)
      | Some (resolved_owner, keeper_id, (_ : Authz_keeper_state.keeper)) ->
        if not (Authz_types.User_id.equal resolved_owner owner)
        then Error (No_operator_keeper engine_name)
        else (
          let stored_scope = Authz_types.Authorization_scope.all in
          Authz_keeper_turn.decide
            trusted
            ~owner
            ~keeper_id
            ~channel
            ~stored_scope
            ~pat
            ~now:(now ())
          |> Result.map (fun (_ : Authz_keeper_turn.turn) -> Authz_types.Pat_binding.scope pat)
          |> Result.map_error (fun refusal -> Turn_refused refusal)))
;;

let person_keeper_of_engine_name engine_name =
  match Atomic.get state with
  | Unpublished -> Error Not_published
  | Published (Host_tool _ | Operator_keeper_process _) | Test_operator _ -> Error No_operator
  | Published (Multi_account { zone; base_path = _; now = _ }) ->
    on_trusted zone (fun (_ : Authz_zone.trusted) authz_state ->
      match Authz_keeper_state.find_by_engine_name authz_state.Authz_state.keepers engine_name with
      | None -> Error (No_operator_keeper engine_name)
      | Some (owner, keeper_id, (_ : Authz_keeper_state.keeper)) -> Ok (owner, keeper_id))
;;

type engine_keeper_admission =
  | Registered_operator_keeper
  | Active_person_keeper of
      { owner : Authz_types.User_id.t
      ; keeper_id : Authz_types.Keeper_id.t
      ; runtime_assigned : Authz_types.Runtime_id.t option
      }
  | Owner_disabled of
      { owner : Authz_types.User_id.t
      ; keeper_id : Authz_types.Keeper_id.t
      }
  | Unregistered_keeper
  | Authz_uncertain

let trusted_engine_keeper_admission (trusted : Authz_zone.trusted) engine_name =
  let authz_state = (trusted :> Authz_zone.snapshot).Authz_zone.state in
  match Authz_keeper_state.engine_owner authz_state.Authz_state.keepers engine_name with
  | None -> Unregistered_keeper
  | Some Authz_keeper_state.Operator -> Registered_operator_keeper
  | Some (Authz_keeper_state.Person (owner, keeper_id)) ->
      if Authz_state.acts authz_state owner then
        let runtime_assigned =
          match Authz_keeper_state.find authz_state.Authz_state.keepers ~owner keeper_id with
          | Some keeper -> keeper.Authz_keeper_state.runtime
          | None -> None
        in
        Active_person_keeper { owner; keeper_id; runtime_assigned }
      else Owner_disabled { owner; keeper_id }
;;

type reading =
  | Without_people
  | One_operator_keeper of string
  | Operator_only
  | Records_unread
  | Records of Authz_zone.trusted

let reading_of = function
  | Unpublished | Published (Host_tool _) -> Without_people
  | Published (Operator_keeper_process { keeper_name; base_path = _; person_runtimes = _ }) ->
    One_operator_keeper keeper_name
  | Test_operator _ -> Operator_only
  | Published (Multi_account { zone; base_path = _; now = _ }) ->
    (match Authz_zone.read zone with
     | Error (_ : Authz_zone.uncertain) -> Records_unread
     | Ok trusted -> Records trusted)
;;

let read_once () = reading_of (Atomic.get state)

let reading_of_trusted trusted = Records trusted

let engine_keeper_admission_of reading engine_name =
  match reading with
  | Without_people -> Unregistered_keeper
  | One_operator_keeper own ->
    if String.equal own engine_name then Registered_operator_keeper else Authz_uncertain
  | Operator_only -> Registered_operator_keeper
  | Records_unread -> Authz_uncertain
  | Records trusted -> trusted_engine_keeper_admission trusted engine_name
;;

let names_persons_keeper reading engine_name =
  match engine_keeper_admission_of reading engine_name with
  | Active_person_keeper _ | Owner_disabled _ -> true
  | Registered_operator_keeper | Unregistered_keeper | Authz_uncertain -> false
;;

let engine_keeper_admission_in publication engine_name =
  engine_keeper_admission_of (reading_of publication) engine_name
;;

let engine_keeper_admission engine_name = engine_keeper_admission_in (Atomic.get state) engine_name

type patch_owner_standing =
  | Patch_owner_active
  | Patch_owner_inactive
  | Patch_owner_unread

(* A server that does not run people's Keepers has no active person: waiting
   there would wait for a publication that never comes. The multi-account
   server publishes before it starts the engine, so no patch is routed
   before people can be read. *)
let patch_owner_standing_of reading owner =
  match reading, Authz_types.User_id.of_string owner with
  | (Without_people | Operator_only), _
  | (One_operator_keeper _ | Records_unread | Records _), Error (_ : Authz_id.error)
    -> Patch_owner_inactive
  | (One_operator_keeper _ | Records_unread), Ok (_ : Authz_types.User_id.t) -> Patch_owner_unread
  | Records trusted, Ok user_id ->
    let authz_state = (trusted :> Authz_zone.snapshot).Authz_zone.state in
    if Authz_state.acts authz_state user_id
    then Patch_owner_active
    else Patch_owner_inactive
;;

let active_authz_keeper_names () =
  match Atomic.get state with
  | Unpublished | Published (Host_tool _) | Test_operator _ -> []
  | Published (Operator_keeper_process { keeper_name; base_path = _; person_runtimes = _ }) ->
    [ keeper_name ]
  | Published (Multi_account { zone; base_path = _; now = _ }) ->
    (match Authz_zone.read zone with
     | Error (_ : Authz_zone.uncertain) -> []
     | Ok trusted ->
       let authz_state = (trusted :> Authz_zone.snapshot).Authz_zone.state in
       let person_names =
         Authz_keeper_state.all authz_state.Authz_state.keepers
         |> List.filter_map
              (fun
                (owner, (_ : Authz_types.Keeper_id.t), (keeper : Authz_keeper_state.keeper)) ->
                if Authz_state.acts authz_state owner
                then Some (Authz_types.Engine_name.to_string keeper.engine_name)
                else None)
       in
       let operator_names =
         Authz_keeper_state.operator_engine_names authz_state.Authz_state.keepers
         |> List.map Authz_types.Engine_name.to_string
       in
       List.sort_uniq String.compare (person_names @ operator_names))
;;

(* An id that is no id of the log names no person's Runtime. *)
let check_not_person_runtime (state : Authz_state.t) = function
  | None -> Ok ()
  | Some runtime_id ->
    (match Authz_types.Runtime_id.of_string runtime_id with
     | Error (_ : Authz_id.error) -> Ok ()
     | Ok rt_id ->
       (match Authz_runtime_state.find state.Authz_state.runtimes rt_id with
        | Some (_ : Authz_runtime_state.runtime) -> Error (Operator_cannot_use_person_runtime rt_id)
        | None -> Ok ()))
;;

let is_person_declared_home ~base_path claim =
  Option.fold ~none:false ~some:(Layout.under_persons ~base_path) claim.declared_home
  || Option.fold ~none:false ~some:(Layout.under_persons ~base_path) claim.key_file
;;

(* An Operator Keeper has one ownership rule for turn admission, captured
   accounts, host clients and native tools. Check any captured home only
   after confirming the keeper's owner in this snapshot. *)
let check_operator_keeper ?home ~keeper_name ~runtime_id zone =
  on_trusted zone (fun trusted state ->
    match trusted_engine_keeper_admission trusted keeper_name with
    | Active_person_keeper _ | Owner_disabled _ | Unregistered_keeper | Authz_uncertain ->
      Error (No_operator_keeper keeper_name)
    | Registered_operator_keeper ->
      (match home with
       | Some (base_path, claim) when is_person_declared_home ~base_path claim ->
         Error Operator_cannot_use_person_home
       | None | Some _ -> check_not_person_runtime state runtime_id))
;;

(* The same rule in the process of one Operator Keeper, on what the server
   judged for it. *)
let check_own_operator_keeper ?claim ~base_path ~own ~person_runtimes ~keeper_name ~runtime_id () =
  if not (String.equal own keeper_name)
  then Error (No_operator_keeper keeper_name)
  else if Option.fold ~none:false ~some:(is_person_declared_home ~base_path) claim
  then Error Operator_cannot_use_person_home
  else (
    match Option.map Authz_types.Runtime_id.of_string runtime_id with
    | None | Some (Error (_ : Authz_id.error)) -> Ok ()
    | Some (Ok runtime) ->
      if List.exists (Authz_types.Runtime_id.equal runtime) (person_runtimes ())
      then Error (Operator_cannot_use_person_runtime runtime)
      else Ok ())
;;

(* The account a decided turn runs on: the one the log gives the turn, under
   the root of the person whose Runtime it is. *)
let decided_turn_account ~base_path state (turn : Authz_keeper_turn.turn) claim =
  let open Result.Syntax in
  let owner = turn.Authz_keeper_turn.runtime_owner in
  let provider_account_id = turn.Authz_keeper_turn.provider_account_id in
  let* runtime_root = person_root ~base_path state owner in
  let* () = own_home ~runtime_root provider_account_id claim in
  let* () = asks_for_nothing provider_account_id claim in
  own_key ~runtime_root state provider_account_id claim
;;

(* The person, the turn and the home are read in the same state. *)
let multi_account ~zone ~base_path ~now request claim =
  let on_trusted judge = on_trusted zone judge in
  match request with
  | Operator_call ->
    if is_person_declared_home ~base_path claim
    then Error No_operator
    else on_trusted (fun (_ : Authz_zone.trusted) (_ : Authz_state.t) -> Ok ())
  | Own_account { user_id; provider_account_id } ->
    on_trusted (fun (_ : Authz_zone.trusted) state ->
      if Authz_state.acts state user_id
      then (
        let open Result.Syntax in
        let* runtime_root = person_root ~base_path state user_id in
        let* () = own_home ~runtime_root provider_account_id claim in
        let* () = asks_for_nothing provider_account_id claim in
        (* What the log says of the account, as a turn reads it. The home
           is checked first, so the answer says nothing of an account
           captured from another home. *)
        let* () =
          Result.map_error
            (fun reason -> Account_unavailable { provider_account_id; reason })
            (Authz_provider_account.availability state ~user_id provider_account_id)
        in
        (* The key is checked once the account is known to be theirs. *)
        own_key ~runtime_root state provider_account_id claim)
      else Error (Not_active user_id))
  | Operator_keeper_turn { keeper_name; runtime_id } ->
    check_operator_keeper ~home:(base_path, claim) ~keeper_name ~runtime_id zone
  | Keeper_turn { owner; keeper_id; channel; stored_scope; pat; runtime_id } ->
    on_trusted (fun trusted state ->
      Result.bind
        (decided_turn trusted ~owner ~keeper_id ~channel ~stored_scope ~pat ~runtime_id ~now)
        (fun turn -> decided_turn_account ~base_path state turn claim))
  | Guest_turn { owner; keeper_id; runtime_id } ->
    on_trusted (fun trusted state ->
      Result.bind
        (decided_guest_turn trusted ~owner ~keeper_id ~runtime_id ~now)
        (fun turn -> decided_turn_account ~base_path state turn claim))
;;

let judge request claim =
  match Atomic.get state with
  | Unpublished -> Error Not_published
  | Test_operator { base_path } ->
    (match request with
     | Keeper_turn _ | Guest_turn _ -> Error (Turn_refused Authz_keeper_turn.Not_bootstrapped)
     | Own_account { user_id; provider_account_id = _ } -> Error (Not_active user_id)
     | Operator_call ->
       if is_person_declared_home ~base_path claim then Error No_operator else Ok ()
     | Operator_keeper_turn _ ->
       if is_person_declared_home ~base_path claim
       then Error Operator_cannot_use_person_home
       else Ok ())
  | Published (Host_tool { base_path }) ->
    (match request with
     | Keeper_turn _ | Guest_turn _ -> Error (Turn_refused Authz_keeper_turn.Not_bootstrapped)
     | Own_account { user_id; provider_account_id = _ } -> Error (Not_active user_id)
     | Operator_keeper_turn { keeper_name; runtime_id = _ } ->
       Error (No_operator_keeper keeper_name)
     | Operator_call ->
       if is_person_declared_home ~base_path claim then Error No_operator else Ok ())
  | Published (Operator_keeper_process { base_path; keeper_name = own; person_runtimes }) ->
    (match request with
     | Keeper_turn _ | Guest_turn _ | Operator_call -> Error No_operator
     | Own_account { user_id; provider_account_id = _ } -> Error (Not_active user_id)
     | Operator_keeper_turn { keeper_name; runtime_id } ->
       check_own_operator_keeper ~claim ~base_path ~own ~person_runtimes ~keeper_name ~runtime_id ())
  | Published (Multi_account { zone; base_path; now }) ->
    multi_account ~zone ~base_path ~now request claim
;;

(* The judgment of a turn that reads no account, for a
   server to refuse on before it takes the call of the account. It gives
   nothing: a client starts only on what [authorize] gives. *)
let admit request =
  match Atomic.get state, request with
  | ( Unpublished
    , (Keeper_turn _ | Guest_turn _ | Operator_keeper_turn _ | Own_account _ | Operator_call) )
    -> Error Not_published
  | ( Published (Multi_account { zone; base_path = _; now })
    , Keeper_turn { owner; keeper_id; channel; stored_scope; pat; runtime_id } ) ->
    on_trusted zone (fun trusted (_ : Authz_state.t) ->
      decided_turn trusted ~owner ~keeper_id ~channel ~stored_scope ~pat ~runtime_id ~now
      |> Result.map (fun (_ : Authz_keeper_turn.turn) -> ()))
  | ( Published (Multi_account { zone; base_path = _; now })
    , Guest_turn { owner; keeper_id; runtime_id } ) ->
    on_trusted zone (fun trusted (_ : Authz_state.t) ->
      decided_guest_turn trusted ~owner ~keeper_id ~runtime_id ~now
      |> Result.map (fun (_ : Authz_keeper_turn.turn) -> ()))
  | ( Published (Multi_account { zone; base_path = _; now = _ })
    , Operator_keeper_turn { keeper_name; runtime_id } ) ->
    check_operator_keeper ~keeper_name ~runtime_id zone
  | Published (Multi_account { zone = _; base_path = _; now = _ }), (Own_account _ | Operator_call)
  | ( Test_operator _
    , (Keeper_turn _ | Guest_turn _ | Operator_keeper_turn _ | Own_account _ | Operator_call) )
    -> Ok ()
  | Published (Host_tool _), Operator_call -> Ok ()
  | ( Published (Operator_keeper_process { base_path; keeper_name = own; person_runtimes })
    , Operator_keeper_turn { keeper_name; runtime_id } ) ->
    check_own_operator_keeper ~base_path ~own ~person_runtimes ~keeper_name ~runtime_id ()
  | Published (Operator_keeper_process _), Operator_call -> Ok ()
  | Published (Operator_keeper_process _), (Keeper_turn _ | Guest_turn _) -> Error No_operator
  | Published (Operator_keeper_process _), Own_account { user_id; provider_account_id = _ } ->
    Error (Not_active user_id)
  | Published (Host_tool _), Operator_keeper_turn { keeper_name; runtime_id = _ } ->
    Error (No_operator_keeper keeper_name)
  | Published (Host_tool _), (Keeper_turn _ | Guest_turn _) ->
    Error (Turn_refused Authz_keeper_turn.Not_bootstrapped)
  | Published (Host_tool _), Own_account { user_id; provider_account_id = _ } ->
    Error (Not_active user_id)
;;

let unread_claim unread =
  { client = layout_client unread.unread_client
  ; declared_home = (if unread.home_is_declared then Some unread.unread_home else None)
  ; key_file = unread.unread_key_file
  ; asked_names = []
  }
;;

let official_claim sealed =
  { client = layout_client (Runtime_official_account.client sealed)
  ; declared_home =
      (match Runtime_official_account.source sealed with
       | Runtime_official_account.Declared_directory -> Some (Runtime_official_account.home sealed)
       | Runtime_official_account.Inherited_directory
       | Runtime_official_account.Inherited_user_home -> None)
  ; key_file = Runtime_official_account.key_file sealed
  ; asked_names = Runtime_official_account.names_asked_by_the_home sealed
  }
;;

let person_expected_home ~runtime_root provider_account_id (person : _ person_sealed) =
  match
    Layout.home
      ~runtime_root
      (layout_client person.person_client)
      ~account_id:(Authz_types.Provider_account_id.to_string provider_account_id)
  with
  | Error detail -> Error (Home_unresolved detail)
  | Ok expected ->
    if
      Authz_types.Provider_account_id.equal provider_account_id person.provider_account_id
      && String.equal expected person.account_home
    then Ok expected
    else Error (Not_the_account_home provider_account_id)
;;

let capture_person_account
    (type client)
    ~runtime_root
    ~expected_home
    ~provider_account_id
    ~(kind : Authz_provider_account_state.kind)
    (person : client person_sealed)
  : (client Runtime_official_account.t, refusal) result
  =
  let check_integration integration_id =
    if Authz_types.Integration_id.equal integration_id person.integration_id
    then Ok ()
    else
      Error
        (Not_the_account_integration
           { provider_account_id; expected = integration_id; claimed = person.integration_id })
  in
  let capture_login () =
    let open Result.Syntax in
    let* () =
      match person.person_client with
      | Runtime_official_account.Claude_code -> Ok ()
      | Runtime_official_account.Codex ->
        (match Runtime_official_account.codex_asked_names ~home:expected_home with
         | Error detail -> Error (Home_unresolved detail)
         | Ok [] -> Ok ()
         | Ok ((_ : string) :: (_ : string list)) ->
           Error (Home_asks_for_environment provider_account_id))
    in
    match
      Runtime_official_account.capture
        ~client:person.person_client
        ~declaration:(Some expected_home)
    with
    | Error detail -> Error (Home_unresolved detail)
    | Ok captured ->
      (match Runtime_official_account.names_asked_by_the_home captured with
       | [] -> Ok captured
       | (_ : string) :: (_ : string list) ->
         Error (Home_asks_for_environment provider_account_id))
  in
  let open Result.Syntax in
  match person.person_client, kind with
  | ( (Runtime_official_account.Claude_code | Runtime_official_account.Codex)
    , Authz_provider_account_state.Login { integration_id } ) ->
    let* () = check_integration integration_id in
    capture_login ()
  | ( Runtime_official_account.Codex
    , Authz_provider_account_state.Key { integration_id; generation = _ } ) ->
    let* () = check_integration integration_id in
    Error (Not_the_account_key provider_account_id)
  | ( Runtime_official_account.Claude_code
    , Authz_provider_account_state.Key { integration_id; generation } ) ->
    let* () = check_integration integration_id in
    (match Layout.key_file ~runtime_root ~account_id:provider_account_id ~generation with
     | Error detail -> Error (Home_unresolved detail)
     | Ok key_file ->
       (match
          Runtime_official_account.capture_on_key
            ~declaration:(Some expected_home)
            ~key_file
        with
        | Ok captured -> Ok captured
        | Error (Runtime_official_account.Key_not_read reason) ->
          Error (Account_key_unusable { provider_account_id; reason })
        | Error (Runtime_official_account.Key_not_captured detail) ->
          Error (Home_unresolved detail)))
;;

type grant =
  { provider_account_id : Authz_types.Provider_account_id.t
  ; runtime_root : string
  ; kind : Authz_provider_account_state.kind
  }

(* What the log gives of [provider_account_id] to the person whose Runtime it
   is, once [check] has passed the runtime root. *)
let granted ~base_path state ~owner provider_account_id ~check =
  let open Result.Syntax in
  let* runtime_root = person_root ~base_path state owner in
  let* () = check ~runtime_root provider_account_id in
  match
    Authz_provider_account_state.find state.Authz_state.provider_accounts provider_account_id
  with
  | None -> Error (Not_the_account_home provider_account_id)
  | Some { Authz_provider_account_state.kind; owner = _ } ->
    Ok { provider_account_id; runtime_root; kind }
;;

let decided_grant ~zone ~base_path ~now request ~check =
  let of_turn state (turn : Authz_keeper_turn.turn) =
    granted ~base_path state ~owner:turn.runtime_owner turn.provider_account_id ~check
  in
  match request with
  | Operator_call -> Error No_operator
  | Operator_keeper_turn { keeper_name; runtime_id = _ } -> Error (No_operator_keeper keeper_name)
  | Own_account { user_id; provider_account_id } ->
    on_trusted zone (fun (_ : Authz_zone.trusted) state ->
      if Authz_state.acts state user_id
      then
        granted ~base_path state ~owner:user_id provider_account_id
          ~check:(fun ~runtime_root provider_account_id ->
            Result.bind (check ~runtime_root provider_account_id) (fun () ->
              Result.map_error
                (fun reason -> Account_unavailable { provider_account_id; reason })
                (Authz_provider_account.availability state ~user_id provider_account_id)))
      else Error (Not_active user_id))
  | Keeper_turn { owner; keeper_id; channel; stored_scope; pat; runtime_id } ->
    on_trusted zone (fun trusted state ->
      Result.bind
        (decided_turn trusted ~owner ~keeper_id ~channel ~stored_scope ~pat ~runtime_id ~now)
        (of_turn state))
  | Guest_turn { owner; keeper_id; runtime_id } ->
    on_trusted zone (fun trusted state ->
      Result.bind
        (decided_guest_turn trusted ~owner ~keeper_id ~runtime_id ~now)
        (of_turn state))
;;

(* A process that opens no authorization log refuses every person's account. *)
let without_a_log = function
  | Operator_call -> No_operator
  | Operator_keeper_turn { keeper_name; runtime_id = _ } -> No_operator_keeper keeper_name
  | Own_account { user_id; provider_account_id = _ } -> Not_active user_id
  | Keeper_turn _ | Guest_turn _ -> Turn_refused Authz_keeper_turn.Not_bootstrapped
;;

let grant_for request provider_account_id =
  match Atomic.get state with
  | Unpublished -> Error Not_published
  | Test_operator _ | Published (Host_tool _ | Operator_keeper_process _) ->
    Error (without_a_log request)
  | Published (Multi_account { zone; base_path; now }) ->
    Result.bind
      (decided_grant ~zone ~base_path ~now request ~check:(fun ~runtime_root:_ _ -> Ok ()))
      (fun grant ->
         if Authz_types.Provider_account_id.equal grant.provider_account_id provider_account_id
         then Ok grant
         else Error (Not_the_account_home grant.provider_account_id))
;;

let capture_on_grant { provider_account_id; runtime_root; kind } (person : _ person_sealed) =
  Result.bind
    (person_expected_home ~runtime_root provider_account_id person)
    (fun expected_home ->
       capture_person_account ~runtime_root ~expected_home ~provider_account_id ~kind person)
;;

let authorize_person ?grant request (person : _ person_sealed) =
  match Atomic.get state, grant with
  | Unpublished, _ -> Error Not_published
  | Published (Operator_keeper_process _), Some grant -> capture_on_grant grant person
  | (Test_operator _ | Published (Host_tool _ | Operator_keeper_process _)), _ ->
    (match request with
     | Operator_call -> Error No_operator
     | Operator_keeper_turn { keeper_name; runtime_id = _ } ->
       Error (No_operator_keeper keeper_name)
     | Own_account { user_id; provider_account_id = _ }
     | Keeper_turn
         { owner = user_id
         ; keeper_id = _
         ; channel = _
         ; stored_scope = _
         ; pat = _
         ; runtime_id = _
         }
     | Guest_turn { owner = user_id; keeper_id = _; runtime_id = _ } ->
       Error (No_membership user_id))
  | Published (Multi_account { zone; base_path; now }), _ ->
    Result.bind
      (decided_grant ~zone ~base_path ~now request
         ~check:(fun ~runtime_root provider_account_id ->
           person_expected_home ~runtime_root provider_account_id person
           |> Result.map (fun (_ : string) -> ())))
      (fun grant -> capture_on_grant grant person)
;;

let host_caller = function
  | Keeper_turn _ | Guest_turn _ | Own_account _ -> Personal
  | Operator_call -> Operator
  | Operator_keeper_turn { keeper_name; runtime_id } -> Operator_keeper { keeper_name; runtime_id }
;;

let authorize ?grant request = function
  | Captured sealed ->
    judge request (official_claim sealed)
    |> Result.map (fun () -> { account = sealed; caller = host_caller request })
  | Person_account person ->
    authorize_person ?grant request person
    |> Result.map (fun account -> { account; caller = Personal })
  | Unread unread ->
    (* Who asks is judged first, as for every account: a caller it is not for
       is not told what is wrong with it. *)
    Result.bind
      (judge request (unread_claim unread))
      (fun () ->
         Error (Account_unread { provider_id = unread.provider_id; why = unread.why }))
;;

type host_refusal =
  | Host_unpublished
  | Host_not_shared

type host_denial =
  | Unavailable of host_refusal
  | Denied of refusal

let host_root publication caller =
  let checked base_path = function
    | Ok () -> Ok base_path
    | Error reason -> Error (Denied reason)
  in
  match publication, caller with
  | Unpublished, _ -> Error (Unavailable Host_unpublished)
  | (Published _ | Test_operator _), Personal
  | Published (Multi_account _), Unnamed -> Error (Unavailable Host_not_shared)
  | Published (Host_tool { base_path }), (Unnamed | Operator)
  | Test_operator { base_path }, (Unnamed | Operator | Operator_keeper _) -> Ok base_path
  | Published (Host_tool _), Operator_keeper { keeper_name; runtime_id = _ } ->
    Error (Denied (No_operator_keeper keeper_name))
  | Published (Operator_keeper_process _), Unnamed -> Error (Unavailable Host_not_shared)
  | Published (Operator_keeper_process { base_path; keeper_name = _; person_runtimes = _ }), Operator ->
    Ok base_path
  | ( Published (Operator_keeper_process { base_path; keeper_name = own; person_runtimes })
    , Operator_keeper { keeper_name; runtime_id } ) ->
    checked base_path
      (check_own_operator_keeper ~base_path ~own ~person_runtimes ~keeper_name ~runtime_id ())
  | Published (Multi_account { zone; base_path; now = _ }), Operator ->
    checked base_path (on_trusted zone (fun _ _ -> Ok ()))
  | Published (Multi_account { zone; base_path; now = _ }), Operator_keeper { keeper_name; runtime_id } ->
    checked base_path (check_operator_keeper ~keeper_name ~runtime_id zone)
;;

let host_access_for request =
  let caller = host_caller request in
  match host_root (Atomic.get state) caller with
  | Ok _ -> Ok (Shared_by_host caller)
  | Error (Unavailable reason) -> Error reason
  | Error (Denied _) -> Error Host_not_shared
;;

let check_host caller client =
  match host_root (Atomic.get state) caller with
  | Ok _ -> Ok ()
  | Error (Unavailable Host_unpublished) -> Error Not_published
  | Error (Unavailable Host_not_shared) -> Error (Host_account client)
  | Error (Denied reason) -> Error reason
;;

let authorize_host caller client =
  check_host caller client |> Result.map (fun () -> Shared_by_host caller)
;;

let recheck_host (Shared_by_host caller) client = check_host caller client

let authorize_host_for request client = authorize_host (host_caller request) client
let keeper_tool_request ~keeper_name = Operator_keeper_turn { keeper_name; runtime_id = None }
let authorize_host_without_request client = authorize_host Unnamed client

(* An API provider of the runtime table sends with the
   credential its operator declared, an account of the host (plan D4). A person
   API key provider sends only with that person's key file on authorized
   [Keeper_turn] or [Own_account] requests, never carrying operator
   credentials or headers from the template. *)
type api_sealed =
  | Host_api of Llm_provider.Provider_config.t
  | Person_api of
      { provider_account_id : Authz_types.Provider_account_id.t
      ; template_config : Llm_provider.Provider_config.t
      }

let seal_api config = Host_api config

let strip_api_credentials (config : Llm_provider.Provider_config.t) =
  { config with
    Llm_provider.Provider_config.api_key = Llm_provider.Secret.empty
  ; headers = []
  ; admission_account = None
  ; generation_authority = None
  ; credential_source = Llm_provider.Provider_config.Static_credential
  }
;;

let seal_person_api ~provider_account_id config =
  Person_api { provider_account_id; template_config = strip_api_credentials config }
;;

let api_provider_account_id = function
  | Host_api _ -> None
  | Person_api { provider_account_id; _ } -> Some provider_account_id
;;

let is_person_api sealed = Option.is_some (api_provider_account_id sealed)

type api_credential_kind =
  | Static_present
  | Static_absent
  | External_refreshable
  | Person_scoped

let api_credential_kind = function
  | Host_api config ->
    (match config.Llm_provider.Provider_config.credential_source with
     | Llm_provider.Provider_config.Refreshable_credential _ -> External_refreshable
     | Llm_provider.Provider_config.Static_credential ->
       if Llm_provider.Secret.is_empty config.Llm_provider.Provider_config.api_key
       then Static_absent
       else Static_present)
  | Person_api _ -> Person_scoped
;;

let raw_api_config = function
  | Host_api config -> config
  | Person_api { provider_account_id = _; template_config } -> template_config
;;

let api_declaration (sealed : api_sealed) =
  let config = raw_api_config sealed in
  { config with Llm_provider.Provider_config.api_key = Llm_provider.Secret.empty; headers = [] }
;;

let inject_person_api_key (template_config : Llm_provider.Provider_config.t) key =
  { template_config with
    Llm_provider.Provider_config.api_key =
      Llm_provider.Secret.of_string (Runtime_api_key_file.value key)
  ; headers = Runtime_provider_binding.default_headers_for_kind template_config.kind
  ; credential_source = Llm_provider.Provider_config.Static_credential
  }
;;

let read_key_generation ~runtime_root ~generation provider_account_id =
  match Layout.key_file ~runtime_root ~account_id:provider_account_id ~generation with
  | Error detail -> Error (Home_unresolved detail)
  | Ok key_path ->
    Runtime_api_key_file.read key_path
    |> Result.map_error (fun reason -> Account_key_unusable { provider_account_id; reason })
;;

let read_granted_key grant ~provider_account_id =
  match grant.kind with
  | Authz_provider_account_state.Key { integration_id = _; generation }
    when Authz_types.Provider_account_id.equal grant.provider_account_id provider_account_id ->
    read_key_generation ~runtime_root:grant.runtime_root ~generation provider_account_id
  | Authz_provider_account_state.Key _ | Authz_provider_account_state.Login _ ->
    Error (Not_the_account_key grant.provider_account_id)
;;

(* Resolves the key path from the owner's runtime root and the current generation
   recorded in the log, and reads it via [Runtime_api_key_file.read]. Never
   exposes filesystem paths in any refusal. *)
let read_person_api_key ~base_path (state : Authz_state.t) ~owner provider_account_id =
  let open Result.Syntax in
  let* runtime_root = person_root ~base_path state owner in
  match Authz_provider_account_state.find state.Authz_state.provider_accounts provider_account_id with
  | Some
      { Authz_provider_account_state.kind =
          Authz_provider_account_state.Key { integration_id = _; generation }
      ; owner = account_owner
      }
    when Authz_types.User_id.equal account_owner owner ->
    read_key_generation ~runtime_root ~generation provider_account_id
  | None
  | Some { Authz_provider_account_state.kind = Authz_provider_account_state.Login { integration_id = _ }; owner = _ }
  | Some { Authz_provider_account_state.kind = Authz_provider_account_state.Key _; owner = _ } ->
    Error (Not_the_account_key provider_account_id)
;;

(* The key of a person's API account a decided turn sends with: only the
   account the log gives the turn, read under the root of the person whose
   Runtime it is. *)
let decided_turn_api_key ~base_path state (turn : Authz_keeper_turn.turn) ~provider_account_id =
  if not (Authz_types.Provider_account_id.equal turn.Authz_keeper_turn.provider_account_id provider_account_id)
  then Error (Not_the_account_key turn.Authz_keeper_turn.provider_account_id)
  else
    read_person_api_key
      ~base_path
      state
      ~owner:turn.Authz_keeper_turn.runtime_owner
      provider_account_id
;;

let authorize_person_api_multi ~zone ~base_path ~now ~provider_account_id request =
  let open Result.Syntax in
  match request with
  | Operator_call -> Error No_operator
  | Operator_keeper_turn { keeper_name; runtime_id = _ } -> Error (No_operator_keeper keeper_name)
  | Own_account { user_id; provider_account_id = requested_id } ->
    if not (Authz_types.Provider_account_id.equal requested_id provider_account_id)
    then Error (Not_the_account_key requested_id)
    else
      on_trusted zone (fun (_ : Authz_zone.trusted) state ->
        if Authz_state.acts state user_id
        then (
          let* () =
            Result.map_error
              (fun reason -> Account_unavailable { provider_account_id; reason })
              (Authz_provider_account.availability state ~user_id provider_account_id)
          in
          read_person_api_key ~base_path state ~owner:user_id provider_account_id)
        else Error (Not_active user_id))
  | Keeper_turn { owner; keeper_id; channel; stored_scope; pat; runtime_id } ->
    on_trusted zone (fun trusted state ->
      let* turn = decided_turn trusted ~owner ~keeper_id ~channel ~stored_scope ~pat ~runtime_id ~now in
      decided_turn_api_key ~base_path state turn ~provider_account_id)
  | Guest_turn { owner; keeper_id; runtime_id } ->
    on_trusted zone (fun trusted state ->
      let* turn = decided_guest_turn trusted ~owner ~keeper_id ~runtime_id ~now in
      decided_turn_api_key ~base_path state turn ~provider_account_id)
;;

let authorize_person_api ?grant ~provider_account_id request =
  match Atomic.get state, grant with
  | Unpublished, _ -> Error Not_published
  | Published (Multi_account { zone; base_path; now }), _ ->
    authorize_person_api_multi ~zone ~base_path ~now ~provider_account_id request
  | Published (Operator_keeper_process _), Some grant ->
    read_granted_key grant ~provider_account_id
  | (Test_operator _ | Published (Host_tool _ | Operator_keeper_process _)), _ ->
    Error (without_a_log request)
;;

let authorize_api_for ?grant request = function
  | Host_api config ->
    authorize_host_for request Api_provider |> Result.map (fun (Shared_by_host _) -> config)
  | Person_api { provider_account_id; template_config } ->
    authorize_person_api ?grant ~provider_account_id request
    |> Result.map (inject_person_api_key template_config)
;;

let authorize_api sealed = authorize_api_for Operator_call sealed

let api_binding_identity sealed =
  Agent_core.Binding_identity.of_provider_config
    ~transport:Agent_core.Binding_identity.Http
    (raw_api_config sealed)
;;

(* Admission knows the accounts of one service apart by their keys. The name of
   an account stands for a key it has not got, or two such accounts would be one
   that declares two numbers. Nothing is sent under it. *)
let api_admission_allowances entries =
  Llm_provider.Provider_admission.allowances_of_configs
    (List.map
       (fun (id, sealed, without_its_key) ->
          let config = raw_api_config sealed in
          match without_its_key with
          | None -> id, config
          | Some account ->
            ( id
            , { config with
                Llm_provider.Provider_config.api_key = Llm_provider.Secret.of_string account
              } ))
       entries)
;;

let api_admission_snapshot = function
  | Host_api config -> Llm_provider.Provider_admission.snapshot_for ~config
  | Person_api _ -> None (* The authorized key determines this caller's pool. *)
;;

type native_refusal =
  | Native_unpublished
  | Native_tools_reach_other_homes of Runtime_native_tools.posture
  | Native_tools_reach_person_homes of Runtime_native_tools.posture
  | Person_homes_unread of
      { posture : Runtime_native_tools.posture
      ; unread : Unix.error
      }

let person_homes_path = Filename.concat Common.masc_dirname Layout.accounts_dir

let isolated_client_guidance =
  Printf.sprintf
    "Use a client that can disable native tools and set keeper.tools.native = %S in the Keeper profile."
    (Runtime_native_tools.to_string Native_none)
;;

let person_homes_present =
  Printf.sprintf
    "Native tools are unavailable while personal logins or keys remain under %s. A client \
     running as the server user could read them. Empty folders there do not count. %s"
    person_homes_path isolated_client_guidance
;;

let person_homes_unread unread =
  Printf.sprintf "Cannot inspect %s (%s). Native tools remain unavailable."
    person_homes_path (Unix.error_message unread)
;;

let person_homes_notice = function
  | Ok false -> None
  | Ok true -> Some person_homes_present
  | Error unread -> Some (person_homes_unread unread)
;;

let native_refusal_to_string = function
  | Native_unpublished ->
    "this process has not published whether a model turn may use the native tools of its CLI"
  | Native_tools_reach_other_homes posture ->
    Printf.sprintf "This request has no host access for native posture %S. %s"
      (Runtime_native_tools.to_string posture) isolated_client_guidance
  | Native_tools_reach_person_homes posture ->
    Printf.sprintf "Requested native posture %S. %s"
      (Runtime_native_tools.to_string posture) person_homes_present
  | Person_homes_unread { posture; unread } ->
    Printf.sprintf "Requested native posture %S. %s"
      (Runtime_native_tools.to_string posture) (person_homes_unread unread)
;;

(* The walk opens every folder under .masc/accounts, and one turn asks for each
   candidate, at admission and twice at the launch. *)
let authorize_native_when_no_person_homes ~base_path posture =
  match
    Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
      Layout.persons_remain ~base_path)
  with
  | Ok false -> Ok ()
  | Ok true -> Error (Native_tools_reach_person_homes posture)
  | Error unread -> Error (Person_homes_unread { posture; unread })
;;

let native_access publication caller posture =
  match publication, posture with
  | Unpublished, _ -> Error Native_unpublished
  | (Published _ | Test_operator _), Runtime_native_tools.Native_none -> Ok ()
  | (Published _ | Test_operator _), (Runtime_native_tools.Native_read | Native_full) ->
    (match host_root publication caller with
     | Ok base_path -> authorize_native_when_no_person_homes ~base_path posture
     | Error (Unavailable Host_unpublished) -> Error Native_unpublished
     | Error (Unavailable Host_not_shared | Denied _) ->
       Error (Native_tools_reach_other_homes posture))
;;

let authorize_native_for request posture =
  native_access (Atomic.get state) (host_caller request) posture
;;

let authorize_native_for_account (authorized : _ authorized) posture =
  native_access (Atomic.get state) authorized.caller posture
;;

let authorize_native posture = native_access (Atomic.get state) Unnamed posture

(* Admission for the engine has no runtime binding or captured account
   yet. In a multi-account process its owner and the refusal must refer
   to the same trusted read. The launcher still checks its own binding. *)
let authorize_native_for_keeper ~keeper_name posture =
  let publication = Atomic.get state in
  match publication with
  | Unpublished | Published (Host_tool _) | Test_operator _ ->
    native_access publication Unnamed posture
    |> Result.map_error (fun reason -> engine_keeper_admission_in publication keeper_name, reason)
  | Published (Operator_keeper_process { base_path; _ } | Multi_account { base_path; _ }) ->
    (match posture with
     | Runtime_native_tools.Native_none -> Ok ()
     | Native_read | Native_full ->
       let admission = engine_keeper_admission_in publication keeper_name in
       match admission with
       | Registered_operator_keeper ->
         authorize_native_when_no_person_homes ~base_path posture
         |> Result.map_error (fun reason -> admission, reason)
       | Active_person_keeper _ | Owner_disabled _ | Unregistered_keeper | Authz_uncertain ->
         Error (admission, Native_tools_reach_other_homes posture))
;;

module For_testing = struct
  let require_test_mode fn_name =
    if not (Host_config.is_test_mode (Host_config.host ()).test_mode)
    then
      invalid_arg
        (Printf.sprintf
           "Runtime_account_access.For_testing.%s is only permitted in test executables"
           fn_name)
  ;;

  let publish_test_operator_access ~base_path =
    require_test_mode "publish_test_operator_access";
    let observed = Atomic.get state in
    match observed with
    | Published (_ : t) | Test_operator _ -> Error Already_published
    | Unpublished ->
      if Atomic.compare_and_set state observed (Test_operator { base_path })
      then Ok ()
      else Error Already_published
  ;;

  let with_published access f =
    require_test_mode "with_published";
    let previous = Atomic.exchange state (Published access) in
    Fun.protect ~finally:(fun () -> Atomic.set state previous) f
  ;;
end
