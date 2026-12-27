open Test_authz_state_fixture

module K = Authz_record.Kind
module L = Authz_log

module Mode = Authz_mode_state
module R = Authz_record
module S = Authz_state

module I = Authz_invite_event

module Pe = Authz_principal_event

module Invites = Authz_invite_state
module People = Authz_principal_state
module Regs = Authz_registration_state

(* ---- the log of a real bootstrap ---- *)

let rec remove_tree path =
  match Unix.lstat path with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> ()
  | { Unix.st_kind = Unix.S_DIR; _ } ->
    Unix.chmod path 0o700;
    Array.iter (fun name -> remove_tree (Filename.concat path name)) (Sys.readdir path);
    Unix.rmdir path
  | { Unix.st_kind = Unix.S_REG | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK; _ }
    -> Sys.remove path
;;

(* The zones of the log and the store are [Eio.Mutex]es, so the case runs in an
   event loop. The base path is 0700, which the owner check of the install
   record needs of the config directory it creates next to it. *)
let test_fresh_bootstrap_log () =
  Eio_main.run (fun _env ->
    let root = Filename.temp_dir "authz-state-" "" in
    Fun.protect
      ~finally:(fun () -> remove_tree root)
      (fun () ->
        let base_path = Filename.concat root "base" in
        Unix.mkdir base_path 0o700;
        (match
           Authz_bootstrap.fresh_bootstrap
             { Authz_bootstrap.base_path
             ; config_dir = Some (Filename.concat root "config")
             ; external_store = Filename.concat (Filename.concat root "store") "external.jsonl"
             ; workspace_id = workspace
             ; now_ms = (fun () -> at_ms)
             }
         with
         | Ok _ -> ()
         | Error error -> Alcotest.failf "bootstrap refused: %s" (Authz_bootstrap.error_to_string error));
        match L.open_at_start ~path:(L.path_of_base_path ~base_path) ~init:S.empty ~step:step with
        | Error error -> Alcotest.failf "the log did not fold: %s" (L.open_error_to_string S.refusal_to_string error)
        | Ok (_log, state, _recovered) ->
          Alcotest.check mode "the workspace of the bootstrap" (Mode.Multi_account workspace) state.S.mode))
;;

module Pae = Authz_provider_account_event
module Pas = Authz_provider_account_state

module Re = Authz_runtime_event

module Ke = Authz_keeper_event
module Ks = Authz_keeper_state

let first_keeper = id_of_string Authz_types.Keeper_id.of_string "keeper-1"

let second_keeper = id_of_string Authz_types.Keeper_id.of_string "keeper-2"

let first_engine_name = id_of_string Authz_types.Engine_name.of_string "kp-engine-1"

let second_engine_name = id_of_string Authz_types.Engine_name.of_string "kp-engine-2"

let third_engine_name = id_of_string Authz_types.Engine_name.of_string "kp-engine-3"

let second_account = id_of_string Authz_types.Provider_account_id.of_string "claude-code-bob"

let bob_runtime = id_of_string Authz_types.Runtime_id.of_string "claude-code-bob.claude-sonnet-5-5"

(* No admission names this id. *)
let stranger = id_of_string Authz_types.User_id.of_string "user-9"

let keeper_record ~author event =
  match Ke.to_body event with
  | Error _ -> Alcotest.fail "fixture Keeper body refused"
  | Ok body -> record_by ~author (Ke.record_kind event) body
;;

let first_policy = id_of_string Authz_types.Policy_id.of_string "policy-1"

let second_policy = id_of_string Authz_types.Policy_id.of_string "policy-2"

let fixture_turn_scope =
  { Authz_types.Authorization_scope.runtimes = Authz_types.Runtime_scope.all
  ; channels =
      Authz_types.Channel_scope.only
        (Authz_types.Channel.Set.of_list Authz_types.Channel.[ Autonomous; Direct ])
  ; allowed_effects = Authz_types.Effect_scope.all
  }
;;

let keeper_made
      ?(keeper_id = first_keeper)
      ?(engine_name = first_engine_name)
      ?(policy_id = first_policy)
      ~by
      ()
  =
  Ke.Made { keeper_id; user_id = by; engine_name; policy_id; turn_scope = fixture_turn_scope }
;;

let assigned ?(keeper_id = first_keeper) runtime_id = Ke.Assigned { keeper_id; runtime_id }

let owned_keepers state user_id =
  List.map
    (fun (keeper_id, (keeper : Ks.keeper)) ->
      ( Authz_types.Keeper_id.to_string keeper_id
      , Option.map Authz_types.Runtime_id.to_string keeper.Ks.runtime ))
    (Authz_keeper.owned state user_id)
;;

(* Plan D1-5: a person makes a Keeper for themselves, once, and gives it only
   a Runtime they own. A Keeper name is a person's own (issue #51073): another
   person makes a Keeper of the same name, and it is another Keeper, with its
   own installation-wide unique engine_name. Both people here are Admins: an
   Admin makes no Keeper for another person, gives no Runtime to the Keeper
   of another person, and gives their own Keeper no Runtime of another
   person. *)
let test_keepers () =
  let check_engine_name_error label expected actual =
    match actual, expected with
    | Error actual, Error expected -> Alcotest.(check bool) label true (actual = expected)
    | Ok _, Ok _ -> ()
    | Error err, Ok _ -> Alcotest.failf "%s: expected Ok, got %s" label (Authz_id.error_to_string err)
    | Ok _, Error err ->
      Alcotest.failf "%s: expected Error %s, got Ok" label (Authz_id.error_to_string err)
  in
  check_engine_name_error
    "empty engine_name rejected"
    (Error Authz_id.Empty)
    (Authz_types.Engine_name.of_string "");
  check_engine_name_error
    "engine_name over 128 bytes rejected"
    (Error Authz_id.Too_long)
    (Authz_types.Engine_name.of_string (String.make 129 'a'));
  check_engine_name_error
    "engine_name with colon rejected"
    (Error (Authz_id.Invalid_byte { index = 2 }))
    (Authz_types.Engine_name.of_string "kp:bad");
  check_engine_name_error
    "engine_name with slash rejected"
    (Error (Authz_id.Invalid_byte { index = 2 }))
    (Authz_types.Engine_name.of_string "kp/bad");
  check_engine_name_error
    "engine_name '.' rejected"
    (Error Authz_id.Path_segment)
    (Authz_types.Engine_name.of_string ".");
  check_engine_name_error
    "engine_name '..' rejected"
    (Error Authz_id.Path_segment)
    (Authz_types.Engine_name.of_string "..");
  check_engine_name_error
    "engine_name store dirname rejected"
    (Error Authz_id.Path_segment)
    (Authz_types.Engine_name.of_string "tool_usage");
  Alcotest.(check bool)
    "128-byte engine_name accepted"
    true
    (Result.is_ok (Authz_types.Engine_name.of_string (String.make 128 'a')));
  let state =
    applied_change "a Keeper" (two_admins ()) (keeper_record ~author:(human user) (keeper_made ~by:user ())) None
  in
  Alcotest.(check (list (pair string (option string))))
    "its owner owns it, with no Runtime yet"
    [ Authz_types.Keeper_id.to_string first_keeper, None ]
    (owned_keepers state user);
  Alcotest.(check int) "another person owns none" 0 (List.length (Authz_keeper.owned state bob));
  (match Ke.to_body (keeper_made ~by:user ()) with
   | Error _ -> Alcotest.fail "the made body was not built"
   | Ok body ->
     Alcotest.(check string)
       "the made body on disk"
       ({|{"event":"made","keeper_id":"|}
        ^ Authz_types.Keeper_id.to_string first_keeper
        ^ {|","user_id":"|}
        ^ Authz_types.User_id.to_string user
        ^ {|","engine_name":"kp-engine-1","policy_id":"policy-1","turn_scope":{"runtimes":"all","channels":["autonomous","direct"],"allowed_effects":"all"}}|})
       (Authz_body.to_string body);
     (match Ke.of_body body with
      | Ok event -> Alcotest.(check bool) "made body read back" true (Ke.equal event (keeper_made ~by:user ()))
      | Error error -> Alcotest.failf "made body refused: %s" (Ke.error_to_string error)));
  let keeper_members_of members =
    record_by ~author:(human user) K.Keeper (body_of_json (`Assoc members))
  in
  let empty_scope =
    `Assoc
      [ "runtimes", `String "all"
      ; "channels", `List [ `String "autonomous"; `String "direct" ]
      ; "allowed_effects", `String "all"
      ]
  in
  refused_as
    "made missing engine_name"
    (two_admins ())
    (keeper_members_of
       [ "event", `String "made"
       ; "keeper_id", `String "keeper-1"
       ; "user_id", `String "user-1"
       ; "policy_id", `String "policy-1"
       ; "turn_scope", empty_scope
       ])
    (S.Keeper_unreadable Ke.Wrong_members);
  refused_as
    "made with members out of order"
    (two_admins ())
    (keeper_members_of
       [ "event", `String "made"
       ; "keeper_id", `String "keeper-1"
       ; "user_id", `String "user-1"
       ; "policy_id", `String "policy-1"
       ; "engine_name", `String "kp-engine-1"
       ; "turn_scope", empty_scope
       ])
    (S.Keeper_unreadable Ke.Wrong_members);
  refused_as
    "made with invalid engine_name"
    (two_admins ())
    (keeper_members_of
       [ "event", `String "made"
       ; "keeper_id", `String "keeper-1"
       ; "user_id", `String "user-1"
       ; "engine_name", `String "kp:bad"
       ; "policy_id", `String "policy-1"
       ; "turn_scope", empty_scope
       ])
    (S.Keeper_unreadable (Ke.Invalid_engine_name (Authz_id.Invalid_byte { index = 2 })));
  Alcotest.(check bool)
    "the name is no Keeper of another person"
    true
    (Option.is_none (Ks.find state.S.keepers ~owner:bob first_keeper));
  (match Ks.find state.S.keepers ~owner:user first_keeper with
   | None -> Alcotest.fail "the Keeper is not in the state"
   | Some keeper ->
     Alcotest.(check string)
       "its engine name"
       "kp-engine-1"
       (Authz_types.Engine_name.to_string keeper.Ks.engine_name);
     Alcotest.(check string)
       "its policy id"
       "policy-1"
       (Authz_types.Policy_id.to_string keeper.Ks.policy_id);
     Alcotest.(check bool)
       "its turn scope"
       true
       (Authz_types.Authorization_scope.equal fixture_turn_scope keeper.Ks.turn_scope));
  (match Ks.find_by_engine_name state.S.keepers "kp-engine-1" with
   | Some (owner, keeper_id, keeper) ->
     Alcotest.(check bool) "found owner" true (Authz_types.User_id.equal owner user);
     Alcotest.(check bool) "found keeper_id" true (Authz_types.Keeper_id.equal keeper_id first_keeper);
     Alcotest.(check string)
       "found keeper policy"
       "policy-1"
       (Authz_types.Policy_id.to_string keeper.Ks.policy_id)
   | None -> Alcotest.fail "find_by_engine_name missed kp-engine-1");
  Alcotest.(check bool)
    "find_by_engine_name returns None for unknown"
    true
    (Option.is_none (Ks.find_by_engine_name state.S.keepers "kp-missing"));
  Alcotest.(check bool)
    "find_by_engine_name returns None for invalid grammar"
    true
    (Option.is_none (Ks.find_by_engine_name state.S.keepers "kp:bad"));
  refused_as
    "made twice"
    state
    (keeper_record
       ~author:(human user)
       (keeper_made ~engine_name:second_engine_name ~policy_id:second_policy ~by:user ()))
    (S.Keeper (Ks.Already_made first_keeper));
  refused_as
    "an engine name another Keeper of the same owner used"
    state
    (keeper_record
       ~author:(human user)
       (keeper_made ~keeper_id:second_keeper ~engine_name:first_engine_name ~policy_id:second_policy ~by:user ()))
    (S.Keeper (Ks.Engine_name_already_used first_engine_name));
  refused_as
    "an engine name another owner tried to reuse"
    state
    (keeper_record
       ~author:(human bob)
       (keeper_made ~keeper_id:first_keeper ~engine_name:first_engine_name ~policy_id:second_policy ~by:bob ()))
    (S.Keeper (Ks.Engine_name_already_used first_engine_name));
  refused_as
    "a policy id another Keeper named"
    state
    (keeper_record
       ~author:(human user)
       (keeper_made ~keeper_id:second_keeper ~engine_name:second_engine_name ~by:user ()))
    (S.Keeper (Ks.Policy_named_before first_policy));
  let both =
    applied_change
      "a Keeper of the same name by another person"
      state
      (keeper_record
         ~author:(human bob)
         (keeper_made ~engine_name:second_engine_name ~policy_id:second_policy ~by:bob ()))
      None
  in
  Alcotest.(check (list (pair string (option string))))
    "the other person owns their Keeper of that name"
    [ Authz_types.Keeper_id.to_string first_keeper, None ]
    (owned_keepers both bob);
  Alcotest.(check (list (pair string (option string))))
    "and the first person still owns theirs"
    [ Authz_types.Keeper_id.to_string first_keeper, None ]
    (owned_keepers both user);
  Alcotest.(check (list string))
    "all keepers returns keepers across all owners"
    [ "kp-engine-1"; "kp-engine-2" ]
    (List.map
       (fun ((_ : Authz_types.User_id.t), (_ : Authz_types.Keeper_id.t), (k : Ks.keeper)) ->
         Authz_types.Engine_name.to_string k.Ks.engine_name)
       (Ks.all both.S.keepers));
  (match Ks.find_by_engine_name both.S.keepers "kp-engine-2" with
   | Some (owner, keeper_id, (_ : Ks.keeper)) ->
     Alcotest.(check bool) "bob found via engine_name" true (Authz_types.User_id.equal owner bob);
     Alcotest.(check bool) "bob keeper_id found" true (Authz_types.Keeper_id.equal keeper_id first_keeper)
   | None -> Alcotest.fail "find_by_engine_name missed kp-engine-2");
  (match Ks.find both.S.keepers ~owner:bob first_keeper with
   | None -> Alcotest.fail "the other person's Keeper is not in the state"
   | Some keeper ->
     Alcotest.(check string)
       "with its own policy"
       (Authz_types.Policy_id.to_string second_policy)
       (Authz_types.Policy_id.to_string keeper.Ks.policy_id));
  refused_as
    "an Admin makes one for another"
    (two_admins ())
    (keeper_record ~author:(human bob) (keeper_made ~by:user ()))
    (S.Keeper (Ks.Made_for_another { author = bob; user_id = user }));
  refused_as
    "a person who never joined"
    (two_admins ())
    (keeper_record ~author:(human stranger) (keeper_made ~by:stranger ()))
    (S.Keeper (Ks.User_not_active stranger));
  refused_as
    "a service"
    (two_admins ())
    (keeper_record
       ~author:(Authz_records.Author.Authenticated (Authz_types.Principal.Service keeper_service))
       (keeper_made ~by:user ()))
    (S.Keeper (Ks.Not_a_human (Authz_types.Principal.Service keeper_service)));
  refused_as
    "a Runtime for a Keeper no record made"
    (two_admins ())
    (keeper_record ~author:(human user) (assigned first_runtime))
    (S.Keeper (Ks.Not_made first_keeper));
  refused_as
    "a Runtime no record made"
    state
    (keeper_record ~author:(human user) (assigned first_runtime))
    (S.Keeper (Ks.Runtime_not_made first_runtime));
  let state =
    List.fold_left
      (fun state (label, record) -> applied_change label state record None)
      state
      [ "a link", account_record ~author:(human user) (linked ~by:user)
      ; "a Runtime", runtime_record ~author:(human user) (made ~by:user ())
      ; ( "a link of the Admin"
        , account_record
            ~author:(human bob)
            (Pae.Linked
               { provider_account_id = second_account
               ; user_id = bob
               ; integration_id = first_integration
               }) )
      ; ( "a Runtime of the Admin"
        , runtime_record
            ~author:(human bob)
            (Re.Made
               { runtime_id = bob_runtime
               ; provider_account_id = second_account
               ; asked = only_a_model
               ; user_id = bob
               ; grant_id = second_grant
               ; self_effects = fixture_self_effects
               }) )
      ; ( "a Keeper of the Admin"
        , keeper_record
            ~author:(human bob)
            (keeper_made
               ~keeper_id:second_keeper
               ~engine_name:third_engine_name
               ~policy_id:second_policy
               ~by:bob
               ()) )
      ]
  in
  refused_as
    "a Runtime of another Admin"
    state
    (keeper_record ~author:(human user) (assigned bob_runtime))
    (S.Keeper
       (Ks.Not_the_owners_runtime
          { keeper_id = first_keeper; runtime_id = bob_runtime; runtime_owner = bob }));
  refused_as
    "the other way round"
    state
    (keeper_record ~author:(human bob) (assigned ~keeper_id:second_keeper first_runtime))
    (S.Keeper
       (Ks.Not_the_owners_runtime
          { keeper_id = second_keeper; runtime_id = first_runtime; runtime_owner = user }));
  refused_as
    "an Admin gives a Runtime to the Keeper of another"
    state
    (keeper_record ~author:(human bob) (assigned bob_runtime))
    (S.Keeper (Ks.Not_made first_keeper));
  let state =
    applied_change
      "a Runtime of the owner"
      state
      (keeper_record ~author:(human user) (assigned first_runtime))
      None
  in
  Alcotest.(check (list (pair string (option string))))
    "its turns run on that Runtime"
    [ ( Authz_types.Keeper_id.to_string first_keeper
      , Some (Authz_types.Runtime_id.to_string first_runtime) )
    ]
    (owned_keepers state user);
  match Ks.find_by_engine_name state.S.keepers "kp-engine-1" with
  | Some (_, _, keeper) ->
    Alcotest.(check (option string))
      "find_by_engine_name reflects assigned runtime"
      (Some (Authz_types.Runtime_id.to_string first_runtime))
      (Option.map Authz_types.Runtime_id.to_string keeper.Ks.runtime)
  | None -> Alcotest.fail "find_by_engine_name missed assigned keeper"
;;

let readers_set readers = Ke.Readers_set { keeper_id = first_keeper; readers }

let keeper_readers state user_id =
  List.map
    (fun (keeper_id, (keeper : Ks.keeper)) ->
      Authz_types.Keeper_id.to_string keeper_id, Ke.readers_to_string keeper.Ks.readers)
    (Authz_keeper.owned state user_id)
;;

(* RFC keeper-events-reach-their-readers D6: a Keeper is made for its owner
   alone, and only its owner puts it in the shared pool or takes it out. A
   readers change names no person, so another person's change finds no Keeper
   of theirs, an Admin's too. *)
let test_keeper_readers () =
  let made =
    applied_change "a Keeper" (two_admins ()) (keeper_record ~author:(human user) (keeper_made ~by:user ())) None
  in
  let first = Authz_types.Keeper_id.to_string first_keeper in
  Alcotest.(check (list (pair string string)))
    "a Keeper is made for its owner alone"
    [ first, "owner_only" ]
    (keeper_readers made user);
  (match Ke.to_body (readers_set Ke.Shared_pool) with
   | Error _ -> Alcotest.fail "the readers body was not built"
   | Ok body ->
     Alcotest.(check string)
       "the readers body on disk"
       ({|{"event":"readers_set","keeper_id":"|} ^ first ^ {|","readers":"shared_pool"}|})
       (Authz_body.to_string body);
     (match Ke.of_body body with
      | Ok event ->
        Alcotest.(check bool) "the readers body read back" true (Ke.equal event (readers_set Ke.Shared_pool))
      | Error error -> Alcotest.failf "the readers body was refused: %s" (Ke.error_to_string error)));
  refused_as
    "a label that is not one of the readers"
    made
    (record_by
       ~author:(human user)
       K.Keeper
       (body_of_json
          (`Assoc
              [ "event", `String "readers_set"; "keeper_id", `String first; "readers", `String "everyone" ])))
    (S.Keeper_unreadable (Ke.Invalid_readers "everyone"));
  refused_as
    "another Admin puts it in the pool"
    made
    (keeper_record ~author:(human bob) (readers_set Ke.Shared_pool))
    (S.Keeper (Ks.Not_made first_keeper));
  refused_as
    "a service"
    made
    (keeper_record
       ~author:(Authz_records.Author.Authenticated (Authz_types.Principal.Service keeper_service))
       (readers_set Ke.Shared_pool))
    (S.Keeper (Ks.Not_a_human (Authz_types.Principal.Service keeper_service)));
  let shared =
    applied_change "into the pool" made (keeper_record ~author:(human user) (readers_set Ke.Shared_pool)) None
  in
  Alcotest.(check (list (pair string string)))
    "its owner put it in the pool"
    [ first, "shared_pool" ]
    (keeper_readers shared user);
  let back =
    applied_change "out of the pool" shared (keeper_record ~author:(human user) (readers_set Ke.Owner_only)) None
  in
  Alcotest.(check (list (pair string string)))
    "and took it out"
    [ first, "owner_only" ]
    (keeper_readers back user)
;;

let test_operator_keeper_ownership () =
  let register = Ke.Operator_registered first_engine_name in
  let register_record = keeper_record ~author:Authz_records.Author.Local_operator register in
  let state = two_admins () in
  let person_record =
    keeper_record ~author:(human user) (keeper_made ~engine_name:first_engine_name ~by:user ())
  in
  let refuse_collision state record =
    refused_as
      "installation-wide engine name already registered"
      state
      record
      (S.Keeper (Ks.Engine_name_already_used first_engine_name))
  in
  let registered = applied_change "operator registers a Keeper" state register_record None in
  Alcotest.(check bool)
    "operator engine name round-trips through the record"
    true
    (Ks.engine_owner registered.S.keepers "kp-engine-1" = Some Ks.Operator);
  Alcotest.(check bool)
    "operator Keeper has no person record"
    true
    (Option.is_none (Ks.find_by_engine_name registered.S.keepers "kp-engine-1"));
  refuse_collision registered person_record;
  refuse_collision registered register_record;
  let coexist =
    applied_change
      "person registers a different engine name"
      registered
      (keeper_record ~author:(human user) (keeper_made ~engine_name:second_engine_name ~by:user ()))
      None
  in
  Alcotest.(check bool)
    "the same state retains both distinct owners"
    true
    (Ks.engine_owner coexist.S.keepers "kp-engine-1" = Some Ks.Operator
     && Ks.engine_owner coexist.S.keepers (Authz_types.Engine_name.to_string second_engine_name)
        = Some (Ks.Person (user, first_keeper)));
  let personal = applied_change "person makes a Keeper" state person_record None in
  refuse_collision personal register_record;
  let wrong_kind = record_by ~author:(human user) K.Keeper register_record.R.body in
  refused_as
    "person Keeper record cannot contain operator registration"
    state
    wrong_kind
    (S.Keeper_unreadable Ke.Wrong_record_kind);
  let wrong_kind =
    record_by ~author:Authz_records.Author.Local_operator K.Operator_keeper person_record.R.body
  in
  refused_as
    "operator Keeper record cannot make a person Keeper"
    state
    wrong_kind
    (S.Keeper_unreadable Ke.Wrong_record_kind);
  (* D3: an authenticated active Admin may also commit Operator_registered,
     while a non-Admin Member cannot. *)
  let admin_register =
    keeper_record ~author:(human user) (Ke.Operator_registered third_engine_name)
  in
  let by_admin = applied_change "Admin registers an operator Keeper" state admin_register None in
  Alcotest.(check bool)
    "Admin-registered operator Keeper has Operator owner"
    true
    (Ks.engine_owner by_admin.S.keepers (Authz_types.Engine_name.to_string third_engine_name)
     = Some Ks.Operator);
  let bob_is_member =
    applied_change
      "revoke bob admin"
      state
      (admin_record ~by:user ~user_id:bob)
      (Some "revoke of principal:human:user-2")
  in
  let member_register =
    keeper_record ~author:(human bob) (Ke.Operator_registered third_engine_name)
  in
  refused_as
    "non-Admin Member cannot register an operator Keeper"
    bob_is_member
    member_register
    (S.Keeper (Ks.Not_a_keeper_author (human bob)))
;;

module Pg = Authz_purge_event
module Pgs = Authz_purge_state

let conversation_of owner : Pg.conversation =
  { owner; conversation_id = id_of_string Authz_types.Conversation_id.of_string "conversation-1" }
;;

let purge_record ~author event =
  match Pg.to_body event with
  | Error _ -> Alcotest.fail "fixture purge body refused"
  | Ok body -> record_by ~author K.Purge body
;;

let copy_word = function
  | Pg.Removed -> "removed"
  | Pg.No_copy -> "none"
  | Pg.May_remain -> "may_remain"
;;

let purge_status state conversation =
  match Pgs.find_conversation state.S.purges conversation with
  | None -> "none"
  | Some (Pgs.Pending { earlier_vendor_copy = None }) -> "pending"
  | Some (Pgs.Pending { earlier_vendor_copy = Some copy }) -> "pending after " ^ copy_word copy
  | Some (Pgs.Purged { vendor_copy }) -> "purged, " ^ copy_word vendor_copy
  | Some (Pgs.Failed { failed_stage = Pg.Folder_not_removed; vendor_copy }) ->
    "failed, " ^ copy_word vendor_copy
;;

(* Plan S1b-3c: the owner starts the purge of their conversation, and only the
   start is a Purge intent. The maintenance ends it, and ends a purge that went
   through once more after a restore. Nobody else writes either. *)
let test_purges_and_their_intent () =
  let conversation = conversation_of user in
  let target = Pg.Keeper_conversation conversation in
  let maintenance = Authz_records.Author.System_maintenance in
  let start = purge_record ~author:(human user) (Pg.Purge_pending { target }) in
  let purged copy =
    purge_record ~author:maintenance (Pg.Purged (Pg.Conversation_purged { conversation; vendor_copy = copy }))
  in
  let failed =
    purge_record
      ~author:maintenance
      (Pg.Purge_failed
         (Pg.Conversation_not_purged
            { conversation; failed_stage = Pg.Folder_not_removed; vendor_copy = Pg.May_remain }))
  in
  let intent = Some "purge of keeper_conversation:user-1/conversation-1" in
  let state = two_admins () in
  refused_as "an end before a start" state (purged Pg.Removed) (S.Purge (Pgs.Not_started target));
  refused_as
    "another's conversation"
    state
    (purge_record ~author:(human bob) (Pg.Purge_pending { target }))
    (S.Purge (Pgs.Not_the_owner { target; author = bob }));
  refused_as
    "a person who never joined"
    state
    (purge_record
       ~author:(human carol)
       (Pg.Purge_pending { target = Pg.Keeper_conversation (conversation_of carol) }))
    (S.Purge (Pgs.User_not_active carol));
  refused_as
    "a start by the maintenance"
    state
    (purge_record ~author:maintenance (Pg.Purge_pending { target }))
    (S.Purge (Pgs.Started_by_the_maintenance target));
  let state = applied_change "a start" state start intent in
  refused_as "a second start" state start (S.Purge (Pgs.Already_pending target));
  refused_as
    "an end by the owner"
    state
    (purge_record
       ~author:(human user)
       (Pg.Purged (Pg.Conversation_purged { conversation; vendor_copy = Pg.Removed })))
    (S.Purge (Pgs.Ended_by_a_principal user));
  let state = applied_change "a failure" state failed None in
  refused_as "an end after a failure" state (purged Pg.Removed) (S.Purge (Pgs.Not_started target));
  let state = applied_change "a start after the failure" state start intent in
  Alcotest.(check string)
    "what the failure wrote of the vendor copy"
    "pending after may_remain"
    (purge_status state conversation);
  let state = applied_change "the end" state (purged Pg.Removed) None in
  refused_as "a start once purged" state start (S.Purge (Pgs.Already_purged target));
  let state = applied_change "the end once more, after a restore" state (purged Pg.No_copy) None in
  Alcotest.(check string) "the last end" "purged, none" (purge_status state conversation)
;;

let account_status_word state provider_account_id =
  match S.provider_account_status state provider_account_id with
  | None -> "not linked"
  | Some Authz_records.Resource_status.Active -> "active"
  | Some Authz_records.Resource_status.Purged -> "purged"
  | Some
      Authz_records.Resource_status.(Disabled | Blocked | Quarantined) -> "another status"
;;

(* Whether a person spends an account now, as a check outside a turn reads
   it. *)
let availability_word state ~by provider_account_id =
  match Authz_provider_account.availability state ~user_id:by provider_account_id with
  | Ok () -> "spent"
  | Error Authz_provider_account.Linked_to_another -> "another's"
  | Error (Authz_provider_account.Defect Authz_decision.Resource_purged) -> "purged"
  | Error
      (Authz_provider_account.Defect
         Authz_decision.(Resource_disabled | Resource_blocked | Resource_quarantined)) ->
    "another defect"
  | Error Authz_provider_account.Reduction_given_up -> "blocked"
;;

(* The accounts of a person as a list shows them
   ({!Authz_provider_account.shown}). *)
let shown_words state ~by =
  List.map
    (fun ({ provider_account_id; kind; blocked } : Authz_provider_account.shown) ->
      Printf.sprintf
        "%s, %s, %s"
        (Authz_types.Provider_account_id.to_string provider_account_id)
        (match kind with
         | Authz_provider_account_state.Login { integration_id } ->
           "a login of " ^ Authz_types.Integration_id.to_string integration_id
         | Authz_provider_account_state.Key { integration_id; generation = _ } ->
           "a key of " ^ Authz_types.Integration_id.to_string integration_id)
        (match blocked with
         | None -> "no removal"
         | Some (Authz_provider_account.Removal Authz_provider_account.Start_given_up) -> "start given up"
         | Some (Authz_provider_account.Removal (Authz_provider_account.Stayed Pg.Key_not_removed)) ->
           "the key stayed"
         | Some (Authz_provider_account.Removal (Authz_provider_account.Stayed Pg.Home_not_removed)) ->
           "the home stayed"
         | Some Authz_provider_account.Replacement_start_given_up -> "replacement start given up"))
    (Authz_provider_account.shown state by)
;;

let account_purge_word state account =
  match Pgs.find_account state.S.purges account with
  | None -> "none"
  | Some Pgs.Account_pending -> "pending"
  | Some Pgs.Account_purged -> "purged"
  | Some (Pgs.Account_failed { failed_stage = Pg.Key_not_removed }) -> "failed, key"
  | Some (Pgs.Account_failed { failed_stage = Pg.Home_not_removed }) -> "failed, home"
;;

(* RFC a-persons-api-key-is-their-own-provider-account 3.6: the owner the log
   links an account to starts its purge, and from the start on the account
   reads as purged, whatever became of the purge. Its start is a Purge intent
   on the credential, the subject a turn decision stands on. *)
let test_account_purges () =
  let account : Pg.account = { owner = user; provider_account_id = key_account } in
  let target = Pg.Provider_account account in
  let maintenance = Authz_records.Author.System_maintenance in
  let start = purge_record ~author:(human user) (Pg.Purge_pending { target }) in
  let purged = purge_record ~author:maintenance (Pg.Purged (Pg.Account_purged { account })) in
  let failed stage =
    purge_record
      ~author:maintenance
      (Pg.Purge_failed (Pg.Account_not_purged { account; failed_stage = stage }))
  in
  let intent = Some "purge of credential:claude-code-key-user" in
  let state =
    applied_change
      "a key link"
      (two_admins ())
      (account_record ~author:(human user) (key_linked ~by:user))
      None
  in
  Alcotest.(check string) "an account before its purge" "active" (account_status_word state key_account);
  Alcotest.(check string) "an account no record linked" "not linked" (account_status_word state first_account);
  let spent_by label state ~owner ~another =
    Alcotest.(check string) (label ^ ", by its owner") owner (availability_word state ~by:user key_account);
    Alcotest.(check string) (label ^ ", by another") another (availability_word state ~by:bob key_account)
  in
  spent_by "an account before its purge" state ~owner:"spent" ~another:"another's";
  (* What a list of the accounts of a person shows (RFC 3.6 and 3.8). *)
  let shown label state expected =
    Alcotest.(check (list string)) (label ^ ", in the list of its owner") expected (shown_words state ~by:user)
  in
  shown "an account before its purge" state [ "claude-code-key-user, a key of claude_code, no removal" ];
  Alcotest.(check (list string)) "the list of another person" [] (shown_words state ~by:bob);
  shown
    "a login account beside it"
    (applied_change "a login link" state (account_record ~author:(human user) (linked ~by:user)) None)
    [ "claude-code-key-user, a key of claude_code, no removal"
    ; "claude-code-user, a login of claude_code, no removal"
    ];
  Alcotest.(check string)
    "an account no record linked, by whoever asks"
    "spent"
    (availability_word state ~by:bob first_account);
  (* The start of a purge that wrote its intent and no record (design 8.3):
     the log has no purge of the account, and its owner does not spend it. *)
  let given_up =
    S.hold_revocations
      state
      [ held ~event:Authz_external_store.Change.Purge (Authz_records.Subject.Credential key_account) ]
  in
  spent_by "an account whose purge start was given up" given_up ~owner:"blocked" ~another:"another's";
  shown "an account whose purge start was given up" given_up [ "claude-code-key-user, a key of claude_code, start given up" ];
  (* The start that was given up blocks its own account and no other. *)
  Alcotest.(check string)
    "another account, while that start is given up"
    "spent"
    (availability_word given_up ~by:user first_account);
  refused_as
    "another's account"
    state
    (purge_record ~author:(human bob) (Pg.Purge_pending { target }))
    (S.Purge (Pgs.Not_the_owner { target; author = bob }));
  let as_bobs = Pg.Provider_account { owner = bob; provider_account_id = key_account } in
  refused_as
    "another's account, named as one's own"
    state
    (purge_record ~author:(human bob) (Pg.Purge_pending { target = as_bobs }))
    (S.Purge (Pgs.Not_the_owner { target = as_bobs; author = bob }));
  (* The owner of the account names it as another's. The log links the
     account to them and not to the owner the target names, so no purge
     starts under that name, and the account is read as before. *)
  refused_as
    "one's own account, named as another's"
    state
    (purge_record ~author:(human user) (Pg.Purge_pending { target = as_bobs }))
    (S.Purge (Pgs.Not_the_owner { target = as_bobs; author = user }));
  let never_linked = Pg.Provider_account { owner = user; provider_account_id = first_account } in
  refused_as
    "an account no record linked"
    state
    (purge_record ~author:(human user) (Pg.Purge_pending { target = never_linked }))
    (S.Purge (Pgs.Not_the_owner { target = never_linked; author = user }));
  refused_as "an end before a start" state purged (S.Purge (Pgs.Not_started target));
  let state = applied_change "a start" state start intent in
  Alcotest.(check string) "an account whose purge is pending" "purged" (account_status_word state key_account);
  spent_by "an account whose purge is pending" state ~owner:"purged" ~another:"another's";
  shown "an account whose purge is pending" state [];
  refused_as "a second start" state start (S.Purge (Pgs.Already_pending target));
  let state = applied_change "a failure" state (failed Pg.Key_not_removed) None in
  Alcotest.(check string) "the stage that failed" "failed, key" (account_purge_word state account);
  Alcotest.(check string) "an account whose purge failed" "purged" (account_status_word state key_account);
  spent_by "an account whose purge failed" state ~owner:"purged" ~another:"another's";
  shown "an account whose purge failed at the key" state [ "claude-code-key-user, a key of claude_code, the key stayed" ];
  refused_as "an end after a failure" state purged (S.Purge (Pgs.Not_started target));
  let state = applied_change "a start after the failure" state start intent in
  let state = applied_change "another failure" state (failed Pg.Home_not_removed) None in
  Alcotest.(check string) "the later stage" "failed, home" (account_purge_word state account);
  shown "an account whose purge failed at the home" state [ "claude-code-key-user, a key of claude_code, the home stayed" ];
  let state = applied_change "a third start" state start intent in
  let state = applied_change "the end" state purged None in
  Alcotest.(check string) "an account whose purge went through" "purged" (account_status_word state key_account);
  spent_by "an account whose purge went through" state ~owner:"purged" ~another:"another's";
  shown "an account whose purge went through" state [];
  refused_as "a start once purged" state start (S.Purge (Pgs.Already_purged target));
  let state = applied_change "the end once more, after a restore" state purged None in
  Alcotest.(check string) "the last end" "purged" (account_purge_word state account)
;;

(* ---- replacing the key of a key account ---- *)

let generation_of value =
  match Authz_types.Key_generation.of_int value with
  | Some generation -> generation
  | None -> Alcotest.failf "fixture generation %d refused" value
;;

let replaced ?(account = key_account) ~by generation =
  Pae.Key_replaced { provider_account_id = account; user_id = by; generation }
;;

let key_generation_word state account =
  match Pas.find state.S.provider_accounts account with
  | Some { Pas.owner = _; kind = Pas.Key { integration_id = _; generation } } ->
    string_of_int (Authz_types.Key_generation.to_int generation)
  | Some { Pas.owner = _; kind = Pas.Login { integration_id = _ } } -> "a login"
  | None -> "not linked"
;;

(* The generation a replacement by this person would follow, or why they
   replace nothing ({!Authz_state.key_to_replace}). *)
let key_to_replace_word state ~by account =
  match S.key_to_replace state ~user_id:by account with
  | Ok generation -> string_of_int (Authz_types.Key_generation.to_int generation)
  | Error refusal -> Pas.refusal_to_string refusal
;;

(* RFC a-persons-api-key-is-their-own-provider-account 3.7: the owner of a
   key account replaces its key with one of the next generation, and no one
   else does. The record is a Credential_replace intent on the credential,
   so a log cut back to before it does not make the key before it the key of
   the account again. An account whose removal began or stopped has no key
   replaced. *)
let test_key_replacements () =
  let credential = Authz_records.Subject.Credential key_account in
  let intent = Some "credential_replace of credential:claude-code-key-user" in
  let first = Authz_types.Key_generation.first in
  let second = generation_of 2 in
  let third = generation_of 3 in
  let replace ?(author = human user) ?(by = user) ?account generation =
    account_record ~author (replaced ?account ~by generation)
  in
  let refused label state record refusal = refused_as label state record (S.Provider_account refusal) in
  let linked_state =
    applied_change
      "a key link"
      (two_admins ())
      (account_record ~author:(human user) (key_linked ~by:user))
      None
  in
  (match Pae.to_body (replaced ~by:user second) with
   | Error _ -> Alcotest.fail "fixture key replacement body refused"
   | Ok body ->
     Alcotest.(check string)
       "the body on disk"
       {|{"event":"key_replaced","provider_account_id":"claude-code-key-user","user_id":"user-1","generation":2}|}
       (Authz_body.to_string body);
     (match Pae.of_body body with
      | Ok event -> Alcotest.(check bool) "read back" true (Pae.equal event (replaced ~by:user second))
      | Error error -> Alcotest.failf "its own body is refused: %s" (Pae.error_to_string error)));
  Alcotest.(check string) "the generation a first replacement follows" "1" (key_to_replace_word linked_state ~by:user key_account);
  let state = applied_change "a replacement" linked_state (replace second) intent in
  Alcotest.(check string) "the generation after a replacement" "2" (key_generation_word state key_account);
  Alcotest.(check string) "its owner spends the account as before" "spent" (availability_word state ~by:user key_account);
  (* The record names the generation after the one held, so a record read
     twice replaces a key once, and a generation is not skipped. *)
  refused "the same record once more" state (replace second) (Pas.Generation_not_next { held = second; given = second });
  refused "a generation that skips one" linked_state (replace third) (Pas.Generation_not_next { held = first; given = third });
  refused "the generation the account holds" linked_state (replace first) (Pas.Generation_not_next { held = first; given = first });
  let state = applied_change "a second replacement" state (replace third) intent in
  Alcotest.(check string) "the generation after two" "3" (key_generation_word state key_account);
  (* Who replaces a key. *)
  refused
    "an Admin replaces the key of another"
    linked_state
    (replace ~author:(human bob) second)
    (Pas.Replaced_for_another { author = bob; user_id = user });
  refused "another's account, as one's own" linked_state (replace ~author:(human bob) ~by:bob second) (Pas.Not_the_owner key_account);
  refused "an account no record linked" linked_state (replace ~account:first_account second) (Pas.Not_linked first_account);
  refused
    "a person who is not active"
    linked_state
    (replace ~author:(human carol) ~by:carol second)
    (Pas.User_not_active carol);
  refused
    "a service"
    linked_state
    (replace ~author:(Authz_records.Author.Authenticated (Authz_types.Principal.Service keeper_service)) second)
    (Pas.Not_a_human (Authz_types.Principal.Service keeper_service));
  let with_login =
    applied_change "a login link" linked_state (account_record ~author:(human user) (linked ~by:user)) None
  in
  refused "a login account" with_login (replace ~account:first_account second) (Pas.Not_a_key_account first_account);
  (* An account whose removal began, or stopped, has no key replaced. *)
  let account : Pg.account = { owner = user; provider_account_id = key_account } in
  let target = Pg.Provider_account account in
  let removal_intent = Some "purge of credential:claude-code-key-user" in
  let pending =
    applied_change
      "a removal starts"
      linked_state
      (purge_record ~author:(human user) (Pg.Purge_pending { target }))
      removal_intent
  in
  refused "an account whose removal is pending" pending (replace second) (Pas.Account_removed key_account);
  let stayed =
    applied_change
      "the removal stops at the key"
      pending
      (purge_record
         ~author:Authz_records.Author.System_maintenance
         (Pg.Purge_failed (Pg.Account_not_purged { account; failed_stage = Pg.Key_not_removed })))
      None
  in
  refused "an account a stage of whose removal stayed" stayed (replace second) (Pas.Removal_stopped key_account);
  let through =
    applied_change
      "a removal goes through"
      pending
      (purge_record ~author:Authz_records.Author.System_maintenance (Pg.Purged (Pg.Account_purged { account })))
      None
  in
  refused "an account that was removed" through (replace second) (Pas.Account_removed key_account);
  let removal_given_up =
    S.hold_revocations linked_state [ held ~event:Authz_external_store.Change.Purge credential ]
  in
  refused
    "an account whose removal start was given up"
    removal_given_up
    (replace second)
    (Pas.Removal_stopped key_account);
  (* Another person learns nothing of the removal of an account: the owner
     is compared first. *)
  refused "another's account whose removal stopped" stayed (replace ~author:(human bob) ~by:bob second) (Pas.Not_the_owner key_account);
  (* The start of a replacement that wrote its intent and no record (design
     8.3) blocks the account. Its list says so, and the replacement asked
     again, which names the block, closes it. *)
  let block =
    held ~aborted:(String.make 64 'b') ~event:Authz_external_store.Change.Credential_replace credential
  in
  let given_up = S.hold_revocations linked_state [ block ] in
  Alcotest.(check string) "an account whose replacement start was given up" "blocked" (availability_word given_up ~by:user key_account);
  Alcotest.(check (list string))
    "in the list of its owner"
    [ "claude-code-key-user, a key of claude_code, replacement start given up" ]
    (shown_words given_up ~by:user);
  Alcotest.(check string) "its key is replaced all the same" "1" (key_to_replace_word given_up ~by:user key_account);
  let again = applied_change "the replacement asked again" given_up (R.closing (replace second) ~closes:[ block.S.aborted ]) intent in
  Alcotest.(check string) "the account after it" "spent" (availability_word again ~by:user key_account);
  Alcotest.(check string) "the generation after it" "2" (key_generation_word again key_account);
  Alcotest.(check (list string))
    "in the list of its owner after it"
    [ "claude-code-key-user, a key of claude_code, no removal" ]
    (shown_words again ~by:user);
  (* A removal that stopped beside it is what the list shows: the account is
     removed next, and its key is not replaced until then. *)
  let both =
    S.hold_revocations
      given_up
      [ held ~aborted:(String.make 64 'c') ~event:Authz_external_store.Change.Purge credential ]
  in
  Alcotest.(check (list string))
    "an account both stopped on, in the list of its owner"
    [ "claude-code-key-user, a key of claude_code, start given up" ]
    (shown_words both ~by:user);
  refused "an account both stopped on" both (replace second) (Pas.Removal_stopped key_account);
  Alcotest.(check string)
    "what its owner is told before a record is written"
    (Pas.refusal_to_string (Pas.Removal_stopped key_account))
    (key_to_replace_word both ~by:user key_account);
  (* A body that names no generation, or one before the first. *)
  let members_of members = record_by ~author:(human user) K.Provider_account (body_of_json (`Assoc members)) in
  let text value = `String value in
  let of_generation generation =
    members_of
      [ "event", text "key_replaced"
      ; "provider_account_id", text "claude-code-key-user"
      ; "user_id", text "user-1"
      ; "generation", generation
      ]
  in
  refused_as "a generation before the first" linked_state (of_generation (`Int 0)) (S.Provider_account_unreadable (Pae.Invalid_generation 0));
  refused_as "a generation that is no integer" linked_state (of_generation (text "2")) (S.Provider_account_unreadable Pae.Wrong_members);
  refused_as
    "a replacement with no generation"
    linked_state
    (members_of
       [ "event", text "key_replaced"
       ; "provider_account_id", text "claude-code-key-user"
       ; "user_id", text "user-1"
       ])
    (S.Provider_account_unreadable Pae.Wrong_members)
;;

module Ps = Authz_permission_set_event
module Psa = Authz_permission_set_attachment_event
module Pss = Authz_permission_set_state

let read_only = id_of_string Authz_types.Permission_set_id.of_string "ps-1"

let other_set = id_of_string Authz_types.Permission_set_id.of_string "ps-2"

let definition_of name permissions =
  let name =
    match Ps.Name.of_string name with
    | Ok name -> name
    | Error _ -> Alcotest.fail "fixture name refused"
  in
  { Ps.name
  ; permissions = Ps.Permissions.of_list permissions
  ; scope =
      { Ps.runtimes = Authz_types.Runtime_scope.all
      ; allowed_effects = Authz_types.Effect_scope.all
      }
  }
;;

let read_only_definition = definition_of "read only" [ Masc_domain.CanReadState ]

let permission_set_record ?at_ms ~by event =
  match Ps.to_body event with
  | Error _ -> Alcotest.fail "fixture permission set refused"
  | Ok body -> record_by ?at_ms ~author:(human by) K.Permission_set body
;;

let attachment_record ~by event =
  match Psa.to_body event with
  | Error _ -> Alcotest.fail "fixture attachment refused"
  | Ok body -> record_by ~author:(human by) K.Permission_set_attachment body
;;

(* user and bob are Admins, and carol joins as a Member through invite-3,
   which user issues. *)
let admins_and_a_member () =
  let member_invite =
    match
      I.to_body
        (I.Issued
           { invite_id = third_invite
           ; token_digest = I.Token_digest.of_token "token-3"
           ; expires_at_ms = at_ms + 1000
           ; role = I.Member
           })
    with
    | Error _ -> Alcotest.fail "fixture invite refused"
    | Ok body -> record_by ~author:(human user) K.Invite body
  in
  let state = step_ok (two_admins ()) member_invite in
  step_ok state (admission_record ~user_id:carol ~identity:(identity_of "333") ~invite:third_invite ())
;;

(* What a request of a Member is judged with: the role and the set they hold in
   [state]. *)
let member_may state user_id permission =
  match
    Auth.check_permission
      ~role:Masc_domain.Worker
      ~narrowing:(Auth.narrowing_of_principal state (Authz_types.Principal.Human user_id))
      ~permission
  with
  | Auth.Permission_allowed -> true
  | Auth.Permission_outside_role | Auth.Permission_outside_set { name = (_ : string) } -> false
;;

let policy_revoke_of user_id =
  Some ("policy_revoke of " ^ Authz_records.Subject.to_string (principal_subject user_id))
;;

(* RFC a-person-is-narrowed-inside-their-role 2.2 and 2.4: an Admin writes a
   set, a Member holds at most one, a disabled holder still holds it, and a
   deleted one holds nothing. An attachment narrows its person, so it takes an
   intent on them. *)
let test_permission_sets () =
  let start = admins_and_a_member () in
  let created = Ps.Created { permission_set_id = read_only; definition = read_only_definition } in
  refused_as
    "a Member writes no set"
    start
    (permission_set_record ~by:carol created)
    (S.Permission_set (Pss.Not_an_admin (human carol)));
  let state = applied_change "an Admin creates a set" start (permission_set_record ~by:user created) None in
  refused_as
    "another set takes no name a set has"
    state
    (permission_set_record
       ~by:user
       (Ps.Created { permission_set_id = other_set; definition = read_only_definition }))
    (S.Permission_set (Pss.Name_taken { name = read_only_definition.Ps.name; holder = read_only }));
  let attach user_id =
    attachment_record ~by:user (Psa.Attached { user_id; permission_set_id = read_only })
  in
  refused_as "an Admin holds no set" state (attach bob) (S.Permission_set (Pss.Holder_is_an_admin bob));
  let state = applied_change "a Member holds it" state (attach carol) (policy_revoke_of carol) in
  let state = step_ok state (principal_record ~by:user (Pe.Disabled { user_id = carol })) in
  let deleted_set = permission_set_record ~by:user (Ps.Deleted { permission_set_id = read_only }) in
  refused_as
    "a disabled holder still holds it"
    state
    deleted_set
    (S.Permission_set (Pss.Still_held { permission_set_id = read_only; holders = [ carol ] }));
  let state =
    step_ok
      state
      (principal_record ~by:user (Pe.Deleted { user_id = carol; identity = identity_of "333" }))
  in
  Alcotest.(check (option string))
    "a deleted principal holds nothing"
    None
    (Option.map
       Authz_types.Permission_set_id.to_string
       (Pss.held_by state.S.permission_sets carol));
  let state = applied_change "nobody holds it, so it goes" state deleted_set None in
  refused_as
    "its id is not given again"
    state
    (permission_set_record ~by:user created)
    (S.Permission_set (Pss.Already_created read_only))
;;

(* Another set takes the place of the first in the one record, so there is no
   state in which carol has the whole role again. The set she holds already is
   taken too: a record of it is how an Admin closes the block of an attachment
   that was given up (design 8.3). *)
let test_an_attachment_replaces_the_set_of_the_person () =
  let attach permission_set_id =
    attachment_record ~by:user (Psa.Attached { user_id = carol; permission_set_id })
  in
  let state =
    List.fold_left
      step_ok
      (admins_and_a_member ())
      [ permission_set_record
          ~by:user
          (Ps.Created { permission_set_id = read_only; definition = read_only_definition })
      ; permission_set_record
          ~by:user
          (Ps.Created
             { permission_set_id = other_set; definition = definition_of "votes" [ Masc_domain.CanVote ] })
      ; attach read_only
      ]
  in
  let replaced =
    applied_change "another set in the place of the first" state (attach other_set) (policy_revoke_of carol)
  in
  Alcotest.(check bool) "she votes" true (member_may replaced carol Masc_domain.CanVote);
  Alcotest.(check bool) "she reads no more" false (member_may replaced carol Masc_domain.CanReadState);
  Alcotest.(check bool)
    "and has not the rest of her role"
    false
    (member_may replaced carol Masc_domain.CanAddTask);
  let given_up =
    held ~event:Authz_external_store.Change.Policy_revoke (principal_subject carol)
  in
  let blocked = S.hold_revocations replaced [ given_up ] in
  Alcotest.(check bool) "given up" true (S.attachment_given_up blocked carol);
  let closed =
    applied_change
      "the set she holds, once more"
      blocked
      (R.closing (attach other_set) ~closes:[ given_up.S.aborted ])
      (policy_revoke_of carol)
  in
  Alcotest.(check bool) "closed" false (S.attachment_given_up closed carol);
  Alcotest.(check bool) "she still votes" true (member_may closed carol Masc_domain.CanVote);
  Alcotest.(check bool)
    "and has not the rest of her role"
    false
    (member_may closed carol Masc_domain.CanAddTask)
;;

(* An invitation and an entry that give the set read_only. *)
let narrowed_invite ~by id token =
  match
    I.to_body
      (I.Issued_narrowed
         { invite_id = id
         ; token_digest = I.Token_digest.of_token token
         ; expires_at_ms = at_ms + 1000
         ; permission_set_id = read_only
         })
  with
  | Error _ -> Alcotest.fail "fixture invite refused"
  | Ok body -> record_by ~author:(human by) K.Invite body
;;

let narrowed_entry ~by identity =
  registration_record
    ~by
    (Reg.Registered_narrowed
       { registration_id = first_registration; identity; permission_set_id = read_only })
;;

let admins_and_a_set () =
  step_ok
    (admins_and_a_member ())
    (permission_set_record
       ~by:user
       (Ps.Created { permission_set_id = read_only; definition = read_only_definition }))
;;

(* erin holds the set of her way in in the very state that has her, so no
   request of hers is answered with the whole role. *)
let test_a_person_joins_with_the_set_of_their_way_in () =
  let joins label way_in admission =
    let let_in = applied_change label (admins_and_a_set ()) way_in None in
    let joined =
      applied_change
        (label ^ ", the admission")
        let_in
        admission
        (Some ("grant of " ^ Authz_records.Subject.to_string (principal_subject erin)))
    in
    Alcotest.(check bool) (label ^ ", she reads") true (member_may joined erin Masc_domain.CanReadState);
    Alcotest.(check bool)
      (label ^ ", she adds no task")
      false
      (member_may joined erin Masc_domain.CanAddTask)
  in
  joins
    "an invitation"
    (narrowed_invite ~by:user fourth_invite "token-4")
    (admission_record ~user_id:erin ~identity:dana_identity ~invite:fourth_invite ());
  joins
    "an entry of the allowlist"
    (narrowed_entry ~by:user dana_identity)
    (registration_admission ~user_id:erin dana_identity)
;;

(* A way in through a set that does not exist would let nobody in, so it is not
   written. Who may not write one is told that, and nothing of the sets. *)
let test_a_way_in_names_a_set_that_exists () =
  let state = admins_and_a_member () in
  let unknown = S.Permission_set (Pss.Unknown_permission_set read_only) in
  refused_as "an invitation" state (narrowed_invite ~by:user fourth_invite "token-4") unknown;
  refused_as "an entry" state (narrowed_entry ~by:user dana_identity) unknown;
  refused_as
    "an invitation by a Member"
    state
    (narrowed_invite ~by:carol fourth_invite "token-4")
    (S.Invite (Invites.Author_is_not_an_admin (Authz_types.Principal.Human carol)));
  refused_as
    "an entry by a Member"
    state
    (narrowed_entry ~by:carol dana_identity)
    (S.Registration (Regs.Author_is_not_an_admin (Authz_types.Principal.Human carol)))
;;

(* A set that somebody can still join with stays: they would join with the
   whole role, or not at all. Once nobody can, it goes, and an admission that
   names it makes nobody. *)
let test_a_set_stays_while_somebody_can_join_with_it () =
  let deleted ?at_ms () =
    permission_set_record ?at_ms ~by:user (Ps.Deleted { permission_set_id = read_only })
  in
  let still_named invitations registrations =
    S.Permission_set
      (Pss.Still_named
         { permission_set_id = read_only; ways_in = { Pss.invitations; registrations } })
  in
  let invited = step_ok (admins_and_a_set ()) (narrowed_invite ~by:bob fourth_invite "token-4") in
  let both = step_ok invited (narrowed_entry ~by:user dana_identity) in
  refused_as
    "an open invitation and an open entry"
    both
    (deleted ())
    (still_named [ fourth_invite ] [ first_registration ]);
  let entry_only = step_ok both (revoke_record ~closes:[] fourth_invite) in
  refused_as "the entry alone" entry_only (deleted ()) (still_named [] [ first_registration ]);
  let (_ : S.t) =
    applied_change "neither" (step_ok entry_only (removed_by ~by:user)) (deleted ()) None
  in
  let join ?at_ms () =
    admission_record ?at_ms ~user_id:erin ~identity:dana_identity ~invite:fourth_invite ()
  in
  let expires_at_ms = at_ms + 1000 in
  let expired = step_ok invited (deleted ~at_ms:expires_at_ms ()) in
  refused_as
    "the invitation expired, and lets nobody in"
    expired
    (join ~at_ms:expires_at_ms ())
    (S.Admission
       (People.Invitation
          (Invites.Invitation_expired
             { invite_id = fourth_invite; expires_at_ms; at_ms = expires_at_ms })));
  let issuer_ended = step_ok invited (admin_record ~by:user ~user_id:bob) in
  refused_as
    "its issuer ended, and an admission without the set makes nobody"
    (step_ok issuer_ended (deleted ()))
    (join ())
    (S.Permission_set (Pss.Unknown_permission_set read_only))
;;

(* The log of an installation from before a way in could name a set: its
   invitations and entries say nothing of one, and an Admin gave a person
   another set with a detachment and an attachment. It leads where it led. *)
let test_a_log_from_before_the_narrowed_ways_in () =
  let text value = `String value in
  let by_user kind members = record_by ~author:(human user) kind (body_of_json (`Assoc members)) in
  let attachment = attachment_record ~by:user in
  let state =
    List.fold_left
      step_ok
      (two_admins ())
      [ permission_set_record
          ~by:user
          (Ps.Created { permission_set_id = read_only; definition = read_only_definition })
      ; permission_set_record
          ~by:user
          (Ps.Created
             { permission_set_id = other_set; definition = definition_of "votes" [ Masc_domain.CanVote ] })
      ; by_user
          K.Invite
          [ "event", text "issued"
          ; "invite_id", text "invite-3"
          ; "token_digest", text (I.Token_digest.to_hex (I.Token_digest.of_token "token-3"))
          ; "expires_at_ms", `Int (at_ms + 1000)
          ; "role", text "member"
          ]
      ; admission_record ~user_id:carol ~identity:(identity_of "333") ~invite:third_invite ()
      ; attachment (Psa.Attached { user_id = carol; permission_set_id = read_only })
      ; attachment (Psa.Detached { user_id = carol })
      ; attachment (Psa.Attached { user_id = carol; permission_set_id = other_set })
      ; by_user
          K.Registration
          [ "event", text "registered"
          ; "registration_id", text "registration-1"
          ; "identity", `Assoc [ "provider", text "google"; "sub", text "444" ]
          ]
      ; permission_set_record ~by:user (Ps.Deleted { permission_set_id = read_only })
      ; registration_admission ~user_id:erin dana_identity
      ]
  in
  Alcotest.(check bool) "carol votes" true (member_may state carol Masc_domain.CanVote);
  Alcotest.(check bool) "and does not read" false (member_may state carol Masc_domain.CanReadState);
  Alcotest.(check bool) "erin has the whole role" true (member_may state erin Masc_domain.CanAddTask)
;;

(* A revision that never reached the log may have allowed less. So the set keeps
   no permission until an Admin revises it again, which also closes the block
   when the set stays as it was. The block goes with the set, as nobody could
   close it any more. *)
let test_a_set_whose_revision_was_given_up () =
  let set = Authz_records.Subject.Permission_set read_only in
  let given_up = held ~event:Authz_external_store.Change.Policy_revoke set in
  let written = permission_set_record ~by:user in
  let attachment = attachment_record ~by:user in
  let reads state = member_may state carol Masc_domain.CanReadState in
  let state =
    List.fold_left
      step_ok
      (admins_and_a_member ())
      [ written (Ps.Created { permission_set_id = read_only; definition = read_only_definition })
      ; attachment (Psa.Attached { user_id = carol; permission_set_id = read_only })
      ]
  in
  Alcotest.(check bool) "the set keeps reading" true (reads state);
  let blocked = S.hold_revocations state [ given_up ] in
  Alcotest.(check bool) "not while its revision is given up" false (reads blocked);
  let revised =
    applied_change
      "a revision takes an intent on the set"
      blocked
      (R.closing
         (written (Ps.Revised { permission_set_id = read_only; definition = read_only_definition }))
         ~closes:[ given_up.S.aborted ])
      (Some ("policy_revoke of " ^ Authz_records.Subject.to_string set))
  in
  Alcotest.(check bool) "it keeps reading again" true (reads revised);
  let deleted =
    List.fold_left
      step_ok
      blocked
      [ attachment (Psa.Detached { user_id = carol })
      ; written (Ps.Deleted { permission_set_id = read_only })
      ]
  in
  Alcotest.(check (list string)) "no block stays behind a deleted set" [] (held_digests deleted)
;;

let suites =
  [ ( "keepers"
    , [ Alcotest.test_case "made by their owner, given their Runtimes" `Quick test_keepers
      ; Alcotest.test_case "who reads them is their owner's choice" `Quick test_keeper_readers
      ; Alcotest.test_case "operator names share the ownership index" `Quick test_operator_keeper_ownership
      ] )
  ; ( "purges"
    , [ Alcotest.test_case "started by the owner, ended by the maintenance" `Quick test_purges_and_their_intent
      ; Alcotest.test_case "of an account, by the owner the log links it to" `Quick test_account_purges
      ; Alcotest.test_case "the key of an account is replaced by its owner" `Quick test_key_replacements
      ] )
  ; ( "permission sets"
    , [ Alcotest.test_case "written by an Admin, held by a Member" `Quick test_permission_sets
      ; Alcotest.test_case "another set in one record" `Quick
          test_an_attachment_replaces_the_set_of_the_person
      ; Alcotest.test_case "a person joins with one" `Quick
          test_a_person_joins_with_the_set_of_their_way_in
      ; Alcotest.test_case "a way in names one that exists" `Quick
          test_a_way_in_names_a_set_that_exists
      ; Alcotest.test_case "stays while somebody can join with it" `Quick
          test_a_set_stays_while_somebody_can_join_with_it
      ; Alcotest.test_case "a log from before the narrowed ways in" `Quick
          test_a_log_from_before_the_narrowed_ways_in
      ; Alcotest.test_case "a revision that was given up" `Quick
            test_a_set_whose_revision_was_given_up
      ] )
  ; ( "log"
    , [ Alcotest.test_case "of a real bootstrap" `Quick test_fresh_bootstrap_log
      ] )
  ]
