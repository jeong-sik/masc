(* The permission set Admin routes against the writer zone on real files: an
   Admin creates, lists, revises, and deletes permission sets, and attaches or
   detaches them on Members. Each case bootstraps a fresh installation in a
   temporary directory. No network. *)

open Authz_types
open Authz_records
module A = Login_allowlist_routes
module B = Authz_bootstrap
module Bs = Authz_browser_session
module E = Authz_invite_event
module I = Login_invite_routes
module M = Login_member_routes
module Ps = Login_permission_set_routes
module Q = Authz_browser_request
module R = Login_routes
module Z = Authz_zone

let start_ms = 1_700_000_000_000
let admin_token = String.make 64 'a'

let get_ok = function
  | Ok value -> value
  | Error _ -> Alcotest.fail "fixture value rejected"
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

let google sub = get_ok (Authz_external_identity.google ~sub)

let sign_in ~now_ms zone ?invite identity =
  Authz_login.sign_in zone ~now_ms ~draw ~identity ~invite
;;

let session_for zone user_id =
  match Bs.issue zone ~user_id ~draw ~replaces:None with
  | Ok cookie -> cookie
  | Error error -> Alcotest.failf "no session: %s" (Authz_write.error_to_string error)
;;

let unreachable ~url ~headers:_ = Alcotest.failf "a request to %s" url

let instant_of ms =
  match Ptime.of_float_s (Float.of_int ms /. 1000.) with
  | Some instant -> instant
  | None -> Alcotest.fail "the clock left the range of Ptime"
;;

let with_installation f =
  Eio_main.run (fun _env ->
    let root = Filename.temp_dir "login-permission-set-routes-" "" in
    Fun.protect
      ~finally:(fun () -> Fs_compat.remove_tree root)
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
            match sign_in ~now_ms zone ~invite:(E.Token_digest.of_token admin_token) (google "111") with
            | Ok (Authz_login.Admitted { user_id; _ }) -> user_id
            | Ok (Authz_login.Signed_in _) | Error _ -> Alcotest.fail "the first Admin did not join"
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
  match sign_in ~now_ms t.zone ~invite:(E.Token_digest.of_token token) (google sub) with
  | Ok (Authz_login.Admitted { user_id; _ }) -> user_id, session_for t.zone user_id
  | Ok (Authz_login.Signed_in _) | Error _ -> Alcotest.fail "invited person did not join"
;;

let request ?(origin = Q.Same_origin) ?(csrf = true) cookie =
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

let read ?(origin = Q.Same_origin) cookie =
  { (request ~origin ~csrf:false cookie) with Q.method_ = Q.Safe }
;;

let code (answer : R.answer) = R.status_code answer.status

let member name (answer : R.answer) =
  match Yojson.Safe.from_string answer.body with
  | `Assoc fields -> List.assoc_opt name fields
  | _ -> Alcotest.failf "the answer %S is not a JSON object" answer.body
;;

let check_no_store label (answer : R.answer) =
  Alcotest.(check (list string))
    (label ^ ": no-store")
    [ "no-store" ]
    (List.assoc_opt "cache-control" answer.headers |> Option.to_list)
;;

let created (answer : R.answer) =
  Alcotest.(check int) ("created: " ^ answer.body) 200 (code answer);
  check_no_store "created" answer;
  match member "permission_set_id" answer with
  | Some (`String id) -> id
  | _ -> Alcotest.failf "no permission_set_id in %S" answer.body
;;

let listed (answer : R.answer) =
  Alcotest.(check int) ("listed: " ^ answer.body) 200 (code answer);
  check_no_store "listed" answer;
  match member "permission_sets" answer with
  | Some (`List entries) ->
    List.map
      (function
        | `Assoc fields ->
          (match List.assoc_opt "permission_set_id" fields with
           | Some (`String id) -> id, fields
           | _ -> Alcotest.failf "an entry with no id in %S" answer.body)
        | _ -> Alcotest.failf "an entry that is not an object in %S" answer.body)
      entries
  | _ -> Alcotest.failf "no permission_sets in %S" answer.body
;;

let read_only_body =
  {|{"name":"read only","permissions":["CanBroadcast","CanReadState"],"scope":{"runtimes":["rt-1"],"allowed_effects":["read_state"]}}|}
;;

let revised_body =
  {|{"name":"read only v2","permissions":["CanReadState"],"scope":{"runtimes":"all","allowed_effects":"all"}}|}
;;

let narrow_body =
  {|{"name":"narrow","permissions":[],"scope":{"runtimes":[],"allowed_effects":[]}}|}
;;

let attach_body permission_set_id =
  Printf.sprintf {|{"permission_set_id":%S}|} permission_set_id
;;

let json_testable = Alcotest.testable Yojson.Safe.pp Yojson.Safe.equal

(* ---- the cases ---- *)

let an_admin_creates_lists_revises_and_deletes () =
  with_installation (fun t ->
    let admin = Some t.admin in
    Alcotest.(check int) "none yet" 0 (List.length (listed (Ps.list t.routes (read admin))));
    let id = created (Ps.create t.routes (request admin) ~body:read_only_body) in
    let entries = listed (Ps.list t.routes (read admin)) in
    Alcotest.(check int) "one set" 1 (List.length entries);
    (match List.assoc_opt id entries with
     | None -> Alcotest.fail "created set not listed"
     | Some fields ->
       Alcotest.(check (option json_testable))
         "name"
         (Some (`String "read only"))
         (List.assoc_opt "name" fields);
       (* Input gave CanBroadcast before CanReadState; canonical order puts CanReadState first. *)
       Alcotest.(check (option json_testable))
         "canonical permissions"
         (Some (`List [ `String "CanReadState"; `String "CanBroadcast" ]))
         (List.assoc_opt "permissions" fields);
       (* RFC §8 Q4: scope carries runtimes and allowed_effects only, never channels. *)
       Alcotest.(check (option json_testable))
         "scope without channels"
         (Some
            (`Assoc
                [ "runtimes", `List [ `String "rt-1" ]
                ; "allowed_effects", `List [ `String "read_state" ]
                ]))
         (List.assoc_opt "scope" fields);
       Alcotest.(check (option json_testable))
         "no holders"
         (Some (`List []))
         (List.assoc_opt "holders" fields);
       Alcotest.(check (option json_testable))
         "created_at_ms"
         (Some (`Int start_ms))
         (List.assoc_opt "created_at_ms" fields);
       Alcotest.(check (option json_testable))
         "revised_at_ms"
         (Some (`Int start_ms))
         (List.assoc_opt "revised_at_ms" fields));
    Alcotest.(check int)
      "duplicate name is 409"
      409
      (code (Ps.create t.routes (request admin) ~body:read_only_body));
    t.clock_ms := start_ms + 5000;
    let revised = Ps.revise t.routes (request admin) ~permission_set_id:id ~body:revised_body in
    Alcotest.(check int) ("revised: " ^ revised.body) 204 (code revised);
    Alcotest.(check string) "revised body empty" "" revised.body;
    check_no_store "revised" revised;
    (match List.assoc_opt id (listed (Ps.list t.routes (read admin))) with
     | None -> Alcotest.fail "revised set missing"
     | Some fields ->
       Alcotest.(check (option json_testable))
         "updated name"
         (Some (`String "read only v2"))
         (List.assoc_opt "name" fields);
       Alcotest.(check (option json_testable))
         "updated permissions"
         (Some (`List [ `String "CanReadState" ]))
         (List.assoc_opt "permissions" fields);
       Alcotest.(check (option json_testable))
         "updated scope"
         (Some (`Assoc [ "runtimes", `String "all"; "allowed_effects", `String "all" ]))
         (List.assoc_opt "scope" fields);
       Alcotest.(check (option json_testable))
         "created_at_ms kept"
         (Some (`Int start_ms))
         (List.assoc_opt "created_at_ms" fields);
       Alcotest.(check (option json_testable))
         "revised_at_ms advanced"
         (Some (`Int (start_ms + 5000)))
         (List.assoc_opt "revised_at_ms" fields));
    Alcotest.(check int)
      "revising with its own name is allowed"
      204
      (code (Ps.revise t.routes (request admin) ~permission_set_id:id ~body:revised_body));
    let other = created (Ps.create t.routes (request admin) ~body:narrow_body) in
    Alcotest.(check int)
      "revising to another set's name is 409"
      409
      (code (Ps.revise t.routes (request admin) ~permission_set_id:id ~body:narrow_body));
    Alcotest.(check int)
      "revising unknown set is 404"
      404
      (code (Ps.revise t.routes (request admin) ~permission_set_id:"ps-unknown" ~body:revised_body));
    let deleted = Ps.delete t.routes (request admin) ~permission_set_id:id in
    Alcotest.(check int) ("deleted: " ^ deleted.body) 204 (code deleted);
    Alcotest.(check string) "deleted body empty" "" deleted.body;
    check_no_store "deleted" deleted;
    Alcotest.(check int)
      "deleting twice is 404"
      404
      (code (Ps.delete t.routes (request admin) ~permission_set_id:id));
    Alcotest.(check (list string))
      "only the second set remains"
      [ other ]
      (List.map fst (listed (Ps.list t.routes (read admin)))))
;;

(* RFC §2.2, §2.4, §8 Q5 & Q6: attachments on Members only, disabled and
   promoted holders keep their attachment and block deletion until detached,
   and deleting a principal clears its attachment on replay. *)
let an_admin_attaches_detaches_and_respects_holders_and_roles () =
  with_installation (fun t ->
    let admin = Some t.admin in
    let member_id, (_ : Bs.Cookie.t) =
      invite_and_join t ~invite_id:"inv-member" ~token:(String.make 64 'b') ~role:E.Member ~sub:"222"
    in
    let player_id, (_ : Bs.Cookie.t) =
      invite_and_join t ~invite_id:"inv-player" ~token:(String.make 64 'c') ~role:E.Player ~sub:"333"
    in
    let second_admin_id, (_ : Bs.Cookie.t) =
      invite_and_join t ~invite_id:"inv-admin-2" ~token:(String.make 64 'd') ~role:E.Admin ~sub:"444"
    in
    let ps1 = created (Ps.create t.routes (request admin) ~body:read_only_body) in
    let ps2 = created (Ps.create t.routes (request admin) ~body:narrow_body) in
    let member_str = User_id.to_string member_id in
    Alcotest.(check int)
      "Admin holds no set"
      409
      (code
         (Ps.attach_member
            t.routes
            (request admin)
            ~user_id:(User_id.to_string second_admin_id)
            ~body:(attach_body ps1)));
    Alcotest.(check int)
      "Player holds no set"
      409
      (code
         (Ps.attach_member
            t.routes
            (request admin)
            ~user_id:(User_id.to_string player_id)
            ~body:(attach_body ps1)));
    Alcotest.(check int)
      "unknown principal is 404"
      404
      (code
         (Ps.attach_member
            t.routes
            (request admin)
            ~user_id:"user-nobody"
            ~body:(attach_body ps1)));
    Alcotest.(check int)
      "unknown set is 404"
      404
      (code
         (Ps.attach_member
            t.routes
            (request admin)
            ~user_id:member_str
            ~body:(attach_body "ps-missing")));
    let attached = Ps.attach_member t.routes (request admin) ~user_id:member_str ~body:(attach_body ps1) in
    Alcotest.(check int) ("attached: " ^ attached.body) 204 (code attached);
    check_no_store "attached" attached;
    (* Audit trail: authz.jsonl records both kinds with the acting Admin as author. *)
    let is_admin_author (record : Authz_record.t) =
      match record.author with
      | Author.Authenticated (Principal.Human uid) -> User_id.equal uid t.admin_id
      | Author.Authenticated (Principal.Service (_ : Service_id.t))
      | Author.Local_operator
      | Author.System_cron
      | Author.System_maintenance -> false
    in
    let log_records =
      match
        Authz_log.open_at_start
          ~path:t.log_path
          ~init:[]
          ~step:(fun acc record -> Ok (record :: acc))
      with
      | Ok ((_ : Authz_log.t), records, (_ : Authz_log.recovered)) -> List.rev records
      | Error error ->
        Alcotest.failf "audit log not read: %s" (Authz_log.open_error_to_string Fun.id error)
    in
    let of_kind kind = List.filter (fun (r : Authz_record.t) -> r.kind = kind) log_records in
    let set_records = of_kind Authz_record.Kind.Permission_set in
    let attachment_records = of_kind Authz_record.Kind.Permission_set_attachment in
    Alcotest.(check int) "two permission_set records written" 2 (List.length set_records);
    Alcotest.(check int)
      "one permission_set_attachment record written"
      1
      (List.length attachment_records);
    Alcotest.(check bool)
      "every permission_set record authored by acting Admin"
      true
      (List.for_all is_admin_author (set_records @ attachment_records));
    Alcotest.(check int)
      "the set the Member holds already"
      409
      (code (Ps.attach_member t.routes (request admin) ~user_id:member_str ~body:(attach_body ps1)));
    let holders_of id routes =
      match List.assoc_opt id (listed (Ps.list routes (read admin))) with
      | Some fields -> List.assoc_opt "holders" fields
      | None -> Alcotest.failf "%s not listed" id
    in
    Alcotest.(check (option json_testable))
      "listed holder"
      (Some (`List [ `String member_str ]))
      (holders_of ps1 t.routes);
    Alcotest.(check int)
      "active holder blocks delete with 409"
      409
      (code (Ps.delete t.routes (request admin) ~permission_set_id:ps1));
    Alcotest.(check int) "disable member" 200 (code (M.disable t.routes (request admin) ~user_id:member_str));
    Alcotest.(check int)
      "disabled holder still blocks delete with 409 (RFC Q6)"
      409
      (code (Ps.delete t.routes (request admin) ~permission_set_id:ps1));
    Alcotest.(check int) "enable member" 200 (code (M.enable t.routes (request admin) ~user_id:member_str));
    Alcotest.(check int)
      "promote member to Admin"
      200
      (code (M.grant_admin t.routes (request admin) ~user_id:member_str));
    Alcotest.(check int)
      "promoted Admin still holds set until detached (RFC Q5)"
      409
      (code (Ps.delete t.routes (request admin) ~permission_set_id:ps1));
    let detached = Ps.detach_member t.routes (request admin) ~user_id:member_str in
    Alcotest.(check int) ("detached: " ^ detached.body) 204 (code detached);
    check_no_store "detached" detached;
    Alcotest.(check int)
      "detaching when none attached is 404"
      404
      (code (Ps.detach_member t.routes (request admin) ~user_id:member_str));
    Alcotest.(check int)
      "unheld set can now be deleted"
      204
      (code (Ps.delete t.routes (request admin) ~permission_set_id:ps1));
    (* Deleting a Member drops their attachment across replay (RFC §2.4). *)
    let member2_id, (_ : Bs.Cookie.t) =
      invite_and_join t ~invite_id:"inv-member-2" ~token:(String.make 64 'e') ~role:E.Member ~sub:"555"
    in
    let member2_str = User_id.to_string member2_id in
    Alcotest.(check int)
      "attach ps2 to member2"
      204
      (code (Ps.attach_member t.routes (request admin) ~user_id:member2_str ~body:(attach_body ps2)));
    Alcotest.(check int)
      "delete member2"
      204
      (code (M.delete t.routes (request admin) ~user_id:member2_str));
    let reopened =
      match
        Z.open_at_start ~changes:None
          ~now_ms:(fun () -> !(t.clock_ms))
          ~log_path:t.log_path
          ~store_path:t.store_path
      with
      | Ok zone -> zone
      | Error error -> Alcotest.failf "zone not reopened: %s" (Z.open_error_to_string error)
    in
    let routes = { t.routes with R.zone = reopened } in
    Alcotest.(check (option json_testable))
      "deleted principal holds nothing after replay"
      (Some (`List []))
      (holders_of ps2 routes);
    Alcotest.(check int)
      "set freed by principal deletion can be deleted"
      204
      (code (Ps.delete routes (request admin) ~permission_set_id:ps2)))
;;

(* What the list says of a set, by the name of the member. *)
let shown t permission_set_id name =
  match List.assoc_opt permission_set_id (listed (Ps.list t.routes (read (Some t.admin)))) with
  | Some fields -> List.assoc_opt name fields
  | None -> Alcotest.failf "%s is not listed" permission_set_id
;;

let another_set_replaces_the_one_a_member_holds () =
  with_installation (fun t ->
    let admin = Some t.admin in
    let member_id, (_ : Bs.Cookie.t) =
      invite_and_join t ~invite_id:"inv-member" ~token:(String.make 64 'b') ~role:E.Member ~sub:"222"
    in
    let user_id = User_id.to_string member_id in
    let first = created (Ps.create t.routes (request admin) ~body:read_only_body) in
    let second = created (Ps.create t.routes (request admin) ~body:narrow_body) in
    let attach label id =
      Alcotest.(check int) label 204 (code (Ps.attach_member t.routes (request admin) ~user_id ~body:(attach_body id)))
    in
    attach "attached" first;
    attach "another one, with no detach" second;
    Alcotest.(check (option json_testable)) "the first is held by nobody" (Some (`List [])) (shown t first "holders");
    Alcotest.(check (option json_testable))
      "the second is held"
      (Some (`List [ `String user_id ]))
      (shown t second "holders"))
;;

(* The two numbers of the list are what keeps a set that nobody holds: the
   links and the allowlist entries that somebody can still join with. *)
let a_set_stays_while_somebody_can_join_with_it () =
  with_installation (fun t ->
    let admin = Some t.admin in
    let id = created (Ps.create t.routes (request admin) ~body:read_only_body) in
    let check label ~invitations ~registrations ~deletion =
      Alcotest.(check (option json_testable))
        (label ^ ": open invitations")
        (Some (`Int invitations))
        (shown t id "open_invitations");
      Alcotest.(check (option json_testable))
        (label ^ ": open registrations")
        (Some (`Int registrations))
        (shown t id "open_registrations");
      Alcotest.(check int)
        (label ^ ": deletion")
        deletion
        (code (Ps.delete t.routes (request admin) ~permission_set_id:id))
    in
    let answered label answer =
      Alcotest.(check int) (label ^ ": " ^ answer.R.body) 200 (code answer);
      answer
    in
    let (_ : R.answer) =
      answered
        "a link"
        (I.issue
           t.routes
           (request admin)
           ~body:(Printf.sprintf {|{"role":"member","permission_set_id":%S}|} id))
    in
    let entry =
      answered
        "an entry"
        (A.register
           t.routes
           (request admin)
           ~body:(Printf.sprintf {|{"provider":"github","user_id":7,"permission_set_id":%S}|} id))
    in
    check "a link and an entry" ~invitations:1 ~registrations:1 ~deletion:409;
    t.clock_ms := start_ms + Authz_invite.lifetime_ms;
    check "the link expired" ~invitations:0 ~registrations:1 ~deletion:409;
    (match member "registration_id" entry with
     | Some (`String registration_id) ->
       Alcotest.(check int) "removed" 204 (code (A.remove t.routes (request admin) ~registration_id))
     | _ -> Alcotest.failf "no registration in %S" entry.R.body);
    check "nobody can join with it" ~invitations:0 ~registrations:0 ~deletion:204)
;;

let non_admins_and_bad_requests_are_refused () =
  with_installation (fun t ->
    let admin = Some t.admin in
    let member_id, member_cookie =
      invite_and_join t ~invite_id:"inv-member" ~token:(String.make 64 'b') ~role:E.Member ~sub:"222"
    in
    let (_ : User_id.t), player_cookie =
      invite_and_join t ~invite_id:"inv-player" ~token:(String.make 64 'c') ~role:E.Player ~sub:"333"
    in
    let ps_id = created (Ps.create t.routes (request admin) ~body:read_only_body) in
    let member_str = User_id.to_string member_id in
    let check label answer expected =
      Alcotest.(check int) label expected (code answer);
      match member "error" answer with
      | Some (`String (_ : string)) -> ()
      | _ -> Alcotest.failf "%s: no error in %S" label answer.R.body
    in
    (* Unauthenticated requests -> 401 *)
    check "list without session" (Ps.list t.routes (read None)) 401;
    check "create without session" (Ps.create t.routes (request None) ~body:narrow_body) 401;
    check "revise without session" (Ps.revise t.routes (request None) ~permission_set_id:ps_id ~body:narrow_body) 401;
    check "delete without session" (Ps.delete t.routes (request None) ~permission_set_id:ps_id) 401;
    check "attach without session" (Ps.attach_member t.routes (request None) ~user_id:member_str ~body:(attach_body ps_id)) 401;
    check "detach without session" (Ps.detach_member t.routes (request None) ~user_id:member_str) 401;
    (* Member and Player sessions -> 403, even on malformed body (auth precedes body parse) *)
    let a_member = Some member_cookie in
    let a_player = Some player_cookie in
    check "member lists" (Ps.list t.routes (read a_member)) 403;
    check "member creates with bad json" (Ps.create t.routes (request a_member) ~body:"{") 403;
    check "member revises" (Ps.revise t.routes (request a_member) ~permission_set_id:ps_id ~body:narrow_body) 403;
    check "member deletes" (Ps.delete t.routes (request a_member) ~permission_set_id:ps_id) 403;
    check "member attaches" (Ps.attach_member t.routes (request a_member) ~user_id:member_str ~body:(attach_body ps_id)) 403;
    check "member detaches" (Ps.detach_member t.routes (request a_member) ~user_id:member_str) 403;
    check "player lists" (Ps.list t.routes (read a_player)) 403;
    check "player creates" (Ps.create t.routes (request a_player) ~body:narrow_body) 403;
    (* CSRF and origin checks -> 403 *)
    check "no CSRF" (Ps.create t.routes (request ~csrf:false admin) ~body:narrow_body) 403;
    check "other origin on create" (Ps.create t.routes (request ~origin:Q.Other_origin admin) ~body:narrow_body) 403;
    check "no origin on delete" (Ps.delete t.routes (request ~origin:Q.No_origin admin) ~permission_set_id:ps_id) 403;
    check "other origin on list" (Ps.list t.routes (read ~origin:Q.Other_origin admin)) 403;
    (* Bad definition bodies -> 400 *)
    List.iter
      (fun (label, body) -> check label (Ps.create t.routes (request admin) ~body) 400)
      [ "not JSON", "{"
      ; "wrong member order", {|{"permissions":[],"name":"x","scope":{"runtimes":"all","allowed_effects":"all"}}|}
      ; "extra top-level member", {|{"name":"x","permissions":[],"scope":{"runtimes":"all","allowed_effects":"all"},"extra":1}|}
      ; "empty name", {|{"name":"","permissions":[],"scope":{"runtimes":"all","allowed_effects":"all"}}|}
      ; "untrimmed name", {|{"name":" x ","permissions":[],"scope":{"runtimes":"all","allowed_effects":"all"}}|}
      ; "control char in name", {|{"name":"x\ny","permissions":[],"scope":{"runtimes":"all","allowed_effects":"all"}}|}
      ; "unknown permission", {|{"name":"x","permissions":["CanFly"],"scope":{"runtimes":"all","allowed_effects":"all"}}|}
      ; "duplicate permission", {|{"name":"x","permissions":["CanReadState","CanReadState"],"scope":{"runtimes":"all","allowed_effects":"all"}}|}
      ; "non-string permission", {|{"name":"x","permissions":[1],"scope":{"runtimes":"all","allowed_effects":"all"}}|}
      ; ( "channels refused per RFC Q4"
        , {|{"name":"x","permissions":[],"scope":{"runtimes":"all","channels":"all","allowed_effects":"all"}}|} )
      ; "unsorted runtimes", {|{"name":"x","permissions":[],"scope":{"runtimes":["rt-b","rt-a"],"allowed_effects":"all"}}|}
      ; "unknown effect", {|{"name":"x","permissions":[],"scope":{"runtimes":"all","allowed_effects":["not_an_effect"]}}|}
      ];
    (* Bad ids and attach bodies -> 400 *)
    check "invalid set id on revise" (Ps.revise t.routes (request admin) ~permission_set_id:".." ~body:narrow_body) 400;
    check "invalid set id on delete" (Ps.delete t.routes (request admin) ~permission_set_id:"..") 400;
    check "invalid user id on attach" (Ps.attach_member t.routes (request admin) ~user_id:".." ~body:(attach_body ps_id)) 400;
    check "invalid user id on detach" (Ps.detach_member t.routes (request admin) ~user_id:"..") 400;
    check "attach not JSON" (Ps.attach_member t.routes (request admin) ~user_id:member_str ~body:"{") 400;
    check "attach extra member" (Ps.attach_member t.routes (request admin) ~user_id:member_str ~body:(Printf.sprintf {|{"permission_set_id":%S,"extra":true}|} ps_id)) 400;
    check "attach invalid set id" (Ps.attach_member t.routes (request admin) ~user_id:member_str ~body:{|{"permission_set_id":".."}|}) 400)
;;

(* A revision that was written to the external store and never reached the log
   blocks the set. The list says so, and the same revision made again closes
   it. *)
let a_revision_that_was_given_up_is_shown_and_made_again () =
  let module S = Authz_external_store in
  with_installation (fun t ->
    let admin = Some t.admin in
    let id = created (Ps.create t.routes (request admin) ~body:read_only_body) in
    let intent =
      { S.previous_record_hash = Authz_record.head_hash (Z.snapshot t.zone).Z.head
      ; intended_next_record_digest =
          Option.get (Authz_record.Hash.of_hex (String.make 64 'a'))
      ; change =
          S.Change.Authz
            { event = S.Change.Policy_revoke
            ; subject = Subject.Permission_set (get_ok (Permission_set_id.of_string id))
            }
      }
    in
    let store, (_ : S.State.t), (_ : S.recovered) =
      get_ok (S.open_at_start ~path:t.store_path ~init:S.State.empty ~step:S.apply)
    in
    let (_ : S.State.t) =
      get_ok
        (get_ok
           (S.with_writer store (fun writer (_ : S.State.t) ->
              S.append writer [ S.Intent_pending intent; S.Aborted_intent intent ])))
    in
    let zone =
      match
        Z.open_at_start
          ~changes:None
          ~now_ms:(fun () -> !(t.clock_ms))
          ~log_path:t.log_path
          ~store_path:t.store_path
      with
      | Ok zone -> zone
      | Error error -> Alcotest.failf "zone not reopened: %s" (Z.open_error_to_string error)
    in
    let routes = { t.routes with R.zone = zone } in
    let pending () =
      Option.bind
        (List.assoc_opt id (listed (Ps.list routes (read admin))))
        (List.assoc_opt "revocation_pending")
    in
    let memory () =
      let fields = List.assoc id (listed (Ps.list routes (read admin))) in
      List.assoc "world_access" fields
      |> Yojson.Safe.Util.member "read_memory" |> Yojson.Safe.Util.to_string
    in
    Alcotest.(check (option json_testable)) "the set is blocked" (Some (`Bool true)) (pending ());
    Alcotest.(check string) "a blocked revision cannot promise a read" "outside_permission_set" (memory ());
    Alcotest.(check int)
      "revised again"
      204
      (code (Ps.revise routes (request admin) ~permission_set_id:id ~body:revised_body));
    Alcotest.(check (option json_testable)) "the block is closed" (Some (`Bool false)) (pending ());
    Alcotest.(check string) "the new revision grants the read" "allowed" (memory ()))
;;

let the_preset_creates_a_read_only_set () =
  with_installation (fun t ->
    let admin = Some t.admin in
    let offered = Ps.list t.routes (read admin) in
    let preset =
      match member "read_only" offered with
      | Some (`Assoc fields) -> fields
      | Some _ | None -> Alcotest.fail "no read-only preset"
    in
    let permissions = `List [ List.assoc "permission" preset ] in
    let scope =
      `Assoc
        [ "runtimes", `List [ `String "rt-1" ]
        ; "allowed_effects", `List [ List.assoc "effect" preset ]
        ]
    in
    let body =
      Yojson.Safe.to_string
        (`Assoc [ "name", `String "observer"; "permissions", permissions; "scope", scope ])
    in
    let id = created (Ps.create t.routes (request admin) ~body) in
    let saved = List.assoc id (listed (Ps.list t.routes (read admin))) in
    Alcotest.check json_testable "only read permission"
      (`List [ `String "CanReadState" ]) (List.assoc "permissions" saved);
    Alcotest.check json_testable "only read effect on the requested runtime"
      (`Assoc
         [ "runtimes", `List [ `String "rt-1" ]
         ; "allowed_effects", `List [ `String "read_state" ]
         ])
      (List.assoc "scope" saved))
;;

let every_name_the_list_offers_can_be_saved () =
  with_installation (fun t ->
    let admin = Some t.admin in
    let answer = Ps.list t.routes (read admin) in
    let offered key =
      match member key answer with
      | Some (`List (_ :: _ as names)) -> names
      | Some _ | None -> Alcotest.failf "no %s in %S" key answer.body
    in
    let permissions = offered "member_permissions" in
    let effects = offered "effects" in
    Alcotest.(check bool)
      "a permission only an Admin holds is not offered"
      false
      (List.mem (`String (Masc_domain.permission_to_string Masc_domain.CanAdmin)) permissions);
    let scope = `Assoc [ "runtimes", `String "all"; "allowed_effects", `List effects ] in
    let body =
      Yojson.Safe.to_string
        (`Assoc
            [ "name", `String "everything"; "permissions", `List permissions; "scope", scope ])
    in
    let id = created (Ps.create t.routes (request admin) ~body) in
    match List.assoc_opt id (listed (Ps.list t.routes (read admin))) with
    | None -> Alcotest.fail "created set not listed"
    | Some fields ->
      Alcotest.(check (option json_testable))
        "every offered permission is kept"
        (Some (`List permissions))
        (List.assoc_opt "permissions" fields);
      Alcotest.(check (option json_testable))
        "every offered effect is kept"
        (Some scope)
        (List.assoc_opt "scope" fields))
;;

let () =
  Alcotest.run
    "login_permission_set_routes"
    [ ( "permission_sets"
      , [ Alcotest.test_case
            "an Admin creates, lists, revises, and deletes"
            `Quick
            an_admin_creates_lists_revises_and_deletes
        ; Alcotest.test_case
            "a revision that was given up is shown and made again"
            `Quick
            a_revision_that_was_given_up_is_shown_and_made_again
        ; Alcotest.test_case
            "the preset creates a read-only set on the chosen runtime"
            `Quick
            the_preset_creates_a_read_only_set
        ; Alcotest.test_case
            "every name the list offers can be saved"
            `Quick
            every_name_the_list_offers_can_be_saved
        ; Alcotest.test_case
            "an Admin attaches, detaches, and respects holders and roles"
            `Quick
            an_admin_attaches_detaches_and_respects_holders_and_roles
        ; Alcotest.test_case
            "another set replaces the one a Member holds"
            `Quick
            another_set_replaces_the_one_a_member_holds
        ; Alcotest.test_case
            "a set stays while somebody can join with it"
            `Quick
            a_set_stays_while_somebody_can_join_with_it
        ; Alcotest.test_case
            "non-Admins and bad requests are refused"
            `Quick
            non_admins_and_bad_requests_are_refused
        ] )
    ]
;;
