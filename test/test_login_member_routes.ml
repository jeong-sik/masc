(* The member route against the writer zone on real files: the first Admin
   joins through an invitation and holds a browser session, others join
   through the allowlist and an Admin invitation, and the Admin lists them as
   a browser would. Each case bootstraps a fresh installation in a temporary
   directory. No network: the route reaches no provider. *)

open Authz_types
open Authz_records
module A = Login_allowlist_routes
module B = Authz_bootstrap
module Bs = Authz_browser_session
module C = Login_change_routes
module E = Authz_invite_event
module M = Login_member_routes
module Q = Authz_browser_request
module R = Login_routes
module Z = Authz_zone

let start_ms = 1_700_000_000_000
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

let start_instant =
  match Ptime.of_float_s (Float.of_int start_ms /. 1000.) with
  | Some instant -> instant
  | None -> Alcotest.fail "the clock left the range of Ptime"
;;

(* An Admin invitation that the local operator issues, as the first Admin's. *)
let admin_invitation zone ~invite_id ~token =
  match
    Z.commit
      zone
      { Z.author = Author.Local_operator
      ; kind = Authz_record.Kind.Invite
      ; body =
          get_ok
            (E.to_body
               (E.Issued
                  { invite_id = get_ok (Invite_id.of_string invite_id)
                  ; token_digest = E.Token_digest.of_token token
                  ; expires_at_ms = start_ms + 3_600_000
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
            ; now = (fun () -> start_instant)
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
    admin_invitation t.zone ~invite_id:"invite-second" ~token:second_admin_token;
    let second_admin =
      match sign_in ~draw:down t.zone ~invite:(E.Token_digest.of_token second_admin_token) (google "222") with
      | Ok (Authz_login.Admitted { user_id; _ }) -> user_id
      | Ok (Authz_login.Signed_in _) | Error _ -> Alcotest.fail "the second Admin did not join"
    in
    (match disable t.zone ~admin:t.admin_id disabled with
     | Ok (_ : Z.committed) -> ()
     | Error error -> Alcotest.failf "the disable was refused: %s" (Z.error_detail error));
    let members = listed (M.list t.routes (read admin)) in
    let expect label id ~identity ~role ~status =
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
        Alcotest.(check (list string))
          (label ^ ": the members")
          [ "user_id"; "identity"; "role"; "status"; "held" ]
          (List.map fst fields)
    in
    Alcotest.(check (list string))
      "in the order of the ids"
      (List.map User_id.to_string [ t.admin_id; second_admin; disabled ])
      (List.map fst members);
    expect "the first Admin" t.admin_id ~identity:{|{"provider":"google","sub":"111"}|} ~role:"admin" ~status:"active";
    expect "the second Admin" second_admin ~identity:{|{"provider":"google","sub":"222"}|} ~role:"admin" ~status:"active";
    expect "the disabled Member" disabled ~identity:{|{"provider":"github","user_id":7}|} ~role:"member" ~status:"disabled";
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

(* A reduction whose record cannot be appended: the log is read-only while the
   zone writes it. The next start reads the given-up intent and holds the
   principal (design 8.3), who is still in the state as before. A disable,
   the disable made again, and then a deletion of the same Member are held
   so, one after the other. The list names each change once; a disable made
   again closes the holds of its own change only, and the deletion made again
   takes the Member off the list. *)
let a_held_member_is_marked () =
  skip_for_superuser ();
  with_installation (fun t ->
    let held = a_member_joins t 7 in
    let reopen () =
      match Z.open_at_start ~changes:None ~now_ms:(fun () -> start_ms) ~log_path:t.log_path ~store_path:t.store_path with
      | Ok zone -> zone
      | Error error -> Alcotest.failf "zone not reopened: %s" (Z.open_error_to_string error)
    in
    let not_recorded label commit =
      Unix.chmod t.log_path 0o400;
      Fun.protect
        ~finally:(fun () -> Unix.chmod t.log_path 0o600)
        (fun () ->
          match commit () with
          | Ok (_ : Z.committed) -> Alcotest.failf "%s: the read-only log took the record" label
          | Error (_ : Z.error) -> ())
    in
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
