(* See the interface. *)

module B = Authz_boot_mode
module E = Authz_invite_event
module I = Authz_install_record
module M = Authz_boot_mode_read
module Z = Authz_zone

let ( let* ) = Result.bind
let admin_invitation_lifetime_ms = 24 * 60 * 60 * 1000

(* 128 bits, as design 4.1 asks of a user id. *)
let id_bytes = 16
let token_bytes = 32

type invitation =
  { invite_id : Authz_types.Invite_id.t
  ; token : string
  ; expires_at_ms : int
  }

let invite_id invitation = invitation.invite_id
let expires_at_ms invitation = invitation.expires_at_ms
let invitation_path = "/accounts/invite"
let link ~base_url invitation = base_url ^ invitation_path ^ "#" ^ invitation.token

type activated =
  { workspace_id : Authz_types.Workspace_id.t
  ; invitation : invitation
  }

type invitation_error =
  | Invite_id_not_built of Authz_id.error
  | Body_not_built of Authz_body.error
  | Zone_not_opened of Z.open_error
  | Commit_failed of Z.error

type error =
  | Not_asked
  | Config_unreadable of string
  | Already_active
  | Turned_off
  | Boot_stops of string * string list
  | Workspace_id_not_built of Authz_id.error
  | Bootstrap_failed of Authz_bootstrap.error
  | Invitation_not_written of invitation_error

let invitation_error_to_string = function
  | Invite_id_not_built error -> "the invite id was refused: " ^ Authz_id.error_to_string error
  | Body_not_built error -> "the invitation was refused: " ^ Authz_body.error_to_string error
  | Zone_not_opened error -> "the zone was not opened: " ^ Z.open_error_to_string error
  | Commit_failed error -> Z.error_detail error
;;

(* Design 10.5: after Off, a boot starts a single user that keeps the records of
   the accounts read-only, and reactivation needs the recovery procedure. *)
let turned_off_text =
  "the accounts of this installation were turned off, so a boot starts a single user that \
   keeps their records read-only; turning them on again is not in this build"
;;

let error_to_string = function
  | Not_asked ->
    "config.json does not ask for Multi_account, so a boot starts a single user and there is \
     nothing to activate"
  | Config_unreadable detail ->
    "config.json cannot be read in full, so a boot starts a single user and there is nothing \
     to activate: "
    ^ detail
  | Already_active ->
    "the authorization log made Multi_account and the external store matches it: this \
     installation is already activated, and masc auth invite writes one more Admin invitation"
  | Turned_off -> turned_off_text
  | Boot_stops (first, rest) ->
    "a boot stops on this installation, and an activation would not change that: "
    ^ String.concat "; " (first :: rest)
  | Workspace_id_not_built error -> "the workspace id was refused: " ^ Authz_id.error_to_string error
  | Bootstrap_failed error -> "the bootstrap failed: " ^ Authz_bootstrap.error_to_string error
  | Invitation_not_written error ->
    "the installation is bootstrapped and holds no Admin invitation; masc auth invite writes \
     one while no server runs: "
    ^ invitation_error_to_string error
;;

(* Design 5.1: the one row where a boot opens the host-local bootstrap. *)
let asked ~base_path ~config_dir ~anonymous_mutations =
  let input = M.input ~base_path ~config_dir ~anonymous_mutations in
  match M.decide input with
  | M.Stop M.Activation_requested -> Ok ()
  | M.Boot_after_off (_ : Authz_state.t) -> Error Turned_off
  | M.Boot_single_user ->
    (match input.B.settings with
     | B.Settings_read _ -> Error Not_asked
     | B.Settings_unreadable detail -> Error (Config_unreadable detail))
  | M.Boot_multi_account -> Error Already_active
  | M.Stop ((M.Refuse _ | M.Authorization_uncertain) as stop) ->
    let first, rest = M.messages input stop in
    Error (Boot_stops (first, rest))
;;

let write_invitation ~base_path ~external_store ~now_ms =
  let* invite_id =
    Result.map_error
      (fun error -> Invite_id_not_built error)
      (Authz_types.Invite_id.of_string (Random_id.hex ~bytes:id_bytes))
  in
  let token = Random_id.hex ~bytes:token_bytes in
  let expires_at_ms = now_ms () + admin_invitation_lifetime_ms in
  let* body =
    Result.map_error
      (fun error -> Body_not_built error)
      (E.to_body
         (E.Issued
            { invite_id; token_digest = E.Token_digest.of_token token; expires_at_ms; role = E.Admin }))
  in
  let* zone =
    Result.map_error
      (fun error -> Zone_not_opened error)
      (Z.open_at_start
         ~now_ms
         ~log_path:(Authz_log.path_of_base_path ~base_path)
         ~store_path:external_store)
  in
  let* (_ : Z.committed) =
    Result.map_error
      (fun error -> Commit_failed error)
      (Z.commit
         zone
         { Z.author = Authz_records.Author.Local_operator; kind = Authz_record.Kind.Invite; body })
  in
  Ok { invite_id; token; expires_at_ms }
;;

type prepared =
  { bootstrap : Authz_bootstrap.prepared
  ; workspace_id : Authz_types.Workspace_id.t
  ; base_path : string
  ; external_store : string
  ; now_ms : unit -> int
  }

let prepare ~base_path ~config_dir ~external_store ~anonymous_mutations ~now_ms =
  let* () = asked ~base_path ~config_dir ~anonymous_mutations in
  let* workspace_id =
    Result.map_error
      (fun error -> Workspace_id_not_built error)
      (Authz_types.Workspace_id.of_string (Random_id.hex ~bytes:id_bytes))
  in
  let* bootstrap =
    Result.map_error
      (fun error -> Bootstrap_failed error)
      (Authz_bootstrap.prepare
         { Authz_bootstrap.base_path; config_dir; external_store; workspace_id; now_ms })
  in
  Ok { bootstrap; workspace_id; base_path; external_store; now_ms }
;;

let complete { bootstrap; workspace_id; base_path; external_store; now_ms } =
  let* (_ : Authz_bootstrap.completed) =
    Result.map_error (fun error -> Bootstrap_failed error) (Authz_bootstrap.write bootstrap)
  in
  let* invitation =
    Result.map_error
      (fun error -> Invitation_not_written error)
      (write_invitation ~base_path ~external_store ~now_ms)
  in
  Ok { workspace_id; invitation }
;;

let activate ~base_path ~config_dir ~external_store ~anonymous_mutations ~now_ms =
  let* prepared = prepare ~base_path ~config_dir ~external_store ~anonymous_mutations ~now_ms in
  complete prepared
;;

type invite_error =
  | Not_activated
  | Accounts_turned_off
  | Not_served_as_active of string * string list
  | Store_not_located of string
  | Invite_not_written of invitation_error

let invite_error_to_string = function
  | Not_activated ->
    "no installation is active for multi-account use here: activate it with masc auth bootstrap"
  | Accounts_turned_off -> turned_off_text
  | Not_served_as_active (first, rest) ->
    "a boot stops on this installation, and not on an active one: " ^ String.concat "; " (first :: rest)
  | Store_not_located detail -> "the external store is not located: " ^ detail
  | Invite_not_written error -> "the Admin invitation was not written: " ^ invitation_error_to_string error
;;

(* Design 5.1: an installation that a boot finds in Multi_account, with an
   external store that matches the log. *)
let active ~base_path ~config_dir ~anonymous_mutations =
  let input = M.input ~base_path ~config_dir ~anonymous_mutations in
  match M.decide input with
  | M.Boot_multi_account -> Ok ()
  | M.Boot_single_user | M.Stop M.Activation_requested -> Error Not_activated
  | M.Boot_after_off (_ : Authz_state.t) -> Error Accounts_turned_off
  | M.Stop ((M.Refuse _ | M.Authorization_uncertain) as stop) ->
    let first, rest = M.messages input stop in
    Error (Not_served_as_active (first, rest))
;;

let located_store ~config_dir ~base_path =
  match I.locate ~config_dir ~base_path with
  | Error error -> Error (Store_not_located (I.locate_error_to_string error))
  | Ok located ->
    (match I.read located with
     | Error error -> Error (Store_not_located (I.read_error_to_string error))
     | Ok None -> Error (Store_not_located "the install record names no external store")
     | Ok (Some store) -> Ok (store : I.Store_path.t :> string))
;;

let active_store ~base_path ~config_dir ~anonymous_mutations =
  let* () = active ~base_path ~config_dir ~anonymous_mutations in
  located_store ~config_dir ~base_path
;;

let invite ~base_path ~config_dir ~anonymous_mutations ~now_ms =
  let* external_store = active_store ~base_path ~config_dir ~anonymous_mutations in
  Result.map_error
    (fun error -> Invite_not_written error)
    (write_invitation ~base_path ~external_store ~now_ms)
;;

type auto_bootstrapped =
  { workspace_id : Authz_types.Workspace_id.t
  ; external_store : string
  ; user_id : Authz_types.User_id.t
  ; operator_keepers : Authz_types.Engine_name.t list
  ; key_path : string
  ; session_path : string
  }

type auto_bootstrap_step =
  | Open_zone
  | Issue_admin_invite
  | Admit_local_operator
  | Enroll_operator_keeper of Authz_types.Engine_name.t
  | Issue_admin_session
  | Write_local_operator_key
  | Write_local_operator_session

let auto_bootstrap_step_to_string = function
  | Open_zone -> "open_zone"
  | Issue_admin_invite -> "issue_admin_invite"
  | Admit_local_operator -> "admit_local_operator"
  | Enroll_operator_keeper name ->
    "enroll_operator_keeper:" ^ Authz_types.Engine_name.to_string name
  | Issue_admin_session -> "issue_admin_session"
  | Write_local_operator_key -> "write_local_operator_key"
  | Write_local_operator_session -> "write_local_operator_session"
;;

type auto_bootstrap_error =
  | Auto_already_active
  | Auto_turned_off
  | Auto_refused of string
  | Auto_default_store_invalid of I.Store_path.problem
  | Auto_workspace_id_not_built of Authz_id.error
  | Auto_bootstrap_failed of Authz_bootstrap.error
  | Auto_bootstrap_partial of
      { step : auto_bootstrap_step
      ; detail : string
      }

let auto_bootstrap_error_to_string = function
  | Auto_already_active ->
    "auto-bootstrap skipped: this installation is already bootstrapped for multi-account \
     mode"
  | Auto_turned_off -> turned_off_text
  | Auto_refused detail -> "auto-bootstrap refused: " ^ detail
  | Auto_default_store_invalid problem ->
    "the default external store path cannot be used: "
    ^ I.Store_path.problem_to_string problem
  | Auto_workspace_id_not_built error ->
    "the workspace id was refused: " ^ Authz_id.error_to_string error
  | Auto_bootstrap_failed error ->
    let detail = Authz_bootstrap.error_to_string error in
    (match error with
     | Authz_bootstrap.External_store_path_invalid { problem = Inside_base_path; _ } ->
       detail
       ^ ". Use a subdirectory workspace, set XDG_CONFIG_HOME outside base_path, or run \
          masc auth bootstrap --external-store PATH"
     | External_store_path_invalid { problem = Store_path _ | Is_install_record; _ }
     | No_config_dir
     | Install_record_not_located _
     | Install_record_unreadable _
     | Install_record_changed _
     | Path_not_inspected _
     | External_store_in_the_way _
     | Log_not_opened _
     | Log_not_empty _
     | External_store_not_opened _
     | Not_a_fresh_installation _
     | Install_record_not_written _
     | External_store_not_created _
     | Zone_failed _
     | Mode_event_not_built _ -> "auto-bootstrap failed before writing the log: " ^ detail)
  | Auto_bootstrap_partial { step; detail } ->
    Printf.sprintf
      "auto-bootstrap failed partway through at step %s (%s); refusing to boot \
       unauthenticated"
      (auto_bootstrap_step_to_string step)
      detail
;;

(* Auto-bootstrap triggers ONLY on [No_mode_event + Authz_high_water.Absent]
   with strict auth settings and no anonymous mutations. Every other state
   fails closed before writing any byte. *)
let check_auto_bootstrap_ready ~base_path ~config_dir ~anonymous_mutations =
  let input = M.input ~base_path ~config_dir ~anonymous_mutations in
  let* () =
    match input.B.log_mode with
    | B.No_mode_event -> Ok ()
    | B.Made_multi_account -> Error Auto_already_active
    | B.Made_off (_ : Authz_state.t) -> Error Auto_turned_off
    | B.Log_unreadable detail -> Error (Auto_refused ("authorization log unreadable: " ^ detail))
  in
  let* () =
    match input.B.high_water with
    | B.Judged Authz_high_water.Absent -> Ok ()
    | B.Judged Authz_high_water.Matches ->
      Error (Auto_refused "external store already holds history for an empty log (Rewound_before_bootstrap)")
    | B.Judged (Authz_high_water.Mismatch (first, rest)) ->
      Error
        (Auto_refused
           ("external store disagrees with an empty log (Rewound_before_bootstrap): "
            ^ String.concat "; " (List.map Authz_high_water.reason_to_string (first :: rest))))
    | B.Store_unreadable detail ->
      Error (Auto_refused ("external store unreadable: " ^ detail))
  in
  let* () =
    if input.B.anonymous_mutations
    then Error (Auto_refused "MASC_ALLOW_ANONYMOUS_MUTATIONS cannot be enabled")
    else Ok ()
  in
  let* () =
    match input.B.settings with
    | B.Settings_read { enabled = true; require_token = true } -> Ok ()
    | B.Settings_read { enabled = false; require_token = _ } ->
      Error (Auto_refused "auth.enabled must be true")
    | B.Settings_read { enabled = true; require_token = false } ->
      Error (Auto_refused "auth.require_token must be true")
    | B.Settings_unreadable detail -> Error (Auto_refused ("config.json unreadable: " ^ detail))
  in
  match input.B.requested with
  | B.Not_set | B.Requested Masc_domain.Multi_account -> Ok ()
  | B.Requested Masc_domain.Single_user ->
    Error (Auto_refused "config.json explicitly sets account_mode to Single_user")
  | B.Unknown_value value ->
    Error (Auto_refused (Printf.sprintf "config.json has unknown account_mode %S" value))
;;

let resolve_auto_store_path ~base_path ~config_dir ~external_store =
  match external_store with
  | Some path -> Ok path
  | None ->
    (match I.locate ~config_dir ~base_path with
     | Error error ->
       Error (Auto_bootstrap_failed (Authz_bootstrap.Install_record_not_located error))
     | Ok I.No_config_dir -> Error (Auto_bootstrap_failed Authz_bootstrap.No_config_dir)
     | Ok (I.Located record) ->
       (match I.default_external_store_path record with
        | Ok store -> Ok (store : I.Store_path.t :> string)
        | Error problem -> Error (Auto_default_store_invalid problem)))
;;

let auto_bootstrap
      ~base_path
      ~config_dir
      ~external_store
      ~operator_keepers
      ~anonymous_mutations
      ~now_ms
  =
  let operator_error detail = Auto_refused detail in
  let fresh () =
    let* () = check_auto_bootstrap_ready ~base_path ~config_dir ~anonymous_mutations in
    let* store_path = resolve_auto_store_path ~base_path ~config_dir ~external_store in
    let* plan, key, cookie =
      Result.map_error
        operator_error
        (Authz_initial_operator.create
           ~expires:(now_ms () + admin_invitation_lifetime_ms)
           ~keepers:operator_keepers)
    in
    let* workspace_id =
      Result.map_error operator_error (Authz_initial_operator.workspace_id plan)
    in
    let* prepared =
      Result.map_error
        (fun error -> Auto_bootstrap_failed error)
        (Authz_bootstrap.prepare
           { base_path; config_dir; external_store = store_path; workspace_id; now_ms })
    in
    let write step result =
      Result.map_error
        (fun e ->
           Auto_bootstrap_partial
             { step; detail = Authz_local_operator.write_error_to_string e })
        result
    in
    let* key_path =
      write Write_local_operator_key (Authz_local_operator.write_key ~base_path key)
    in
    let* session_path =
      write
        Write_local_operator_session
        (Authz_local_operator.write_session ~base_path cookie)
    in
    let* () =
      write
        Open_zone
        (Authz_local_operator.write_initial_setup
           ~base_path
           (Authz_initial_operator.encode plan))
    in
    let* _ =
      Result.map_error
        (fun error -> Auto_bootstrap_failed error)
        (Authz_bootstrap.write prepared)
    in
    let* () =
      Result.map_error
        operator_error
        (Authz_initial_operator.finish
           ~base_path
           ~external_store:store_path
           ~now_ms
           ~invite_lifetime_ms:admin_invitation_lifetime_ms
           plan)
    in
    Ok
      { workspace_id
      ; external_store = store_path
      ; user_id = Authz_initial_operator.user_id plan
      ; operator_keepers = Authz_initial_operator.operator_keepers plan
      ; key_path
      ; session_path
      }
  in
  (* Validate the fresh installation before creating its private lock directory;
     then recheck freshness while holding the process and file lock. *)
  let* () = check_auto_bootstrap_ready ~base_path ~config_dir ~anonymous_mutations in
  let* locked =
    Result.map_error
      operator_error
      (Authz_local_operator.with_initial_setup_lock ~base_path fresh)
  in
  locked
;;

let resume_initial_operator ~booted ~now_ms =
  let base_path = M.multi_account_base_path booted in
  let external_store = M.multi_account_external_store booted in
  let* pending = Authz_local_operator.read_initial_setup ~base_path in
  match pending with
  | None -> Ok ()
  | Some _ ->
    let* result =
      Authz_local_operator.with_initial_setup_lock ~base_path (fun () ->
        Authz_initial_operator.resume
          ~base_path
          ~external_store
          ~now_ms
          ~invite_lifetime_ms:admin_invitation_lifetime_ms)
    in
    result
;;
