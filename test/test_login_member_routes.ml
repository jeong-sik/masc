(* The member routes against the writer zone on real files: the first Admin
   joins through an invitation and holds a browser session, others join
   through the allowlist and an Admin invitation, and the Admin lists them and
   reads what each holds as a browser would. Each case bootstraps a fresh
   installation in a temporary directory. No network: the routes reach no
   provider. *)

open Authz_types
open Authz_records
module A = Login_allowlist_routes
module B = Authz_bootstrap
module Bs = Authz_browser_session
module C = Login_change_routes
module E = Authz_invite_event
module F = Masc_test_rbac_fixture
module M = Login_member_routes
module Q = Authz_browser_request
module R = Login_routes
module Z = Authz_zone

let start_ms = 1_700_000_000_000
let an_hour_ms = 3_600_000
let admin_token = String.make 64 'a'
let second_admin_token = String.make 64 'b'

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
  }

let fresh = ref 0

let draw () =
  incr fresh;
  Printf.sprintf "%064x" !fresh
;;

let google sub = get_ok (Authz_external_identity.google ~sub)
let github user_id = get_ok (Authz_external_identity.github ~user_id)

let sign_in ?(draw = draw) zone ?invite identity =
  Authz_login.sign_in zone ~now_ms:(fun () -> start_ms) ~draw ~identity ~invite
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

(* An Admin invitation that lasts an hour. The local operator issues the first
   Admin's. *)
let admin_invitation ?(author = Author.Local_operator) zone ~invite_id ~token =
  match
    Z.commit
      zone
      { Z.author
      ; kind = Authz_record.Kind.Invite
      ; body =
          get_ok
            (E.to_body
               (E.Issued
                  { invite_id = get_ok (Invite_id.of_string invite_id)
                  ; token_digest = E.Token_digest.of_token token
                  ; expires_at_ms = start_ms + an_hour_ms
                  ; role = E.Admin
                  }))
      }
  with
  | Ok (_ : Z.committed) -> ()
  | Error error -> Alcotest.failf "invitation refused: %s" (Z.error_detail error)
;;

let with_installation ?(changes = None) f =
  Eio_main.run (fun _env ->
    let root = Filename.temp_dir "login-member-routes-" "" in
    Fun.protect
      ~finally:(fun () -> Fs_compat.remove_tree root)
      (fun () ->
        let base = Filename.concat root "base" in
        Unix.mkdir base 0o700;
        let store = Filename.concat (Filename.concat root "store") "external.jsonl" in
        let now_ms () = start_ms in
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
        match Z.open_at_start ~changes ~now_ms ~log_path ~store_path:store with
        | Error error -> Alcotest.failf "zone not opened: %s" (Z.open_error_to_string error)
        | Ok zone ->
          admin_invitation zone ~invite_id:"invite-admin" ~token:admin_token;
          let admin_id =
            match sign_in zone ~invite:(E.Token_digest.of_token admin_token) (google "111") with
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
            ; now = (fun () -> instant_of start_ms)
            ; draw
            }
          in
          f { routes; zone; admin; admin_id; log_path; store_path = store }))
;;

let request ?(origin = Q.Same_origin) cookie =
  { Q.method_ = Q.Unsafe
  ; session_cookie =
      (match cookie with
       | None -> Q.No_cookie
       | Some cookie -> Q.One_cookie (Bs.Cookie.to_value cookie))
  ; bearer = false
  ; query_credential = false
  ; origin
  ; csrf = Option.map Bs.csrf_token cookie
  }
;;

(* A read as a browser sends it: a GET with no CSRF token. *)
let read ?(origin = Q.Same_origin) cookie =
  { (request ~origin cookie) with Q.method_ = Q.Safe; csrf = None }
;;

let code (answer : R.answer) = R.status_code answer.status

let member name (answer : R.answer) =
  match Yojson.Safe.from_string answer.body with
  | `Assoc fields -> List.assoc_opt name fields
  | _ -> Alcotest.failf "the answer %S is not a JSON object" answer.body
;;

(* A Member who joins through an allowlist entry that the Admin registers. *)
let a_member_joins ?draw t user_id =
  let registered =
    A.register t.routes (request (Some t.admin)) ~body:(Printf.sprintf {|{"provider":"github","user_id":%d}|} user_id)
  in
  Alcotest.(check int) ("registered: " ^ registered.R.body) 200 (code registered);
  match sign_in ?draw t.zone (github user_id) with
  | Ok (Authz_login.Admitted { user_id; _ }) -> user_id
  | Ok (Authz_login.Signed_in _) | Error _ -> Alcotest.fail "the registered identity did not join"
;;

let principal_event zone ~admin event =
  Z.commit
    zone
    { Z.author = Author.Authenticated (Principal.Human admin)
    ; kind = Authz_record.Kind.Principal
    ; body = get_ok (Authz_principal_event.to_body event)
    }
;;

let disable zone ~admin user_id = principal_event zone ~admin (Authz_principal_event.Disabled { user_id })

let delete zone ~admin user_id identity =
  principal_event zone ~admin (Authz_principal_event.Deleted { user_id; identity })
;;

(* The members of a 200 list, each by its user id. *)
let listed (answer : R.answer) =
  Alcotest.(check int) ("listed: " ^ answer.body) 200 (code answer);
  Alcotest.(check (list string))
    "not cached"
    [ "no-store" ]
    (List.assoc_opt "cache-control" answer.headers |> Option.to_list);
  match member "members" answer with
  | Some (`List members) ->
    List.map
      (function
        | `Assoc fields ->
          (match List.assoc_opt "user_id" fields with
           | Some (`String id) -> id, fields
           | _ -> Alcotest.failf "a member with no id in %S" answer.body)
        | _ -> Alcotest.failf "a member that is not an object in %S" answer.body)
      members
  | _ -> Alcotest.failf "no members in %S" answer.body
;;

(* Values are compared as JSON, so a member of another type fails. *)
let json = Alcotest.testable Yojson.Safe.pp Yojson.Safe.equal
let field name fields = List.assoc_opt name fields
let text value = Some (`String value)
let labels values = Some (`List (List.map (fun value -> `String value) values))

let skip_for_superuser () = if Unix.geteuid () = 0 then Alcotest.skip ()

(* The record of [commit] cannot be appended: the log is read-only while the zone
   writes it, so the external store keeps an intent that no record follows. *)
let not_recorded ~log_path label commit =
  Unix.chmod log_path 0o400;
  Fun.protect
    ~finally:(fun () -> Unix.chmod log_path 0o600)
    (fun () ->
      match commit () with
      | Ok (_ : Z.committed) -> Alcotest.failf "%s: the read-only log took the record" label
      | Error (_ : Z.error) -> ())
;;

(* The next start, which reads a given-up intent and holds its subject (design 8.3). *)
let reopened ~log_path ~store_path =
  match Z.open_at_start ~changes:None ~now_ms:(fun () -> start_ms) ~log_path ~store_path with
  | Ok zone -> zone
  | Error error -> Alcotest.failf "zone not reopened: %s" (Z.open_error_to_string error)
;;

(* ---- the cases ---- *)

(* The two who join after the first Admin draw their ids counting down, so the
   order of the ids is not the order they joined in. *)
let an_admin_lists_every_member () =
  with_installation (fun t ->
    let admin = Some t.admin in
    let countdown = ref 0x1000 in
    let down () =
      decr countdown;
      Printf.sprintf "%064x" !countdown
    in
    let disabled = a_member_joins ~draw:down t 7 in
    let registration_id =
      match member "registrations" (A.list t.routes (read admin)) with
      | Some (`List [ `Assoc entry ]) -> Option.value ~default:`Null (field "registration_id" entry)
      | _ -> Alcotest.fail "the allowlist does not have the one entry"
    in
    admin_invitation
      t.zone
      ~author:(Author.Authenticated (Principal.Human t.admin_id))
      ~invite_id:"invite-second"
      ~token:second_admin_token;
    let second_admin =
      match sign_in ~draw:down t.zone ~invite:(E.Token_digest.of_token second_admin_token) (google "222") with
      | Ok (Authz_login.Admitted { user_id; _ }) -> user_id
      | Ok (Authz_login.Signed_in _) | Error _ -> Alcotest.fail "the second Admin did not join"
    in
    (match disable t.zone ~admin:t.admin_id disabled with
     | Ok (_ : Z.committed) -> ()
     | Error error -> Alcotest.failf "the disable was refused: %s" (Z.error_detail error));
    let members = listed (M.list t.routes (read admin)) in
    let invitation id = `Assoc [ "kind", `String "invitation"; "invite_id", `String id ] in
    let the_first_admin = `String (User_id.to_string t.admin_id) in
    let expect label id ~identity ~role ~status ~through ~let_in_by =
      match List.assoc_opt (User_id.to_string id) members with
      | None -> Alcotest.failf "%s: not listed" label
      | Some fields ->
        Alcotest.(check (option json))
          (label ^ ": identity")
          (Some (Yojson.Safe.from_string identity))
          (field "identity" fields);
        Alcotest.(check (option json)) (label ^ ": role") (text role) (field "role" fields);
        Alcotest.(check (option json)) (label ^ ": status") (text status) (field "status" fields);
        Alcotest.(check (option json)) (label ^ ": not held") (labels []) (field "held" fields);
        Alcotest.(check (option json))
          (label ^ ": joined at")
          (Some (`Int start_ms))
          (field "joined_at_ms" fields);
        Alcotest.(check (option json))
          (label ^ ": joined through")
          (Some through)
          (field "joined_through" fields);
        Alcotest.(check (option json)) (label ^ ": let in by") (Some let_in_by) (field "let_in_by" fields);
        Alcotest.(check (list string))
          (label ^ ": the members")
          [ "user_id"
          ; "identity"
          ; "role"
          ; "status"
          ; "held"
          ; "joined_at_ms"
          ; "joined_through"
          ; "let_in_by"
          ; "last_used_at_ms"
          ]
          (List.map fst fields)
    in
    Alcotest.(check (list string))
      "in the order of the ids"
      (List.map User_id.to_string [ t.admin_id; second_admin; disabled ])
      (List.map fst members);
    expect
      "the first Admin"
      t.admin_id
      ~identity:{|{"provider":"google","sub":"111"}|}
      ~role:"admin"
      ~status:"active"
      ~through:(invitation "invite-admin")
      ~let_in_by:`Null;
    expect
      "the second Admin"
      second_admin
      ~identity:{|{"provider":"google","sub":"222"}|}
      ~role:"admin"
      ~status:"active"
      ~through:(invitation "invite-second")
      ~let_in_by:the_first_admin;
    expect
      "the disabled Member"
      disabled
      ~identity:{|{"provider":"github","user_id":7}|}
      ~role:"member"
      ~status:"disabled"
      ~through:(`Assoc [ "kind", `String "allowlist"; "registration_id", registration_id ])
      ~let_in_by:the_first_admin;
    (match disable t.zone ~admin:t.admin_id second_admin with
     | Ok (_ : Z.committed) -> ()
     | Error error -> Alcotest.failf "the second Admin was not disabled: %s" (Z.error_detail error));
    let members = listed (M.list t.routes (read admin)) in
    Alcotest.(check (option json))
      "a disabled Admin keeps the role"
      (text "admin")
      (Option.bind (List.assoc_opt (User_id.to_string second_admin) members) (field "role"));
    Alcotest.(check (option json))
      "and is disabled"
      (text "disabled")
      (Option.bind (List.assoc_opt (User_id.to_string second_admin) members) (field "status")))
;;

(* The latest of what the person signs in with, whichever it was. A person whose
   use nobody recorded has none, and does not get somebody else's. *)
let the_last_use_is_the_newest () =
  with_installation (fun t ->
    let member_id = a_member_joins t 7 in
    let a_session () = Authz_credential_use.Session (Bs.Cookie.session_id (session_for t.zone member_id)) in
    let earlier = a_session () in
    let later = a_session () in
    let pat =
      match
        Authz_pat.issue
          t.zone
          ~user_id:member_id
          ~draw
          ~scope:Authorization_scope.all
          ~expires_at_ms:None
      with
      | Ok token -> Authz_credential_use.Pat (Authz_credential_token.Pat.id token)
      | Error error -> Alcotest.failf "no PAT: %s" (Authz_write.error_to_string error)
    in
    let uses = Z.uses t.zone in
    Authz_credential_use.start uses ~now_ms:start_ms;
    let used credential at_ms =
      Authz_credential_use.note uses credential { Authz_credential_use.at_ms; client = None }
    in
    let answer () = M.list t.routes (read (Some t.admin)) in
    let check_last label expected user_id =
      Alcotest.(check (option json))
        label
        (Some expected)
        (Option.bind
           (List.assoc_opt (User_id.to_string user_id) (listed (answer ())))
           (field "last_used_at_ms"))
    in
    check_last "no use is known" `Null member_id;
    used earlier (start_ms + 1);
    used pat (start_ms + 2);
    used later (start_ms + 3);
    check_last "a session was last" (`Int (start_ms + 3)) member_id;
    used pat (start_ms + 4);
    check_last "a PAT was last" (`Int (start_ms + 4)) member_id;
    check_last "the Admin used nothing" `Null t.admin_id;
    Alcotest.(check (option json))
      "since when uses are recorded"
      (Some (`Int start_ms))
      (member "recorded_since_ms" (answer ())))
;;

let a_member_does_not_list_members () =
  with_installation (fun t ->
    let a_member = session_for t.zone (a_member_joins t 7) in
    let answer = M.list t.routes (read (Some a_member)) in
    Alcotest.(check int) "a Member lists" 403 (code answer);
    Alcotest.(check bool) "no members" true (Option.is_none (member "members" answer));
    Alcotest.(check int) "no session" 401 (code (M.list t.routes (read None)));
    Alcotest.(check int) "another origin" 403 (code (M.list t.routes (read ~origin:Q.Other_origin (Some t.admin))));
    Alcotest.(check int) "a navigation" 200 (code (M.list t.routes (read ~origin:Q.No_origin (Some t.admin)))))
;;

(* The next start holds a principal whose reduction was not recorded, and who is
   still in the state as before. A disable,
   the disable made again, and then a deletion of the same Member are held
   so, one after the other. The list names each change once; a disable made
   again closes the holds of its own change only, and the deletion made again
   takes the Member off the list. *)
let a_held_member_is_marked () =
  skip_for_superuser ();
  with_installation (fun t ->
    let held = a_member_joins t 7 in
    let reopen () = reopened ~log_path:t.log_path ~store_path:t.store_path in
    let not_recorded = not_recorded ~log_path:t.log_path in
    not_recorded "the disable" (fun () -> disable t.zone ~admin:t.admin_id held);
    let zone = reopen () in
    not_recorded "the disable made again" (fun () -> disable zone ~admin:t.admin_id held);
    let zone = reopen () in
    not_recorded "the deletion" (fun () -> delete zone ~admin:t.admin_id held (github 7));
    let zone = reopen () in
    let routes = { t.routes with R.zone } in
    let fields_of id =
      List.assoc_opt (User_id.to_string id) (listed (M.list routes (read (Some t.admin))))
    in
    let fields () =
      match fields_of held with
      | Some fields -> fields
      | None -> Alcotest.fail "the held Member is not listed"
    in
    let before = fields () in
    Alcotest.(check (option json)) "still active in the state" (text "active") (field "status" before);
    Alcotest.(check (option json)) "each held change once" (labels [ "delete"; "disable" ]) (field "held" before);
    Alcotest.(check (option json))
      "the Admin is not held"
      (labels [])
      (Option.bind (fields_of t.admin_id) (field "held"));
    (match disable zone ~admin:t.admin_id held with
     | Ok (_ : Z.committed) -> ()
     | Error error -> Alcotest.failf "the disable made again was refused: %s" (Z.error_detail error));
    let after = fields () in
    Alcotest.(check (option json)) "disabled" (text "disabled") (field "status" after);
    Alcotest.(check (option json)) "the deletion is still held" (labels [ "delete" ]) (field "held" after);
    (match delete zone ~admin:t.admin_id held (github 7) with
     | Ok (_ : Z.committed) -> ()
     | Error error -> Alcotest.failf "the deletion made again was refused: %s" (Z.error_detail error));
    Alcotest.(check bool) "a deleted Member is not listed" true (Option.is_none (fields_of held)))
;;

let an_admin_disables_and_enables_a_member () =
  with_installation (fun t ->
    let member_id = a_member_joins t 42 in
    let member_cookie = session_for t.zone member_id in
    let member_str = User_id.to_string member_id in
    let admin_str = User_id.to_string t.admin_id in
    (* Non-admin 403 oracle symmetry on disable & enable: existing, missing, and invalid targets *)
    List.iter
      (fun (label, target) ->
        Alcotest.(check int)
          ("a Member cannot disable " ^ label)
          403
          (code (M.disable t.routes (request (Some member_cookie)) ~user_id:target));
        Alcotest.(check int)
          ("a Member cannot enable " ^ label)
          403
          (code (M.enable t.routes (request (Some member_cookie)) ~user_id:target)))
      [ "existing member", member_str; "missing user", "missing-user"; "invalid empty id", "" ];
    (* Missing auth, CSRF, and cross-origin checks *)
    Alcotest.(check int)
      "unauthenticated cannot disable"
      401
      (code (M.disable t.routes (request None) ~user_id:member_str));
    Alcotest.(check int)
      "missing CSRF cannot disable"
      403
      (code (M.disable t.routes { (request (Some t.admin)) with Q.csrf = None } ~user_id:member_str));
    Alcotest.(check int)
      "other origin cannot disable"
      403
      (code (M.disable t.routes (request ~origin:Q.Other_origin (Some t.admin)) ~user_id:member_str));
    (* Invalid / missing target checks *)
    Alcotest.(check int)
      "invalid user_id is 400"
      400
      (code (M.disable t.routes (request (Some t.admin)) ~user_id:""));
    Alcotest.(check int)
      "missing user_id is 404"
      404
      (code (M.disable t.routes (request (Some t.admin)) ~user_id:"missing-user"));
    (* Last-admin protection *)
    Alcotest.(check int)
      "disabling the only active Admin is 409"
      409
      (code (M.disable t.routes (request (Some t.admin)) ~user_id:admin_str));
    (* Disable then double-disable *)
    let disabled = M.disable t.routes (request (Some t.admin)) ~user_id:member_str in
    Alcotest.(check int) ("disable member: " ^ disabled.R.body) 200 (code disabled);
    Alcotest.(check (option json)) "disabled status" (text "disabled") (member "status" disabled);
    Alcotest.(check int)
      "disabling an already disabled member is 409"
      409
      (code (M.disable t.routes (request (Some t.admin)) ~user_id:member_str));
    (* Enable then double-enable *)
    let enabled = M.enable t.routes (request (Some t.admin)) ~user_id:member_str in
    Alcotest.(check int) ("enable member: " ^ enabled.R.body) 200 (code enabled);
    Alcotest.(check (option json)) "active status" (text "active") (member "status" enabled);
    Alcotest.(check int)
      "enabling an already active member is 409"
      409
      (code (M.enable t.routes (request (Some t.admin)) ~user_id:member_str)))
;;

let an_admin_revokes_admin_with_strict_cause () =
  with_installation (fun t ->
    let member_id = a_member_joins t 55 in
    let member_cookie = session_for t.zone member_id in
    admin_invitation t.zone ~invite_id:"invite-second-revoke" ~token:second_admin_token;
    let second_admin =
      match
        sign_in t.zone ~invite:(E.Token_digest.of_token second_admin_token) (google "222-revoke")
      with
      | Ok (Authz_login.Admitted { user_id; _ }) -> user_id
      | Ok (Authz_login.Signed_in _) | Error _ -> Alcotest.fail "the second Admin did not join"
    in
    let second_str = User_id.to_string second_admin in
    (* Strict closed-sum cause parsing: unknown / missing / extra / malformed -> 400 *)
    List.iter
      (fun (label, body) ->
        Alcotest.(check int)
          label
          400
          (code (M.revoke_admin t.routes (request (Some t.admin)) ~user_id:second_str ~body)))
      [ "unknown cause", {|{"cause":"routine"}|}
      ; "empty cause", {|{"cause":""}|}
      ; "missing cause", {|{}|}
      ; "extra member", {|{"cause":"operational","extra":true}|}
      ; "not JSON", "cause=operational"
      ];
    (* Non-admin 403 oracle symmetry on revoke_admin: existing, missing, invalid id, and invalid body *)
    List.iter
      (fun (label, target, body) ->
        Alcotest.(check int)
          ("a Member cannot revoke Admin (" ^ label ^ ")")
          403
          (code (M.revoke_admin t.routes (request (Some member_cookie)) ~user_id:target ~body)))
      [ "existing admin", second_str, {|{"cause":"operational"}|}
      ; "missing user", "missing-user", {|{"cause":"operational"}|}
      ; "invalid empty id", "", {|{"cause":"operational"}|}
      ; "invalid cause body", second_str, {|{"cause":"bad"}|}
      ];
    (* Revoking a non-admin member -> 409 *)
    Alcotest.(check int)
      "revoking a non-Admin is 409"
      409
      (code
         (M.revoke_admin
            t.routes
            (request (Some t.admin))
            ~user_id:(User_id.to_string member_id)
            ~body:{|{"cause":"operational"}|}));
    (* Valid revocation succeeds *)
    let revoked =
      M.revoke_admin
        t.routes
        (request (Some t.admin))
        ~user_id:second_str
        ~body:{|{"cause":"security_incident"}|}
    in
    Alcotest.(check int) ("revoke second Admin: " ^ revoked.R.body) 200 (code revoked);
    Alcotest.(check (option json)) "demoted role" (text "member") (member "role" revoked);
    Alcotest.(check (option json))
      "recorded cause"
      (text "security_incident")
      (member "cause" revoked);
    (* Last active Admin cannot be revoked *)
    Alcotest.(check int)
      "revoking the last active Admin is 409"
      409
      (code
         (M.revoke_admin
            t.routes
            (request (Some t.admin))
            ~user_id:(User_id.to_string t.admin_id)
            ~body:{|{"cause":"operational"}|})))
;;

(* A Member that an Admin gives the assignment acts as an Admin at once: the
   list reads the role from the log on each request. *)
let an_admin_makes_a_member_an_admin () =
  with_installation (fun t ->
    let member_id = a_member_joins t 88 in
    let member_cookie = session_for t.zone member_id in
    let member_str = User_id.to_string member_id in
    let grant cookie user_id = M.grant_admin t.routes (request cookie) ~user_id in
    Alcotest.(check int) "a Member cannot grant" 403 (code (grant (Some member_cookie) member_str));
    Alcotest.(check int)
      "a Member gets 403 on a missing id"
      403
      (code (grant (Some member_cookie) "missing-user"));
    Alcotest.(check int) "no session" 401 (code (grant None member_str));
    Alcotest.(check int)
      "missing CSRF gets 403"
      403
      (code (M.grant_admin t.routes { (request (Some t.admin)) with Q.csrf = None } ~user_id:member_str));
    Alcotest.(check int) "an empty id is 400" 400 (code (grant (Some t.admin) ""));
    Alcotest.(check int) "a missing user is 404" 404 (code (grant (Some t.admin) "missing-user"));
    Alcotest.(check int)
      "an Admin already is 409"
      409
      (code (grant (Some t.admin) (User_id.to_string t.admin_id)));
    Alcotest.(check int) "the Member does not list yet" 403 (code (M.list t.routes (read (Some member_cookie))));
    let granted = grant (Some t.admin) member_str in
    Alcotest.(check int) ("grant: " ^ granted.R.body) 200 (code granted);
    Alcotest.(check (option json)) "the role" (text "admin") (member "role" granted);
    Alcotest.(check int) "twice is 409" 409 (code (grant (Some t.admin) member_str));
    Alcotest.(check int)
      "the new Admin lists the members"
      200
      (code (M.list t.routes (read (Some member_cookie))));
    (* The first Admin is no longer the last: the new one revokes it. *)
    Alcotest.(check int)
      "the new Admin revokes the first"
      200
      (code
         (M.revoke_admin
            t.routes
            (request (Some member_cookie))
            ~user_id:(User_id.to_string t.admin_id)
            ~body:{|{"cause":"operational"}|})))
;;

let an_admin_deletes_a_member_and_protects_last_admin () =
  with_installation (fun t ->
    let member_id = a_member_joins t 77 in
    let member_cookie = session_for t.zone member_id in
    let member_str = User_id.to_string member_id in
    (* Non-admin gets 403 even for a missing user id (no existence oracle) *)
    Alcotest.(check int)
      "a Member gets 403 on missing id"
      403
      (code (M.delete t.routes (request (Some member_cookie)) ~user_id:"missing-user"));
    Alcotest.(check int)
      "unauthenticated gets 401"
      401
      (code (M.delete t.routes (request None) ~user_id:member_str));
    Alcotest.(check int)
      "missing CSRF gets 403"
      403
      (code (M.delete t.routes { (request (Some t.admin)) with Q.csrf = None } ~user_id:member_str));
    (* Last-admin protection *)
    Alcotest.(check int)
      "deleting the last active Admin is 409"
      409
      (code (M.delete t.routes (request (Some t.admin)) ~user_id:(User_id.to_string t.admin_id)));
    (* Missing user -> 404 *)
    Alcotest.(check int)
      "deleting a missing user is 404"
      404
      (code (M.delete t.routes (request (Some t.admin)) ~user_id:"missing-user"));
    (* Delete member -> 204 and removed from list *)
    let deleted = M.delete t.routes (request (Some t.admin)) ~user_id:member_str in
    Alcotest.(check int) "delete member is 204" 204 (code deleted);
    Alcotest.(check string) "204 body is empty" "" deleted.R.body;
    let remaining = listed (M.list t.routes (read (Some t.admin))) in
    Alcotest.(check bool)
      "deleted member is gone from list"
      true
      (Option.is_none (List.assoc_opt member_str remaining));
    Alcotest.(check int)
      "deleting the same member again is 404"
      404
      (code (M.delete t.routes (request (Some t.admin)) ~user_id:member_str)))
;;

(* ---- what one person holds ---- *)

let no_patches (_ : User_id.t) = Some []

(* What [cookie], an Admin's, reads of a person. *)
let access_through ?tool routes cookie user_id =
  let answer =
    M.access routes (read (Some cookie)) ~patches:no_patches ~user_id:(User_id.to_string user_id) ~tool
  in
  Alcotest.(check int) ("access: " ^ answer.R.body) 200 (code answer);
  answer
;;

let access_of ?(now_ms = start_ms) t user_id =
  access_through { t.routes with R.now = (fun () -> instant_of now_ms) } t.admin user_id
;;

(* A Runtime of [owner], on an account of its own. *)
let a_runtime t ~owner name =
  let provider_account_id = get_ok (Provider_account_id.of_string ("account-" ^ name)) in
  let runtime_id = get_ok (Runtime_id.of_string name) in
  (match
     Authz_provider_account.link
       t.zone
       ~user_id:owner
       ~provider_account_id
       ~integration_id:(get_ok (Integration_id.of_string "an-integration"))
   with
   | Ok () -> ()
   | Error error -> Alcotest.failf "no account: %s" (Authz_provider_account.error_to_string error));
  match
    Authz_runtime.make
      t.zone
      ~user_id:owner
      ~provider_account_id
      ~runtime_id
      ~asked:{ Authz_runtime_event.model = "a-model"; effort = None; thinking = None }
      ~self_effects:(Effect.Set.of_list [ Effect.Invoke_model; Effect.Use_tool ])
      ~draw
  with
  | Ok (_ : Grant_id.t) -> runtime_id
  | Error error -> Alcotest.failf "no Runtime: %s" (Authz_write.error_detail error)
;;

let lend t ~lender ~borrower ~expires_at_ms runtime_id =
  match
    Authz_runtime_grant.issue
      t.zone
      ~user_id:lender
      ~runtime_id
      ~grantee:borrower
      ~allowed_effects:(Effect.Set.singleton Effect.Invoke_model)
      ~expires_at_ms
      ~draw
  with
  | Ok grant_id -> grant_id
  | Error error -> Alcotest.failf "no loan: %s" (Authz_write.error_detail error)
;;

let committed label = function
  | Ok (_ : Z.committed) -> ()
  | Error error -> Alcotest.failf "%s: %s" label (Z.error_detail error)
;;

(* A loan is in the answer about the one who lends and in the answer about the one
   who borrows, and leaves both when it ends. A lender who is stopped lends
   nothing meanwhile. *)
let a_loan_is_in_both_answers () =
  with_installation (fun t ->
    let lender = a_member_joins t 7 in
    let borrower = a_member_joins t 8 in
    let runtime_id = a_runtime t ~owner:lender "lent" in
    let expires_at_ms = start_ms + an_hour_ms in
    let grant_id = lend t ~lender ~borrower ~expires_at_ms:(Some expires_at_ms) runtime_id in
    let lent_to ?now_ms () =
      match member "runtimes" (access_of ?now_ms t lender) with
      | Some (`List [ `Assoc runtime ]) -> field "lent_to" runtime
      | _ -> Alcotest.fail "the lender does not have the one Runtime"
    in
    let borrowed ?now_ms () = member "borrowed_runtimes" (access_of ?now_ms t borrower) in
    let check_rows label rows shown = Alcotest.(check (option json)) label (Some (`List rows)) shown in
    let what_is_lent =
      [ "effects", `List [ `String (Effect.to_string Effect.Invoke_model) ]
      ; "expires_at_ms", `Int expires_at_ms
      ]
    in
    check_rows
      "the lender sees whom"
      [ `Assoc
          ([ "grant_id", `String (Grant_id.to_string grant_id)
           ; "user_id", `String (User_id.to_string borrower)
           ]
           @ what_is_lent)
      ]
      (lent_to ());
    check_rows
      "the borrower sees whose"
      [ `Assoc
          ([ "runtime_id", `String (Runtime_id.to_string runtime_id)
           ; "lender", `String (User_id.to_string lender)
           ]
           @ what_is_lent)
      ]
      (borrowed ());
    check_rows "its time is over, for the lender" [] (lent_to ~now_ms:expires_at_ms ());
    check_rows "its time is over, for the borrower" [] (borrowed ~now_ms:expires_at_ms ());
    committed "the lender is disabled" (disable t.zone ~admin:t.admin_id lender);
    check_rows "the lender is stopped" [] (borrowed ());
    committed
      "the lender is enabled"
      (principal_event t.zone ~admin:t.admin_id (Authz_principal_event.Enabled { user_id = lender }));
    (match Authz_runtime_grant.revoke t.zone ~user_id:lender ~grant_id with
     | Ok () -> ()
     | Error error -> Alcotest.failf "the loan was not revoked: %s" (Authz_write.error_detail error));
    check_rows "it was revoked, for the lender" [] (lent_to ());
    check_rows "it was revoked, for the borrower" [] (borrowed ()))
;;

(* A permission set cuts what the person can spend, and not what is theirs: a
   Runtime that it leaves out stays in the answer, without an effect and with the
   reason. *)
let a_permission_set_cuts_what_a_runtime_gives () =
  with_installation (fun t ->
    let member_id = a_member_joins t 7 in
    let user_id = User_id.to_string member_id in
    let (_ : Runtime_id.t) = a_runtime t ~owner:member_id "left-in" in
    let (_ : Runtime_id.t) = a_runtime t ~owner:member_id "left-out" in
    let (_ : Grant_id.t) =
      lend
        t
        ~lender:t.admin_id
        ~borrower:member_id
        ~expires_at_ms:None
        (a_runtime t ~owner:t.admin_id "borrowed")
    in
    let shown () =
      let answer = access_of t member_id in
      List.concat_map
        (fun name ->
          match member name answer with
          | Some (`List rows) ->
            List.map
              (function
                | `Assoc fields ->
                  List.map
                    (fun name -> field name fields)
                    [ "runtime_id"; "effects"; "outside_permission_set" ]
                | _ -> Alcotest.failf "a Runtime that is not an object in %S" answer.R.body)
              rows
          | _ -> Alcotest.failf "no %s in %S" name answer.R.body)
        [ "runtimes"; "borrowed_runtimes" ]
    in
    let check_runtimes = Alcotest.(check (list (list (option json)))) in
    let gives runtime_id effects = [ text runtime_id; labels (List.map Effect.to_string effects); None ] in
    let left_out runtime_id = [ text runtime_id; labels []; Some (`Bool true) ] in
    check_runtimes
      "without a set"
      [ gives "left-in" [ Effect.Invoke_model; Effect.Use_tool ]
      ; gives "left-out" [ Effect.Invoke_model; Effect.Use_tool ]
      ; gives "borrowed" [ Effect.Invoke_model ]
      ]
      (shown ());
    let created =
      Login_permission_set_routes.create
        t.routes
        (request (Some t.admin))
        ~body:
          {|{"name":"one model","permissions":["CanReadState"],"scope":{"runtimes":["left-in"],"allowed_effects":["invoke_model"]}}|}
    in
    let set =
      match member "permission_set_id" created with
      | Some (`String id) -> id
      | _ -> Alcotest.failf "no permission set in %S" created.R.body
    in
    let attached =
      Login_permission_set_routes.attach_member
        t.routes
        (request (Some t.admin))
        ~user_id
        ~body:(Printf.sprintf {|{"permission_set_id":%S}|} set)
    in
    Alcotest.(check int) ("attached: " ^ attached.R.body) 204 (code attached);
    check_runtimes
      "under the set"
      [ gives "left-in" [ Effect.Invoke_model ]; left_out "left-out"; left_out "borrowed" ]
      (shown ()))
;;

(* A key stays on the server until its removal went through, and so long the answer
   has the account, with how far the removal got. *)
let an_account_is_shown_until_it_is_gone () =
  with_installation (fun t ->
    let owner = a_member_joins t 7 in
    let provider_account_id = get_ok (Provider_account_id.of_string "account-1") in
    (match
       Authz_provider_account.link_key
         t.zone
         ~user_id:owner
         ~provider_account_id
         ~integration_id:(get_ok (Integration_id.of_string "an-integration"))
     with
     | Ok () -> ()
     | Error error -> Alcotest.failf "no account: %s" (Authz_provider_account.error_to_string error));
    let check_accounts label rows =
      Alcotest.(check (option json))
        label
        (Some (`List rows))
        (member "provider_accounts" (access_of t owner))
    in
    let with_removal removal =
      [ `Assoc
          [ "provider_account_id", `String "account-1"
          ; "kind", `String "key"
          ; "integration_id", `String "an-integration"
          ; "removal", removal
          ]
      ]
    in
    let written label = function
      | Ok () -> ()
      | Error error -> Alcotest.failf "%s: %s" label (Authz_purge.error_detail error)
    in
    let account = { Authz_purge_event.owner; provider_account_id } in
    let removes () =
      written
        "the removal starts"
        (Authz_purge.start t.zone ~user_id:owner (Authz_purge_event.Provider_account account))
    in
    check_accounts "nobody removes it" (with_removal `Null);
    removes ();
    check_accounts "its removal began" (with_removal (`String "begun"));
    written
      "the key is not removed"
      (Authz_purge.failed
         t.zone
         (Authz_purge_event.Account_not_purged
            { account; failed_stage = Authz_purge_event.Key_not_removed }));
    check_accounts "the key is still there" (with_removal (`String "key_not_removed"));
    removes ();
    written
      "the key is gone"
      (Authz_purge.purged t.zone (Authz_purge_event.Account_purged { account }));
    check_accounts "nothing of it is left" [])
;;

(* How many ways in a person wrote that still let somebody in: what the lists of the
   invitations and the entries call open. *)
let the_ways_in_a_person_wrote_are_counted_while_they_are_open () =
  with_installation (fun t ->
    let admin = Some t.admin in
    admin_invitation
      t.zone
      ~author:(Author.Authenticated (Principal.Human t.admin_id))
      ~invite_id:"invite-of-the-admin"
      ~token:second_admin_token;
    admin_invitation t.zone ~invite_id:"invite-of-the-operator" ~token:(String.make 64 'c');
    let (_ : User_id.t) = a_member_joins t 7 in
    let registered = A.register t.routes (request admin) ~body:{|{"provider":"github","user_id":8}|} in
    let registration_id =
      match member "registration_id" registered with
      | Some (`String id) -> id
      | _ -> Alcotest.failf "no entry in %S" registered.R.body
    in
    let check_open ?now_ms label ~invitations ~registrations =
      let answer = access_of ?now_ms t t.admin_id in
      Alcotest.(check (list (option json)))
        label
        [ Some (`Int invitations); Some (`Int registrations) ]
        [ member "open_invitations" answer; member "open_registrations" answer ]
    in
    check_open "theirs, and none that was spent" ~invitations:1 ~registrations:1;
    check_open
      "once the invitation is over"
      ~now_ms:(start_ms + an_hour_ms)
      ~invitations:0
      ~registrations:1;
    Alcotest.(check int)
      "the invitation is revoked"
      204
      (code (Login_invite_routes.revoke t.routes (request admin) ~invite_id:"invite-of-the-admin"));
    Alcotest.(check int)
      "the entry is removed"
      204
      (code (A.remove t.routes (request admin) ~registration_id));
    check_open "none is left" ~invitations:0 ~registrations:0)
;;

(* Everybody who signed in reads of themselves what an Admin reads of them, and
   nothing of anybody else. *)
let a_person_reads_their_own_access () =
  with_installation (fun t ->
    let member_id = a_member_joins t 7 in
    let cookie = Some (session_for t.zone member_id) in
    let own ?expected_user request =
      M.own_access ?expected_user t.routes request ~patches:no_patches ~tool:None
    in
    let theirs = own (read cookie) in
    Alcotest.(check int) ("their own: " ^ theirs.R.body) 200 (code theirs);
    Alcotest.(check string) "what the Admin reads of them" (access_of t member_id).R.body theirs.R.body;
    let of_somebody user_id =
      M.access
        t.routes
        (read cookie)
        ~patches:no_patches
        ~user_id:(User_id.to_string user_id)
        ~tool:None
    in
    Alcotest.(check int) "somebody else's" 403 (code (of_somebody t.admin_id));
    Alcotest.(check int) "no session" 401 (code (own (read None)));
    Alcotest.(check int) "a token and no session" 401 (code (own { (read None) with Q.bearer = true }));
    Alcotest.(check int)
      "a page that still shows somebody else"
      403
      (code
         (own
            ~expected_user:(R.expected_user_of_values [ User_id.to_string t.admin_id ])
            (read cookie))))
;;

(* Follow a real browser session across attachment and promotion. Compare
   the way in, what the Admin sees for the Member, and the actual read and
   model gates, including a set with an intentionally misleading name. *)
let world_access_follows_the_browser () =
  let module Gate = Masc.Auth_gate in
  let module Route = Masc.Route_access in
  let module Sets = Login_permission_set_routes in
  let module Json = Yojson.Safe.Util in
  F.with_fixture_eio (fun t ->
    let routes = t.F.login_routes and admin = Some t.admin_session in
    let catalog () = Yojson.Safe.from_string (Sets.list routes (read admin)).body in
    let preview role = Json.(member role (member "world_access" (catalog ()))) in
    let access label user cookie ~readable ~ask =
      let shown = member "world_access" (access_through routes t.admin_session user) |> Option.get in
      let decide access =
        let req : Gate.request =
          { credentials =
              { authorization = []; internal_token = []; query_credential = false
              ; session_cookies = [Bs.Cookie.to_value cookie] }
          ; method_ = Q.Unsafe; origin = Q.Same_origin; csrf = Some (Bs.csrf_token cookie) }
        in
        Gate.decide (get_ok (Z.read t.zone)) ~now_ms:(t.now_ms ()) access req
      in
      let memory =
        match decide (Route.Ready_read Route.Signed_in) with
        | Ok (Gate.Authenticated caller) ->
          List.for_all (fun field ->
            Masc.Graphql_field_permissions.authorize_caller_entry caller ~parent:"Query" ~field
            |> Result.is_ok) ["worldMemory"; "worldMemoryDiff"]
        | Ok (Anonymous | Judged_by_route) | Error _ -> false
      in
      let observer = Result.is_ok (decide (Route.Token_permission World_access.ask_observer)) in
      let verify key expected actual =
        let answer = Json.(member key shown |> to_string) in
        Alcotest.(check string) (label ^ " " ^ key) expected answer;
        Alcotest.(check bool) (label ^ " at the gate") actual (String.equal answer "allowed")
      in
      verify "read_memory" readable memory;
      verify "ask_observer" ask observer;
      shown
    in
    let worker = access "member" t.worker_user_id t.worker_session in
    Alcotest.(check json) "an unrestricted invitation" (preview "member")
      (worker ~readable:"allowed" ~ask:"outside_role");
    ignore (access "player" t.player_user_id t.player_session ~readable:"outside_role" ~ask:"outside_role");
    let created = Sets.create routes (request admin)
        ~body:{|{"name":"Read everything","permissions":[],"scope":{"runtimes":"all","allowed_effects":"all"}}|} in
    let id = Option.get (member "permission_set_id" created) |> Json.to_string in
    let expected =
      let entries = Json.(member "permission_sets" (catalog ()) |> to_list) in
      List.find (fun set -> Json.(member "permission_set_id" set |> to_string) = id) entries
      |> Json.member "world_access"
    in
    let attached = Sets.attach_member routes (request admin) ~user_id:(User_id.to_string t.worker_user_id)
        ~body:(Printf.sprintf {|{"permission_set_id":%S}|} id) in
    Alcotest.(check int) "attached" 204 (code attached);
    Alcotest.(check json) "the preview is what the holder gets" expected
      (worker ~readable:"outside_permission_set" ~ask:"outside_role");
    committed "grant Admin, making the same set dormant" (F.grant_worker_admin t);
    Alcotest.(check json) "the role takes precedence" (preview "admin")
      (worker ~readable:"allowed" ~ask:"allowed");
    committed "disable the account" (disable t.zone ~admin:t.admin_user_id t.worker_user_id);
    ignore (worker ~readable:"not_acting" ~ask:"not_acting"))
;;

(* ["allowed"] is not all of an answer when a tool asks for a Keeper. The word beside
   it says on which Keepers the call goes through, so [Keeper_access.check], which
   judges the call, admits the person on those and on no other. *)
let the_word_for_the_keeper_of_a_tool_is_how_the_call_is_judged () =
  let of_the_member = "the-members"
  and of_the_admin = "the-admins"
  and of_the_operator = "the-operators" in
  F.with_fixture_eio ~operator_keepers:[ of_the_operator ] (fun t ->
    F.create_person_keeper
      t
      ~owner:t.F.worker_user_id
      ~keeper_id:"keeper-of-the-member"
      ~engine_name:of_the_member;
    F.create_person_keeper
      t
      ~owner:t.F.admin_user_id
      ~keeper_id:"keeper-of-the-admin"
      ~engine_name:of_the_admin;
    let state = (Z.snapshot t.F.zone).Z.state in
    let word user_id tool =
      match member "tool" (access_through ~tool t.F.login_routes t.F.admin_session user_id) with
      | Some (`Assoc fields) -> field "keeper" fields
      | _ -> Alcotest.failf "no answer about %s" tool
    in
    (* On a Keeper of their own, on somebody else's and on one of the operator.
       Nobody here shares a Keeper, so a person reads their own, and an Admin the
       operator's too. *)
    let said ~is_admin = function
      | Some (`String "own_keeper") -> [ true; false; false ]
      | Some (`String "own_or_operator_keeper") -> [ true; false; true ]
      | Some (`String "any_keeper") -> [ true; true; true ]
      | Some (`String "operator_keeper_admin_session") -> [ false; false; is_admin ]
      | Some (`String "readable_keeper") -> [ true; false; is_admin ]
      | Some other -> Alcotest.failf "%s says nothing of a named Keeper" (Yojson.Safe.to_string other)
      | None -> Alcotest.fail "no word for the Keeper"
    in
    let judged user_id scope keeper =
      Masc.Keeper_access.check
        ~state
        ~caller:(Masc.Keeper_access.Slack_linked_person user_id)
        ~scope
        ~keeper
    in
    List.iter
      (fun tool ->
        match Tool_catalog.keeper_column tool with
        | Some
            ( Keeper_access_scope.Names_keeper { argument = _; scope }
            | Keeper_access_scope.Names_keeper_or_agent { argument = _; scope }
            | Keeper_access_scope.Names_keeper_maybe_unregistered
                { argument = _; allowed_by = _; scope } ) ->
          List.iter
            (fun (who, user_id, is_admin, own, somebody_elses) ->
              Alcotest.(check (list bool))
                (Printf.sprintf "%s calls %s" who tool)
                (List.map (judged user_id scope) [ own; somebody_elses; of_the_operator ])
                (said ~is_admin (word user_id tool)))
            [ "a Member", t.F.worker_user_id, false, of_the_member, of_the_admin
            ; "an Admin", t.F.admin_user_id, true, of_the_admin, of_the_member
            ]
        | Some
            ( Keeper_access_scope.No_keeper
            | Keeper_access_scope.Resolves_keeper
            | Keeper_access_scope.Carries_keepers
            | Keeper_access_scope.Own_keepers )
        | None -> ())
      (Tool_catalog.known_names ());
    Alcotest.(check (list (option json)))
      "a message goes to a Keeper of their own, and the status asks for none"
      [ text "own_keeper"; text "none" ]
      (List.map (word t.F.worker_user_id) [ "masc_keeper_msg"; "masc_status" ]))
;;

(* A Keeper of [owner], who registered its Slack app. *)
let a_keeper_in_slack t ~owner keeper =
  F.create_person_keeper t ~owner ~keeper_id:"keeper-1" ~engine_name:keeper;
  let (_ : Slack_link_id.t) =
    F.register_slack_owner t ~app_id:"A1" ~keeper ~owner ~team:"TOFTHEOWNER" ~user:"UOFTHEOWNER"
  in
  ()
;;

(* Somebody in Slack whom [owner] let in with a code of the Keeper. *)
let a_guest t ~owner keeper =
  match
    Authz_slack_guest.grant
      t.F.zone
      ~author:owner
      ~engine_name:(get_ok (Engine_name.of_string keeper))
      ~subject:
        (Authz_slack_guest_event.By_code
           { owner_link = F.slack_owner_link t ~keeper
           ; team_id = get_ok (Slack_team_id.of_string "TOFTHEGUEST")
           ; slack_user_id = get_ok (Slack_user_id.of_string "UOFTHEGUEST")
           })
      ~draw
  with
  | Ok grant_id -> grant_id
  | Error error -> Alcotest.failf "no guest: %s" (Authz_write.error_detail error)
;;

(* An Admin learns how many people in Slack talk to a Keeper of this person, and
   not who they are there. *)
let the_guests_of_a_keeper_are_counted_and_not_named () =
  F.with_fixture_eio (fun t ->
    let owner = t.F.worker_user_id in
    let keeper = "the-members" in
    a_keeper_in_slack t ~owner keeper;
    let answer () = access_through t.F.login_routes t.F.admin_session owner in
    let check_guests label rows =
      Alcotest.(check (option json)) label (Some (`List rows)) (member "slack_guests" (answer ()))
    in
    check_guests "nobody was let in" [];
    let grant_id = a_guest t ~owner keeper in
    check_guests "one guest" [ `Assoc [ "keeper", `String keeper; "guests", `Int 1 ] ];
    let shown = answer () in
    Alcotest.(check (option json))
      "one account acts as the person"
      (Some (`Int 1))
      (member "slack_accounts" shown);
    List.iter
      (fun slack_id ->
        Alcotest.(check bool)
          (slack_id ^ " is not in the answer")
          false
          (Astring.String.is_infix ~affix:slack_id shown.R.body))
      [ "TOFTHEOWNER"; "UOFTHEOWNER"; "TOFTHEGUEST"; "UOFTHEGUEST" ];
    (match Authz_slack_guest.revoke t.F.zone ~author:owner grant_id with
     | Ok () -> ()
     | Error error -> Alcotest.failf "the guest was not ended: %s" (Authz_write.error_detail error));
    check_guests "the guest is out" [])
;;

(* Nobody gets in through a person who does not act, so the answer about them counts
   no way in: not while a disabling that did not reach the log holds them, and not
   once they are disabled. *)
let nobody_gets_in_through_a_person_who_does_not_act () =
  skip_for_superuser ();
  F.with_fixture_eio (fun t ->
    let person = t.F.worker_user_id in
    let keeper = "the-members" in
    a_keeper_in_slack t ~owner:person keeper;
    let (_ : Slack_guest_grant_id.t) = a_guest t ~owner:person keeper in
    committed "the person becomes an Admin" (F.grant_worker_admin t);
    admin_invitation
      t.F.zone
      ~author:(Author.Authenticated (Principal.Human person))
      ~invite_id:"invite-of-the-person"
      ~token:second_admin_token;
    let check_ways_in label zone ways_in =
      let answer = access_through { t.F.login_routes with R.zone } t.F.admin_session person in
      Alcotest.(check (list (option json)))
        label
        (List.map Option.some ways_in)
        (List.map
           (fun name -> member name answer)
           [ "slack_accounts"; "slack_guests"; "open_invitations" ])
    in
    check_ways_in
      "while they act"
      t.F.zone
      [ `Int 1; `List [ `Assoc [ "keeper", `String keeper; "guests", `Int 1 ] ]; `Int 1 ];
    let none = [ `Int 0; `List []; `Int 0 ] in
    let stopped zone = disable zone ~admin:t.F.admin_user_id person in
    not_recorded ~log_path:t.F.log_path "the disabling" (fun () -> stopped t.F.zone);
    let zone = reopened ~log_path:t.F.log_path ~store_path:t.F.store_path in
    check_ways_in "while a disabling is held" zone none;
    committed "the disabling made again" (stopped zone);
    check_ways_in "once they are disabled" zone none)
;;

(* ---- the access changes ---- *)

(* The installation with a ring of the access changes, as the account server
   opens it. *)
let with_ring ?(capacity = 50) f =
  match Authz_change_view.create ~capacity with
  | Error `Capacity_not_positive -> Alcotest.fail "the ring was refused"
  | Ok ring -> with_installation ~changes:(Some ring) f
;;

let read_changes ?(query = []) t cookie = C.list t.routes (read (Some cookie)) ~query

(* The changes of a 200 answer, newest first, each as its fields. *)
let changes_of (answer : R.answer) =
  Alcotest.(check int) ("changes: " ^ answer.body) 200 (code answer);
  match member "changes" answer with
  | Some (`List changes) ->
    List.map
      (function
        | `Assoc fields -> fields
        | _ -> Alcotest.failf "a change that is not an object in %S" answer.body)
      changes
  | _ -> Alcotest.failf "no changes in %S" answer.body
;;

let seq_of change_fields =
  match field "seq" change_fields with
  | Some (`Int seq) -> seq
  | _ -> Alcotest.fail "a change with no seq"
;;

let object_field name fields =
  match field name fields with
  | Some (`Assoc inner) -> inner
  | _ -> Alcotest.failf "no object %s" name
;;

let kind_of change_fields =
  match field "kind" (object_field "change" change_fields) with
  | Some (`String kind) -> kind
  | _ -> Alcotest.fail "a change with no kind"
;;

let only_an_admin_reads_the_changes () =
  with_ring (fun t ->
    let a_member = session_for t.zone (a_member_joins t 7) in
    Alcotest.(check int) "a Member" 403 (code (read_changes t a_member));
    Alcotest.(check int) "no session" 401 (code (C.list t.routes (read None) ~query:[]));
    Alcotest.(check int)
      "another origin"
      403
      (code (C.list t.routes (read ~origin:Q.Other_origin (Some t.admin)) ~query:[]));
    Alcotest.(check int) "the Admin" 200 (code (read_changes t t.admin)))
;;

(* The first Admin joined by an invitation that the local operator issued, on
   an installation that was bootstrapped: those are the changes of the log. *)
let an_admin_reads_the_changes_newest_first () =
  with_ring (fun t ->
    let answer = read_changes t t.admin in
    let changes = changes_of answer in
    let seqs = List.map seq_of changes in
    let kinds = List.map kind_of changes in
    Alcotest.(check (list string))
      "not cached"
      [ "no-store" ]
      (List.assoc_opt "cache-control" answer.headers |> Option.to_list);
    Alcotest.(check (list int))
      "newest first, each once"
      (List.sort_uniq (fun a b -> Int.compare b a) seqs)
      seqs;
    let position kind =
      match List.find_index (String.equal kind) kinds with
      | Some index -> index
      | None -> Alcotest.failf "no %s in %s" kind (String.concat ", " kinds)
    in
    Alcotest.(check bool)
      "the admission is newer than the invitation, and that than the bootstrap"
      true
      (position "person_joined" < position "invite_issued" && position "invite_issued" < position "mode_changed");
    Alcotest.(check string) "the oldest is the bootstrap" "mode_changed" (List.nth kinds (List.length kinds - 1));
    let head = object_field "head" (match Yojson.Safe.from_string answer.body with `Assoc fields -> fields | _ -> []) in
    (match field "seq" head, field "hash" head with
     | Some (`Int head_seq), Some (`String hash) ->
       Alcotest.(check bool) "the head is at or after the newest change" true (head_seq >= List.hd seqs);
       Alcotest.(check int) "the head hash is shown short" C.head_hash_chars (String.length hash)
     | _ -> Alcotest.failf "no head in %S" answer.body);
    Alcotest.(check (option json)) "nothing more in the ring" (Some (`Bool false)) (member "more" answer);
    Alcotest.(check (option json)) "nothing older in the file" (Some (`Bool false)) (member "older" answer))
;;

let the_changes_are_paged_by_seq () =
  with_ring (fun t ->
    let seqs = List.map seq_of (changes_of (read_changes t t.admin)) in
    Alcotest.(check bool) "the log has several changes" true (List.length seqs >= 3);
    let newest = List.nth seqs 0 and next = List.nth seqs 1 in
    let one = read_changes ~query:[ "limit", "1" ] t t.admin in
    Alcotest.(check (list int)) "a page of one" [ newest ] (List.map seq_of (changes_of one));
    Alcotest.(check (option json)) "the ring has older ones" (Some (`Bool true)) (member "more" one);
    let after = read_changes ~query:[ "limit", "1"; "before", string_of_int newest ] t t.admin in
    Alcotest.(check (list int)) "the one below it" [ next ] (List.map seq_of (changes_of after));
    let oldest = List.nth seqs (List.length seqs - 1) in
    let past = read_changes ~query:[ "before", string_of_int oldest ] t t.admin in
    Alcotest.(check (list int)) "nothing below the oldest" [] (List.map seq_of (changes_of past));
    Alcotest.(check (option json)) "and nothing more" (Some (`Bool false)) (member "more" past))
;;

(* A value is read as what it says or refused: it never becomes another one. *)
let a_query_that_is_not_understood_is_refused () =
  with_ring (fun t ->
    let answer query = read_changes ~query t t.admin in
    let refused label query = Alcotest.(check int) label 400 (code (answer query)) in
    refused "a limit of zero" [ "limit", "0" ];
    refused "a limit above the largest" [ "limit", string_of_int (C.max_limit + 1) ];
    refused "a limit with a sign" [ "limit", "+5" ];
    refused "a before below zero" [ "before", "-1" ];
    refused "a hex number" [ "before", "0x10" ];
    refused "a number with an underscore" [ "limit", "1_0" ];
    refused "a number too large to fit" [ "before", "99999999999999999999999" ];
    refused "an empty value" [ "limit", "" ];
    refused "a key that is not known" [ "after", "1" ];
    refused "a limit given twice" [ "limit", "1"; "limit", "2" ];
    refused "a before given twice" [ "before", "1"; "before", "2" ];
    Alcotest.(check int)
      "the largest limit"
      200
      (code (answer [ "limit", string_of_int C.max_limit ]));
    Alcotest.(check int) "a before of zero" 200 (code (answer [ "before", "0" ])))
;;

let a_change_names_its_author_and_what_it_changed () =
  with_ring (fun t ->
    let member_id = a_member_joins t 7 in
    (match disable t.zone ~admin:t.admin_id member_id with
     | Ok (_ : Z.committed) -> ()
     | Error error -> Alcotest.failf "disable refused: %s" (Z.error_detail error));
    match changes_of (read_changes t t.admin) with
    | newest :: _ ->
      Alcotest.(check string) "the newest change" "person_disabled" (kind_of newest);
      Alcotest.(check (option json))
        "whom"
        (text (User_id.to_string member_id))
        (field "user_id" (object_field "change" newest));
      let author = object_field "author" newest in
      Alcotest.(check (option json)) "by a person" (text "human") (field "kind" author);
      Alcotest.(check (option json)) "which one" (text (User_id.to_string t.admin_id)) (field "user_id" author)
    | [] -> Alcotest.fail "no changes")
;;

(* The change of a link or an allowlist entry says which permission set comes
   with it, by the id that the change of an attachment has. A way in without a
   set does not have the member. *)
let a_way_in_shows_the_set_it_names () =
  with_ring (fun t ->
    let admin = Some t.admin in
    let written label answer =
      Alcotest.(check int) (label ^ ": " ^ answer.R.body) 200 (code answer);
      answer
    in
    let set =
      match
        member
          "permission_set_id"
          (written
             "a permission set"
             (Login_permission_set_routes.create
                t.routes
                (request admin)
                ~body:
                  {|{"name":"read only","permissions":["CanReadState"],"scope":{"runtimes":"all","allowed_effects":"all"}}|}))
      with
      | Some (`String id) -> id
      | _ -> Alcotest.fail "no permission set"
    in
    let issue body = Login_invite_routes.issue t.routes (request admin) ~body in
    let register body = A.register t.routes (request admin) ~body in
    List.iter
      (fun (label, write, body, kind, shown) ->
        let (_ : R.answer) = written label (write body) in
        match changes_of (read_changes t t.admin) with
        | newest :: _ ->
          Alcotest.(check string) (label ^ ": the newest change") kind (kind_of newest);
          Alcotest.(check (option json))
            (label ^ ": the set")
            (Option.bind shown text)
            (field "permission_set_id" (object_field "change" newest))
        | [] -> Alcotest.failf "%s: no changes" label)
      [ ( "a link with a set"
        , issue
        , Printf.sprintf {|{"role":"member","permission_set_id":%S}|} set
        , "invite_issued"
        , Some set )
      ; "a link without one", issue, {|{"role":"member"}|}, "invite_issued", None
      ; ( "an entry with a set"
        , register
        , Printf.sprintf {|{"provider":"github","user_id":7,"permission_set_id":%S}|} set
        , "allowlist_registered"
        , Some set )
      ; "an entry without one", register, {|{"provider":"github","user_id":8}|}, "allowlist_registered", None
      ])
;;

(* What an Admin did to somebody else is shown, with whose it was. What a
   person did with their own is not, so the changes that matter are not lost
   among sign-ins and sign-outs. *)
let ending_what_is_somebody_elses_is_shown () =
  with_ring (fun t ->
    let member_id = a_member_joins t 7 in
    let their_session () = Bs.Cookie.session_id (session_for t.zone member_id) in
    let pat_of user_id =
      match
        Authz_pat.issue t.zone ~user_id ~draw ~scope:Authorization_scope.all ~expires_at_ms:None
      with
      | Ok token -> Authz_credential_token.Pat.id token
      | Error error -> Alcotest.failf "no PAT: %s" (Authz_write.error_to_string error)
    in
    let written label = function
      | Ok () -> ()
      | Error error -> Alcotest.failf "%s: %s" label (Authz_write.error_to_string error)
    in
    let before = List.length (changes_of (read_changes t t.admin)) in
    let shown () =
      let changes = changes_of (read_changes t t.admin) in
      List.filteri (fun index (_ : (string * Yojson.Safe.t) list) -> index < List.length changes - before) changes
      |> List.map (fun fields -> `Assoc (object_field "change" fields))
    in
    written
      "the Member signs out"
      (Bs.sign_out t.zone ~user_id:member_id (their_session ()));
    written
      "the Member ends their PAT"
      (Authz_pat.revoke t.zone ~user_id:member_id (pat_of member_id));
    Alcotest.(check (list json)) "a person's own are not shown" [] (shown ());
    let session_id = their_session () in
    let pat_id = pat_of member_id in
    written "the Admin ends the session" (Bs.sign_out t.zone ~user_id:t.admin_id session_id);
    written "the Admin ends the PAT" (Authz_pat.revoke t.zone ~user_id:t.admin_id pat_id);
    let whose = "user_id", `String (User_id.to_string member_id) in
    Alcotest.(check (list json))
      "what the Admin ended, newest first"
      [ `Assoc [ "kind", `String "pat_revoked"; "pat_id", `String (Pat_id.to_string pat_id); whose ]
      ; `Assoc
          [ "kind", `String "session_ended"
          ; "session_id", `String (Session_id.to_string session_id)
          ; whose
          ]
      ]
      (shown ()))
;;

(* [more] and [older] are two facts. A ring that holds two changes lets the
   oldest of the three go: its page shows the two it holds and nothing older is
   in the ring, so [more] is false, while the log file does hold an older one,
   so [older] is true. The dashboard asks again only on [more]. *)
let a_ring_that_let_a_change_go_says_older_and_not_more () =
  with_ring ~capacity:2 (fun t ->
    let answer = read_changes t t.admin in
    Alcotest.(check int) "the ring holds two" 2 (List.length (changes_of answer));
    Alcotest.(check (option json)) "nothing older in the ring" (Some (`Bool false)) (member "more" answer);
    Alcotest.(check (option json)) "an older one is in the log file" (Some (`Bool true)) (member "older" answer))
;;

(* A process that opened its zone without a ring has nothing to show, and says
   so instead of answering an empty list. *)
let a_zone_without_a_ring_answers_503 () =
  with_installation (fun t ->
    Alcotest.(check int) "no ring" 503 (code (read_changes t t.admin)))
;;

let () =
  Alcotest.run
    "login_member_routes"
    [ ( "members"
      , [ Alcotest.test_case "an Admin lists every member" `Quick an_admin_lists_every_member
        ; Alcotest.test_case "the last use is the newest" `Quick the_last_use_is_the_newest
        ; Alcotest.test_case "a Member does not" `Quick a_member_does_not_list_members
        ; Alcotest.test_case "a held Member is marked" `Quick a_held_member_is_marked
        ; Alcotest.test_case
            "an Admin disables and enables a member"
            `Quick
            an_admin_disables_and_enables_a_member
        ; Alcotest.test_case
            "an Admin revokes Admin with strict cause"
            `Quick
            an_admin_revokes_admin_with_strict_cause
        ; Alcotest.test_case "an Admin makes a Member an Admin" `Quick an_admin_makes_a_member_an_admin
        ; Alcotest.test_case
            "an Admin deletes a member and protects last Admin"
            `Quick
            an_admin_deletes_a_member_and_protects_last_admin
        ] )
    ; ( "access"
      , [ Alcotest.test_case "a loan is in both answers" `Quick a_loan_is_in_both_answers
        ; Alcotest.test_case
            "a permission set cuts what a Runtime gives"
            `Quick
            a_permission_set_cuts_what_a_runtime_gives
        ; Alcotest.test_case
            "an account is shown until it is gone"
            `Quick
            an_account_is_shown_until_it_is_gone
        ; Alcotest.test_case
            "the ways in a person wrote are counted while they are open"
            `Quick
            the_ways_in_a_person_wrote_are_counted_while_they_are_open
        ; Alcotest.test_case "a person reads their own" `Quick a_person_reads_their_own_access
        ; Alcotest.test_case "World previews agree with browser access" `Quick world_access_follows_the_browser
        ; Alcotest.test_case
            "the word for the Keeper of a tool is how the call is judged"
            `Quick
            the_word_for_the_keeper_of_a_tool_is_how_the_call_is_judged
        ; Alcotest.test_case
            "the guests of a Keeper are counted and not named"
            `Quick
            the_guests_of_a_keeper_are_counted_and_not_named
        ; Alcotest.test_case
            "nobody gets in through a person who does not act"
            `Quick
            nobody_gets_in_through_a_person_who_does_not_act
        ] )
    ; ( "changes"
      , [ Alcotest.test_case "only an Admin reads them" `Quick only_an_admin_reads_the_changes
        ; Alcotest.test_case "newest first, with the head" `Quick an_admin_reads_the_changes_newest_first
        ; Alcotest.test_case "paged by seq" `Quick the_changes_are_paged_by_seq
        ; Alcotest.test_case
            "a query that is not understood is refused"
            `Quick
            a_query_that_is_not_understood_is_refused
        ; Alcotest.test_case
            "a change names its author and what it changed"
            `Quick
            a_change_names_its_author_and_what_it_changed
        ; Alcotest.test_case
            "a way in shows the set it names"
            `Quick
            a_way_in_shows_the_set_it_names
        ; Alcotest.test_case
            "ending what is somebody else's is shown"
            `Quick
            ending_what_is_somebody_elses_is_shown
        ; Alcotest.test_case
            "a ring that let a change go says older and not more"
            `Quick
            a_ring_that_let_a_change_go_says_older_and_not_more
        ; Alcotest.test_case "a zone without a ring answers 503" `Quick a_zone_without_a_ring_answers_503
        ] )
    ]
;;
