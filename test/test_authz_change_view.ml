(* Pure checks of the read model of access changes (RFC
   access-changes-are-read-from-the-log): which records become an entry, what an
   entry holds, and how the ring pages and lets go. No files, clock, or network. *)

open Authz_types
open Authz_records
module R = Authz_record
module K = Authz_record.Kind
module V = Authz_change_view

let get = function
  | Ok value -> value
  | Error _ -> Alcotest.fail "fixture rejected"
;;

let id of_string text = get (of_string text)
let user = id User_id.of_string
let alice = Author.Authenticated (Principal.Human (user "alice"))
let operator = Author.Local_operator

let record ?(seq_head = R.genesis) ?(at_ms = 1000) ~author ~kind body =
  match R.make ~head:seq_head ~at_ms ~author ~kind ~body:(get body) with
  | Ok record -> record
  | Error (R.Author_not_admitted _) -> Alcotest.fail "fixture author not admitted"
;;

(* No case here ends a session or a PAT, which is all that the state is read
   for. [test_login_member_routes] shows those through the zone. *)
let read record = V.of_record ~state:Authz_state.empty record

let entry_of record =
  match read record with
  | Ok (Some entry) -> entry
  | Ok None -> Alcotest.fail "the kind should show"
  | Error error -> Alcotest.fail ("body did not read: " ^ error.V.what)
;;

let github n = get (Authz_external_identity.github ~user_id:n)
let sub s = get (Authz_external_identity.google ~sub:s)

let narrowed_to = function
  | None -> ""
  | Some permission_set_id -> " with " ^ Permission_set_id.to_string permission_set_id
;;

(* One line per case, so a test names the change and the ids it holds. *)
let describe : V.change -> string = function
  | V.Mode_changed _ -> "mode"
  | V.Invite_issued { invite_id; role; expires_at_ms; permission_set_id } ->
    Printf.sprintf
      "invite_issued %s %s %d%s"
      (Invite_id.to_string invite_id)
      (Authz_invite_event.role_label role)
      expires_at_ms
      (narrowed_to permission_set_id)
  | V.Invite_revoked { invite_id } -> "invite_revoked " ^ Invite_id.to_string invite_id
  | V.Person_joined { user_id; identity = _; through = _ } ->
    "joined " ^ User_id.to_string user_id
  | V.Admin_granted { user_id } -> "admin_granted " ^ User_id.to_string user_id
  | V.Admin_revoked { user_id; cause = Authz_admin_event.Operational } ->
    "admin_revoked operational " ^ User_id.to_string user_id
  | V.Admin_revoked { user_id; cause = Authz_admin_event.Security_incident } ->
    "admin_revoked security_incident " ^ User_id.to_string user_id
  | V.Person_disabled { user_id } -> "disabled " ^ User_id.to_string user_id
  | V.Person_enabled { user_id } -> "enabled " ^ User_id.to_string user_id
  | V.Person_deleted { user_id; identity = _ } -> "deleted " ^ User_id.to_string user_id
  | V.Allowlist_registered { registration_id; identity = _; permission_set_id } ->
    "registered " ^ Registration_id.to_string registration_id ^ narrowed_to permission_set_id
  | V.Allowlist_removed { registration_id } ->
    "removed " ^ Registration_id.to_string registration_id
  | V.Permission_set_created { permission_set_id } ->
    "set_created " ^ Permission_set_id.to_string permission_set_id
  | V.Permission_set_revised { permission_set_id } ->
    "set_revised " ^ Permission_set_id.to_string permission_set_id
  | V.Permission_set_deleted { permission_set_id } ->
    "set_deleted " ^ Permission_set_id.to_string permission_set_id
  | V.Permission_set_attached { user_id; permission_set_id } ->
    Printf.sprintf
      "attached %s %s"
      (User_id.to_string user_id)
      (Permission_set_id.to_string permission_set_id)
  | V.Permission_set_detached { user_id } -> "detached " ^ User_id.to_string user_id
  | V.Permission_revoked _ -> "permission_revoked"
  | V.Block_cancelled _ -> "block_cancelled"
  | V.Session_ended { session_id; user_id } ->
    Printf.sprintf
      "session_ended %s %s"
      (Session_id.to_string session_id)
      (User_id.to_string user_id)
  | V.Pat_revoked { pat_id; user_id } ->
    Printf.sprintf "pat_revoked %s %s" (Pat_id.to_string pat_id) (User_id.to_string user_id)
  | V.Recovery_recorded -> "recovery"
;;

let check_change name expected record =
  Alcotest.(check string) name expected (describe (entry_of record).V.change)
;;

let invite_issued_and_revoked () =
  let invite_id = id Invite_id.of_string "inv-1" in
  let issued =
    Authz_invite_event.Issued
      { invite_id
      ; token_digest = Authz_invite_event.Token_digest.of_token "a-token"
      ; expires_at_ms = 5000
      ; role = Authz_invite_event.Member
      }
  in
  let issued_record =
    record ~author:operator ~kind:K.Invite (Authz_invite_event.to_body issued)
  in
  check_change "issued" "invite_issued inv-1 member 5000" issued_record;
  check_change
    "issued with a permission set"
    "invite_issued inv-1 member 5000 with set-1"
    (record
       ~author:alice
       ~kind:K.Invite
       (Authz_invite_event.to_body
          (Authz_invite_event.Issued_narrowed
             { invite_id
             ; token_digest = Authz_invite_event.Token_digest.of_token "a-token"
             ; expires_at_ms = 5000
             ; permission_set_id = id Permission_set_id.of_string "set-1"
             })));
  let entry = entry_of issued_record in
  Alcotest.(check int) "seq" 1 entry.V.seq;
  Alcotest.(check int) "at_ms" 1000 entry.V.at_ms;
  let revoked_record =
    record
      ~seq_head:(R.head_after issued_record)
      ~author:operator
      ~kind:K.Invite
      (Authz_invite_event.to_body (Authz_invite_event.Revoked { invite_id }))
  in
  check_change "revoked" "invite_revoked inv-1" revoked_record;
  Alcotest.(check int) "seq follows the record" 2 (entry_of revoked_record).V.seq
;;

let admin_granted_and_revoked () =
  let bob = user "bob" in
  check_change
    "granted"
    "admin_granted bob"
    (record
       ~author:alice
       ~kind:K.Admin_assignment
       (Authz_admin_event.to_body (Authz_admin_event.Granted { user_id = bob })));
  check_change
    "revoked with its cause"
    "admin_revoked operational bob"
    (record
       ~author:alice
       ~kind:K.Admin_assignment
       (Authz_admin_event.to_body
          (Authz_admin_event.Revoked
             { user_id = bob; cause = Authz_admin_event.Operational })))
;;

let principal_changes () =
  let bob = user "bob" in
  let principal event =
    record ~author:alice ~kind:K.Principal (Authz_principal_event.to_body event)
  in
  check_change
    "disabled"
    "disabled bob"
    (principal (Authz_principal_event.Disabled { user_id = bob }));
  check_change
    "enabled"
    "enabled bob"
    (principal (Authz_principal_event.Enabled { user_id = bob }));
  check_change
    "deleted"
    "deleted bob"
    (principal (Authz_principal_event.Deleted { user_id = bob; identity = github 7 }))
;;

let allowlist_changes () =
  let registration_id = id Registration_id.of_string "reg-1" in
  let registration event =
    record ~author:alice ~kind:K.Registration (Authz_registration_event.to_body event)
  in
  check_change
    "registered"
    "registered reg-1"
    (registration
       (Authz_registration_event.Registered { registration_id; identity = sub "abc" }));
  check_change
    "registered with a permission set"
    "registered reg-1 with set-1"
    (registration
       (Authz_registration_event.Registered_narrowed
          { registration_id
          ; identity = sub "abc"
          ; permission_set_id = id Permission_set_id.of_string "set-1"
          }));
  check_change
    "removed"
    "removed reg-1"
    (registration (Authz_registration_event.Removed { registration_id }))
;;

let attachment_changes () =
  let bob = user "bob" in
  let set_id = id Permission_set_id.of_string "set-1" in
  let attachment event =
    record
      ~author:alice
      ~kind:K.Permission_set_attachment
      (Authz_permission_set_attachment_event.to_body event)
  in
  check_change
    "attached"
    "attached bob set-1"
    (attachment
       (Authz_permission_set_attachment_event.Attached
          { user_id = bob; permission_set_id = set_id }));
  check_change
    "detached"
    "detached bob"
    (attachment (Authz_permission_set_attachment_event.Detached { user_id = bob }))
;;

let permission_set_changes () =
  let set_id = id Permission_set_id.of_string "set-1" in
  let definition =
    { Authz_permission_set_event.name = get (Authz_permission_set_event.Name.of_string "읽기만")
    ; permissions = Authz_permission_set_event.Permissions.of_list []
    ; scope =
        { Authz_permission_set_event.runtimes = Runtime_scope.all
        ; allowed_effects = Effect_scope.all
        }
    }
  in
  let set event =
    record ~author:alice ~kind:K.Permission_set (Authz_permission_set_event.to_body event)
  in
  check_change
    "created"
    "set_created set-1"
    (set (Authz_permission_set_event.Created { permission_set_id = set_id; definition }));
  check_change
    "revised"
    "set_revised set-1"
    (set (Authz_permission_set_event.Revised { permission_set_id = set_id; definition }));
  check_change
    "deleted"
    "set_deleted set-1"
    (set (Authz_permission_set_event.Deleted { permission_set_id = set_id }))
;;

let mode_and_recovery () =
  let workspace_id = id Workspace_id.of_string "ws-1" in
  check_change
    "mode"
    "mode"
    (record
       ~author:operator
       ~kind:K.Mode_event
       (Authz_mode_event.to_body
          { Authz_mode_event.event = Authz_mode_event.Fresh_bootstrap; workspace_id }));
  check_change
    "recovery"
    "recovery"
    (record ~author:operator ~kind:K.Local_recovery (Authz_body.object_ []))
;;

(* A kind that the RFC does not show answers [Ok None] by name. *)
let a_hidden_kind_shows_nothing () =
  let keeper = record ~author:alice ~kind:K.Keeper (Authz_body.object_ []) in
  match read keeper with
  | Ok None -> ()
  | Ok (Some _) -> Alcotest.fail "a Keeper of one's own is not an access change"
  | Error _ -> Alcotest.fail "a Keeper body should not be read at all"
;;

(* A shown kind whose body does not read is a defect to report, not a skip. *)
let an_unreadable_body_is_an_error () =
  let empty = record ~author:operator ~kind:K.Invite (Authz_body.object_ []) in
  match read empty with
  | Error error ->
    Alcotest.(check int) "record_seq" 1 error.V.record_seq;
    Alcotest.(check bool) "kind" true (error.V.kind = K.Invite);
    Alcotest.(check bool) "names what failed" true (String.length error.V.what > 0)
  | Ok _ -> Alcotest.fail "an empty body is not an invitation"
;;

let entry_at seq =
  { V.seq
  ; at_ms = seq * 10
  ; author = operator
  ; change = V.Recovery_recorded
  }
;;

let ring ~capacity entries =
  match V.create ~capacity with
  | Error `Capacity_not_positive -> Alcotest.fail "fixture capacity"
  | Ok empty -> List.fold_left (fun ring seq -> V.add ring (entry_at seq)) empty entries
;;

let seqs (page : V.page) = List.map (fun (entry : V.entry) -> entry.V.seq) page.V.entries

let a_ring_needs_room () =
  match V.create ~capacity:0 with
  | Error `Capacity_not_positive -> ()
  | Ok _ -> Alcotest.fail "a ring that keeps nothing hides that it dropped the log"
;;

let a_page_is_newest_first () =
  let page = V.page (ring ~capacity:10 [ 1; 2; 3; 4; 5 ]) ~before:None ~limit:3 in
  Alcotest.(check (list int)) "newest three" [ 5; 4; 3 ] (seqs page);
  Alcotest.(check bool) "older ones are still in the ring" true page.V.more_in_ring;
  Alcotest.(check bool) "nothing was let go" false page.V.older_in_file
;;

let before_pages_back () =
  let ring = ring ~capacity:10 [ 1; 2; 3; 4; 5 ] in
  let page = V.page ring ~before:(Some 3) ~limit:5 in
  Alcotest.(check (list int)) "below seq 3" [ 2; 1 ] (seqs page);
  Alcotest.(check bool) "the end of the ring" false page.V.more_in_ring
;;

let a_full_ring_lets_the_oldest_go () =
  let ring = ring ~capacity:3 [ 1; 2; 3; 4; 5 ] in
  Alcotest.(check int) "length" 3 (V.length ring);
  Alcotest.(check int) "capacity" 3 (V.capacity ring);
  let page = V.page ring ~before:None ~limit:10 in
  Alcotest.(check (list int)) "the newest three stay" [ 5; 4; 3 ] (seqs page);
  Alcotest.(check bool) "older changes exist only in the file" true page.V.older_in_file;
  Alcotest.(check bool) "nothing older in the ring" false page.V.more_in_ring
;;

let a_limit_below_one_answers_nothing () =
  let page = V.page (ring ~capacity:3 [ 1; 2 ]) ~before:None ~limit:0 in
  Alcotest.(check (list int)) "no entries" [] (seqs page);
  Alcotest.(check bool) "but the ring has some" true page.V.more_in_ring
;;

let () =
  Alcotest.run
    "authz change view"
    [ ( "of_record"
      , [ Alcotest.test_case "invite issued and revoked" `Quick invite_issued_and_revoked
        ; Alcotest.test_case "admin granted and revoked" `Quick admin_granted_and_revoked
        ; Alcotest.test_case "principal changes" `Quick principal_changes
        ; Alcotest.test_case "allowlist changes" `Quick allowlist_changes
        ; Alcotest.test_case "permission set attachment" `Quick attachment_changes
        ; Alcotest.test_case "permission set changes" `Quick permission_set_changes
        ; Alcotest.test_case "mode and recovery" `Quick mode_and_recovery
        ; Alcotest.test_case "a hidden kind shows nothing" `Quick a_hidden_kind_shows_nothing
        ; Alcotest.test_case "an unreadable body" `Quick an_unreadable_body_is_an_error
        ] )
    ; ( "ring"
      , [ Alcotest.test_case "needs room" `Quick a_ring_needs_room
        ; Alcotest.test_case "newest first" `Quick a_page_is_newest_first
        ; Alcotest.test_case "before pages back" `Quick before_pages_back
        ; Alcotest.test_case "full ring lets go" `Quick a_full_ring_lets_the_oldest_go
        ; Alcotest.test_case "limit below one" `Quick a_limit_below_one_answers_nothing
        ] )
    ]
;;
