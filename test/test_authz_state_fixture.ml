module K = Authz_record.Kind

module M = Authz_mode_event
module Mode = Authz_mode_state
module R = Authz_record
module S = Authz_state

(* The replay keeps the state and counts the changes ([S.apply]); these cases read only the state. *)
let step state record = Result.map (fun (applied : S.applied) -> applied.S.state) (S.apply state record)

let id_of_string of_string text =
  match of_string text with
  | Ok id -> id
  | Error _ -> Alcotest.failf "fixture id %s rejected by Authz_id" text
;;

let workspace = id_of_string Authz_types.Workspace_id.of_string "workspace-1"

let user = id_of_string Authz_types.User_id.of_string "user-1"

let at_ms = 1_700_000_000_000

let authors =
  [ Authz_records.Author.Authenticated (Authz_types.Principal.Human user)
  ; Authz_records.Author.Local_operator
  ; Authz_records.Author.System_cron
  ; Authz_records.Author.System_maintenance
  ]
;;

(* A record of [kind] by the first author that may write it. The chain is not
   checked by [step], so every record starts at the genesis. *)
let record kind body =
  match List.find_opt (fun author -> R.admits kind author) authors with
  | None -> Alcotest.failf "no author may write %s" (K.to_string kind)
  | Some author ->
    (match R.make ~head:R.genesis ~at_ms ~author ~kind ~body with
     | Ok record -> record
     | Error _ -> Alcotest.failf "fixture %s record refused" (K.to_string kind))
;;

let body_of_json json =
  match Authz_body.of_yojson json with
  | Ok body -> body
  | Error error -> Alcotest.failf "fixture body refused: %s" (Authz_body.error_to_string error)
;;

let mode_record event workspace_id =
  match M.to_body { M.event; workspace_id } with
  | Ok body -> record K.Mode_event body
  | Error error -> Alcotest.failf "fixture mode event refused: %s" (Authz_body.error_to_string error)
;;

let mode = Alcotest.testable (fun fmt m -> Format.pp_print_string fmt (Mode.to_string m)) Mode.equal

let step_label = function
  | Ok (state : S.t) -> "ok: " ^ Mode.to_string state.S.mode
  | Error refusal -> "refused: " ^ S.refusal_to_string refusal
;;

let step_ok state record =
  match step state record with
  | Ok state -> state
  | Error refusal -> Alcotest.failf "the fixture record was refused: %s" (S.refusal_to_string refusal)
;;

let bootstrapped () = step_ok S.empty (mode_record M.Fresh_bootstrap workspace)

(* ---- invitations ---- *)

module I = Authz_invite_event

let invite_id = id_of_string Authz_types.Invite_id.of_string "invite-1"

(* A reduction that the store gave up, named by the record it was for. *)
let intent_for ~aborted change =
  match Authz_record.Hash.of_hex aborted with
  | Some aborted ->
    { Authz_external_store.previous_record_hash = R.Hash.genesis
    ; intended_next_record_digest = aborted
    ; change
    }
  | None -> Alcotest.fail "fixture digest refused"
;;

let held ?(aborted = String.make 64 'a') ?(event = Authz_external_store.Change.Revoke) subject =
  match S.held_of_intent (intent_for ~aborted (Authz_external_store.Change.Authz { event; subject })) with
  | Some held -> held
  | None -> Alcotest.fail "fixture change reduces nothing"
;;

let hex_list hashes = List.sort String.compare (List.map R.Hash.to_hex hashes)

let held_digests state = hex_list (List.map (fun held -> held.S.aborted) state.S.revocation_pending)

let principal_subject id = Authz_records.Subject.Principal (Authz_types.Principal.Human id)

(* ---- admissions ---- *)

module Adm = Authz_admission_event

module X = Authz_external_identity

let identity_of sub =
  match X.google ~sub with
  | Ok identity -> identity
  | Error error -> Alcotest.failf "fixture identity refused: %s" (X.error_to_string error)
;;

let bob = id_of_string Authz_types.User_id.of_string "user-2"

let second_invite = id_of_string Authz_types.Invite_id.of_string "invite-2"

let third_invite = id_of_string Authz_types.Invite_id.of_string "invite-3"

let fourth_invite = id_of_string Authz_types.Invite_id.of_string "invite-4"

let issue_record ?(at_ms = at_ms) id token =
  match
    I.to_body
      (I.Issued
         { invite_id = id
         ; token_digest = I.Token_digest.of_token token
         ; expires_at_ms = at_ms + 1000
         ; role = I.Admin
         })
  with
  | Error _ -> Alcotest.fail "fixture invite refused"
  | Ok body ->
    (match R.make ~head:R.genesis ~at_ms ~author:Authz_records.Author.Local_operator ~kind:K.Invite ~body with
     | Ok record -> record
     | Error _ -> Alcotest.fail "fixture invite record refused")
;;

(* The revocation of an invitation that closes the given blocks. *)
let revoke_record ~closes id =
  match I.to_body (I.Revoked { invite_id = id }) with
  | Error error -> Alcotest.failf "fixture revocation refused: %s" (Authz_body.error_to_string error)
  | Ok body ->
    (match R.make ~head:R.genesis ~at_ms ~author:Authz_records.Author.Local_operator ~kind:K.Invite ~body with
     | Ok record -> R.closing record ~closes:(List.map (fun held -> held.S.aborted) closes)
     | Error _ -> Alcotest.fail "fixture revocation record refused")
;;

let admission_through_record ?author ?(at_ms = at_ms) ~user_id ~identity through =
  let author =
    match author with
    | Some author -> author
    | None -> Authz_records.Author.Authenticated (Authz_types.Principal.Human user_id)
  in
  let membership =
    { Adm.workspace_id = workspace
    ; account_home_namespace =
        id_of_string Authz_types.Account_home_namespace.of_string ("ns-" ^ Authz_types.User_id.to_string user_id)
    }
  in
  match Adm.to_body { Adm.user_id; identity; through; membership } with
  | Error _ -> Alcotest.fail "fixture admission refused"
  | Ok body ->
    (match R.make ~head:R.genesis ~at_ms ~author ~kind:K.Admission ~body with
     | Ok record -> record
     | Error _ -> Alcotest.fail "fixture admission record refused")
;;

let admission_record ?author ?at_ms ~user_id ~identity ~invite () =
  admission_through_record ?author ?at_ms ~user_id ~identity (Adm.Invite invite)
;;

let invited () =
  step_ok (step_ok (bootstrapped ()) (issue_record invite_id "token-1")) (issue_record second_invite "token-2")
;;

let alice_identity = identity_of "111"

(* ---- Admin assignments ---- *)

module Admin = Authz_admin_event

let admin_ended ~cause ~by ~user_id =
  match Admin.to_body (Admin.Revoked { user_id; cause }) with
  | Error _ -> Alcotest.fail "fixture revocation refused"
  | Ok body ->
    (match
       R.make
         ~head:R.genesis
         ~at_ms
         ~author:(Authz_records.Author.Authenticated (Authz_types.Principal.Human by))
         ~kind:K.Admin_assignment
         ~body
     with
     | Ok record -> record
     | Error _ -> Alcotest.fail "fixture revocation record refused")
;;

let admin_record ~by ~user_id = admin_ended ~cause:Admin.Operational ~by ~user_id

(* user and bob, both Admins. *)
let two_admins () =
  let state = step_ok (invited ()) (admission_record ~user_id:user ~identity:alice_identity ~invite:invite_id ()) in
  step_ok state (admission_record ~user_id:bob ~identity:(identity_of "222") ~invite:second_invite ())
;;

let revocation_word state subject =
  match S.revocation state subject with
  | Authz_records.Revocation_state.Pending -> "pending"
  | Authz_records.Revocation_state.Not_pending -> "clear"
;;

(* ---- principal records ---- *)

module Pe = Authz_principal_event

let principal_record ~by event =
  match Pe.to_body event with
  | Error _ -> Alcotest.fail "fixture principal event refused"
  | Ok body ->
    (match
       R.make
         ~head:R.genesis
         ~at_ms
         ~author:(Authz_records.Author.Authenticated (Authz_types.Principal.Human by))
         ~kind:K.Principal
         ~body
     with
     | Ok record -> record
     | Error _ -> Alcotest.fail "fixture principal record refused")
;;

let applied_change label state record expected =
  match S.apply state record with
  | Error refusal -> Alcotest.failf "%s: refused: %s" label (S.refusal_to_string refusal)
  | Ok { S.state; high_water } ->
    Alcotest.(check (option string))
      label
      expected
      (Option.map Authz_external_store.Change.to_string high_water);
    state
;;

(* ---- revocation cancels ---- *)

module Cancel = Authz_cancel_event

let human id = Authz_records.Author.Authenticated (Authz_types.Principal.Human id)

let carol = id_of_string Authz_types.User_id.of_string "user-3"

let record_by ?(at_ms = at_ms) ~author kind body =
  match R.make ~head:R.genesis ~at_ms ~author ~kind ~body with
  | Ok record -> record
  | Error _ -> Alcotest.failf "fixture %s record refused" (K.to_string kind)
;;

let cancel_named ?(author = human bob) ~aborted subject =
  match Cancel.to_body { Cancel.aborted; subject } with
  | Error _ -> Alcotest.fail "fixture cancel refused"
  | Ok body -> record_by ~author K.Revocation_cancel body
;;

let cancel_record ?author (held : S.held) = cancel_named ?author ~aborted:held.S.aborted held.S.subject

let cancel_word state record =
  match S.apply state record with
  | Ok { S.state = (_ : S.t); high_water = None } -> "lifted"
  | Ok { S.state = (_ : S.t); high_water = Some change } ->
    "lifted with an intent: " ^ Authz_external_store.Change.to_string change
  | Error refusal -> S.refusal_to_string refusal
;;

let step_word state record =
  match step state record with
  | Ok (_ : S.t) -> "taken"
  | Error refusal -> S.refusal_to_string refusal
;;

let keeper_service = id_of_string Authz_types.Service_id.of_string "keeper-runner"

let refused_as label state record expected =
  Alcotest.(check string) label (S.refusal_to_string expected) (step_word state record)
;;

(* ---- registrations ---- *)

module Reg = Authz_registration_event

let first_registration = id_of_string Authz_types.Registration_id.of_string "registration-1"

let erin = id_of_string Authz_types.User_id.of_string "user-5"

let dana_identity = identity_of "444"

let registration_record ~by event =
  match Reg.to_body event with
  | Error _ -> Alcotest.fail "fixture registration refused"
  | Ok body -> record_by ~author:(human by) K.Registration body
;;

let removed_by ~by = registration_record ~by (Reg.Removed { registration_id = first_registration })

let registration_admission ~user_id identity =
  admission_through_record ~user_id ~identity (Adm.Registration first_registration)
;;

(* ---- provider accounts ---- *)

module Pae = Authz_provider_account_event

let first_account = id_of_string Authz_types.Provider_account_id.of_string "claude-code-user"

let key_account = id_of_string Authz_types.Provider_account_id.of_string "claude-code-key-user"

let first_integration = id_of_string Authz_types.Integration_id.of_string "claude_code"

let account_record ~author event =
  match Pae.to_body event with
  | Error _ -> Alcotest.fail "fixture provider account body refused"
  | Ok body -> record_by ~author K.Provider_account body
;;

let linked ~by =
  Pae.Linked { provider_account_id = first_account; user_id = by; integration_id = first_integration }
;;

let key_linked ~by =
  Pae.Key_linked
    { provider_account_id = key_account; user_id = by; integration_id = first_integration }
;;

(* ---- Runtimes ---- *)

module Re = Authz_runtime_event

let first_runtime = id_of_string Authz_types.Runtime_id.of_string "claude-code-user.claude-sonnet-5-5"

let first_grant = id_of_string Authz_types.Grant_id.of_string "grant-1"

let second_grant = id_of_string Authz_types.Grant_id.of_string "grant-2"

let runtime_record ~author event =
  match Re.to_body event with
  | Error _ -> Alcotest.fail "fixture Runtime body refused"
  | Ok body -> record_by ~author K.Runtime body
;;

let fixture_self_effects = Authz_types.Effect.(Set.of_list [ Invoke_model; Use_tool ])

let only_a_model = { Re.model = "claude-sonnet-5-5"; effort = None; thinking = None }

let made ?(runtime_id = first_runtime) ?(asked = only_a_model) ?(grant_id = first_grant) ~by () =
  Re.Made
    { runtime_id
    ; provider_account_id = first_account
    ; asked
    ; user_id = by
    ; grant_id
    ; self_effects = fixture_self_effects
    }
;;
