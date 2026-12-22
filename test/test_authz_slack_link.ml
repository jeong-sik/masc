(* Slack links against the writer zone, on real files: each case bootstraps a
   fresh installation in a temporary directory, lets the first Admin join
   through the invitation of the local operator, and links, unlinks, and reads
   the person a Slack account acts as. No network. *)

open Authz_types
open Authz_records
module B = Authz_bootstrap
module E = Authz_invite_event
module Login = Authz_login
module Pe = Authz_principal_event
module Sl = Authz_slack_link
module Z = Authz_zone

let start_ms = 1_700_000_000_000

let rec remove_tree path =
  match Unix.lstat path with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> ()
  | { Unix.st_kind = Unix.S_DIR; _ } ->
    Array.iter (fun name -> remove_tree (Filename.concat path name)) (Sys.readdir path);
    Unix.rmdir path
  | { Unix.st_kind = Unix.S_REG | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK; _ } ->
    Sys.remove path
;;

let get = function
  | Ok value -> value
  | Error _ -> Alcotest.fail "fixture value rejected"
;;

type installation =
  { zone : Z.t
  ; admin : User_id.t  (** The first Admin, who joined. *)
  ; log_path : string
  ; store_path : string
  }

let now_ms () = start_ms
let admin_token = String.make 64 'a'

(* Ids from a list, then fresh ones. *)
let drawing values =
  let left = ref values in
  let fresh = ref 0 in
  fun () ->
    match !left with
    | value :: rest ->
      left := rest;
      value
    | [] ->
      incr fresh;
      Printf.sprintf "%032x" !fresh
;;

let google sub = get (Authz_external_identity.google ~sub)
let team = get (Slack_team_id.of_string "T0TEAM1")
let alice_account = get (Slack_user_id.of_string "U0ALICE1")
let bob_account = get (Slack_user_id.of_string "U0BOB1")

let with_installation f =
  Eio_main.run (fun _env ->
    let root = Filename.temp_dir "authz-slack-link-" "" in
    Fun.protect
      ~finally:(fun () -> remove_tree root)
      (fun () ->
        let base = Filename.concat root "base" in
        Unix.mkdir base 0o700;
        let store = Filename.concat (Filename.concat root "store") "external.jsonl" in
        (match
           B.fresh_bootstrap
             { B.base_path = base
             ; config_dir = Some (Filename.concat root "config")
             ; external_store = store
             ; workspace_id = get (Workspace_id.of_string "workspace-1")
             ; now_ms
             }
         with
         | Ok (_ : B.completed) -> ()
         | Error error -> Alcotest.failf "bootstrap refused: %s" (B.error_to_string error));
        let log_path = Authz_log.path_of_base_path ~base_path:base in
        match Z.open_at_start ~changes:None ~now_ms ~log_path ~store_path:store with
        | Error error -> Alcotest.failf "zone not opened: %s" (Z.open_error_to_string error)
        | Ok zone ->
          let invitation =
            E.Issued
              { invite_id = get (Invite_id.of_string "invite-admin")
              ; token_digest = E.Token_digest.of_token admin_token
              ; expires_at_ms = start_ms + 3_600_000
              ; role = E.Admin
              }
          in
          (match
             Z.commit
               zone
               { Z.author = Author.Local_operator
               ; kind = Authz_record.Kind.Invite
               ; body = get (E.to_body invitation)
               }
           with
           | Ok (_ : Z.committed) -> ()
           | Error error -> Alcotest.failf "invitation refused: %s" (Z.error_detail error));
          let admin =
            match
              Login.sign_in
                zone
                ~now_ms
                ~draw:(drawing [])
                ~identity:(google "111")
                ~invite:(Some (E.Token_digest.of_token admin_token))
            with
            | Ok (Login.Admitted { user_id; _ }) -> user_id
            | Ok (Login.Signed_in _) | Error _ -> Alcotest.fail "the first Admin did not join"
          in
          f { zone; admin; log_path; store_path = store }))
;;

(* A member that the Admin invites, who joins. *)
let member ?(role = E.Member) t =
  let token = String.make 64 'b' in
  (match
     Z.commit
       t.zone
       { Z.author = Author.Authenticated (Principal.Human t.admin)
       ; kind = Authz_record.Kind.Invite
       ; body =
           get
             (E.to_body
                (E.Issued
                   { invite_id = get (Invite_id.of_string "invite-2")
                   ; token_digest = E.Token_digest.of_token token
                   ; expires_at_ms = start_ms + 3_600_000
                   ; role
                   }))
       }
   with
   | Ok (_ : Z.committed) -> ()
   | Error error -> Alcotest.failf "invitation refused: %s" (Z.error_detail error));
  match
    Login.sign_in
      t.zone
      ~now_ms
      ~draw:(drawing [ String.make 32 'm' ])
      ~identity:(google "222")
      ~invite:(Some (E.Token_digest.of_token token))
  with
  | Ok (Login.Admitted { user_id; _ }) -> user_id
  | Ok (Login.Signed_in _) | Error _ -> Alcotest.fail "the member did not join"
;;

(* Only Oidc_slack.verify makes the identity a link names, so the test plays
   Slack: an ID token signed with an RSA key made for the run, for this
   client and nonce, verified against that key. *)
let client_id = "fixture-client.slack"
let nonce = "nonce-of-this-link"

(* 2026-12-14T00:00:00Z. *)
let token_now_s = 1_797_206_400

let token_now =
  match Ptime.of_float_s (Float.of_int token_now_s) with
  | Some instant -> instant
  | None -> Alcotest.fail "the clock left the range of Ptime"
;;

let identity account =
  let claims =
    [ "iss", `String Oidc_slack.issuer
    ; "aud", `String client_id
    ; "nonce", `String nonce
    ; "iat", `Int token_now_s
    ; "exp", `Int (token_now_s + 3600)
    ; "https://slack.com/team_id", `String (Slack_team_id.to_string team)
    ; "https://slack.com/user_id", `String (Slack_user_id.to_string account)
    ]
  in
  match
    Oidc_slack.verify
      ~jwks:(Slack_id_token_fixture.jwks ())
      ~now:token_now
      ~client_id
      ~nonce
      (Slack_id_token_fixture.sign claims)
  with
  | Ok identity -> identity
  | Error error -> Alcotest.failf "the fixture token was refused: %s" (Oidc_slack.error_to_string error)
;;

let proof account = Slack_account.of_id_token (identity account)

let link ?(draw = drawing [ "link-1" ]) ?(account = alice_account) t ~person =
  match Sl.link t.zone ~person ~draw (proof account) with
  | Ok link_id -> link_id
  | Error error -> Alcotest.failf "no link was written: %s" (Sl.error_to_string error)
;;

let unlink t ~person link_id =
  match Sl.unlink t.zone ~person link_id with
  | Ok () -> ()
  | Error error -> Alcotest.failf "the unlink was refused: %s" (Sl.error_to_string error)
;;

let admin_writes t event =
  match
    Z.commit
      t.zone
      { Z.author = Author.Authenticated (Principal.Human t.admin)
      ; kind = Authz_record.Kind.Principal
      ; body = get (Pe.to_body event)
      }
  with
  | Ok (_ : Z.committed) -> ()
  | Error error -> Alcotest.failf "the principal record was refused: %s" (Z.error_detail error)
;;

let uncertain_name : Z.uncertain -> string = function
  | Z.Log_is_stopped _ -> "log stopped"
  | Z.Store_is_stopped _ -> "store stopped"
  | Z.Files_disagree _ -> "files disagree"
  | Z.Store_answers_nothing -> "store holds no answer"
;;

(* What a Slack account acts as in the zone as it stands. A zone that cannot
   be trusted gives no snapshot to read the owner from. *)
let acts ?(account = alice_account) t =
  match Z.read t.zone with
  | Error uncertain -> "no decision: " ^ uncertain_name uncertain
  | Ok trusted ->
    (match Sl.owner trusted ~team_id:team ~slack_user_id:account with
     | Ok user_id -> "acts as " ^ User_id.to_string user_id
     | Error refusal -> Sl.owner_refusal_to_string refusal)
;;

let refused why = Sl.owner_refusal_to_string why
let acts_as user_id = "acts as " ^ User_id.to_string user_id
let read_file path = In_channel.with_open_bin path In_channel.input_all

let contains ~sub text =
  let n = String.length sub in
  let rec go i = i + n <= String.length text && (String.equal (String.sub text i n) sub || go (i + 1)) in
  go 0
;;

let unlink_intent link_id =
  {|"event":"revoke","subject":{"type":"slack_link","id":"|} ^ Slack_link_id.to_string link_id ^ {|"}|}
;;

(* The reason the state gave, or a failure for anything else. *)
let state_refusal = function
  | Ok (_ : Slack_link_id.t) -> Alcotest.fail "the zone took the record"
  | Error (Sl.Commit_failed (Z.Refused refusal)) -> Authz_state.refusal_to_string refusal
  | Error error -> Alcotest.failf "another error: %s" (Sl.error_to_string error)
;;

let skip_for_superuser () = if Unix.geteuid () = 0 then Alcotest.skip ()

(* ---- the checks ---- *)

let a_linked_account_acts_as_its_owner () =
  with_installation (fun t ->
    Alcotest.(check string) "before the link" (refused Sl.Not_linked) (acts t);
    let link_id = link t ~person:t.admin in
    Alcotest.(check string) "the id" "link-1" (Slack_link_id.to_string link_id);
    Alcotest.(check string) "after the link" (acts_as t.admin) (acts t);
    Alcotest.(check string) "another Slack account" (refused Sl.Not_linked) (acts ~account:bob_account t);
    Alcotest.(check bool)
      "a link writes no intent"
      false
      (contains ~sub:{|"type":"slack_link"|} (read_file t.store_path)))
;;

(* A Slack account has one live link. A second one, by the same person or by
   another, is refused inside the zone, and neither file changes. *)
let a_linked_account_is_not_linked_again () =
  with_installation (fun t ->
    let member_id = member t in
    let (_ : Slack_link_id.t) = link t ~person:t.admin in
    let log = read_file t.log_path in
    let store = read_file t.store_path in
    let again person =
      state_refusal
        (Sl.link t.zone ~person ~draw:(drawing [ "link-2" ]) (proof alice_account))
    in
    let linked =
      Authz_state.refusal_to_string
        (Authz_state.Slack_link
           (Authz_slack_link_state.Account_already_linked (get (Slack_link_id.of_string "link-1"))))
    in
    Alcotest.(check string) "by the same person" linked (again t.admin);
    Alcotest.(check string) "by another person" linked (again member_id);
    Alcotest.(check bool) "the log is as it was" true (String.equal log (read_file t.log_path));
    Alcotest.(check bool) "the store is as it was" true (String.equal store (read_file t.store_path));
    Alcotest.(check string) "the first link stays" (acts_as t.admin) (acts t))
;;

(* An unlink is a Revoke intent on the link before its record (design 8.2).
   The account is then free for another person. *)
let an_unlink_frees_the_account () =
  with_installation (fun t ->
    let member_id = member t in
    let link_id = link t ~person:t.admin in
    (match Sl.unlink t.zone ~person:member_id link_id with
     | Ok () -> Alcotest.fail "another person unlinked the link"
     | Error (Sl.Commit_failed (Z.Refused _)) -> ()
     | Error error -> Alcotest.failf "another error: %s" (Sl.error_to_string error));
    unlink t ~person:t.admin link_id;
    Alcotest.(check string) "after the unlink" (refused Sl.Not_linked) (acts t);
    Alcotest.(check bool)
      "the unlink is an intent on the link"
      true
      (contains ~sub:(unlink_intent link_id) (read_file t.store_path));
    let again = link t ~person:member_id ~draw:(drawing [ "link-2" ]) in
    Alcotest.(check string) "the new id" "link-2" (Slack_link_id.to_string again);
    Alcotest.(check string) "linked by another person" (acts_as member_id) (acts t))
;;

(* A disable keeps the link and the account acts as nobody; an enable gives
   it back, as with sessions. A deletion ends the link. *)
let the_owner_must_be_active () =
  with_installation (fun t ->
    let member_id = member t in
    let (_ : Slack_link_id.t) = link t ~person:member_id in
    admin_writes t (Pe.Disabled { user_id = member_id });
    Alcotest.(check string) "a disabled owner" (refused (Sl.Principal_inactive member_id)) (acts t);
    admin_writes t (Pe.Enabled { user_id = member_id });
    Alcotest.(check string) "enabled again" (acts_as member_id) (acts t);
    admin_writes t (Pe.Deleted { user_id = member_id; identity = google "222" });
    Alcotest.(check string) "a deleted owner" (refused Sl.Not_linked) (acts t);
    let again = link t ~person:t.admin ~draw:(drawing [ "link-2" ]) in
    Alcotest.(check string) "the new id" "link-2" (Slack_link_id.to_string again);
    Alcotest.(check string) "linked by the Admin" (acts_as t.admin) (acts t))
;;

let a_taken_id_is_drawn_again () =
  with_installation (fun t ->
    let first = link t ~person:t.admin in
    unlink t ~person:t.admin first;
    let again = link t ~person:t.admin ~draw:(drawing [ "link-1"; "link-2" ]) in
    Alcotest.(check string) "the next id" "link-2" (Slack_link_id.to_string again);
    Alcotest.(check string) "acts" (acts_as t.admin) (acts t);
    Alcotest.(check string)
      "the last attempt goes to the zone"
      (Authz_state.refusal_to_string
         (Authz_state.Slack_link (Authz_slack_link_state.Link_id_used (get (Slack_link_id.of_string "link-1")))))
      (state_refusal
         (Sl.link
            t.zone
            ~person:t.admin
            ~draw:(drawing [ "link-1"; "link-1"; "link-1" ])
            (proof bob_account)));
    match Sl.link t.zone ~person:t.admin ~draw:(drawing [ "" ]) (proof bob_account) with
    | Error (Sl.Id_not_drawn Authz_id.Empty) -> ()
    | Ok _ | Error _ -> Alcotest.fail "an empty id was not refused")
;;

let reopen t =
  match Z.open_at_start ~changes:None ~now_ms ~log_path:t.log_path ~store_path:t.store_path with
  | Ok zone -> { t with zone }
  | Error error -> Alcotest.failf "zone not reopened: %s" (Z.open_error_to_string error)
;;

let registration_cannot_disappear_on_restore () =
  with_installation (fun t ->
    let engine_name = get (Engine_name.of_string "luna") in
    get (Authz_keeper.register_operator t.zone ~author:Author.Local_operator engine_name);
    ignore (link t ~person:t.admin);
    let before = read_file t.log_path in
    let registration =
      get (Sl.register_owner t.zone ~person:t.admin ~engine_name
        ~installation_matches:(Fun.const true) ~draw:(drawing []) (proof alice_account))
    in
    Alcotest.(check bool) "registered" true (Option.is_some registration);
    let after = reopen t in
    Alcotest.(check bool) "registered after restart" true
      (Option.is_some (Authz_state.slack_owner (Z.snapshot after.zone).state engine_name));
    Out_channel.with_open_bin t.log_path (fun ch -> output_string ch before);
    let restored = reopen t in
    Alcotest.(check bool) "pre-registration history cannot be trusted" true
      (Result.is_error (Z.read restored.zone)))
;;

(* The Admin who registered an Operator Keeper's app keeps it while they are
   there. After they are disabled another Admin registers, and a restart
   reads the same owner. *)
let a_keeper_app_passes_to_the_next_manager () =
  with_installation (fun t ->
    let engine_name = get (Engine_name.of_string "luna") in
    get (Authz_keeper.register_operator t.zone ~author:Author.Local_operator engine_name);
    let next = member ~role:E.Admin t in
    let register ~person ~link_id account =
      Sl.register_owner t.zone ~person ~engine_name ~installation_matches:(Fun.const true)
        ~draw:(drawing [ link_id ]) (proof account)
    in
    let owner t =
      Option.map
        (fun (_, link) -> User_id.to_string link.Authz_slack_link_state.owner)
        (Authz_state.slack_owner (Z.snapshot t.zone).state engine_name)
    in
    let owned_by person = Some (User_id.to_string person) in
    ignore (get (register ~person:t.admin ~link_id:"owner-1" alice_account));
    (match register ~person:next ~link_id:"owner-2" bob_account with
     | Error
         (Sl.Commit_failed
           (Z.Refused (Authz_state.Slack_link Authz_slack_link_state.Owner_registration_refused))) -> ()
     | Ok _ | Error _ -> Alcotest.fail "another Admin took over the app of an active one");
    (match
       Z.commit t.zone
         { Z.author = Author.Authenticated (Principal.Human next)
         ; kind = Authz_record.Kind.Principal
         ; body = get (Pe.to_body (Pe.Disabled { user_id = t.admin }))
         }
     with
     | Ok (_ : Z.committed) -> ()
     | Error error -> Alcotest.failf "disable refused: %s" (Z.error_detail error));
    Alcotest.(check (option string)) "a disabled owner owns nothing" None (owner t);
    ignore (get (register ~person:next ~link_id:"owner-2" bob_account));
    Alcotest.(check (option string)) "the next Admin" (owned_by next) (owner t);
    Alcotest.(check (option string)) "after a restart" (owned_by next) (owner (reopen t)))
;;

(* An unlink whose record cannot be appended: the log is read-only while the
   zone writes it. The next start reads the given-up intent and holds the
   block of the link (design 8.3), which then acts as nobody though it is live
   in the state. Its owner unlinks again and closes the block. *)
let a_blocked_link_acts_as_nobody () =
  skip_for_superuser ();
  with_installation (fun t ->
    let link_id = link t ~person:t.admin in
    Unix.chmod t.log_path 0o400;
    Fun.protect
      ~finally:(fun () -> Unix.chmod t.log_path 0o600)
      (fun () ->
        match Sl.unlink t.zone ~person:t.admin link_id with
        | Ok () -> Alcotest.fail "the read-only log took the record"
        | Error (_ : Sl.error) -> ());
    let t = reopen t in
    Alcotest.(check int)
      "live in the state"
      1
      (List.length (Authz_state.slack_links_of (Z.snapshot t.zone).state t.admin));
    Alcotest.(check string) "blocked" (refused (Sl.Link_revocation_pending t.admin)) (acts t);
    let engine_name = get (Engine_name.of_string "luna") in
    get (Authz_keeper.register_operator t.zone ~author:Author.Local_operator engine_name);
    (match Sl.register_owner t.zone ~person:t.admin ~engine_name
       ~installation_matches:(Fun.const true) ~draw:(drawing []) (proof alice_account) with
     | Error (Sl.Commit_failed (Z.Refused (Authz_state.Revocation_pending (Subject.Slack_link id))))
       when Slack_link_id.equal link_id id -> ()
     | Ok _ | Error _ -> Alcotest.fail "pending unlink must block owner registration");
    Alcotest.(check bool) "no permanent reservation" true
      (Option.is_none (Authz_slack_link_state.registration (Z.snapshot t.zone).state.slack_links engine_name));
    unlink t ~person:t.admin link_id;
    Alcotest.(check string) "unlinked at last" (refused Sl.Not_linked) (acts t))
;;

(* A disable whose record cannot be appended. The next start holds the block
   of the member, who is still active in the state, and their Slack account
   acts as nobody. *)
let the_account_of_a_blocked_owner_acts_as_nobody () =
  skip_for_superuser ();
  with_installation (fun t ->
    let member_id = member t in
    let (_ : Slack_link_id.t) = link t ~person:member_id in
    Unix.chmod t.log_path 0o400;
    Fun.protect
      ~finally:(fun () -> Unix.chmod t.log_path 0o600)
      (fun () ->
        match
          Z.commit
            t.zone
            { Z.author = Author.Authenticated (Principal.Human t.admin)
            ; kind = Authz_record.Kind.Principal
            ; body = get (Pe.to_body (Pe.Disabled { user_id = member_id }))
            }
        with
        | Ok (_ : Z.committed) -> Alcotest.fail "the read-only log took the record"
        | Error (_ : Z.error) -> ());
    let t = reopen t in
    Alcotest.(check bool)
      "still active in the state"
      true
      (Authz_principal_state.is_active (Z.snapshot t.zone).state.principals member_id);
    Alcotest.(check string)
      "the account of the blocked member"
      (refused (Sl.Principal_revocation_pending member_id))
      (acts t))
;;

(* Bytes another writer added to the log: the next commit finds the end moved
   and stops the log. The link stays live in the published snapshot, and no
   decision rests on that snapshot any more. *)
let a_stopped_zone_lets_no_account_act () =
  with_installation (fun t ->
    let (_ : Slack_link_id.t) = link t ~person:t.admin in
    Alcotest.(check string) "acts while the zone can be trusted" (acts_as t.admin) (acts t);
    Out_channel.with_open_gen [ Open_append; Open_binary ] 0o600 t.log_path (fun channel ->
      Out_channel.output_string channel "{}\n");
    (match Sl.link t.zone ~person:t.admin ~draw:(drawing [ "link-2" ]) (proof bob_account) with
     | Ok (_ : Slack_link_id.t) -> Alcotest.fail "the zone wrote over a log another writer moved"
     | Error (_ : Sl.error) -> ());
    Alcotest.(check int)
      "live in the snapshot"
      1
      (List.length (Authz_state.slack_links_of (Z.snapshot t.zone).state t.admin));
    Alcotest.(check string) "once the log is stopped" "no decision: log stopped" (acts t))
;;

let texts_are_told_apart () =
  let alice = get (User_id.of_string "alice") in
  let texts =
    List.map
      Sl.owner_refusal_to_string
      [ Sl.Not_linked
      ; Sl.Link_revocation_pending alice
      ; Sl.Principal_inactive alice
      ; Sl.Principal_revocation_pending alice
      ]
  in
  Alcotest.(check int)
    "each reason has its own text"
    (List.length texts)
    (List.length (List.sort_uniq String.compare texts))
;;

let () =
  Alcotest.run
    "authz_slack_link"
    [ ( "links"
      , [ Alcotest.test_case "acts as its owner" `Quick a_linked_account_acts_as_its_owner
        ; Alcotest.test_case "not linked again" `Quick a_linked_account_is_not_linked_again
        ; Alcotest.test_case "an unlink" `Quick an_unlink_frees_the_account
        ; Alcotest.test_case "an active owner" `Quick the_owner_must_be_active
        ; Alcotest.test_case "a taken id" `Quick a_taken_id_is_drawn_again
        ; Alcotest.test_case "restore before registration" `Quick registration_cannot_disappear_on_restore
        ; Alcotest.test_case "the next manager" `Quick a_keeper_app_passes_to_the_next_manager
        ; Alcotest.test_case "a blocked link" `Quick a_blocked_link_acts_as_nobody
        ; Alcotest.test_case "a blocked owner" `Quick the_account_of_a_blocked_owner_acts_as_nobody
        ; Alcotest.test_case "a stopped zone" `Quick a_stopped_zone_lets_no_account_act
        ; Alcotest.test_case "texts" `Quick texts_are_told_apart
        ] )
    ]
;;
