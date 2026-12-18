open Authz_types

type key_state =
  | Key_readable
  | Key_missing
  | Key_unreadable
  | Key_not_looked_at

type kind =
  | Login
  | Key of key_state

type blocked =
  | Removal_start_given_up
  | Removal_key_not_removed
  | Removal_home_not_removed
  | Replacement_start_given_up

type account =
  { provider_account_id : string
  ; integration_id : string
  ; kind : kind
  ; blocked : blocked option
  }

type unread =
  | Unread_configuration_unavailable
  | Unread_template_not_declared
  | Unread_model_not_bound
  | Unread_runtime_not_bound
  | Unread_not_materialized
  | Unread_key_missing
  | Unread_key_unreadable

type model =
  | Model of string
  | Unread of unread

type runtime =
  { runtime_id : string
  ; provider_account_id : string
  ; model : model
  }

type t =
  { accounts : account list
  ; runtimes : runtime list
  }

let all_blocked =
  [ Removal_start_given_up
  ; Removal_key_not_removed
  ; Removal_home_not_removed
  ; Replacement_start_given_up
  ]
;;

let all_unread =
  [ Unread_configuration_unavailable
  ; Unread_template_not_declared
  ; Unread_model_not_bound
  ; Unread_runtime_not_bound
  ; Unread_not_materialized
  ; Unread_key_missing
  ; Unread_key_unreadable
  ]
;;

let unread_of_error = function
  | Runtime_account_runtime.Template_not_declared (_ : string) -> Unread_template_not_declared
  | Runtime_account_runtime.Model_not_bound _ -> Unread_model_not_bound
  | Runtime_account_runtime.Runtime_not_bound _ -> Unread_runtime_not_bound
  | Runtime_account_runtime.Key_missing -> Unread_key_missing
  | Runtime_account_runtime.Key_unreadable (_ : Runtime_api_key_file.unreadable) ->
    Unread_key_unreadable
  | Runtime_account_runtime.Not_materialized (_ : string) -> Unread_not_materialized
;;

(* The model of the binding of the account's template that makes the Runtime
   id, the binding a turn of the Runtime finds: the key of its [models.<id>]
   table, as the integrations list names it and a verification takes it. A
   binding may remain after the operator removes its model, so the model
   declaration is looked up as well. *)
let model_of ~config ~integration id (runtime : Authz_runtime_state.runtime) =
  match config with
  | None -> Unread Unread_configuration_unavailable
  | Some config ->
    (match
       Runtime_account_runtime.binding_of
         config
         ~template:integration
         ~provider_id:(Provider_account_id.to_string runtime.provider_account_id)
         ~binding:(Runtime_account_runtime.Runtime (Runtime_id.to_string id))
     with
     | Error error -> Unread (unread_of_error error)
     | Ok binding ->
       (match Runtime_schema.model_of_id config binding.model_id with
        | Some _ -> Model binding.model_id
        | None -> Unread Unread_not_materialized))
;;

(* What the list says of the key of a key account. A place that was not
   looked at has its reason in the log. *)
let key_state_of account = function
  | Runtime_key_account_files.Key_readable -> Key_readable
  | Runtime_key_account_files.Key_not_read Runtime_api_key_file.Key_missing -> Key_missing
  | Runtime_key_account_files.Key_not_read
      (Runtime_api_key_file.Key_unreadable (_ : Runtime_api_key_file.unreadable)) ->
    Key_unreadable
  | Runtime_key_account_files.Key_not_looked_at detail ->
    Log.Server.warn
      "The key file of account %s was not looked at for the list of its owner: %s"
      (Provider_account_id.to_string account)
      detail;
    Key_not_looked_at
;;

let blocked_of = function
  | Authz_provider_account.Removal Authz_provider_account.Start_given_up ->
    Removal_start_given_up
  | Authz_provider_account.Removal
      (Authz_provider_account.Stayed Authz_purge_event.Key_not_removed) ->
    Removal_key_not_removed
  | Authz_provider_account.Removal
      (Authz_provider_account.Stayed Authz_purge_event.Home_not_removed) ->
    Removal_home_not_removed
  | Authz_provider_account.Replacement_start_given_up -> Replacement_start_given_up
;;

let load ~runtime_root ~config state user_id =
  (* What an account runs on is named in its record in the authorization log. *)
  let shown =
    List.map
      (fun ({ provider_account_id = account; kind; blocked } : Authz_provider_account.shown) ->
        let integration, kind =
          match kind with
          | Authz_provider_account_state.Login { integration_id } ->
            Integration_id.to_string integration_id, Login
          | Authz_provider_account_state.Key { integration_id; generation } ->
            ( Integration_id.to_string integration_id
            , Key
                (key_state_of
                   account
                   (Runtime_key_account_files.key_state
                      ~runtime_root
                      ~account_id:account
                      ~generation)) )
        in
        (* Whether a Runtime of the account is listed is what a turn of it is
           judged by, not what the list has a word for: a reduction on the
           credential that [blocked] does not name hides the Runtimes all the
           same. *)
        let in_use = Result.is_ok (Authz_provider_account.availability state ~user_id account) in
        ( account
        , in_use
        , { provider_account_id = Provider_account_id.to_string account
          ; integration_id = integration
          ; kind
          ; blocked = Option.map blocked_of blocked
          } ))
      (Authz_provider_account.shown state user_id)
  in
  (* A Runtime is made only on an account its maker owns (the log refuses
     [Account_not_theirs]). One whose account is not shown, because its
     removal is pending or went through, is not shown either, and neither is
     one on an account a removal or the start of a replacement of its key
     stopped on: its record stays, and every turn of it is refused. *)
  let runtimes =
    List.filter_map
      (fun (id, (runtime : Authz_runtime_state.runtime)) ->
        List.find_map
          (fun (account, in_use, (shown : account)) ->
            if in_use && Provider_account_id.equal account runtime.provider_account_id
            then
              Some
                { runtime_id = Runtime_id.to_string id
                ; provider_account_id = Provider_account_id.to_string runtime.provider_account_id
                ; model = model_of ~config ~integration:shown.integration_id id runtime
                }
            else None)
          shown)
      (Authz_runtime.owned state user_id)
  in
  { accounts = List.map (fun (_, _, account) -> account) shown; runtimes }
;;

type error = No_membership

let error_message = function
  | No_membership -> "the principal has no membership"
;;

let load_of_person ~base_path (state : Authz_state.t) user_id =
  match Authz_principal_state.find_membership state.Authz_state.principals user_id with
  | None -> Error No_membership
  | Some { Authz_principal_state.account_home_namespace = namespace; workspace_id = _ } ->
    let runtime_root = Runtime_account_home_layout.person_runtime_root ~base_path ~namespace in
    let config = Result.to_option (Server_runtime_setup_actions.config ~base_path) in
    Ok (load ~runtime_root ~config state user_id)
;;

module K = Authz_record.Kind

let changes_the_list = function
  (* A new block hides the Runtimes of its account when it is on a
     credential, and the publication does not name the subject. *)
  | Authz_zone.Held -> true
  | Authz_zone.Recorded kind ->
    (match kind with
     (* What [load] reads: the accounts and their owners, the removals, the
        Runtimes a person owns and the membership of the person, which a
        delete of the person drops. *)
     | K.Provider_account | K.Purge | K.Runtime | K.Principal -> true
     (* A cancel drops a block only on a subject with an owner behind it, an
        invite, a registration or a person ([Authz_state.owner_behind]).
        [load] reads only the blocks on a credential. *)
     | K.Revocation_cancel -> false
     (* A grant, and its revocation: a permission revocation takes a grant
        and no other subject. [load] reads the Runtimes by their owner. *)
     | K.Runtime_grant | K.Permission_revocation -> false
     (* An admission makes a person who had no membership, and so no list:
        the log refuses a user id that is taken. *)
     | K.Admission -> false
     (* Who may read, not what the list holds: the gate of the list lets an
        Admin and a Member read their own alike. *)
     | K.Invite | K.Registration | K.Session | K.Pat | K.Admin_assignment -> false
     (* Owners that never own a provider account: services, guest Players
        and Slack people. *)
     | K.Internal_service_credential | K.Player_credential | K.Slack_link | K.Slack_guest -> false
     (* Keepers on a Runtime, and the sets of permissions: [load] reads
        neither. *)
     | K.Keeper | K.Operator_keeper | K.Permission_set | K.Permission_set_attachment -> false
     (* The server writes the mode while it boots, before it serves
        ([Server_runtime_bootstrap.judge]), and [masc login] writes it in
        its own process: no zone of a serving server publishes one. *)
     | K.Mode_event -> false
     (* The state reads none of these, so no zone publishes one. *)
     | K.Delegate_policy
     | K.Trigger_evidence
     | K.Lease_terminal_evidence
     | K.Preauthorized_expiry
     | K.Local_recovery -> false)
;;

let subscribe_changed changed =
  let from_zone =
    Authz_zone.subscribe (fun publication -> if changes_the_list publication then changed ())
  in
  let from_key_files = Runtime_key_account_files.subscribe_written changed in
  fun () ->
    from_zone ();
    from_key_files ()
;;
