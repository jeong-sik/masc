(* Whether a CLI may start on an account in a multi-account process, by the
   access the preview publishes. The zone is on real files, made by the real
   bootstrap, and holds two persons whose accounts, Runtimes and Keepers the
   real writers recorded. The homes are spelled by the layout and captured as
   a client captures them. The access is published once per process, so the
   executable has one case and it runs in order. *)

open Authz_types
module Access = Runtime_account_access
module Account = Runtime_official_account
module Layout = Runtime_account_home_layout
module B = Authz_bootstrap
module E = Authz_invite_event
module Z = Authz_zone

let get = function
  | Ok value -> value
  | Error _ -> Alcotest.fail "a fixture value was refused"
;;

let get_text = function
  | Ok value -> value
  | Error detail -> Alcotest.failf "a fixture step failed: %s" detail
;;

let start_ms = 1_700_000_000_000
let workspace = get (Workspace_id.of_string "workspace-1")

let rec remove_tree path =
  match Unix.lstat path with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> ()
  | { Unix.st_kind = Unix.S_DIR; _ } ->
    Array.iter (fun name -> remove_tree (Filename.concat path name)) (Sys.readdir path);
    Unix.rmdir path
  | { Unix.st_kind = Unix.S_REG | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK; _ }
    -> Sys.remove path
;;

let commit zone ~author ~kind body =
  match Z.commit zone { Z.author; kind; body } with
  | Ok (_ : Z.committed) -> ()
  | Error error -> Alcotest.failf "a record was refused: %s" (Z.error_detail error)
;;

type person =
  { user_id : User_id.t
  ; account : Provider_account_id.t
  ; runtime : Runtime_id.t
  ; keeper : string
  ; runtime_root : string  (** The runtime root of the person's namespace. *)
  ; home : string  (** The Claude Code home of [account], as the layout spells it. *)
  }

(* A Runtime of the person on [account] and a Keeper on that Runtime, each
   through its writer. *)
let runtime_and_keeper zone ~user_id ~account ~name =
  let runtime = get (Runtime_id.of_string ("account-" ^ name ^ ".model")) in
  (match
     Authz_runtime.make
       zone
       ~user_id
       ~provider_account_id:account
       ~runtime_id:runtime
       ~self_effects:Effect.(Set.of_list [ Read_state; Invoke_model; Use_tool ])
       ~draw:(fun () -> "grant-" ^ name)
   with
   | Ok (_ : Grant_id.t) -> ()
   | Error error -> Alcotest.fail (Authz_runtime.error_detail error));
  let keeper = "keeper-" ^ name in
  let keeper_id = get (Keeper_id.of_string keeper) in
  let turn_scope =
    { Authorization_scope.runtimes = Runtime_scope.all
    ; channels = Channel_scope.only (Channel.Set.of_list Channel.[ Autonomous; Direct ])
    ; allowed_effects = Effect_scope.all
    }
  in
  (match
     Authz_keeper.make
       zone
       ~user_id
       ~keeper_id
       ~turn_scope
       ~draw:(fun () -> "policy-" ^ name)
       ~draw_engine_name:(fun () -> "kp-" ^ name)
   with
   | Ok () -> ()
   | Error error -> Alcotest.fail (Authz_keeper.error_detail error));
  (match Authz_keeper.assign zone ~user_id ~keeper_id ~runtime_id:runtime with
   | Ok () -> ()
   | Error error -> Alcotest.fail (Authz_keeper.error_detail error));
  runtime, keeper
;;

(* The Claude Code home of [account] under [runtime_root], as the layout
   spells it, made. *)
let claude_home ~runtime_root account =
  let home =
    get_text
      (Layout.home ~runtime_root Layout.Claude_home ~account_id:(Provider_account_id.to_string account))
  in
  Fs_compat.mkdir_p home;
  home
;;

(* The Codex home of [account] under [runtime_root], as the layout spells it,
   made. *)
let codex_home ~runtime_root account =
  let home =
    get_text
      (Layout.home ~runtime_root Layout.Codex_home ~account_id:(Provider_account_id.to_string account))
  in
  Fs_compat.mkdir_p home;
  home
;;

(* One person joins through an invitation, links one account, makes a Runtime
   on it, and makes a Keeper on that Runtime, each through its writer. *)
let person
    ?(role = E.Admin)
    ?(inviter = Authz_records.Author.Local_operator)
    zone
    ~base_path
    ~name
    ~hex
  =
  let user_id = get (User_id.of_string (String.make 32 hex)) in
  let invite_id = get (Invite_id.of_string ("invite-" ^ name)) in
  let namespace = get (Account_home_namespace.of_string ("ns-" ^ name)) in
  commit
    zone
    ~author:inviter
    ~kind:Authz_record.Kind.Invite
    (get
       (E.to_body
          (E.Issued
             { invite_id
             ; token_digest = E.Token_digest.of_token ("token-" ^ name)
             ; expires_at_ms = start_ms + 3_600_000
             ; role
             })));
  commit
    zone
    ~author:(Authz_records.Author.Authenticated (Principal.Human user_id))
    ~kind:Authz_record.Kind.Admission
    (get
       (Authz_admission_event.to_body
          { Authz_admission_event.user_id
          ; identity = get (Authz_external_identity.google ~sub:name)
          ; through = Authz_admission_event.Invite invite_id
          ; membership = { workspace_id = workspace; account_home_namespace = namespace }
          }));
  let account = get (Provider_account_id.of_string ("account-" ^ name)) in
  (match
     Authz_provider_account.link
       zone
       ~user_id
       ~provider_account_id:account
       ~integration_id:(get (Integration_id.of_string "claude_code"))
   with
   | Ok () -> ()
   | Error error -> Alcotest.fail (Authz_provider_account.error_to_string error));
  let runtime, keeper = runtime_and_keeper zone ~user_id ~account ~name in
  let runtime_root = Layout.person_runtime_root ~base_path ~namespace in
  Fs_compat.mkdir_p runtime_root;
  let home = claude_home ~runtime_root account in
  { user_id; account; runtime; keeper; runtime_root; home }
;;

let captured home =
  get_text (Account.capture ~client:Account.Claude_code ~declaration:(Some home))
;;

(* The account of [home] on the key of [key_file]. *)
let captured_on_key home ~key_file =
  match Account.capture_on_key ~declaration:(Some home) ~key_file with
  | Ok account -> account
  | Error (Account.Key_not_read error) ->
    Alcotest.failf "the key was not read: %s" (Runtime_api_key_file.read_error_to_string error)
  | Error (Account.Key_not_captured detail) -> Alcotest.failf "the account was not captured: %s" detail
;;

let allowed label request captured =
  match Access.authorize request (Access.seal captured) with
  | Ok authorized ->
    Alcotest.(check bool)
      (label ^ ": the authorized account is the one sealed")
      true
      (Account.same (Access.account authorized) captured)
  | Error refusal -> Alcotest.failf "%s: refused: %s" label (Access.refusal_to_string refusal)
;;

let refused label request captured expected =
  match Access.authorize request (Access.seal captured) with
  | Ok (_ : Account.claude_code Access.authorized) -> Alcotest.failf "%s: authorized" label
  | Error refusal ->
    if not (expected refusal)
    then
      Alcotest.failf "%s: refused for another reason: %s" label (Access.refusal_to_string refusal)
;;

let refused_sealed (type c) label request (sealed : c Access.sealed) expected =
  match Access.authorize request sealed with
  | Ok (_ : c Access.authorized) -> Alcotest.failf "%s: authorized" label
  | Error refusal ->
    if not (expected refusal)
    then
      Alcotest.failf "%s: refused for another reason: %s" label (Access.refusal_to_string refusal)
;;

(* What the judgment says of a client on the Codex home [home], captured as
   the home is now. *)
let codex_judged request home =
  match
    Access.authorize
      request
      (Access.seal (get_text (Account.capture ~client:Account.Codex ~declaration:(Some home))))
  with
  | Ok (_ : Account.codex Access.authorized) -> Ok ()
  | Error refusal -> Error refusal
;;

(* The judgment of a turn before its account is read ({!Access.admit}). *)
let admitted label request =
  match Access.admit request with
  | Ok () -> ()
  | Error refusal -> Alcotest.failf "%s: not admitted: %s" label (Access.refusal_to_string refusal)
;;

let not_admitted label request expected =
  match Access.admit request with
  | Ok () -> Alcotest.failf "%s: admitted" label
  | Error refusal ->
    if not (expected refusal)
    then
      Alcotest.failf "%s: refused for another reason: %s" label (Access.refusal_to_string refusal)
;;

let turn
      (who : person)
      ?(channel = Channel.Autonomous)
      ?(stored_scope = Authorization_scope.all)
      ?(pat = Pat_binding.Not_pat)
      ?(runtime = who.runtime)
      ?(keeper = who.keeper)
      ()
  =
  Access.Keeper_turn
    { owner = who.user_id
    ; keeper_id = get (Keeper_id.of_string keeper)
    ; channel
    ; stored_scope
    ; pat
    ; runtime_id = Runtime_id.to_string runtime
    }
;;

(* The name both persons give a Keeper of their own. *)
let shared_keeper = "keeper-shared"

let make_shared_keeper zone (who : person) ~policy =
  let keeper_id = get (Keeper_id.of_string shared_keeper) in
  let turn_scope =
    { Authorization_scope.runtimes = Runtime_scope.all
    ; channels = Channel_scope.only (Channel.Set.of_list Channel.[ Autonomous; Direct ])
    ; allowed_effects = Effect_scope.all
    }
  in
  (match
     Authz_keeper.make
       zone
       ~user_id:who.user_id
       ~keeper_id
       ~turn_scope
       ~draw:(fun () -> policy)
       ~draw_engine_name:(fun () -> "kp-" ^ policy)
   with
   | Ok () -> ()
   | Error error -> Alcotest.fail (Authz_keeper.error_detail error));
  match Authz_keeper.assign zone ~user_id:who.user_id ~keeper_id ~runtime_id:who.runtime with
  | Ok () -> ()
  | Error error -> Alcotest.fail (Authz_keeper.error_detail error)
;;

(* A personal access token whose scope covers a direct turn of [who]'s Keeper:
   the Runtime, the [Direct] channel, and the effects a turn asks for. Each
   argument replaces one dimension. *)
let turn_pat
      (who : person)
      ?(runtimes = Runtime_scope.only (Runtime_id.Set.singleton who.runtime))
      ?(channels = Channel_scope.only (Channel.Set.singleton Channel.Direct))
      ?(effects = Effect.[ Invoke_model; Use_tool ])
      ?expires_at
      ()
  =
  Pat_binding.Pat
    { Pat_scope.scope =
        { Authorization_scope.runtimes
        ; channels
        ; allowed_effects = Effect_scope.only (Effect.Set.of_list effects)
        }
    ; expires_at
    }
;;

let denied expected = function
  | Access.Turn_refused (Authz_keeper_turn.Denied reason) -> expected reason
  | _ -> false
;;

let own (who : person) ?(account = who.account) () =
  Access.Own_account { user_id = who.user_id; provider_account_id = account }
;;

(* An API runtime as the runtime table materializes it: an OpenAI-compatible
   endpoint on [port] with the credential its operator declared. "operator" is
   a reserved top-level runtime.toml name since #57928, so the endpoint is
   declared under [providers.operator_api]. *)
let api_runtime ~port =
  let toml =
    Printf.sprintf
      {|
[runtime]
default = "main"
[providers.operator_api]
display-name = "Operator endpoint"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:%d/v1"
[providers.operator_api.credentials]
type = "inline"
value = "operator-key"

[runtime.orders.main]
steps = [{ service = "operator_api", model = "first" }]

[runtime.services.operator_api.models.first]
max-context = 4096
tools-support = true
streaming = true

[runtime.services.operator_api.models.first.capabilities]
supports-tool-choice = true
|}
      port
  in
  match Runtime_toml.parse_string toml with
  | Error _ -> Alcotest.fail "the API runtime fixture does not parse"
  | Ok config ->
    (match config.Runtime_schema.bindings with
     | [ binding ] ->
       (match Runtime_instance.of_binding config binding with
        | Ok runtime -> runtime
        | Error reason -> Alcotest.fail (Runtime_config_error.string_of_drop_reason reason))
     | [] | _ :: _ :: _ -> Alcotest.fail "the API runtime fixture declares one binding")
;;

let rec make_dirs path =
  if not (Sys.file_exists path)
  then (
    make_dirs (Filename.dirname path);
    Unix.mkdir path 0o700)
;;

(* Sets [name] to [value] while [f] runs. OCaml has no unsetenv, so a variable
   that was not set goes back to the empty value. *)
let with_env name value f =
  let previous = Option.value (Sys.getenv_opt name) ~default:"" in
  Unix.putenv name value;
  Fun.protect ~finally:(fun () -> Unix.putenv name previous) f
;;

let test_multi_account () =
  Eio_main.run (fun env ->
    let root = Filename.temp_dir "runtime-account-access-multi-" "" in
    Fun.protect
      ~finally:(fun () -> remove_tree root)
      (fun () ->
        let base_path = Filename.concat root "base" in
        Unix.mkdir base_path 0o700;
        let store = Filename.concat (Filename.concat root "store") "external.jsonl" in
        let now_ms () = start_ms in
        (match
           B.fresh_bootstrap
             { B.base_path
             ; config_dir = Some (Filename.concat root "config")
             ; external_store = store
             ; workspace_id = workspace
             ; now_ms
             }
         with
         | Ok (_ : B.completed) -> ()
         | Error error -> Alcotest.failf "bootstrap refused: %s" (B.error_to_string error));
        let zone =
          match
            Z.open_at_start ~changes:None
              ~now_ms
              ~log_path:(Authz_log.path_of_base_path ~base_path)
              ~store_path:store
          with
          | Ok zone -> zone
          | Error error -> Alcotest.failf "zone not opened: %s" (Z.open_error_to_string error)
        in
        let alice = person zone ~base_path ~name:"alice" ~hex:'a' in
        let bob = person zone ~base_path ~name:"bob" ~hex:'b' in
        make_shared_keeper zone alice ~policy:"policy-shared-alice";
        make_shared_keeper zone bob ~policy:"policy-shared-bob";
        let alice_account = captured alice.home in
        refused "before the publication" (own alice ()) alice_account (function
          | Access.Not_published -> true
          | _ -> false);
        (match
           Access.publish
             (Access.Multi_account
                { zone; base_path; now = (fun () -> Float.of_int start_ms /. 1000.) })
         with
         | Ok published ->
           Alcotest.(check string)
             "the published access is of the base path it was given"
             base_path
             (Access.published_base_path published)
         | Error error -> Alcotest.fail (Access.publish_error_to_string error));
        (* A person checks and verifies their own account. *)
        allowed "the person's own account" (own alice ()) alice_account;
        refused
          "another account of the person"
          (own alice ~account:bob.account ())
          alice_account
          (function
            | Access.Not_the_account_home _ -> true
            | _ -> false);
        refused "the account of another person" (own bob ~account:alice.account ()) alice_account
          (function
          | Access.Not_the_account_home _ -> true
          | _ -> false);
        let carol = get (User_id.of_string (String.make 32 'c')) in
        refused
          "a person the log does not have"
          (Access.Own_account { user_id = carol; provider_account_id = alice.account })
          alice_account
          (function
            | Access.Not_active _ -> true
            | _ -> false);
        (* A Keeper turn runs on the account of the Runtime its owner gave it. *)
        allowed "a turn of the person's Keeper" (turn alice ()) alice_account;
        (* The Codex home of a person asks the environment of the server for
           nothing: a client starts on it until its config.toml names a
           variable. *)
        let alice_codex = codex_home ~runtime_root:alice.runtime_root alice.account in
        let on_the_codex_home =
          [ "the person's own account", own alice (); "a turn of the person's Keeper", turn alice () ]
        in
        List.iter
          (fun (label, request) ->
             match codex_judged request alice_codex with
             | Ok () -> ()
             | Error refusal ->
               Alcotest.failf
                 "%s on a Codex home that names no variable: refused: %s"
                 label
                 (Access.refusal_to_string refusal))
          on_the_codex_home;
        Out_channel.with_open_bin (Filename.concat alice_codex "config.toml") (fun channel ->
          Out_channel.output_string
            channel
            "[model_providers.made_up]\nname = \"made up\"\nenv_key = \"MADE_UP_NAME\"\n");
        List.iter
          (fun (label, request) ->
             match codex_judged request alice_codex with
             | Error (Access.Home_asks_for_environment account) ->
               Alcotest.(check bool)
                 (label ^ ": the refusal names the account of the home")
                 true
                 (Provider_account_id.equal account alice.account)
             | Ok () ->
               Alcotest.failf "%s on a Codex home that names a variable: authorized" label
             | Error refusal ->
               Alcotest.failf
                 "%s on a Codex home that names a variable: refused for another reason: %s"
                 label
                 (Access.refusal_to_string refusal))
          on_the_codex_home;
        (* The home is judged before what it asks for, so the answer to
           another person says nothing of the configuration of this home. *)
        List.iter
          (fun (label, request) ->
             match codex_judged request alice_codex with
             | Error (Access.Not_the_account_home account) ->
               Alcotest.(check bool)
                 (label ^ ": the refusal names the account that was asked for")
                 true
                 (Provider_account_id.equal account bob.account)
             | Ok () ->
               Alcotest.failf "%s on the Codex home of another person: authorized" label
             | Error refusal ->
               Alcotest.failf
                 "%s on the Codex home of another person: refused for another reason: %s"
                 label
                 (Access.refusal_to_string refusal))
          [ "another person's own account", own bob ()
          ; "a turn of another person's Keeper", turn bob ()
          ];
        allowed "a direct turn" (turn alice ~channel:Channel.Direct ()) alice_account;
        (* A turn that a personal access token asked for runs inside the scope
           of that token. *)
        let by_pat pat = turn alice ~channel:Channel.Direct ~pat () in
        allowed "a direct turn by a token that covers it" (by_pat (turn_pat alice ())) alice_account;
        allowed
          "a token of every Runtime"
          (by_pat (turn_pat alice ~runtimes:Runtime_scope.all ()))
          alice_account;
        refused
          "a token that manages Keepers and calls no model"
          (by_pat (turn_pat alice ~effects:Effect.[ Manage_own_keeper; Read_state ] ()))
          alice_account
          (denied (function
             | Authz_decision.Effects_out_of_scope { missing; cut_by } ->
               Effect.Set.equal missing (Effect.Set.of_list Effect.[ Invoke_model; Use_tool ])
               && cut_by = [ Authz_decision.Pat_scope ]
             | _ -> false));
        refused
          "a token that calls the model and uses no tool"
          (by_pat (turn_pat alice ~effects:Effect.[ Invoke_model ] ()))
          alice_account
          (denied (function
             | Authz_decision.Effects_out_of_scope { missing; cut_by } ->
               Effect.Set.equal missing (Effect.Set.singleton Effect.Use_tool)
               && cut_by = [ Authz_decision.Pat_scope ]
             | _ -> false));
        refused
          "a token of another channel"
          (by_pat
             (turn_pat
                alice
                ~channels:(Channel_scope.only (Channel.Set.singleton Channel.Schedule))
                ()))
          alice_account
          (denied (function
             | Authz_decision.Channel_out_of_scope [ Authz_decision.Pat_scope ] -> true
             | _ -> false));
        refused
          "a token of another Runtime"
          (by_pat
             (turn_pat alice ~runtimes:(Runtime_scope.only (Runtime_id.Set.singleton bob.runtime)) ()))
          alice_account
          (denied (function
             | Authz_decision.Runtime_out_of_scope [ Authz_decision.Pat_scope ] -> true
             | _ -> false));
        refused
          "a token that expired"
          (by_pat (turn_pat alice ~expires_at:(Float.of_int start_ms /. 1000.) ()))
          alice_account
          (denied (function
             | Authz_decision.Pat_expired -> true
             | _ -> false));
        (* A server asks whether the log gives the turn before it takes the
           call of the account, so a turn the log refuses holds no call. *)
        admitted "a direct turn by a token that covers it, before its account" (by_pat (turn_pat alice ()));
        not_admitted
          "a token of another Runtime, before its account"
          (by_pat
             (turn_pat alice ~runtimes:(Runtime_scope.only (Runtime_id.Set.singleton bob.runtime)) ()))
          (denied (function
             | Authz_decision.Runtime_out_of_scope [ Authz_decision.Pat_scope ] -> true
             | _ -> false));
        (* RFC a-person-is-narrowed-inside-their-role L4: a Member's attached
           permission set narrows even their own Runtime and effects, while an
           unattached Member and a promoted Admin are unaffected. *)
        let admin_author = Authz_records.Author.Authenticated (Principal.Human alice.user_id) in
        let ps_member =
          person ~role:E.Member ~inviter:admin_author zone ~base_path ~name:"ps-member" ~hex:'8'
        in
        let ps_member_account = captured ps_member.home in
        allowed
          "unattached Member runs turn on own Runtime"
          (turn ps_member ~channel:Channel.Direct ())
          ps_member_account;
        let ps_other_rt_id = get (Permission_set_id.of_string "ps-other-runtime-only") in
        let ps_other_rt_name =
          get (Authz_permission_set_event.Name.of_string "other runtime only")
        in
        commit
          zone
          ~author:admin_author
          ~kind:Authz_record.Kind.Permission_set
          (get
             (Authz_permission_set_event.to_body
                (Authz_permission_set_event.Created
                   { permission_set_id = ps_other_rt_id
                   ; definition =
                       { name = ps_other_rt_name
                       ; permissions = Authz_permission_set_event.Permissions.of_list []
                       ; scope =
                           { runtimes = Runtime_scope.only (Runtime_id.Set.singleton bob.runtime)
                           ; allowed_effects = Effect_scope.all
                           }
                       }
                   })));
        commit
          zone
          ~author:admin_author
          ~kind:Authz_record.Kind.Permission_set_attachment
          (get
             (Authz_permission_set_attachment_event.to_body
                (Authz_permission_set_attachment_event.Attached
                   { user_id = ps_member.user_id; permission_set_id = ps_other_rt_id })));
        refused
          "permission set cuts Member's own Runtime"
          (turn ps_member ~channel:Channel.Direct ())
          ps_member_account
          (denied (function
             | Authz_decision.Runtime_out_of_scope [ Authz_decision.Permission_set ] -> true
             | _ -> false));
        (* Revising the set to allow the Runtime but omit Use_tool cuts by Permission_set on effects. *)
        commit
          zone
          ~author:admin_author
          ~kind:Authz_record.Kind.Permission_set
          (get
             (Authz_permission_set_event.to_body
                (Authz_permission_set_event.Revised
                   { permission_set_id = ps_other_rt_id
                   ; definition =
                       { name = ps_other_rt_name
                       ; permissions = Authz_permission_set_event.Permissions.of_list []
                       ; scope =
                           { runtimes = Runtime_scope.only (Runtime_id.Set.singleton ps_member.runtime)
                           ; allowed_effects =
                               Effect_scope.only (Effect.Set.singleton Effect.Invoke_model)
                           }
                       }
                   })));
        refused
          "permission set cuts Member's turn effects"
          (turn ps_member ~channel:Channel.Direct ())
          ps_member_account
          (denied (function
             | Authz_decision.Effects_out_of_scope { missing; cut_by } ->
               Effect.Set.equal missing (Effect.Set.singleton Effect.Use_tool)
               && cut_by = [ Authz_decision.Permission_set ]
             | _ -> false));
        (* Promoting the Member to Admin lifts runtime narrowing; revoking restores it. *)
        commit
          zone
          ~author:admin_author
          ~kind:Authz_record.Kind.Admin_assignment
          (get
             (Authz_admin_event.to_body (Authz_admin_event.Granted { user_id = ps_member.user_id })));
        allowed
          "promoted Admin ignores dormant permission set runtime scope"
          (turn ps_member ~channel:Channel.Direct ())
          ps_member_account;
        commit
          zone
          ~author:admin_author
          ~kind:Authz_record.Kind.Admin_assignment
          (get
             (Authz_admin_event.to_body
                (Authz_admin_event.Revoked
                   { user_id = ps_member.user_id; cause = Authz_admin_event.Operational })));
        refused
          "demoted Member re-enforces dormant permission set runtime scope"
          (turn ps_member ~channel:Channel.Direct ())
          ps_member_account
          (denied (function
             | Authz_decision.Effects_out_of_scope { missing; cut_by } ->
               Effect.Set.equal missing (Effect.Set.singleton Effect.Use_tool)
               && cut_by = [ Authz_decision.Permission_set ]
             | _ -> false));
        not_admitted
          "a token that expired, before its account"
          (by_pat (turn_pat alice ~expires_at:(Float.of_int start_ms /. 1000.) ()))
          (denied (function
             | Authz_decision.Pat_expired -> true
             | _ -> false));
        not_admitted
          "a turn on a Runtime the Keeper is not on, before its account"
          (turn alice ~runtime:bob.runtime ())
          (function
            | Access.Not_the_assigned_runtime _ -> true
            | _ -> false);
        (* What only the account tells is left to the call. *)
        admitted "a request for one's own account, which the call judges whole" (own alice ());
        refused "a turn of another person's Keeper" (turn bob ()) alice_account (function
          | Access.Not_the_account_home _ -> true
          | _ -> false);
        refused
          "a turn on another Runtime"
          (turn alice ~runtime:bob.runtime ())
          alice_account
          (function
            | Access.Not_the_assigned_runtime _ -> true
            | _ -> false);
        refused
          "a channel the policy does not name"
          (turn alice ~channel:Channel.Delegate ())
          alice_account
          (function
            | Access.Turn_refused (Authz_keeper_turn.Denied _) -> true
            | _ -> false);
        let not_made = function
          | Access.Turn_refused (Authz_keeper_turn.Keeper_not_made _) -> true
          | _ -> false
        in
        refused "a Keeper no record made" (turn alice ~keeper:"keeper-nobody" ()) alice_account not_made;
        (* A Keeper is its owner's: the name of another person's Keeper names
           nothing of the person who asks. *)
        refused
          "another person's Keeper asked for as one's own"
          (turn alice ~keeper:bob.keeper ())
          alice_account
          not_made;
        (* Two persons each made a Keeper of one name, and each runs their
           own, on their own Runtime and account (issue #51073). *)
        allowed "the person's Keeper of the shared name" (turn alice ~keeper:shared_keeper ()) alice_account;
        allowed
          "the other person's Keeper of the shared name"
          (turn bob ~keeper:shared_keeper ())
          (captured bob.home);
        refused
          "the other person's Keeper of the shared name on this person's account"
          (turn bob ~keeper:shared_keeper ())
          alice_account
          (function
            | Access.Not_the_account_home _ -> true
            | _ -> false);
        (* A lane runs Keepers of the operator, and multi-account mode has
           none. *)
        refused
          "a Keeper of the operator"
          (Access.Operator_keeper_turn
             { keeper_name = alice.keeper; runtime_id = Some (Runtime_id.to_string alice.runtime) })
          alice_account
          (function
            | Access.No_operator_keeper name -> String.equal name alice.keeper
            | _ -> false);
        (* No operator owns the account of a person, and an inherited home
           carries the credentials of the process environment. *)
        refused "an operator call" Access.Operator_call alice_account (function
          | Access.No_operator -> true
          | _ -> false);
        let inherited =
          get_text (Account.capture ~client:Account.Claude_code ~declaration:None)
        in
        refused "an inherited home" (own alice ()) inherited (function
          | Access.Not_a_declared_home -> true
          | _ -> false);
        (* The spelling of a home is the identity of its account: the layout
           spells every home from the real path of the runtime root, a
           declaration keeps its spelling, and another spelling of the same
           directory is another account. *)
        let link = Filename.concat root "alice-home-link" in
        Unix.symlink alice.home link;
        refused "another spelling of her home" (own alice ()) (captured link) (function
          | Access.Not_the_account_home _ -> true
          | _ -> false);
        (* #55931: concurrent Operator + Person Keepers in Multi_account.
           Host accounts are STRICTLY DENIED to Person Keeper turns and
           Own_account calls, and denied to unregistered/spoofed Operator keeper
           turns; registered Operator Keepers and Operator_call are allowed on
           host accounts while remaining strictly isolated from Person homes and
           Person runtimes. *)
        let op_keeper_name = "op-keeper-55931" in
        (match
           Authz_keeper.register_operator
             zone
             ~author:Authz_records.Author.Local_operator
             (get (Engine_name.of_string op_keeper_name))
         with
         | Ok () -> ()
         | Error err -> Alcotest.fail (Authz_keeper.error_detail err));
        let op_turn =
          Access.Operator_keeper_turn
            { keeper_name = op_keeper_name; runtime_id = Some "operator_api.first" }
        in
        let op_home = Filename.concat root "operator-claude-home" in
        Fs_compat.mkdir_p op_home;
        let op_account = captured op_home in
        allowed "registered Operator Keeper on operator home" op_turn op_account;
        allowed "Operator_call on operator home" Access.Operator_call op_account;
        refused
          "registered Operator Keeper on Person home"
          op_turn
          alice_account
          (function
            | Access.Operator_cannot_use_person_home -> true
            | _ -> false);
        refused
          "registered Operator Keeper on Person runtime"
          (Access.Operator_keeper_turn
             { keeper_name = op_keeper_name; runtime_id = Some (Runtime_id.to_string alice.runtime) })
          op_account
          (function
            | Access.Operator_cannot_use_person_runtime id -> Runtime_id.equal id alice.runtime
            | _ -> false);
        List.iter
          (fun client ->
            (match Access.authorize_host_without_request client with
             | Ok (_ : Access.host_account) ->
               Alcotest.fail "a host client asked with no request was allowed in Multi_account"
             | Error (Access.Host_account refused_client) when refused_client = client -> ()
             | Error refusal ->
               Alcotest.failf
                 "a host client asked with no request was refused for another reason: %s"
                 (Access.refusal_to_string refusal));
            (* A Fusion seat names no request and is refused like one. The
               one-shot answer of an exact-output lane, the Librarian's among
               them, is the operator's call and gets the host account. *)
            (match
               Masc.Fusion_official_client.For_testing.host_account
                 ~caller:Masc.Fusion_official_client.Unnamed
                 client
             with
             | Error (Access.Host_account refused_client) when refused_client = client -> ()
             | Error refusal ->
               Alcotest.failf
                 "an unnamed run was refused for another reason: %s"
                 (Access.refusal_to_string refusal)
             | Ok (_ : Access.host_account) ->
               Alcotest.fail "an unnamed run got a host client in Multi_account");
            (match
               Masc.Fusion_official_client.For_testing.host_account
                 ~caller:Masc.Fusion_official_client.Operator
                 client
             with
             | Ok (_ : Access.host_account) -> ()
             | Error refusal ->
               Alcotest.failf
                 "an exact-lane one-shot was refused a host client: %s"
                 (Access.refusal_to_string refusal));
            List.iter
              (fun (label, req) ->
                match Access.authorize_host_for req client with
                | Ok (_ : Access.host_account) ->
                  Alcotest.failf "%s was allowed a host client" label
                | Error (Access.Host_account refused_client) when refused_client = client -> ()
                | Error refusal ->
                  Alcotest.failf
                    "%s refused for another reason: %s"
                    label
                    (Access.refusal_to_string refusal))
              [ "Person Keeper turn", turn alice (); "Person Own_account", own alice () ];
            (match
               Access.authorize_host_for
                 (Access.Operator_keeper_turn
                    { keeper_name = alice.keeper; runtime_id = Some "operator_api.first" })
                 client
             with
             | Error (Access.No_operator_keeper name) when String.equal name alice.keeper -> ()
             | Error refusal ->
               Alcotest.failf
                 "unregistered operator host request refused for another reason: %s"
                 (Access.refusal_to_string refusal)
             | Ok (_ : Access.host_account) ->
               Alcotest.fail "unregistered operator keeper got host access");
            List.iter
              (fun (label, req) ->
                match Access.authorize_host_for req client with
                | Ok (_ : Access.host_account) -> ()
                | Error refusal ->
                  Alcotest.failf
                    "%s refused host client: %s"
                    label
                    (Access.refusal_to_string refusal))
              [ "registered Operator Keeper", op_turn; "Operator_call", Access.Operator_call ])
          (List.map
             (fun driver -> Access.Acp_client driver)
             Runtime_acp_client.all_drivers
           @ Access.
               [ Api_provider
               ; Files_api
               ; Replacement_catalog
               ; Web_search
               ; Systemone_cloud
               ; Voice_endpoint
               ]);
        List.iter
          (fun (label, req) ->
            match Access.host_access_for req with
            | Error Access.Host_not_shared -> ()
            | Error Access.Host_unpublished ->
              Alcotest.failf "%s: multi-account access was not published" label
            | Ok (_ : Access.host_account) ->
              Alcotest.failf "%s was granted host_access_for" label)
          [ "Person Keeper turn", turn alice ()
          ; "Person Own_account", own alice ()
          ; ( "unregistered Operator Keeper"
            , Access.Operator_keeper_turn
                { keeper_name = alice.keeper; runtime_id = Some "operator_api.first" } )
          ];
        List.iter
          (fun (label, req) ->
            match Access.host_access_for req with
            | Ok (_ : Access.host_account) -> ()
            | Error Access.Host_unpublished ->
              Alcotest.failf "%s: multi-account access was not published" label
            | Error Access.Host_not_shared ->
              Alcotest.failf "%s was refused host_access_for" label)
          [ "registered Operator Keeper", op_turn; "Operator_call", Access.Operator_call ];
        (* An API runtime of the table is sealed. A Person turn or Own_account is
           strictly refused on Host_api (0 TCP connections), while a registered
           Operator Keeper or Operator_call is authorized on Host_api. *)
        Eio.Switch.run (fun sw ->
          let connections = Atomic.make 0 in
          let listening =
            Eio.Net.listen
              ~sw
              ~backlog:5
              ~reuse_addr:true
              env#net
              (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0))
          in
          Eio.Fiber.fork_daemon ~sw (fun () ->
            while true do
              Eio.Net.accept_fork ~sw listening ~on_error:(fun _ -> ()) (fun _flow _addr ->
                Atomic.incr connections)
            done);
          let port =
            match Eio.Net.listening_addr listening with
            | `Tcp (_, port) -> port
            | `Unix _ -> Alcotest.fail "the endpoint is not a TCP socket"
          in
          let runtime = api_runtime ~port in
          let sealed =
            match runtime.Runtime_instance.execution with
            | Runtime_execution.Agent_core sealed -> sealed
            | Runtime_execution.Codex_app_server _
            | Runtime_execution.Claude_code _
            | Runtime_execution.Acp _ -> Alcotest.fail "the API runtime fixture is not Agent Core"
          in
          (match Access.authorize_api_for (turn alice ()) sealed with
           | Error (Access.Host_account Access.Api_provider) -> ()
           | Error refusal ->
             Alcotest.failf
               "Person turn on Host_api refused for another reason: %s"
               (Access.refusal_to_string refusal)
           | Ok (_ : Llm_provider.Provider_config.t) ->
             Alcotest.fail "Person turn was allowed Host_api");
          (match Access.authorize_api_for op_turn sealed with
           | Ok (_ : Llm_provider.Provider_config.t) -> ()
           | Error refusal ->
             Alcotest.failf
               "registered Operator Keeper refused Host_api: %s"
               (Access.refusal_to_string refusal));
          Alcotest.(check string)
            "a reader of the declaration sees no credential"
            ""
            ((Access.api_declaration sealed).Llm_provider.Provider_config.api_key :> string);
          let verified =
            Runtime_verification.verify_as_command
              ~env
              ~sw
              ~private_dir:(Filename.temp_dir ~temp_dir:root "verify-" "")
              ~timeout_s:5.
              ~account_request:(own alice ())
              runtime
          in
          (match verified.Runtime_verification.failure with
           | Some failure ->
             Alcotest.(check string)
               "Person verification of Host API runtime is refused for the account"
               "account_not_authorized"
               (Runtime_verification.failure_code failure)
           | None -> Alcotest.fail "Person verification of a Host API runtime ran");
          (* Outside the table (plan D4b). Request-blind host-key callers stay
             closed in Multi_account so no Person Keeper turn can reach host
             credentials through them. *)
          (* The Files API of masc_file_* is called with DEEPSEEK_API_KEY. A
             person's Keeper is refused before the key is read; a registered
             Operator Keeper reads it, and an empty key ends the call before
             any request. *)
          let files_error ~keeper_name =
            let files =
              with_env "DEEPSEEK_API_KEY" "" (fun () ->
                Eio_context.with_test_env
                  ~net:env#net
                  ~clock:env#clock
                  ~mono_clock:env#mono_clock
                  ~sw
                  (fun () ->
                    Masc.Keeper_tool_in_process_runtime.handle_masc_file_with_outcome
                      ~account_request:(Access.keeper_tool_request ~keeper_name)
                      ~name:"masc_file_list"
                      ~args:(`Assoc [])
                      ()))
            in
            match Yojson.Safe.from_string files.Masc.Keeper_tool_execution.raw_output with
            | `Assoc fields ->
              (match List.assoc_opt "error" fields with
               | Some (`String error) -> Some error
               | Some _ | None -> None)
            | _ -> Alcotest.fail "the Files API answered no JSON object"
          in
          Alcotest.(check (option string))
            "the Files API is refused to a person's Keeper"
            (Some (Access.refusal_to_string (Access.No_operator_keeper alice.keeper)))
            (files_error ~keeper_name:alice.keeper);
          Alcotest.(check (option string))
            "the Files API reads the key for an Operator Keeper"
            (Some "masc_file requires the DEEPSEEK_API_KEY environment variable")
            (files_error ~keeper_name:op_keeper_name);
          (* A full replacement catalog carries its own providers and their
             credentials, so its request-blind registry build stays refused. *)
          let replacement =
            with_env
              Runtime.agent_core_model_catalog_env_var_name
              (Filename.concat root "replacement-catalog.json")
              (fun () -> Runtime.exact_output_resolver_catalog ~turned_off_ids:[] ~exact_output_lane_decls:[] [])
          in
          (match replacement with
           | Error (Access.Host_account Access.Replacement_catalog) -> ()
           | Error refusal ->
             Alcotest.failf
               "the replacement catalog was refused for another reason: %s"
               (Access.refusal_to_string refusal)
           | Ok (_ : Runtime.exact_output_catalog) ->
             Alcotest.fail "the replacement catalog was allowed");
          (* TypeSafe AI: a person's turn and Person Keepers' gates are refused
             with Host_account_not_shared; the operator's view of the lane and
             registered Operator Keepers are admitted via host_access_for. *)
          let jev_key_variable = "MASC_TEST_D4C_JEV_KEY" in
          let found_policy = Runtime_typesafeai_policy.current () in
          let shipped_policy =
            match Runtime_toml.shipped_typesafeai () with
            | Ok policy -> policy
            | Error _ -> Alcotest.fail "this build's runtime.toml cannot supply [typesafeai]"
          in
          let lane, operator_lane, person_gates, health, op_gate =
            with_env jev_key_variable "jev-key" (fun () ->
              Runtime_typesafeai_policy.publish
                { shipped_policy with
                  destinations =
                    ( { (fst shipped_policy.Runtime_schema.destinations) with
                        endpoint = Printf.sprintf "http://127.0.0.1:%d/v1/systemone" port
                      ; api_key_env = jev_key_variable
                      }
                    , [] )
                ; context_review = true
                };
              Fun.protect
                ~finally:(fun () -> Runtime_typesafeai_policy.publish found_policy)
                (fun () ->
                  ( Masc.Typesafeai_config.lane_destinations ~account_request:(turn alice ())
                  , Masc.Typesafeai_config.lane_destinations ~account_request:Access.Operator_call
                  , [ ( "Person Board attention"
                      , Masc.Typesafeai_config.board_attention_destinations ~keeper_id:"kp-alice" )
                    ; ( "Person context review"
                      , Masc.Typesafeai_config.context_review_destinations ~keeper_id:"kp-alice" )
                    ]
                  , Server_typesafeai_health.health_json ()
                  , Masc.Typesafeai_config.board_attention_destinations ~keeper_id:op_keeper_name )))
          in
          List.iter
            (fun (label, destinations) ->
              match destinations with
              | Error Masc.Typesafeai_config.Host_account_not_shared -> ()
              | Error reason ->
                Alcotest.failf
                  "%s was refused for another reason: %s"
                  label
                  (Masc.Typesafeai_config.unavailable_reason_to_string reason)
              | Ok (_ : Masc.Typesafeai_config.destinations) ->
                Alcotest.failf "%s was given a destination with the key of the host" label)
            (("a person's view of the lane", lane) :: person_gates);
          (match operator_lane with
           | Ok (_ : Masc.Typesafeai_config.destinations) -> ()
           | Error reason ->
             Alcotest.failf
               "the operator's view of the lane was refused: %s"
               (Masc.Typesafeai_config.unavailable_reason_to_string reason));
          Alcotest.(check bool)
            "the health of the lane is the operator's view and is not disabled"
            true
            (match health with
             | `Assoc fields ->
               (match List.assoc_opt "status" fields, List.assoc_opt "reason" fields with
                | Some (`String status), None -> not (String.equal status "disabled")
                | _ -> false)
             | _ -> false);
          (match op_gate with
           | Ok (_ : Masc.Typesafeai_config.destinations) -> ()
           | Error reason ->
             Alcotest.failf
               "Operator Keeper Board attention refused: %s"
               (Masc.Typesafeai_config.unavailable_reason_to_string reason));
          (* MASC tools that send with a key of the host (plan D4d). Web
             search (direct handle, keeper enrichment path, and Lane Add-on
             runner) refuses host-key providers to a person before any network
             request; SystemOne cloud and Voice endpoints do the same. *)
          let person_keeper = Masc.Lane_addon_sources.Keeper alice.keeper in
          let web_search, keeper_web_search, addon_search =
            with_env "MASC_WEB_SEARCH_PROVIDER_ORDER" "brave" (fun () ->
              with_env "BRAVE_SEARCH_API_KEY" "brave-key" (fun () ->
                ( Masc.Tool_misc_web_search.handle
                    ~host:(Access.authorize_host_for (turn alice ()) Access.Web_search)
                    ~tool_name:"masc_web_search"
                    ~start_time:(Tool_timing.start ())
                    (`Assoc [ "query", `String "multi-account" ])
                , Masc.Tool_misc_web_enrichment.handle
                    ~base_path
                    ~host:(Masc.Lane_addon_sources.host_account_for person_keeper Access.Web_search)
                    ~tool_name:"masc_web_search"
                    ~start_time:(Tool_timing.start ())
                    (`Assoc [ "query", `String "person-keeper-web-search" ])
                , Masc.Tool_misc_web_search.addon_search_runner
                    ~access:person_keeper
                    ~query:"multi-account"
                    ~limit:None )))
          in
          (* Tavily, whose address no runtime.toml of the repository names:
             the Operator Keeper's search fails on it before any request. *)
          let operator_web_search =
            with_env "MASC_WEB_SEARCH_PROVIDER_ORDER" "tavily" (fun () ->
              with_env "TAVILY_API_KEY" "tavily-key" (fun () ->
                Masc.Tool_misc_web_search.handle
                  ~host:
                    (Masc.Lane_addon_sources.host_account_for
                       (Masc.Lane_addon_sources.Keeper op_keeper_name)
                       Access.Web_search)
                  ~tool_name:"masc_web_search"
                  ~start_time:(Tool_timing.start ())
                  (`Assoc [ "query", `String "operator-keeper-web-search" ])))
          in
          let web_refusal = Access.refusal_to_string (Access.Host_account Access.Web_search) in
          let keeper_web_refusal =
            Access.refusal_to_string (Access.No_operator_keeper alice.keeper)
          in
          List.iter
            (fun (label, refusal, result) ->
              Alcotest.(check bool)
                (label ^ " is refused as a policy")
                true
                (Tool_result.failure_class result = Some Tool_result.Policy_rejection);
              Alcotest.(check bool)
                (label ^ " names the refusal")
                true
                (String.starts_with ~prefix:refusal (Tool_result.message result)))
            [ "a person's web search", web_refusal, web_search
            ; "a person Keeper's masc_web_search", keeper_web_refusal, keeper_web_search
            ];
          (match addon_search with
           | Error message ->
             Alcotest.(check bool)
               "the Lane Add-on web search of a person's Keeper names the refusal"
               true
               (String.starts_with ~prefix:keeper_web_refusal message)
           | Ok _ -> Alcotest.fail "the Lane Add-on web search was answered");
          (* The Operator Keeper is sent the key: Tavily fails in the chain on
             its unset address, not on the account. *)
          Alcotest.(check bool)
            "an Operator Keeper's web search is not refused as a policy"
            false
            (Tool_result.failure_class operator_web_search = Some Tool_result.Policy_rejection);
          Alcotest.(check bool)
            "an Operator Keeper's web search reaches the keyed provider"
            true
            (String.starts_with
               ~prefix:"all web search providers failed: tavily: config:"
               (Tool_result.message operator_web_search));
          (* An answer is kept per access to the keys of the host: the
             operator's answer is not served to a refused caller, nor one
             refused caller's answer to a caller refused for another reason,
             whose refusal names another Keeper. The simulator answers with
             [title], so an answer served from the cache keeps the title of
             the call that stored it. *)
          let searched_title ~host ~title =
            let result =
              with_env "MASC_WEB_SEARCH_CACHE_TTL_SEC" "900" (fun () ->
                Masc.Tool_misc_web_search.with_simulated_search_for_test
                  ~outcomes:[ "brave", `Hits [ title, "https://example.com/" ^ title, "row" ] ]
                  (fun () ->
                    Masc.Tool_misc_web_search.handle
                      ~host
                      ~tool_name:"masc_web_search"
                      ~start_time:(Tool_timing.start ())
                      (`Assoc [ "query", `String "an answer kept per access" ])))
            in
            let data = Yojson.Safe.to_string (Tool_result.data result) in
            let has title =
              let n = String.length title in
              let rec at i =
                i + n <= String.length data && (String.equal (String.sub data i n) title || at (i + 1))
              in
              at 0
            in
            List.filter has [ "operator-row"; "refused-row"; "other-keeper-row"; "never-asked-row" ]
          in
          let operator_host =
            Masc.Lane_addon_sources.host_account_for
              Masc.Lane_addon_sources.Operator_configuration
              Access.Web_search
          in
          Alcotest.(check (list string))
            "the operator is answered by the provider"
            [ "operator-row" ]
            (searched_title ~host:operator_host ~title:"operator-row");
          Alcotest.(check (list string))
            "a refused caller is not served the operator's answer"
            [ "refused-row" ]
            (searched_title
               ~host:(Error (Access.No_operator_keeper alice.keeper))
               ~title:"refused-row");
          Alcotest.(check (list string))
            "a caller refused for another Keeper is not served that answer"
            [ "other-keeper-row" ]
            (searched_title
               ~host:(Error (Access.No_operator_keeper "another-keeper"))
               ~title:"other-keeper-row");
          Alcotest.(check (list string))
            "the same refusal is served the answer kept for it"
            [ "refused-row" ]
            (searched_title
               ~host:(Error (Access.No_operator_keeper alice.keeper))
               ~title:"never-asked-row");
          let module Systemone = Masc.Tool_local_runtime_systemone in
          let systemone_cloud caller =
            with_env Systemone.cloud_key_env "cloud-key" (fun () ->
              Systemone.decide
                ~caller
                ~timeout_sec:5
                { Systemone.model = "clef:cloud"
                ; state = "a multi-account process"
                ; questions =
                    [ ( "risk"
                      , Systemone.Noul
                          { instructions = "Is it risky?"
                          ; true_description = None
                          ; false_description = None
                          } )
                    ]
                }
                Systemone.Cloud)
          in
          let systemone_refusal = Access.refusal_to_string (Access.Host_account Access.Systemone_cloud) in
          List.iter
            (fun (label, caller, expected) ->
              match systemone_cloud caller with
              | Error message -> Alcotest.(check string) label expected message
              | Ok (_ : Yojson.Safe.t) -> Alcotest.failf "%s: SystemOne answered" label)
            [ ( "the cloud backend of SystemOne is refused to an unknown caller"
              , Masc.Lane_addon_sources.Unauthenticated
              , systemone_refusal )
            ; ( "the cloud backend of SystemOne is refused to a person's Keeper"
              , person_keeper
              , keeper_web_refusal )
            ];
          (* The Operator Keeper passes the account check and reads the key;
             no address of the cloud backend is declared here, so it stops
             before any request. *)
          (match systemone_cloud (Masc.Lane_addon_sources.Keeper op_keeper_name) with
           | Error message ->
             Alcotest.(check bool)
               "the cloud backend of SystemOne stops at its address for an Operator Keeper"
               true
               (String.equal
                  message
                  "no runtime configuration is loaded, so no Ollama address is known"
                || String.starts_with
                     ~prefix:"runtime.toml declares no [providers.ollama_cloud]"
                     message)
           | Ok (_ : Yojson.Safe.t) ->
             Alcotest.fail "the cloud backend of SystemOne answered without an address");
          let voice_endpoint =
            { Voice_config.id = "voice-d4d"
            ; kind = Voice_config.Elevenlabs_direct
            ; base_url = Some (Printf.sprintf "http://127.0.0.1:%d" port)
            ; mcp_url = None
            ; health_url = None
            ; api_key_env = Some "MASC_TEST_D4D_VOICE_KEY"
            ; enabled = true
            ; timeout_seconds = Some 1.
            ; default_voice = Some "voice"
            ; agent_voices = []
            ; command = None
            ; model = None
            }
          in
          let person_turn = turn alice () in
          let voices, spoken, person_tool_key, operator_tool_key =
            with_env "MASC_TEST_D4D_VOICE_KEY" "voice-key" (fun () ->
              ( Masc.Voice_probe.list_voices_via_http ~account_request:person_turn voice_endpoint
              , Masc.Voice_speak.speak_via_http_tts_to_file
                  voice_endpoint
                  ~account_request:person_turn
                  ~agent_id:"reader"
                  ~message:"hello"
                  ~voice:"voice"
                  ~model:"model"
                  ~output_file:(Filename.concat root "voice.mp3")
              , Masc.Voice_endpoint_key.resolve
                  ~account_request:(Access.keeper_tool_request ~keeper_name:alice.keeper)
                  voice_endpoint
              , Masc.Voice_endpoint_key.resolve
                  ~account_request:(Access.keeper_tool_request ~keeper_name:op_keeper_name)
                  voice_endpoint ))
          in
          let voice_refusal = Access.refusal_to_string (Access.Host_account Access.Voice_endpoint) in
          (match voices with
           | Error message -> Alcotest.(check string) "the voice catalogue is refused" voice_refusal message
           | Ok (_ : Yojson.Safe.t) -> Alcotest.fail "the voice catalogue was read");
          (match spoken with
           | Error message -> Alcotest.(check string) "speech is refused" voice_refusal message
           | Ok (_ : int) -> Alcotest.fail "speech was synthesized");
          (* A tool of a person's Keeper asks as its turn and is refused before
             the key is read. *)
          (match person_tool_key with
           | Error message ->
             Alcotest.(check string)
               "a person's Keeper tool is refused the voice key"
               (Access.refusal_to_string (Access.No_operator_keeper alice.keeper))
               message
           | Ok (_ : string) -> Alcotest.fail "a person's Keeper tool read the voice key");
          (* A tool of a registered Operator Keeper reads the key of the host
             (#57146). *)
          (match operator_tool_key with
           | Ok key ->
             Alcotest.(check string) "an Operator Keeper tool reads the voice key" "voice-key" key
           | Error message ->
             Alcotest.failf "an Operator Keeper tool was refused the voice key: %s" message);
          Alcotest.(check int) "the endpoint saw no connection" 0 (Atomic.get connections));
        let preflight keeper_name =
          Access.authorize_native_for_keeper ~keeper_name Runtime_native_tools.Native_read
        in
        (match preflight "kp-alice" with
         | Error (Access.Active_person_keeper {owner; _}, Access.Native_tools_reach_other_homes Native_read)
           when User_id.equal owner alice.user_id -> ()
         | _ -> Alcotest.fail "a personal engine's access and owner must agree");
        (match preflight "not-registered" with
         | Error (Access.Unregistered_keeper, Access.Native_tools_reach_other_homes Native_read) -> ()
         | _ -> Alcotest.fail "missing registration is distinct from a known person's isolation");
        (match preflight op_keeper_name with
         | Error (Access.Registered_operator_keeper, Access.Native_tools_reach_person_homes Native_read) -> ()
         | _ -> Alcotest.fail "the operator sees the workspace restriction");
        let native_from_account request captured posture =
          match Access.authorize request (Access.seal captured) with
          | Error refusal -> Alcotest.fail (Access.refusal_to_string refusal)
          | Ok authorized ->
            Alcotest.(check bool) "request and launch agree on the authorized account" true
              (Access.authorize_native_for request posture
               = Access.authorize_native_for_account authorized posture)
        in
        List.iter
          (fun posture ->
             native_from_account op_turn op_account posture;
             native_from_account Access.Operator_call op_account posture;
             native_from_account (turn alice ()) alice_account posture;
             native_from_account (own alice ()) alice_account posture)
          Runtime_native_tools.[Native_none; Native_read; Native_full];
        (* The zone and the runtime owner remain authoritative even while
           the temporary fixture has no accounts directory. *)
        let op_on_person = Access.Operator_keeper_turn
            { keeper_name = op_keeper_name; runtime_id = Some (Runtime_id.to_string alice.runtime) } in
        let homes = Filename.dirname alice.runtime_root in
        let aside = Filename.concat root "fixture-homes" in
        Unix.rename homes aside;
        Fun.protect ~finally:(fun () -> Unix.rename aside homes) (fun () ->
          Alcotest.(check bool) "operator preflight without personal homes" true
            (preflight op_keeper_name = Ok ());
          let runtime_id = get (Runtime_id.of_string "later-private.model") in
          let request = Access.Operator_keeper_turn
              { keeper_name = op_keeper_name; runtime_id = Some (Runtime_id.to_string runtime_id) } in
          let account = get (Access.authorize request (Access.seal op_account)) in
          Alcotest.(check bool) "operator at capture" true
            (Access.authorize_native_for_account account Runtime_native_tools.Native_read = Ok ());
          (match Authz_runtime.make zone ~user_id:alice.user_id ~provider_account_id:alice.account
                   ~runtime_id ~self_effects:Effect.(Set.of_list [Read_state; Invoke_model; Use_tool])
                   ~draw:(fun () -> "grant-later-private") with
           | Ok _ -> ()
           | Error error -> Alcotest.fail (Authz_runtime.error_detail error));
          Alcotest.(check bool) "runtime ownership changed after capture" true
            (Access.authorize_native_for_account account Runtime_native_tools.Native_read
             = Error (Access.Native_tools_reach_other_homes Native_read));
          Alcotest.(check bool) "the host also refuses the person's runtime" true
            (Access.host_access_for op_on_person = Error Access.Host_not_shared);
          List.iter
            (fun posture ->
              Alcotest.(check bool) "a registered operator with no homes may use native tools" true
                (Access.authorize_native_for op_turn posture = Ok ());
              native_from_account op_turn op_account posture;
              List.iter
                (fun request ->
                  Alcotest.(check bool) "a non-host request cannot use host native tools" true
                    (Access.authorize_native_for request posture
                     = Error (Access.Native_tools_reach_other_homes posture)))
                [turn alice (); own alice (); op_on_person];
              Alcotest.(check bool) "an unnamed call does not inherit an operator" true
                (Access.authorize_native posture = Error (Access.Native_tools_reach_other_homes posture)))
            Runtime_native_tools.[Native_read; Native_full]);
        (* Native tools (#55931): Person Keeper always refuses Native_read/Native_full
           with Native_tools_reach_other_homes; Operator Keeper refuses with
           Native_tools_reach_person_homes while a person left a file under
           .masc/accounts, here the config.toml of alice's Codex home. *)
        List.iter
          (fun posture ->
            (match Access.authorize_native_for (turn alice ()) posture with
             | Error (Access.Native_tools_reach_other_homes _) -> ()
             | Error refusal ->
               Alcotest.failf
                 "Person native refused for another reason: %s"
                 (Access.native_refusal_to_string refusal)
             | Ok () -> Alcotest.fail "Person turn allowed native tools");
            (match Access.authorize_native_for op_turn posture with
             | Error (Access.Native_tools_reach_person_homes _) -> ()
             | Error refusal ->
               Alcotest.failf
                 "Operator native with person homes refused for another reason: %s"
                 (Access.native_refusal_to_string refusal)
             | Ok () -> Alcotest.fail "Operator turn allowed native tools beside person homes"))
          Runtime_native_tools.[ Native_read; Native_full ];
        (* A native tool runs as the user of the server process and reaches
           the account homes of other people, so a model turn runs here only
           without native tools (plan D3c). *)
        (match Access.authorize_native Runtime_native_tools.Native_none with
         | Ok () -> ()
         | Error refusal ->
           Alcotest.failf
             "a turn without native tools was refused: %s"
             (Access.native_refusal_to_string refusal));
        List.iter
          (fun posture ->
            match Access.authorize_native posture with
            | Error (Access.Native_tools_reach_other_homes refused) ->
              Alcotest.(check string)
                "the refusal names the posture of the turn"
                (Runtime_native_tools.to_string posture)
                (Runtime_native_tools.to_string refused)
            | Error Access.Native_unpublished ->
              Alcotest.fail "the multi-account access was not published"
            | Error
                ((Access.Native_tools_reach_person_homes _ | Access.Person_homes_unread _) as
                 refusal) ->
              Alcotest.failf
                "a multi-account process got the refusal of a single user: %s"
                (Access.native_refusal_to_string refusal)
            | Ok () ->
              Alcotest.failf
                "a turn with native %s tools was allowed"
                (Runtime_native_tools.to_string posture))
          Runtime_native_tools.[ Native_read; Native_full ];
        (match
           Access.publish
             (Access.Multi_account { zone; base_path; now = (fun () -> 0.) })
         with
         | Error Access.Already_published -> ()
         | Ok (_ : Access.published) -> Alcotest.fail "a second publication was taken");
        (* RFC a-persons-api-key-is-their-own-provider-account 3.4: a key
           account is spent on the key of the file its records say, and on
           no other. Frank has a key account, with a Runtime and a Keeper on
           it, beside the login account every person of this test has. *)
        let frank = person zone ~base_path ~name:"frank" ~hex:'f' in
        let frank_key =
          let account = get (Provider_account_id.of_string "account-frank-key") in
          (match
             Authz_provider_account.link_key
               zone
               ~user_id:frank.user_id
               ~provider_account_id:account
               ~integration_id:(get (Integration_id.of_string "claude_code"))
           with
           | Ok () -> ()
           | Error error -> Alcotest.fail (Authz_provider_account.error_to_string error));
          let runtime, keeper =
            runtime_and_keeper zone ~user_id:frank.user_id ~account ~name:"frank-key"
          in
          { frank with
            account
          ; runtime
          ; keeper
          ; home = claude_home ~runtime_root:frank.runtime_root account
          }
        in
        let key_of_frank =
          (match
             Option.map
               (Runtime_api_key_file.write
                  ~runtime_root:frank.runtime_root
                  ~account_id:frank_key.account
                  ~generation:Key_generation.first)
               (Runtime_api_key_file.key_of_string "sk-test-the-key-of-frank")
           with
           | Some (Ok ()) -> ()
           | None -> Alcotest.fail "the fixture key is no key"
           | Some
               (Error
                 ( Runtime_api_key_file.Root_unavailable _
                 | Runtime_api_key_file.Folder_not_private _
                 | Runtime_api_key_file.Generation_taken
                 | Runtime_api_key_file.Not_written _ )) ->
             Alcotest.fail "the key file was not written");
          get_text
            (Layout.key_file
               ~runtime_root:frank.runtime_root
               ~account_id:frank_key.account
               ~generation:Key_generation.first)
        in
        (* A private file of this user that holds a key and is not the file
           of any account. *)
        let a_key_elsewhere =
          let path = Filename.concat frank.runtime_root "a-key-elsewhere" in
          Out_channel.with_open_gen [ Open_wronly; Open_creat; Open_excl ] 0o600 path (fun channel ->
            Out_channel.output_string channel "sk-test-a-key-elsewhere");
          Unix.chmod path 0o600;
          path
        in
        let not_the_key_of (who : person) refusal = refusal = Access.Not_the_account_key who.account in
        let on_its_key = captured_on_key frank_key.home ~key_file:key_of_frank in
        allowed "a key account, on the key of its records" (own frank_key ()) on_its_key;
        allowed "a turn on a key account, on the key of its records" (turn frank_key ()) on_its_key;
        (* Operator Keeper and Operator_call with an Operator home + Person key
           file under .masc/accounts are refused at authorization time, where
           the request says who asks. *)
        let op_on_person_key = captured_on_key op_home ~key_file:key_of_frank in
        refused
          "registered Operator Keeper on Operator home with Person key file"
          op_turn
          op_on_person_key
          (function
            | Access.Operator_cannot_use_person_home -> true
            | _ -> false);
        refused
          "Operator_call on Operator home with Person key file"
          Access.Operator_call
          op_on_person_key
          (function
            | Access.No_operator -> true
            | _ -> false);
        let without_key = captured frank_key.home in
        refused "a key account, on no key" (own frank_key ()) without_key (not_the_key_of frank_key);
        refused "a turn on a key account, on no key" (turn frank_key ()) without_key (not_the_key_of frank_key);
        let on_another_file = captured_on_key frank_key.home ~key_file:a_key_elsewhere in
        refused
          "a key account, on the key of another file"
          (own frank_key ())
          on_another_file
          (not_the_key_of frank_key);
        refused
          "a turn on a key account, on the key of another file"
          (turn frank_key ())
          on_another_file
          (not_the_key_of frank_key);
        (* A file that shares a part of the spelling of the key file is not
           it: another generation in the folder of the account, the first
           generation in the folder of another account of the person, and
           the same spelling under the runtime root of another person. *)
        let key_at path =
          make_dirs (Filename.dirname path);
          Out_channel.with_open_gen [ Open_wronly; Open_creat; Open_excl ] 0o600 path (fun channel ->
            Out_channel.output_string channel "sk-test-a-key-beside");
          Unix.chmod path 0o600;
          path
        in
        List.iter
          (fun (what, path) ->
             let on_it = captured_on_key frank_key.home ~key_file:(key_at path) in
             refused ("a key account, on " ^ what) (own frank_key ()) on_it (not_the_key_of frank_key);
             refused
               ("a turn on a key account, on " ^ what)
               (turn frank_key ())
               on_it
               (not_the_key_of frank_key))
          [ "another generation of the account", Filename.concat (Filename.dirname key_of_frank) "2"
          ; ( "the first generation of another account of the person"
            , get_text
                (Layout.key_file
                   ~runtime_root:frank.runtime_root
                   ~account_id:frank.account
                   ~generation:Key_generation.first) )
          ; ( "the same spelling under the root of another person"
            , get_text
                (Layout.key_file
                   ~runtime_root:bob.runtime_root
                   ~account_id:frank_key.account
                   ~generation:Key_generation.first) )
          ];
        (* An account no record links carries no key: the home of an id of
           the person's own choosing, on a key file, is refused. *)
        let unlinked = get (Provider_account_id.of_string "account-no-record-links") in
        refused
          "an account no record links, on a key"
          (own frank ~account:unlinked ())
          (captured_on_key (claude_home ~runtime_root:frank.runtime_root unlinked) ~key_file:key_of_frank)
          (fun refusal -> refusal = Access.Not_the_account_key unlinked);
        (* The key of one's own key account is not the key of one's login
           account either: an account runs on what its records say. *)
        let login_on_a_key = captured_on_key frank.home ~key_file:key_of_frank in
        refused "a login account, on a key" (own frank ()) login_on_a_key (not_the_key_of frank);
        refused "a turn on a login account, on a key" (turn frank ()) login_on_a_key (not_the_key_of frank);
        allowed "the login account of the same person, on no key" (own frank ()) (captured frank.home);
        (* Another person names the key account, on the home their own
           namespace spells for its id and on the key file itself. The
           answer is the one of any account of another person. *)
        refused
          "the key account of another person, on its key"
          (own bob ~account:frank_key.account ())
          (captured_on_key (claude_home ~runtime_root:bob.runtime_root frank_key.account) ~key_file:key_of_frank)
          (fun refusal ->
            refusal
            = Access.Account_unavailable
                { provider_account_id = frank_key.account
                ; reason = Authz_provider_account.Linked_to_another
                });
        (* RFC a-persons-api-key-is-their-own-provider-account 3.6: from the
           start of the purge of an account on, no turn spends it, before
           anything of it is deleted. *)
        let dave = person zone ~base_path ~name:"dave" ~hex:'d' in
        let dave_account = captured dave.home in
        let erin = person zone ~base_path ~name:"erin" ~hex:'e' in
        let erin_account = captured erin.home in
        allowed "a turn before the purge of its account" (turn dave ()) dave_account;
        (* The home the layout spells for the id of dave's account under the
           namespace of erin: what a caller that did not compare the owner
           would claim. The log links the account to dave, so erin gets one
           answer for it, before the purge and after. *)
        let dave_id_under_erin =
          let home =
            get_text
              (Layout.home
                 ~runtime_root:erin.runtime_root
                 Layout.Claude_home
                 ~account_id:(Provider_account_id.to_string dave.account))
          in
          Fs_compat.mkdir_p home;
          captured home
        in
        let anothers label =
          refused label (own erin ~account:dave.account ()) dave_id_under_erin (fun refusal ->
            refusal
            = Access.Account_unavailable
                { provider_account_id = dave.account
                ; reason = Authz_provider_account.Linked_to_another
                })
        in
        anothers "the account of another person, on a home of one's own namespace";
        allowed "the person's own account before its purge" (own dave ()) dave_account;
        (match
           Authz_purge.start
             zone
             ~user_id:dave.user_id
             (Authz_purge_event.Provider_account
                { owner = dave.user_id; provider_account_id = dave.account })
         with
         | Ok () -> ()
         | Error error -> Alcotest.fail (Authz_purge.error_detail error));
        refused
          "a turn once the purge of its account started"
          (turn dave ())
          dave_account
          (denied (fun reason ->
             reason = Authz_decision.Provider_account_unavailable Authz_decision.Resource_purged));
        refused
          "the person's own account once its purge started"
          (own dave ())
          dave_account
          (fun refusal ->
            refusal
            = Access.Account_unavailable
                { provider_account_id = dave.account
                ; reason = Authz_provider_account.Defect Authz_decision.Resource_purged
                });
        anothers "the same account once its purge started";
        (* The home is checked before the status: another person learns
           nothing of the purge from the id of the account. *)
        refused
          "the purged account of another person"
          (own erin ~account:dave.account ())
          dave_account
          (fun refusal -> refusal = Access.Not_the_account_home dave.account);
        allowed "a turn on an account no purge names" (turn erin ()) erin_account;
        allowed "the own account no purge names" (own erin ()) erin_account;
        (* RFC §3.4: credential-free person seals ([seal_person] /
           [Runtime_account_runtime.of_person_template]) carry no key or env
           at table-build time; [authorize] resolves namespace, home,
           integration, and current-generation key on demand. *)
        let grace = person zone ~base_path ~name:"grace" ~hex:'9' in
        let claude_integration = get (Integration_id.of_string "claude_code") in
        let other_integration = get (Integration_id.of_string "other_claude") in
        let codex_integration = get (Integration_id.of_string "codex") in
        let grace_key_account = get (Provider_account_id.of_string "account-grace-key") in
        (match
           Authz_provider_account.link_key
             zone
             ~user_id:grace.user_id
             ~provider_account_id:grace_key_account
             ~integration_id:claude_integration
         with
         | Ok () -> ()
         | Error error -> Alcotest.fail (Authz_provider_account.error_to_string error));
        let grace_runtime, grace_keeper_name =
          runtime_and_keeper zone ~user_id:grace.user_id ~account:grace_key_account ~name:"grace-key"
        in
        let grace_key =
          { grace with
            account = grace_key_account
          ; runtime = grace_runtime
          ; keeper = grace_keeper_name
          ; home = claude_home ~runtime_root:grace.runtime_root grace_key_account
          }
        in
        let grace_codex_account = get (Provider_account_id.of_string "account-grace-codex") in
        (match
           Authz_provider_account.link
             zone
             ~user_id:grace.user_id
             ~provider_account_id:grace_codex_account
             ~integration_id:codex_integration
         with
         | Ok () -> ()
         | Error error -> Alcotest.fail (Authz_provider_account.error_to_string error));
        let grace_codex_runtime, grace_codex_keeper_name =
          runtime_and_keeper zone ~user_id:grace.user_id ~account:grace_codex_account ~name:"grace-codex"
        in
        let grace_codex =
          { grace with
            account = grace_codex_account
          ; runtime = grace_codex_runtime
          ; keeper = grace_codex_keeper_name
          ; home = codex_home ~runtime_root:grace.runtime_root grace_codex_account
          }
        in
        let template_toml =
          {|
[providers.claude_code]
display-name = "Claude Code"
protocol = "claude-code"
command = "/bin/echo"
account-home = "/tmp/operator-claude-home"

[providers.codex]
display-name = "Codex"
protocol = "codex-app-server"
command = "/bin/echo"

[providers.local]
display-name = "Local HTTP"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1"

[runtime]
default = "main"

[runtime.orders.main]
steps = [{ service = "claude-code", model = "sonnet" }]

[runtime.orders.codex]
steps = [{ service = "codex", model = "codex" }]

[runtime.orders.local]
steps = [{ service = "local", model = "sonnet" }]

[runtime.services.claude-code.models.sonnet]
max-context = 200000

[runtime.services.codex.models.codex]
max-context = 128000

[runtime.services.local.models.sonnet]
max-context = 200000
tools-support = true
streaming = true
|}
        in
        let template_cfg =
          match Runtime_toml.parse_string template_toml with
          | Ok cfg -> cfg
          | Error _ -> Alcotest.fail "the person template fixture does not parse"
        in
        (* RFC a-persons-api-key-is-their-own-provider-account 3.4: the key
           of a key account goes the way of the declaration of the provider.
           The runtime of Frank's key account is made on his own key file
           under .masc/accounts while the multi-account access is published,
           and the turn on it is judged by who asks (issue #57142). *)
        (match
           Runtime_account_runtime.of_template
             template_cfg
             ~template:"claude_code"
             ~provider_id:(Provider_account_id.to_string frank_key.account)
             ~account_home:(Some frank_key.home)
             ~account:(Runtime_account_runtime.Key { key_file = key_of_frank })
             ~binding:(Runtime_account_runtime.Model "sonnet")
         with
         | Error error ->
           Alcotest.failf
             "the runtime of a key account was not made on its key: %s"
             (Runtime_account_runtime.error_to_string error)
         | Ok runtime ->
           (match runtime.Runtime_instance.execution with
            | Runtime_execution.Claude_code execution ->
              (match Access.authorize (turn frank_key ()) execution.account_home with
               | Ok authorized ->
                 Alcotest.(check (option string))
                   "a turn on the runtime of a key account runs on its key file"
                   (Some key_of_frank)
                   (Account.key_file (Access.account authorized))
               | Error refusal ->
                 Alcotest.failf
                   "a turn on the runtime of a key account was refused: %s"
                   (Access.refusal_to_string refusal));
              refused_sealed
                "registered Operator Keeper on the runtime of a key account"
                op_turn
                execution.account_home
                (fun refusal -> refusal = Access.Operator_cannot_use_person_home)
            | Runtime_execution.Agent_core _
            | Runtime_execution.Codex_app_server _
            | Runtime_execution.Acp _ ->
              Alcotest.fail "the runtime of a Claude Code key account is not of Claude Code"));
        (* Build both person seals and runtime BEFORE any key file exists on
           disk AND with an operator credential in the process env. *)
        let sealed_grace_person, grace_person_runtime =
          with_env "ANTHROPIC_API_KEY" "sk-operator-should-not-leak" (fun () ->
            let sealed =
              Access.seal_person
                ~client:Account.Claude_code
                ~provider_account_id:grace_key.account
                ~integration_id:claude_integration
                ~account_home:grace_key.home
            in
            let runtime =
              match
                Runtime_account_runtime.of_person_template
                  template_cfg
                  ~template:"claude_code"
                  ~provider_account_id:grace_key.account
                  ~integration_id:claude_integration
                  ~account_home:(Some grace_key.home)
                  ~binding:(Runtime_account_runtime.Model "sonnet")
              with
              | Ok rt -> rt
              | Error error -> Alcotest.fail (Runtime_account_runtime.error_to_string error)
            in
            sealed, runtime)
        in
        let sealed_grace_from_runtime =
          match grace_person_runtime.Runtime_instance.execution with
          | Runtime_execution.Claude_code exec -> exec.account_home
          | Runtime_execution.Agent_core _
          | Runtime_execution.Codex_app_server _
          | Runtime_execution.Acp _ ->
            Alcotest.fail "expected Claude_code execution from of_person_template"
        in
        Alcotest.(check string)
          "seal_person preserves account_home without credentials"
          grace_key.home
          (Access.home sealed_grace_person);
        Alcotest.(check bool)
          "of_person_template uses matching person seal"
          true
          (Access.same sealed_grace_person sealed_grace_from_runtime);
        Alcotest.(check string)
          "of_person_template seals passed account_home rather than operator account-home"
          grace_key.home
          (Access.home sealed_grace_from_runtime);
        (match
           List.find_opt
             (fun (b : Runtime_schema.binding) -> String.equal b.provider_id "local")
             template_cfg.Runtime_schema.bindings
         with
         | None -> Alcotest.fail "missing local HTTP fixture binding"
         | Some http_binding ->
           (match
              Runtime_instance.of_person_binding
                ~provider_account_id:grace_key.account
                ~integration_id:claude_integration
                ~account_home:(Some grace_key.home)
                template_cfg
                http_binding
            with
            | Ok (_ : Runtime_instance.t) ->
              Alcotest.fail "of_person_binding must refuse HTTP bindings with account_home"
            | Error (Runtime_config_error.Execution_unbuildable _) -> ()
            | Error reason ->
              Alcotest.failf
                "unexpected drop reason for HTTP binding with account_home: %s"
                (Runtime_config_error.string_of_drop_reason reason));
           (match
              Runtime_instance.of_person_binding
                ~provider_account_id:grace_key.account
                ~integration_id:claude_integration
                ~account_home:None
                template_cfg
                http_binding
            with
            | Error reason ->
              Alcotest.failf
                "of_person_binding must build credential-free HTTP binding with account_home=None: %s"
                (Runtime_config_error.string_of_drop_reason reason)
            | Ok http_rt ->
              (match http_rt.Runtime_instance.execution with
               | Runtime_execution.Agent_core sealed ->
                 Alcotest.(check bool)
                   "of_person_binding HTTP seals as Person_api"
                   true
                   (Access.is_person_api sealed)
               | _ -> Alcotest.fail "expected Agent_core execution from HTTP of_person_binding");
              Alcotest.(check string) "HTTP binding keeps its template provider ID" "local" http_rt.provider.id;
              (* RFC operator-quota-under-accounts §4.1: a person's API key
                 carries its own quota scope. A production person runtime
                 comes from [of_person_template], which renames the template
                 row to the account id; that row id told nothing about whose
                 key it was, so [record] could not refuse it. *)
              let person_http account =
                match
                  Runtime_account_runtime.of_person_template
                    template_cfg
                    ~template:"local"
                    ~provider_account_id:account
                    ~integration_id:claude_integration
                    ~account_home:None
                    ~binding:(Runtime_account_runtime.Model "sonnet")
                with
                | Ok rt -> Runtime_instance.quota_scope_of_runtime rt
                | Error error ->
                  Alcotest.failf "person HTTP runtime from the template: %s"
                    (Runtime_account_runtime.error_to_string error)
              in
              let person_scope = person_http grace_key.account in
              (match Runtime_quota_window.owner person_scope with
               | Person_api_key_of account ->
                 Alcotest.(check string) "a person's API key scope names the person's account"
                   (Provider_account_id.to_string grace_key.account)
                   (Provider_account_id.to_string account)
               | Credential_at (_ : Runtime_quota_window.source) ->
                 Alcotest.fail "a person's API key scope names a credential location");
              Alcotest.(check bool) "a person's API key is a person scope"
                true (Runtime_provider_usage_window.is_person_scope person_scope);
              Alcotest.(check bool) "a person's API key does not share an operator row's scope"
                false
                (Runtime_quota_window.scope_equal person_scope
                   (Runtime_quota_window.scope_of_credential
                      ~provider_id:(Provider_account_id.to_string grace_key.account) None));
              Alcotest.(check bool) "two people on one template have different quota scopes"
                false
                (Runtime_quota_window.scope_equal person_scope
                   (person_http (get (Provider_account_id.of_string "account-heidi-key"))));
              Alcotest.(check bool) "the runtime built directly from the binding gets the same scope"
                true
                (Runtime_quota_window.scope_equal person_scope
                   (Runtime_instance.quota_scope_of_runtime http_rt));
              let report : Runtime_provider_usage_window.report =
                { source = Runtime_provider_usage_window.Claude_code_rate_limit_event
                ; windows =
                    [ { limit_id = None
                      ; model_group = None
                      ; kind = Runtime_provider_usage_window.Five_hour
                      ; role = Runtime_provider_usage_window.Gates_model_calls
                      ; utilization = Runtime_provider_usage_window.Fraction 0.75
                      ; resets_at = Some 1_700_010_000
                      }
                    ]
                }
              in
              Runtime_provider_usage_window.record ~scope:person_scope ~observed_at:1_700_000_100.0 report;
              Alcotest.(check bool) "the operator table refuses a person's API key scope"
                false
                (List.exists (Runtime_quota_window.scope_equal person_scope)
                   (Runtime_provider_usage_window.recorded_scopes ()));
              let attempt ~on_busy run =
                Masc.Keeper_turn_account.with_call_slot
                  ~has_remaining_candidates:true ~runtime:http_rt ~on_busy run
              in
              let on_busy error =
                match Keeper_provider_refusal.of_core_error error with
                | Some (Account_busy { provider; account_id }) ->
                  Alcotest.(check (pair string string)) "busy refusal names the provider and held account"
                    ("local", Provider_account_id.to_string grace_key.account) (provider, account_id)
                | Some (Key_refused _ | Spawn_refused _) | None ->
                  Alcotest.fail "expected a typed account-busy refusal"
              in
              (match Runtime_account_call.try_acquire grace_key.account (fun _ ->
                 attempt ~on_busy
                   (fun () -> Alcotest.fail "Keeper dispatched while Grace's account was in use")) with
               | Runtime_account_call.Acquired () -> ()
               | Runtime_account_call.Account_busy _ -> Alcotest.fail "fixture could not hold Grace's account");
              attempt ~on_busy:(fun _ -> Alcotest.fail "released account still busy") (fun () -> ())));
        (match
           Runtime_account_runtime.of_person_template
             template_cfg
             ~template:"claude_code"
             ~provider_account_id:grace_key.account
             ~integration_id:claude_integration
             ~account_home:None
             ~binding:(Runtime_account_runtime.Model "sonnet")
         with
         | Ok (_ : Runtime_instance.t) ->
           Alcotest.fail "of_person_template must refuse official CLI binding with account_home=None"
         | Error _ -> ());
        let claude_cred_cfg =
          { template_cfg with
            Runtime_schema.providers =
              List.map
                (fun (p : Runtime_schema.provider) ->
                   if String.equal p.id "claude_code"
                   then { p with credentials = Some (Runtime_schema.Env "ANTHROPIC_API_KEY") }
                   else p)
                template_cfg.Runtime_schema.providers
          }
        in
        (match
           List.find_opt
             (fun (b : Runtime_schema.binding) -> String.equal b.provider_id "claude_code")
             claude_cred_cfg.Runtime_schema.bindings
         with
         | None -> Alcotest.fail "missing claude_code fixture binding"
         | Some claude_binding ->
           (match
              Runtime_instance.of_person_binding
                ~provider_account_id:grace_key.account
                ~integration_id:claude_integration
                ~account_home:(Some grace_key.home)
                claude_cred_cfg
                claude_binding
            with
            | Ok (_ : Runtime_instance.t) ->
              Alcotest.fail "of_person_binding must refuse providers declaring credentials"
            | Error (Runtime_config_error.Execution_unbuildable _) -> ()
            | Error reason ->
              Alcotest.failf
                "unexpected drop reason for credentialed provider: %s"
                (Runtime_config_error.string_of_drop_reason reason)));
        Alcotest.(check bool)
          "person seal differs from Captured seal"
          false
          (Access.same sealed_grace_person (Access.seal (captured grace_key.home)));
        let personal_scope = Access.claude_quota_scope sealed_grace_person in
        Alcotest.(check (option string)) "a person's quota keeps the account home"
          (Some grace_key.home) (Runtime_quota_window.official_client_home personal_scope);
        Alcotest.(check bool) "global usage never publishes the person's quota"
          true (Runtime_provider_usage_window.is_person_scope personal_scope);
        Alcotest.(check bool)
          "person seal differs when integration changes"
          false
          (Access.same
             sealed_grace_person
             (Access.seal_person
                ~client:Account.Claude_code
                ~provider_account_id:grace_key.account
                ~integration_id:other_integration
                ~account_home:grace_key.home));
        (* Unlinked account refuses Own_account symmetrically with Keeper_turn
           before any key file or capture runs. *)
        let unlinked_account = get (Provider_account_id.of_string "account-grace-unlinked") in
        let unlinked_home = claude_home ~runtime_root:grace.runtime_root unlinked_account in
        refused_sealed
          "unlinked person seal refuses Own_account cleanly"
          (Access.Own_account { user_id = grace.user_id; provider_account_id = unlinked_account })
          (Access.seal_person
             ~client:Account.Claude_code
             ~provider_account_id:unlinked_account
             ~integration_id:claude_integration
             ~account_home:unlinked_home)
          (function
            | Access.Not_the_account_home id -> Provider_account_id.equal id unlinked_account
            | _ -> false);
        (* Before generation 1 exists on disk, authorize fails with Key_missing
           on demand rather than at table-build time. *)
        refused_sealed
          "person seal with missing gen-1 key file"
          (own grace_key ())
          sealed_grace_person
          (function
            | Access.Account_key_unusable
                { provider_account_id; reason = Runtime_api_key_file.Key_missing } ->
              Provider_account_id.equal provider_account_id grace_key.account
            | _ -> false);
        (* Write generation 1 and authorize with operator env still set. *)
        let write_grace_key ~generation raw =
          match
            Option.map
              (Runtime_api_key_file.write
                 ~runtime_root:grace.runtime_root
                 ~account_id:grace_key.account
                 ~generation)
              (Runtime_api_key_file.key_of_string raw)
          with
          | Some (Ok ()) -> ()
          | _ -> Alcotest.fail ("failed writing grace key: " ^ raw)
        in
        write_grace_key ~generation:Key_generation.first "sk-grace-gen1";
        with_env "ANTHROPIC_API_KEY" "sk-operator-should-not-leak" (fun () ->
          (match Access.authorize (own grace_key ()) sealed_grace_person with
           | Error refusal -> Alcotest.fail (Access.refusal_to_string refusal)
           | Ok auth ->
             Alcotest.(check (option string))
               "own person seal captures gen-1 key on demand"
               (Some "sk-grace-gen1")
               (Account.environment_value (Access.account auth) "ANTHROPIC_API_KEY"));
          (match Access.authorize (turn grace_key ()) sealed_grace_person with
           | Error refusal -> Alcotest.fail (Access.refusal_to_string refusal)
           | Ok auth ->
             Alcotest.(check (option string))
               "turn person seal captures gen-1 key on demand"
               (Some "sk-grace-gen1")
               (Account.environment_value (Access.account auth) "ANTHROPIC_API_KEY")));
        (* Rotate key to generation 2; the SAME person seal refuses while gen-2
           is missing, then picks up gen-2 dynamically once written. *)
        let grace_gen2 =
          match
            Authz_provider_account.replace_key
              zone
              ~user_id:grace.user_id
              ~provider_account_id:grace_key.account
          with
          | Ok gen -> gen
          | Error _ -> Alcotest.fail "replace_key failed for grace_key"
        in
        refused_sealed
          "same person seal sees missing gen-2 after rotation"
          (own grace_key ())
          sealed_grace_person
          (function
            | Access.Account_key_unusable
                { provider_account_id; reason = Runtime_api_key_file.Key_missing } ->
              Provider_account_id.equal provider_account_id grace_key.account
            | _ -> false);
        write_grace_key ~generation:grace_gen2 "sk-grace-gen2";
        (match Access.authorize (turn grace_key ()) sealed_grace_person with
         | Error refusal -> Alcotest.fail (Access.refusal_to_string refusal)
         | Ok auth ->
           Alcotest.(check (option string))
             "same person seal picks up gen-2 key dynamically without rebuild"
             (Some "sk-grace-gen2")
             (Account.environment_value (Access.account auth) "ANTHROPIC_API_KEY"));
        (* Integration mismatch, home mismatch, operator calls refused. *)
        let wrong_integration_seal =
          Access.seal_person
            ~client:Account.Claude_code
            ~provider_account_id:grace_key.account
            ~integration_id:other_integration
            ~account_home:grace_key.home
        in
        refused_sealed
          "person seal refuses mismatched integration_id"
          (own grace_key ())
          wrong_integration_seal
          (function
            | Access.Not_the_account_integration { provider_account_id; expected; claimed } ->
              Provider_account_id.equal provider_account_id grace_key.account
              && Integration_id.equal expected claude_integration
              && Integration_id.equal claimed other_integration
            | _ -> false);
        let wrong_home_seal =
          Access.seal_person
            ~client:Account.Claude_code
            ~provider_account_id:grace_key.account
            ~integration_id:claude_integration
            ~account_home:alice.home
        in
        refused_sealed
          "person seal refuses foreign account_home"
          (turn grace_key ())
          wrong_home_seal
          (fun refusal -> refusal = Access.Not_the_account_home grace_key.account);
        refused_sealed
          "person seal refuses Operator_call"
          Access.Operator_call
          sealed_grace_person
          (fun refusal -> refusal = Access.No_operator);
        refused_sealed
          "person seal refuses Operator_keeper_turn"
          (Access.Operator_keeper_turn
             { keeper_name = alice.keeper; runtime_id = Some (Runtime_id.to_string grace_key.runtime) })
          sealed_grace_person
          (function
            | Access.No_operator_keeper name -> String.equal name alice.keeper
            | _ -> false);
        (* Codex person seal captures login when clean, refuses config.toml env_key. *)
        let sealed_grace_codex =
          match
            Runtime_account_runtime.of_person_template
              template_cfg
              ~template:"codex"
              ~provider_account_id:grace_codex.account
              ~integration_id:codex_integration
              ~account_home:(Some grace_codex.home)
              ~binding:(Runtime_account_runtime.Model "codex")
          with
          | Ok rt ->
            (match rt.Runtime_instance.execution with
             | Runtime_execution.Codex_app_server exec -> exec.account_home
             | Runtime_execution.Agent_core _
             | Runtime_execution.Claude_code _
             | Runtime_execution.Acp _ ->
               Alcotest.fail "expected Codex_app_server execution")
          | Error error -> Alcotest.fail (Runtime_account_runtime.error_to_string error)
        in
        (match Access.authorize (turn grace_codex ()) sealed_grace_codex with
         | Ok _ -> ()
         | Error refusal -> Alcotest.fail (Access.refusal_to_string refusal));
        Out_channel.with_open_text
          (Filename.concat grace_codex.home "config.toml")
          (fun oc ->
             Out_channel.output_string
               oc
               "[model_providers.custom]\nenv_key = \"OPENAI_API_KEY\"\n");
        refused_sealed
          "codex person seal asking for env_key is refused on demand"
          (turn grace_codex ())
          sealed_grace_codex
          (fun refusal -> refusal = Access.Home_asks_for_environment grace_codex.account);
        (* Purged account refuses as Account_unavailable even after key file removal. *)
        (match
           Authz_purge.start
             zone
             ~user_id:grace.user_id
             (Authz_purge_event.Provider_account
                { owner = grace.user_id; provider_account_id = grace_key.account })
         with
         | Ok () -> ()
         | Error error -> Alcotest.fail (Authz_purge.error_detail error));
        (match
           Layout.key_file
             ~runtime_root:grace.runtime_root
             ~account_id:grace_key.account
             ~generation:grace_gen2
         with
         | Ok p when Sys.file_exists p -> Sys.remove p
         | _ -> ());
        refused_sealed
          "purged person seal fails availability before reading key file"
          (own grace_key ())
          sealed_grace_person
          (fun refusal ->
            refusal
            = Access.Account_unavailable
                { provider_account_id = grace_key.account
                ; reason = Authz_provider_account.Defect Authz_decision.Resource_purged
                });
        (* RFC a-persons-api-key-is-their-own-provider-account 3.9: person-owned
           HTTP API keys. Seal strips operator credentials/headers (Plan D4),
           authorize_api_for checks zone owner/active/availability and injects
           the person's current-generation key file, refusing Operator_call,
           Operator_keeper_turn, cross-owner, login accounts, and open keys
           without leaking filesystem paths. *)
        let op_template =
          Llm_provider.Provider_config.make
            ~kind:Llm_provider.Provider_config.Anthropic
            ~model_id:"claude-sonnet-5"
            ~base_url:"https://api.anthropic.com"
            ~api_key:"sk-operator-leaked"
            ~headers:[ "x-api-key", "op-hdr"; "x-operator-secret", "op-secret" ]
            ()
        in
        let person_sealed =
          Access.seal_person_api ~provider_account_id:frank_key.account op_template
        in
        Alcotest.(check bool) "person api seal marked" true (Access.is_person_api person_sealed);
        let decl = Access.api_declaration person_sealed in
        Alcotest.(check string) "person api declaration has empty api_key" "" (decl.api_key :> string);
        Alcotest.(check int) "person api declaration strips headers" 0 (List.length decl.headers);
        let refuse_api label request sealed expected =
          match Access.authorize_api_for request sealed with
          | Ok (_ : Llm_provider.Provider_config.t) ->
            Alcotest.failf "%s: unexpectedly authorized" label
          | Error refusal ->
            if not (expected refusal)
            then
              Alcotest.failf
                "%s: refused for another reason: %s"
                label
                (Access.refusal_to_string refusal)
        in
        refuse_api
          "host authorize_api refuses Person_api"
          Access.Operator_call
          person_sealed
          (function
            | Access.No_operator -> true
            | _ -> false);
        (match Access.authorize_api person_sealed with
         | Error Access.No_operator -> ()
         | Error refusal ->
           Alcotest.failf
             "authorize_api refused Person_api with unexpected reason: %s"
             (Access.refusal_to_string refusal)
         | Ok (_ : Llm_provider.Provider_config.t) ->
           Alcotest.fail "authorize_api allowed Person_api");
        refuse_api
          "Operator_keeper_turn refuses Person_api"
          (Access.Operator_keeper_turn { keeper_name = "k-op"; runtime_id = Some (Runtime_id.to_string frank_key.runtime) })
          person_sealed
          (function
            | Access.No_operator_keeper name -> String.equal name "k-op"
            | _ -> false);
        (match Access.authorize_api_for (own frank_key ()) person_sealed with
         | Error refusal ->
           Alcotest.failf "Own_account on person key refused: %s" (Access.refusal_to_string refusal)
         | Ok authorized_cfg ->
           Alcotest.(check string)
             "Own_account injects person key"
             "sk-test-the-key-of-frank"
             (authorized_cfg.api_key :> string);
           Alcotest.(check (option string))
             "wire default anthropic-version header present"
             (Some "2023-06-01")
             (List.assoc_opt "anthropic-version" authorized_cfg.headers);
           Alcotest.(check (option string))
             "operator custom header not carried"
             None
             (List.assoc_opt "x-operator-secret" authorized_cfg.headers));
        (match Access.authorize_api_for (turn frank_key ()) person_sealed with
         | Error refusal ->
           Alcotest.failf "Keeper_turn on person key refused: %s" (Access.refusal_to_string refusal)
         | Ok authorized_cfg ->
           Alcotest.(check string)
             "Keeper_turn injects person key"
             "sk-test-the-key-of-frank"
             (authorized_cfg.api_key :> string));
        refuse_api
          "cross-owner Own_account refuses Person_api"
          (own bob ~account:frank_key.account ())
          person_sealed
          (function
            | Access.Account_unavailable
                { provider_account_id; reason = Authz_provider_account.Linked_to_another } ->
              Provider_account_id.equal provider_account_id frank_key.account
            | _ -> false);
        refuse_api
          "mismatched Own_account id refuses Person_api"
          (own frank_key ~account:frank.account ())
          person_sealed
          (not_the_key_of frank);
        refuse_api
          "cross-owner Keeper_turn refuses Person_api"
          (turn bob ())
          person_sealed
          (fun refusal ->
             match refusal with
             | Access.Not_the_account_key id -> Provider_account_id.equal id bob.account
             | _ -> false);
        refuse_api
          "Person_api on login account is refused"
          (own frank ())
          (Access.seal_person_api ~provider_account_id:frank.account op_template)
          (not_the_key_of frank);
        Unix.chmod key_of_frank 0o640;
        (match Access.authorize_api_for (own frank_key ()) person_sealed with
         | Ok (_ : Llm_provider.Provider_config.t) ->
           Unix.chmod key_of_frank 0o600;
           Alcotest.fail "open key file was authorized"
         | Error refusal ->
           Unix.chmod key_of_frank 0o600;
           let text = Access.refusal_to_string refusal in
           Alcotest.(check bool)
             "refusal does not leak key file path"
             false
             (String.contains text '/'));
        (* Purged key account refuses Person_api. *)
        let purged_key_id = get (Provider_account_id.of_string "account-frank-purged-key") in
        (match
           Authz_provider_account.link_key
             zone
             ~user_id:frank.user_id
             ~provider_account_id:purged_key_id
             ~integration_id:(get (Integration_id.of_string "operator"))
         with
         | Ok () -> ()
         | Error error -> Alcotest.fail (Authz_provider_account.error_to_string error));
        (match
           Option.map
             (Runtime_api_key_file.write
                ~runtime_root:frank.runtime_root
                ~account_id:purged_key_id
                ~generation:Key_generation.first)
             (Runtime_api_key_file.key_of_string "sk-test-purged-key")
         with
         | Some (Ok ()) -> ()
         | _ -> Alcotest.fail "purged fixture key not written");
        (match
           Authz_purge.start
             zone
             ~user_id:frank.user_id
             (Authz_purge_event.Provider_account
                { owner = frank.user_id; provider_account_id = purged_key_id })
         with
         | Ok () -> ()
         | Error error -> Alcotest.fail (Authz_purge.error_detail error));
        refuse_api
          "purged key account refuses Person_api"
          (own frank ~account:purged_key_id ())
          (Access.seal_person_api ~provider_account_id:purged_key_id op_template)
          (function
            | Access.Account_unavailable
                { provider_account_id; reason = Authz_provider_account.Defect Authz_decision.Resource_purged } ->
              Provider_account_id.equal provider_account_id purged_key_id
            | _ -> false);
        (* HTTP verify_as_command against loopback HTTP with Person_api:
           Operator_call stops before connecting, person key reaches the wire
           and 401 maps to key_refused while 403 maps to provider_auth_refused. *)
        Eio.Switch.run (fun sw ->
          let reply_status = ref 401 in
          let observed_headers = ref "" in
          let connections = Atomic.make 0 in
          let listening =
            Eio.Net.listen
              ~sw
              ~backlog:5
              ~reuse_addr:true
              env#net
              (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0))
          in
          Eio.Fiber.fork_daemon ~sw (fun () ->
            while true do
              Eio.Net.accept_fork ~sw listening ~on_error:(fun _ -> ()) (fun flow _addr ->
                Atomic.incr connections;
                let reader = Eio.Buf_read.of_flow ~max_size:65536 flow in
                let rec read_headers acc =
                  let line = Eio.Buf_read.line reader in
                  let trimmed =
                    let n = String.length line in
                    if n > 0 && line.[n - 1] = '\r' then String.sub line 0 (n - 1) else line
                  in
                  if String.equal trimmed "" then List.rev acc else read_headers (trimmed :: acc)
                in
                let header_lines = read_headers [] in
                let content_len =
                  List.find_map
                    (fun line ->
                       match String.index_opt line ':' with
                       | Some idx ->
                         let k = String.lowercase_ascii (String.trim (String.sub line 0 idx)) in
                         if String.equal k "content-length"
                         then int_of_string_opt (String.trim (String.sub line (idx + 1) (String.length line - idx - 1)))
                         else None
                       | None -> None)
                    header_lines
                  |> Option.value ~default:0
                in
                let body_str = Eio.Buf_read.take content_len reader in
                observed_headers := String.concat "\r\n" header_lines ^ "\r\n\r\n" ^ body_str;
                let status = !reply_status in
                let reason = if status = 401 then "Unauthorized" else "Forbidden" in
                let body = {|{"error":{"message":"bad auth","type":"auth_error"}}|} in
                let response =
                  Printf.sprintf
                    "HTTP/1.1 %d %s\r\nContent-Type: application/json\r\nContent-Length: %d\r\nConnection: close\r\n\r\n%s"
                    status
                    reason
                    (String.length body)
                    body
                in
                Eio.Flow.copy_string response flow;
                (try Eio.Flow.shutdown flow `Send with
                 | Eio.Io _ | Unix.Unix_error _ -> ()))
            done);
          let port =
            match Eio.Net.listening_addr listening with
            | `Tcp (_, port) -> port
            | `Unix _ -> Alcotest.fail "expected TCP listening socket"
          in
          (* The template provider of the person HTTP fixture. It is
             [providers.operator_api] for the reserved-name reason at [api_runtime]. *)
          let http_toml =
            Printf.sprintf
              {|
[runtime]
default = "main"
[providers.operator_api]
display-name = "Operator endpoint"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:%d/v1"
[providers.operator_api.credentials]
type = "inline"
value = "sk-operator-must-not-leak"
[providers.operator_api.headers]
x-operator-secret = "op-header-must-not-leak"
[runtime.orders.main]
steps = [{ service = "operator_api", model = "first" }]
[runtime.services.operator_api.models.first]
max-context = 4096
tools-support = true
streaming = true
[runtime.services.operator_api.models.first.capabilities]
supports-tool-choice = true
|}
              port
          in
          let http_config =
            match Runtime_toml.parse_string http_toml with
            | Ok cfg -> cfg
            | Error _ -> Alcotest.fail "person HTTP fixture runtime.toml refused"
          in
          let operator_integration = get (Integration_id.of_string "operator") in
          let person_runtime =
            match
              Runtime_account_runtime.of_person_template
                http_config
                ~template:"operator_api"
                ~provider_account_id:frank_key.account
                ~integration_id:operator_integration
                ~account_home:None
                ~binding:(Runtime_account_runtime.Model "first")
            with
            | Ok rt -> rt
            | Error err -> Alcotest.fail (Runtime_account_runtime.error_to_string err)
          in
          let verify_op =
            Runtime_verification.verify_as_command
              ~env
              ~sw
              ~private_dir:(Filename.temp_dir ~temp_dir:root "verify-op-" "")
              ~timeout_s:5.
              ~account_request:Access.Operator_call
              person_runtime
          in
          (match verify_op.Runtime_verification.failure with
           | Some failure ->
             Alcotest.(check string)
               "operator verification of person runtime refused"
               "account_not_authorized"
               (Runtime_verification.failure_code failure)
           | None -> Alcotest.fail "operator verification of person runtime ran");
          Alcotest.(check int)
            "operator verification made no HTTP connections"
            0
            (Atomic.get connections);
          reply_status := 401;
          observed_headers := "";
          let verify_401 =
            Runtime_verification.verify_as_command
              ~env
              ~sw
              ~private_dir:(Filename.temp_dir ~temp_dir:root "verify-401-" "")
              ~timeout_s:5.
              ~account_request:(own frank_key ())
              person_runtime
          in
          (match verify_401.Runtime_verification.failure with
           | Some failure ->
             Alcotest.(check string)
               "HTTP 401 on person key verification maps to key_refused"
               "key_refused"
               (Runtime_verification.failure_code failure)
           | None -> Alcotest.fail "HTTP 401 verification unexpectedly succeeded");
          let contains s sub =
            let slen = String.length s and sublen = String.length sub in
            let rec loop i =
              i + sublen <= slen && (String.equal (String.sub s i sublen) sub || loop (i + 1))
            in
            sublen = 0 || loop 0
          in
          Alcotest.(check bool)
            "wire request used person key"
            true
            (contains !observed_headers "Bearer sk-test-the-key-of-frank");
          Alcotest.(check bool)
            "wire request leaked no operator inline key"
            false
            (contains !observed_headers "sk-operator-must-not-leak");
          Alcotest.(check bool)
            "wire request leaked no operator header"
            false
            (contains !observed_headers "op-header-must-not-leak");
          reply_status := 403;
          let verify_403 =
            Runtime_verification.verify_as_command
              ~env
              ~sw
              ~private_dir:(Filename.temp_dir ~temp_dir:root "verify-403-" "")
              ~timeout_s:5.
              ~account_request:(own frank_key ())
              person_runtime
          in
          (match verify_403.Runtime_verification.failure with
           | Some failure ->
             Alcotest.(check string)
               "HTTP 403 on person key verification stays provider_auth_refused"
               "provider_auth_refused"
               (Runtime_verification.failure_code failure)
           | None -> Alcotest.fail "HTTP 403 verification unexpectedly succeeded"));
        (* RFC #57350 L5: a delegated grant lets bob's Keeper run on alice's CLI
           Runtime and frank_key's API-key Runtime, resolving the Runtime owner's
           provider account namespace rather than bob's; revoking stops it at once. *)
        let delegated_keeper = get (Keeper_id.of_string "bob-delegated-helper") in
        (match
           Authz_keeper.make
             zone
             ~user_id:bob.user_id
             ~keeper_id:delegated_keeper
             ~turn_scope:Authorization_scope.all
             ~draw:(fun () -> "policy-bob-delegated")
             ~draw_engine_name:(fun () -> "kp-bob-delegated")
         with
         | Ok () -> ()
         | Error error -> Alcotest.fail (Authz_keeper.error_detail error));
        let delegated_grant_cli =
          match
            Authz_runtime_grant.issue
              zone
              ~user_id:alice.user_id
              ~runtime_id:alice.runtime
              ~grantee:bob.user_id
              ~allowed_effects:(Effect.Set.of_list Effect.[ Invoke_model; Use_tool ])
              ~expires_at_ms:None
              ~draw:(fun () -> "grant-delegated-cli-1")
          with
          | Ok id -> id
          | Error error -> Alcotest.fail (Authz_runtime_grant.error_to_string error)
        in
        (match
           Authz_keeper.assign
             zone
             ~user_id:bob.user_id
             ~keeper_id:delegated_keeper
             ~runtime_id:alice.runtime
         with
         | Ok () -> ()
         | Error error -> Alcotest.fail (Authz_keeper.error_detail error));
        let bob_on_alice =
          Access.Keeper_turn
            { owner = bob.user_id
            ; keeper_id = delegated_keeper
            ; channel = Channel.Direct
            ; stored_scope = Authorization_scope.all
            ; pat = Pat_binding.Not_pat
            ; runtime_id = Runtime_id.to_string alice.runtime
            }
        in
        allowed "bob turn on alice delegated CLI runtime" bob_on_alice alice_account;
        (* A guest walk borrows a person's Keeper and its Runtime. It runs on
           the owner's own Runtime, and on one another person lent the owner
           it is refused: the grant serves the owner, not their guests. It
           starts no host client and no native tools. *)
        let guest_walk (who : person) ~keeper_id ~runtime =
          Access.Guest_walk
            { owner = who.user_id; keeper_id; runtime_id = Runtime_id.to_string runtime }
        in
        let alice_guest =
          guest_walk alice ~keeper_id:(get (Keeper_id.of_string alice.keeper)) ~runtime:alice.runtime
        in
        admitted "a guest walk on the owner's own Runtime" alice_guest;
        allowed "a guest walk on the owner's own Runtime" alice_guest alice_account;
        (* The walk names its host by the engine name it answers as. The owner
           and the Keeper id come from the zone, not from the caller. *)
        (match Masc.Keeper_slack_guest_walk_parts.person_host ~engine_name:"kp-alice" with
         | Ok (Masc.Keeper_turn_driver.Person_host { owner; keeper_id; engine_name }) ->
           Alcotest.(check bool)
             "the host of kp-alice is alice's Keeper"
             true
             (User_id.equal owner alice.user_id
              && Keeper_id.equal keeper_id (get (Keeper_id.of_string alice.keeper))
              && String.equal engine_name "kp-alice")
         | Ok (Masc.Keeper_turn_driver.Operator_host _) ->
           Alcotest.fail "a person's Keeper was named as the operator's"
         | Error refusal ->
           Alcotest.failf "kp-alice has no host: %s" (Access.refusal_to_string refusal));
        (* The same admission names a person's Keeper: its walk keeps to the
           owner's assignment and takes no spare candidate. *)
        Alcotest.(check bool) "kp-alice walks its own assignment only" true
          (match Runtime.spill_of_keeper ~keeper_name:"kp-alice" with
           | Runtime.Own_assignment_only -> true
           | Runtime.Operator_keeper_spill -> false);
        (match Masc.Keeper_slack_guest_walk_parts.person_host ~engine_name:"kp-nobody" with
         | Error (Access.No_operator_keeper _) -> ()
         | Error refusal ->
           Alcotest.failf
             "an unknown engine name refused for another reason: %s"
             (Access.refusal_to_string refusal)
         | Ok (_ : Masc.Keeper_turn_driver.guest_host) ->
           Alcotest.fail "an unknown engine name got a host");
        let bob_guest_on_alice =
          guest_walk bob ~keeper_id:delegated_keeper ~runtime:alice.runtime
        in
        let lent = function
          | Access.Runtime_lent -> true
          | _ -> false
        in
        not_admitted "a guest walk on a lent Runtime" bob_guest_on_alice lent;
        refused "a guest walk on a lent Runtime" bob_guest_on_alice alice_account lent;
        (* The same walk on a person seal of the lender's account: the seal
           a turn of bob's Keeper on this Runtime would run on. *)
        refused_sealed
          "a guest walk on a lent Runtime, on a person seal"
          bob_guest_on_alice
          (Access.seal_person
             ~client:Account.Claude_code
             ~provider_account_id:alice.account
             ~integration_id:claude_integration
             ~account_home:alice.home)
          lent;
        (match Access.authorize_host_for alice_guest Access.Api_provider with
         | Error (Access.Host_account Access.Api_provider) -> ()
         | Error refusal ->
           Alcotest.failf
             "a guest walk's host client refused for another reason: %s"
             (Access.refusal_to_string refusal)
         | Ok (_ : Access.host_account) -> Alcotest.fail "a guest walk was given a host client");
        (match Access.host_access_for alice_guest with
         | Error Access.Host_not_shared -> ()
         | Error Access.Host_unpublished -> Alcotest.fail "the access was not published"
         | Ok (_ : Access.host_account) -> Alcotest.fail "a guest walk was shared the host");
        (match Access.authorize_native_for alice_guest Runtime_native_tools.Native_read with
         | Error (Access.Native_tools_reach_other_homes Runtime_native_tools.Native_read) -> ()
         | Error refusal ->
           Alcotest.failf
             "a guest walk's native read refused for another reason: %s"
             (Access.native_refusal_to_string refusal)
         | Ok () -> Alcotest.fail "a guest walk was allowed native read");
        (match Access.authorize_native_for alice_guest Runtime_native_tools.Native_full with
         | Error (Access.Native_tools_reach_other_homes Runtime_native_tools.Native_full) -> ()
         | Error refusal ->
           Alcotest.failf
             "a guest walk's native full refused for another reason: %s"
             (Access.native_refusal_to_string refusal)
         | Ok () -> Alcotest.fail "a guest walk was allowed native full");
        (match Access.authorize_native_for alice_guest Runtime_native_tools.Native_none with
         | Ok () -> ()
         | Error refusal ->
           Alcotest.failf
             "a guest walk without native tools was refused: %s"
             (Access.native_refusal_to_string refusal));
        (match
           Authz_runtime_grant.revoke zone ~user_id:alice.user_id ~grant_id:delegated_grant_cli
         with
         | Ok () -> ()
         | Error error -> Alcotest.fail (Authz_runtime_grant.error_to_string error));
        refused
          "bob turn on alice runtime after revoke"
          bob_on_alice
          alice_account
          (denied (function
            | Authz_decision.Initiator_grant_not_current Authz_decision.Grant_revoked -> true
            | _ -> false));
        let _delegated_grant_api =
          match
            Authz_runtime_grant.issue
              zone
              ~user_id:frank_key.user_id
              ~runtime_id:frank_key.runtime
              ~grantee:bob.user_id
              ~allowed_effects:(Effect.Set.of_list Effect.[ Invoke_model; Use_tool ])
              ~expires_at_ms:None
              ~draw:(fun () -> "grant-delegated-api-1")
          with
          | Ok id -> id
          | Error error -> Alcotest.fail (Authz_runtime_grant.error_to_string error)
        in
        (match
           Authz_keeper.assign
             zone
             ~user_id:bob.user_id
             ~keeper_id:delegated_keeper
             ~runtime_id:frank_key.runtime
         with
         | Ok () -> ()
         | Error error -> Alcotest.fail (Authz_keeper.error_detail error));
        let bob_on_frank_api =
          Access.Keeper_turn
            { owner = bob.user_id
            ; keeper_id = delegated_keeper
            ; channel = Channel.Direct
            ; stored_scope = Authorization_scope.all
            ; pat = Pat_binding.Not_pat
            ; runtime_id = Runtime_id.to_string frank_key.runtime
            }
        in
        (match Access.authorize_api_for bob_on_frank_api person_sealed with
         | Ok _ -> ()
         | Error refusal ->
           Alcotest.failf
             "bob turn on frank delegated API runtime refused: %s"
             (Access.refusal_to_string refusal));
        (* A guest walk of the same Keeper on the same lent API Runtime gets
           no key: the grant serves bob, not bob's guests. *)
        refuse_api
          "bob guest walk on frank delegated API runtime"
          (guest_walk bob ~keeper_id:delegated_keeper ~runtime:frank_key.runtime)
          person_sealed
          lent;
        (* Bytes another writer added to the log: the next commit finds the
           end moved and stops the log. No decision rests on the state of the
           zone from then on, so no client starts for a person or for a turn
           of their Keeper. A refusal that reads no record stays as it was. *)
        Out_channel.with_open_gen
          [ Open_append; Open_binary ]
          0o600
          (Authz_log.path_of_base_path ~base_path)
          (fun channel -> Out_channel.output_string channel "{}\n");
        (match
           Authz_provider_account.link
             zone
             ~user_id:alice.user_id
             ~provider_account_id:(get (Provider_account_id.of_string "account-late"))
             ~integration_id:(get (Integration_id.of_string "claude_code"))
         with
         | Ok () -> Alcotest.fail "the zone wrote over a log another writer moved"
         | Error (_ : Authz_provider_account.error) -> ());
        let log_stopped = function
          | Access.Zone_uncertain (Z.Log_is_stopped _) -> true
          | _ -> false
        in
        (match preflight op_keeper_name with
         | Error (Access.Authz_uncertain, Access.Native_tools_reach_other_homes Native_read) -> ()
         | _ -> Alcotest.fail "an uncertain zone cannot establish owner isolation");
        List.iter
          (fun request ->
             Alcotest.(check bool) "no host on a stopped zone" true
               (Access.host_access_for request = Error Access.Host_not_shared);
             Alcotest.(check bool) "no native read on a stopped zone" true
               (Access.authorize_native_for request Runtime_native_tools.Native_read
                = Error (Access.Native_tools_reach_other_homes Native_read)))
          [op_turn; Access.Operator_call];
        refused "the person's own account in a stopped zone" (own alice ()) alice_account log_stopped;
        refused "a turn in a stopped zone" (turn alice ()) alice_account log_stopped;
        refused "an operator call in a stopped zone" Access.Operator_call alice_account (function
          | Access.No_operator -> true
          | _ -> false);
        refused_sealed
          "person seal own account in a stopped zone"
          (own grace_key ())
          sealed_grace_person
          log_stopped;
        refused_sealed
          "person seal turn in a stopped zone"
          (turn grace_key ())
          sealed_grace_person
          log_stopped;
        refused_sealed
          "person seal operator call in a stopped zone"
          Access.Operator_call
          sealed_grace_person
          (function
            | Access.No_operator -> true
            | _ -> false);
        refuse_api "Person_api in a stopped zone" (own frank_key ()) person_sealed log_stopped))
;;

let () =
  Alcotest.run
    "runtime_account_access_multi"
    [ "access", [ Alcotest.test_case "multi-account" `Quick test_multi_account ] ]
;;
