(* Delegated Runtime grant HTTP routes, Authz_state high-water revocation
   intents, Keeper assignment, and Authz_keeper_turn end-to-end execution
   against a real writer zone (RFC #57350 L5). No network. *)

open Authz_types
open Authz_records
module B = Authz_bootstrap
module Bs = Authz_browser_session
module D = Authz_decision
module E = Authz_invite_event
module G = Login_runtime_grant_routes
module Ge = Authz_runtime_grant_event
module K = Authz_keeper
module Ks = Authz_keeper_state
module Kt = Authz_keeper_turn
module Pa = Authz_provider_account
module Ps = Authz_permission_set
module Pse = Authz_permission_set_event
module Q = Authz_browser_request
module R = Login_routes
module Re = Authz_revocation_event
module Rt = Authz_runtime
module S = Authz_state
module Z = Authz_zone

let start_ms = 1_700_000_000_000
let admin_token = String.make 64 'a'

let get_ok = function
  | Ok value -> value
  | Error _ -> Alcotest.fail "fixture value rejected"
;;

let rec remove_tree path =
  match Unix.lstat path with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> ()
  | { Unix.st_kind = Unix.S_DIR; _ } ->
    Array.iter (fun name -> remove_tree (Filename.concat path name)) (Sys.readdir path);
    Unix.rmdir path
  | { Unix.st_kind =
        Unix.S_REG | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK
    ; _
    } -> Sys.remove path
;;

type installation =
  { routes : R.t
  ; zone : Z.t
  ; admin : Bs.Cookie.t
  ; admin_id : User_id.t
  ; log_path : string
  ; store_path : string
  ; clock_ms : int ref
  }

let fresh = ref 0

let draw () =
  incr fresh;
  Printf.sprintf "%064x" !fresh
;;

let draw_engine_name () =
  incr fresh;
  Printf.sprintf "kp-%016x" !fresh
;;

let google sub = get_ok (Authz_external_identity.google ~sub)

let sign_in ~now_ms zone ~invite identity =
  Authz_login.sign_in zone ~now_ms ~draw ~identity ~invite
;;

let session_for zone user_id =
  match Bs.issue zone ~user_id ~draw ~replaces:None with
  | Ok cookie -> cookie
  | Error error -> Alcotest.failf "no session: %s" (Authz_write.error_to_string error)
;;

let unreachable ~url ~headers:_ = Alcotest.failf "unexpected request to %s" url

let instant_of ms =
  match Ptime.of_float_s (Float.of_int ms /. 1000.) with
  | Some instant -> instant
  | None -> Alcotest.fail "clock out of Ptime range"
;;

let with_installation f =
  Eio_main.run (fun _env ->
    let root = Filename.temp_dir "login-runtime-grant-routes-" "" in
    Fun.protect
      ~finally:(fun () -> remove_tree root)
      (fun () ->
         let base = Filename.concat root "base" in
         Unix.mkdir base 0o700;
         let store = Filename.concat (Filename.concat root "store") "external.jsonl" in
         let clock_ms = ref start_ms in
         let now_ms () = !clock_ms in
         (match
            B.fresh_bootstrap
              { B.base_path = base
              ; config_dir = Some (Filename.concat root "config")
              ; external_store = store
              ; workspace_id = get_ok (Workspace_id.of_string "workspace-1")
              ; now_ms
              }
          with
          | Ok (_ : B.completed) -> ()
          | Error error -> Alcotest.failf "bootstrap refused: %s" (B.error_to_string error));
         let log_path = Authz_log.path_of_base_path ~base_path:base in
         match Z.open_at_start ~changes:None ~now_ms ~log_path ~store_path:store with
         | Error error -> Alcotest.failf "zone not opened: %s" (Z.open_error_to_string error)
         | Ok zone ->
           (match
              Z.commit
                zone
                { Z.author = Author.Local_operator
                ; kind = Authz_record.Kind.Invite
                ; body =
                    get_ok
                      (E.to_body
                         (E.Issued
                            { invite_id = get_ok (Invite_id.of_string "invite-admin")
                            ; token_digest = E.Token_digest.of_token admin_token
                            ; expires_at_ms = start_ms + 3_600_000
                            ; role = E.Admin
                            }))
                }
            with
            | Ok (_ : Z.committed) -> ()
            | Error error -> Alcotest.failf "invitation refused: %s" (Z.error_detail error));
           let admin_id =
             match
               sign_in
                 ~now_ms
                 zone
                 ~invite:(Some (E.Token_digest.of_token admin_token))
                 (google "100")
             with
             | Ok (Authz_login.Admitted { user_id; _ }) -> user_id
             | Ok (Authz_login.Signed_in _) | Error _ -> Alcotest.fail "first Admin did not join"
           in
           let admin = session_for zone admin_id in
           let routes =
             { R.zone
             ; transactions = Oidc_login_transaction.create ()
             ; google = None
             ; github = None
             ; get = unreachable
             ; post = (fun ~url ~headers ~body:_ -> unreachable ~url ~headers)
             ; now = (fun () -> instant_of !clock_ms)
             ; draw
             }
           in
           f { routes; zone; admin; admin_id; log_path; store_path = store; clock_ms }))
;;

let invite_and_join t ~invite_id ~token ~role ~sub =
  let now_ms () = !(t.clock_ms) in
  (match
     Z.commit
       t.zone
       { Z.author = Author.Authenticated (Principal.Human t.admin_id)
       ; kind = Authz_record.Kind.Invite
       ; body =
           get_ok
             (E.to_body
                (E.Issued
                   { invite_id = get_ok (Invite_id.of_string invite_id)
                   ; token_digest = E.Token_digest.of_token token
                   ; expires_at_ms = !(t.clock_ms) + 3_600_000
                   ; role
                   }))
       }
   with
   | Ok (_ : Z.committed) -> ()
   | Error error -> Alcotest.failf "invite refused: %s" (Z.error_detail error));
  match sign_in ~now_ms t.zone ~invite:(Some (E.Token_digest.of_token token)) (google sub) with
  | Ok (Authz_login.Admitted { user_id; _ }) -> user_id, session_for t.zone user_id
  | Ok (Authz_login.Signed_in _) | Error _ -> Alcotest.fail "invited person did not join"
;;

let make_runtime zone ~user_id ~account_id ~runtime_id ~effects =
  let provider_account_id = get_ok (Provider_account_id.of_string account_id) in
  let integration_id = get_ok (Integration_id.of_string "claude") in
  let runtime_id = get_ok (Runtime_id.of_string runtime_id) in
  (match Pa.link zone ~user_id ~provider_account_id ~integration_id with
   | Ok () -> ()
   | Error err -> Alcotest.failf "link account failed: %s" (Pa.error_to_string err));
  let self_effects = Effect.Set.of_list effects in
  let asked = { Authz_runtime_event.model = "claude-sonnet-5"; effort = None; thinking = None } in
  match Rt.make zone ~user_id ~provider_account_id ~runtime_id ~asked ~self_effects ~draw with
  | Ok grant_id -> provider_account_id, runtime_id, grant_id
  | Error err -> Alcotest.failf "make runtime failed: %s" (Authz_write.error_detail err)
;;

let unsafe_req ~origin ~csrf cookie =
  { Q.method_ = Q.Unsafe
  ; session_cookie =
      (match cookie with
       | None -> Q.No_cookie
       | Some cookie -> Q.One_cookie (Bs.Cookie.to_value cookie))
  ; bearer = false
  ; query_credential = false
  ; origin
  ; csrf = (if csrf then Option.map Bs.csrf_token cookie else None)
  }
;;

let safe_req cookie =
  { (unsafe_req ~origin:Q.Same_origin ~csrf:false cookie) with Q.method_ = Q.Safe }
;;

let code (answer : R.answer) = R.status_code answer.status

let check_no_store label (answer : R.answer) =
  Alcotest.(check (list string))
    (label ^ ": cache-control")
    [ "no-store" ]
    (List.assoc_opt "cache-control" answer.headers |> Option.to_list)
;;

let json_field name (answer : R.answer) =
  match Yojson.Safe.from_string answer.body with
  | `Assoc fields -> List.assoc_opt name fields
  | _ -> Alcotest.failf "expected JSON object, got %S" answer.body
;;

let issue_body ~grantee ~effects ~expires_at_ms =
  let expiry =
    match expires_at_ms with
    | None -> `Null
    | Some ms -> `Int ms
  in
  Yojson.Safe.to_string
    (`Assoc
        [ "grantee", `String (User_id.to_string grantee)
        ; "allowed_effects", `List (List.map (fun e -> `String e) effects)
        ; "expires_at_ms", expiry
        ])
;;

let test_routes_owner_only_and_lifecycle () =
  with_installation (fun t ->
    let alice_id, alice_cookie =
      invite_and_join
        t
        ~invite_id:"inv-alice"
        ~token:(String.make 64 'b')
        ~role:E.Member
        ~sub:"201"
    in
    let bob_id, bob_cookie =
      invite_and_join
        t
        ~invite_id:"inv-bob"
        ~token:(String.make 64 'c')
        ~role:E.Member
        ~sub:"202"
    in
    let player_id, player_cookie =
      invite_and_join
        t
        ~invite_id:"inv-player"
        ~token:(String.make 64 'd')
        ~role:E.Player
        ~sub:"203"
    in
    let _pa1, _rt1, _self1 =
      make_runtime
        t.zone
        ~user_id:alice_id
        ~account_id:"pa-alice-1"
        ~runtime_id:"rt-alice-1"
        ~effects:[ Effect.Invoke_model; Effect.Read_state; Effect.Use_tool ]
    in
    let _pa2, _rt2, _self2 =
      make_runtime
        t.zone
        ~user_id:alice_id
        ~account_id:"pa-alice-2"
        ~runtime_id:"rt-alice-2"
        ~effects:[ Effect.Invoke_model; Effect.Use_tool ]
    in
    let no_expected = R.expected_user_of_values [] in
    (* Player cannot read, issue, or revoke. *)
    Alcotest.(check int)
      "player list refused 403"
      403
      (code
         (G.list
            ~expected_user:no_expected
            t.routes
            (safe_req (Some player_cookie))
            ~runtime_id:"rt-alice-1"));
    (* Missing CSRF / cross-origin refused 403. *)
    Alcotest.(check int)
      "missing csrf refused 403"
      403
      (code
         (G.issue
            t.routes
            (unsafe_req ~origin:Q.Same_origin ~csrf:false (Some alice_cookie))
            ~runtime_id:"rt-alice-1"
            ~body:(issue_body ~grantee:bob_id ~effects:[ "invoke_model" ] ~expires_at_ms:None)));
    (* Non-owner Admin receives 404 on alice's Runtime (RFC §8 Q2). *)
    Alcotest.(check int)
      "admin list on alice runtime -> 404"
      404
      (code
         (G.list
            ~expected_user:no_expected
            t.routes
            (safe_req (Some t.admin))
            ~runtime_id:"rt-alice-1"));
    Alcotest.(check int)
      "admin issue on alice runtime -> 404"
      404
      (code
         (G.issue
            t.routes
            (unsafe_req ~origin:Q.Same_origin ~csrf:true (Some t.admin))
            ~runtime_id:"rt-alice-1"
            ~body:(issue_body ~grantee:bob_id ~effects:[ "invoke_model" ] ~expires_at_ms:None)));
    (* Expected user mismatch on list -> 403. *)
    Alcotest.(check int)
      "expected_user mismatch -> 403"
      403
      (code
         (G.list
            ~expected_user:(R.expected_user_of_values [ User_id.to_string bob_id ])
            t.routes
            (safe_req (Some alice_cookie))
            ~runtime_id:"rt-alice-1"));
    (* Invalid payloads -> 400. *)
    Alcotest.(check int)
      "self grant -> 400"
      400
      (code
         (G.issue
            t.routes
            (unsafe_req ~origin:Q.Same_origin ~csrf:true (Some alice_cookie))
            ~runtime_id:"rt-alice-1"
            ~body:(issue_body ~grantee:alice_id ~effects:[ "invoke_model" ] ~expires_at_ms:None)));
    Alcotest.(check int)
      "player grantee -> 400"
      400
      (code
         (G.issue
            t.routes
            (unsafe_req ~origin:Q.Same_origin ~csrf:true (Some alice_cookie))
            ~runtime_id:"rt-alice-1"
            ~body:(issue_body ~grantee:player_id ~effects:[ "invoke_model" ] ~expires_at_ms:None)));
    Alcotest.(check int)
      "effects outside self_effects -> 400"
      400
      (code
         (G.issue
            t.routes
            (unsafe_req ~origin:Q.Same_origin ~csrf:true (Some alice_cookie))
            ~runtime_id:"rt-alice-1"
            ~body:
              (issue_body ~grantee:bob_id ~effects:[ "manage_own_keeper" ] ~expires_at_ms:None)));
    Alcotest.(check int)
      "past expiry -> 400"
      400
      (code
         (G.issue
            t.routes
            (unsafe_req ~origin:Q.Same_origin ~csrf:true (Some alice_cookie))
            ~runtime_id:"rt-alice-1"
            ~body:
              (issue_body
                 ~grantee:bob_id
                 ~effects:[ "invoke_model" ]
                 ~expires_at_ms:(Some !(t.clock_ms)))));
    Alcotest.(check int)
      "non-admin manage_operator_keeper -> 403"
      403
      (code
         (G.issue
            t.routes
            (unsafe_req ~origin:Q.Same_origin ~csrf:true (Some alice_cookie))
            ~runtime_id:"rt-alice-1"
            ~body:
              (issue_body
                 ~grantee:bob_id
                 ~effects:[ "manage_operator_keeper" ]
                 ~expires_at_ms:None)));
    Alcotest.(check int)
      "unknown grantee -> 404"
      404
      (code
         (G.issue
            t.routes
            (unsafe_req ~origin:Q.Same_origin ~csrf:true (Some alice_cookie))
            ~runtime_id:"rt-alice-1"
            ~body:
              (issue_body
                 ~grantee:(get_ok (User_id.of_string "nobody-here"))
                 ~effects:[ "invoke_model" ]
                 ~expires_at_ms:None)));
    (* Alice issues a grant on rt-alice-1 to bob with expiry. *)
    let expiry_ms = start_ms + 60_000 in
    let issued =
      G.issue
        t.routes
        (unsafe_req ~origin:Q.Same_origin ~csrf:true (Some alice_cookie))
        ~runtime_id:"rt-alice-1"
        ~body:
          (issue_body
             ~grantee:bob_id
             ~effects:[ "invoke_model"; "use_tool" ]
             ~expires_at_ms:(Some expiry_ms))
    in
    Alcotest.(check int) ("issue 200: " ^ issued.body) 200 (code issued);
    check_no_store "issue" issued;
    let grant_id =
      match json_field "grant_id" issued with
      | Some (`String id) -> id
      | _ -> Alcotest.failf "missing grant_id in %S" issued.body
    in
    (* Second active grant for (bob, rt-alice-1) -> 409 Conflict. *)
    Alcotest.(check int)
      "duplicate active grant -> 409"
      409
      (code
         (G.issue
            t.routes
            (unsafe_req ~origin:Q.Same_origin ~csrf:true (Some alice_cookie))
            ~runtime_id:"rt-alice-1"
            ~body:(issue_body ~grantee:bob_id ~effects:[ "read_state" ] ~expires_at_ms:None)));
    (* Non-owner Admin cannot revoke alice's grant -> 404. *)
    Alcotest.(check int)
      "admin revoke alice grant -> 404"
      404
      (code
         (G.revoke
            t.routes
            (unsafe_req ~origin:Q.Same_origin ~csrf:true (Some t.admin))
            ~runtime_id:"rt-alice-1"
            ~grant_id));
    (* Grantee bob cannot revoke alice's grant -> 404. *)
    Alcotest.(check int)
      "grantee revoke -> 404"
      404
      (code
         (G.revoke
            t.routes
            (unsafe_req ~origin:Q.Same_origin ~csrf:true (Some bob_cookie))
            ~runtime_id:"rt-alice-1"
            ~grant_id));
    (* Revoking through wrong Runtime URL -> 404. *)
    Alcotest.(check int)
      "wrong runtime url revoke -> 404"
      404
      (code
         (G.revoke
            t.routes
            (unsafe_req ~origin:Q.Same_origin ~csrf:true (Some alice_cookie))
            ~runtime_id:"rt-alice-2"
            ~grant_id));
    (* List shows open before expiry and expired at expiry. *)
    let check_listed_status label expected =
      let ans =
        G.list
          ~expected_user:no_expected
          t.routes
          (safe_req (Some alice_cookie))
          ~runtime_id:"rt-alice-1"
      in
      Alcotest.(check int) (label ^ ": 200") 200 (code ans);
      match json_field "grants" ans with
      | Some (`List [ `Assoc fields ]) ->
        Alcotest.(check (option string))
          (label ^ ": status")
          (Some expected)
          (match List.assoc_opt "status" fields with
           | Some (`String s) -> Some s
           | _ -> None)
      | _ -> Alcotest.failf "%s: unexpected list body %S" label ans.body
    in
    check_listed_status "before expiry" "open";
    t.clock_ms := expiry_ms;
    check_listed_status "at expiry" "expired";
    (* Alice revokes -> 204, double revoke -> 409, status -> revoked. *)
    let revoked =
      G.revoke
        t.routes
        (unsafe_req ~origin:Q.Same_origin ~csrf:true (Some alice_cookie))
        ~runtime_id:"rt-alice-1"
        ~grant_id
    in
    Alcotest.(check int) "revoke -> 204" 204 (code revoked);
    check_no_store "revoke" revoked;
    Alcotest.(check int)
      "double revoke -> 409"
      409
      (code
         (G.revoke
            t.routes
            (unsafe_req ~origin:Q.Same_origin ~csrf:true (Some alice_cookie))
            ~runtime_id:"rt-alice-1"
            ~grant_id));
    check_listed_status "after revoke" "revoked";
    (* Reopening the zone confirms log and external high-water store agree. *)
    let reopened =
      match
        Z.open_at_start ~changes:None
          ~now_ms:(fun () -> !(t.clock_ms))
          ~log_path:t.log_path
          ~store_path:t.store_path
      with
      | Ok z -> z
      | Error err -> Alcotest.failf "reopen failed: %s" (Z.open_error_to_string err)
    in
    let gid = get_ok (Grant_id.of_string grant_id) in
    match Authz_runtime_grant_state.find (Z.snapshot reopened).state.runtime_grants gid with
    | Some { Runtime_grant.status = Grant_status.Revoked; _ } -> ()
    | Some { Runtime_grant.status = Grant_status.Active | Grant_status.Purged; _ } | None ->
      Alcotest.fail "expected revoked grant after replay")
;;

let test_delegated_turn_and_high_water_end_to_end () =
  with_installation (fun t ->
    let alice_id, alice_cookie =
      invite_and_join
        t
        ~invite_id:"inv-alice"
        ~token:(String.make 64 'e')
        ~role:E.Member
        ~sub:"301"
    in
    let bob_id, _bob_cookie =
      invite_and_join
        t
        ~invite_id:"inv-bob"
        ~token:(String.make 64 'f')
        ~role:E.Member
        ~sub:"302"
    in
    let pa1, rt1, _self1 =
      make_runtime
        t.zone
        ~user_id:alice_id
        ~account_id:"pa-a1"
        ~runtime_id:"rt-a1"
        ~effects:[ Effect.Invoke_model; Effect.Use_tool ]
    in
    let _pa2, rt2, _self2 =
      make_runtime
        t.zone
        ~user_id:alice_id
        ~account_id:"pa-a2"
        ~runtime_id:"rt-a2"
        ~effects:[ Effect.Invoke_model; Effect.Use_tool ]
    in
    let bob_keeper = get_ok (Keeper_id.of_string "bob-helper") in
    (match
       K.make
         t.zone
         ~user_id:bob_id
         ~keeper_id:bob_keeper
         ~turn_scope:Authorization_scope.all
         ~draw
         ~draw_engine_name
     with
     | Ok () -> ()
     | Error err -> Alcotest.failf "make keeper failed: %s" (K.error_detail err));
    (* Before grant: bob cannot assign rt-a1 or rt-a2. *)
    (match K.assign t.zone ~user_id:bob_id ~keeper_id:bob_keeper ~runtime_id:rt1 with
     | Error (K.Refused (Ks.Not_the_owners_runtime _)) -> ()
     | Ok () | Error _ -> Alcotest.fail "expected Not_the_owners_runtime before grant");
    (* Alice grants bob Delegated access ONLY on rt-a1 with expiry at start + 60s. *)
    let expiry_ms = start_ms + 60_000 in
    let issued =
      G.issue
        t.routes
        (unsafe_req ~origin:Q.Same_origin ~csrf:true (Some alice_cookie))
        ~runtime_id:"rt-a1"
        ~body:
          (issue_body
             ~grantee:bob_id
             ~effects:[ "invoke_model"; "use_tool" ]
             ~expires_at_ms:(Some expiry_ms))
    in
    Alcotest.(check int) "grant issued" 200 (code issued);
    let grant_id_str =
      match json_field "grant_id" issued with
      | Some (`String id) -> id
      | _ -> Alcotest.fail "missing grant_id"
    in
    let grant_id = get_ok (Grant_id.of_string grant_id_str) in
    (* Bob can assign rt-a1, still cannot assign rt-a2. *)
    (match K.assign t.zone ~user_id:bob_id ~keeper_id:bob_keeper ~runtime_id:rt1 with
     | Ok () -> ()
     | Error err -> Alcotest.failf "assign rt-a1 failed: %s" (K.error_detail err));
    (match K.assign t.zone ~user_id:bob_id ~keeper_id:bob_keeper ~runtime_id:rt2 with
     | Error (K.Refused (Ks.Not_the_owners_runtime _)) -> ()
     | Ok () | Error _ -> Alcotest.fail "expected Not_the_owners_runtime for ungranted rt-a2");
    let decide_at now_s =
      let trusted =
        match Z.read t.zone with
        | Ok tr -> tr
        | Error _ -> Alcotest.fail "zone not trusted"
      in
      Kt.decide
        trusted
        ~owner:bob_id
        ~keeper_id:bob_keeper
        ~channel:Channel.Direct
        ~stored_scope:Authorization_scope.all
        ~pat:Pat_binding.Not_pat
        ~now:now_s
    in
    let before_expiry_s = Float.of_int (start_ms + 1_000) /. 1000. in
    (match decide_at before_expiry_s with
     | Ok turn ->
       Alcotest.(check bool) "turn owner is bob" true (User_id.equal turn.owner bob_id);
       Alcotest.(check bool)
         "turn runtime_owner is alice"
         true
         (User_id.equal turn.runtime_owner alice_id);
       Alcotest.(check bool)
         "turn provider_account_id is alice's"
         true
         (Provider_account_id.equal turn.provider_account_id pa1)
     | Error err -> Alcotest.failf "expected allowed turn, got %s" (Kt.refusal_to_string err));
    (* L4 + L5 intersection: a permission set excluding rt-a1 denies bob's delegated turn. *)
    let ps_id =
      let def : Pse.definition =
        { name = get_ok (Pse.Name.of_string "only-rt-a2")
        ; permissions = Pse.Permissions.of_list [ Masc_domain.CanReadState ]
        ; scope =
            { runtimes = Runtime_scope.only (Runtime_id.Set.singleton rt2)
            ; allowed_effects = Effect_scope.all
            }
        }
      in
      get_ok (Ps.create t.zone ~admin:t.admin_id ~draw def)
    in
    ignore (get_ok (Ps.attach t.zone ~admin:t.admin_id ~user_id:bob_id ps_id) : unit);
    (match decide_at before_expiry_s with
     | Error (Kt.Denied (D.Runtime_out_of_scope [ D.Permission_set ])) -> ()
     | Ok _ | Error _ -> Alcotest.fail "expected Runtime_out_of_scope [Permission_set]");
    ignore (get_ok (Ps.detach t.zone ~admin:t.admin_id ~user_id:bob_id) : unit);
    (* Expiry check at exact deadline denies with Grant_expired. *)
    let at_expiry_s = Float.of_int expiry_ms /. 1000. in
    (match decide_at at_expiry_s with
     | Error (Kt.Denied (D.Initiator_grant_not_current D.Grant_expired)) -> ()
     | Ok _ | Error _ -> Alcotest.fail "expected Grant_expired at deadline");
    (* Pure Authz_state check: Permission_revocation emits Change.Revoke intent and closes held block. *)
    let snap_state = (Z.snapshot t.zone).state in
    let revoke_change =
      Authz_external_store.Change.Authz
        { event = Authz_external_store.Change.Revoke; subject = Subject.Grant grant_id }
    in
    let aborted_hash =
      match Authz_record.Hash.of_hex (String.make 64 '9') with
      | Some h -> h
      | None -> Alcotest.fail "invalid fixture hash"
    in
    let held_item =
      match
        S.held_of_intent
          { Authz_external_store.previous_record_hash = Authz_record.Hash.genesis
          ; intended_next_record_digest = aborted_hash
          ; change = revoke_change
          }
      with
      | Some h -> h
      | None -> Alcotest.fail "Revoke must be a reduction"
    in
    let held_state = S.hold_revocations snap_state [ held_item ] in
    let rev_body = get_ok (Re.to_body { Re.subject = Subject.Grant grant_id }) in
    let rev_rec =
      get_ok
        (Authz_record.make
           ~head:Authz_record.genesis
           ~at_ms:(start_ms + 2_000)
           ~author:(Author.Authenticated (Principal.Human alice_id))
           ~kind:Authz_record.Kind.Permission_revocation
           ~body:rev_body)
      |> Authz_record.closing ~closes:[ aborted_hash ]
    in
    (match S.apply held_state rev_rec with
     | Ok applied ->
       Alcotest.(check bool)
         "high_water is Revoke on Subject.Grant"
         true
         (Option.equal Authz_external_store.Change.equal applied.high_water (Some revoke_change));
       Alcotest.(check bool)
         "held revocation block closed"
         true
         (S.revocation applied.state (Subject.Grant grant_id) = Revocation_state.Not_pending)
     | Error refusal ->
       Alcotest.failf "expected revocation apply ok, got %s" (S.refusal_to_string refusal));
    (* Live revoke through route denies turn even before expiry. *)
    let rev_ans =
      G.revoke
        t.routes
        (unsafe_req ~origin:Q.Same_origin ~csrf:true (Some alice_cookie))
        ~runtime_id:"rt-a1"
        ~grant_id:grant_id_str
    in
    Alcotest.(check int) "live revoke 204" 204 (code rev_ans);
    (match decide_at before_expiry_s with
     | Error (Kt.Denied (D.Initiator_grant_not_current D.Grant_revoked)) -> ()
     | Ok _ | Error _ -> Alcotest.fail "expected Grant_revoked after revoke");
    (* Pure check: issuing a fresh grant after revoke has high_water = None. *)
    let fresh_gid = get_ok (Grant_id.of_string "grant-fresh-after-revoke") in
    let fresh_body =
      get_ok
        (Ge.to_body
           (Ge.Delegated_granted
              { grant_id = fresh_gid
              ; runtime_id = rt1
              ; grantee = bob_id
              ; allowed_effects = Effect.Set.of_list [ Effect.Invoke_model; Effect.Use_tool ]
              ; expires_at_ms = None
              }))
    in
    let fresh_rec =
      get_ok
        (Authz_record.make
           ~head:Authz_record.genesis
           ~at_ms:(start_ms + 3_000)
           ~author:(Author.Authenticated (Principal.Human alice_id))
           ~kind:Authz_record.Kind.Runtime_grant
           ~body:fresh_body)
    in
    match S.apply (Z.snapshot t.zone).state fresh_rec with
    | Ok applied ->
      Alcotest.(check bool) "Runtime_grant takes no high_water intent" true (applied.high_water = None)
    | Error refusal ->
      Alcotest.failf "expected fresh grant ok after revoke, got %s" (S.refusal_to_string refusal))
;;

let () =
  Alcotest.run
    "login_runtime_grant_routes"
    [ ( "delegated runtime grants"
      , [ Alcotest.test_case "owner-only HTTP routes and lifecycle" `Quick
            test_routes_owner_only_and_lifecycle
        ; Alcotest.test_case "delegated Keeper turn, permission-set intersection, expiry, and revocation" `Quick
            test_delegated_turn_and_high_water_end_to_end
        ] )
    ]
;;
