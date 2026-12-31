(* See the interface. *)

open Authz_types
open Authz_records

type t =
  { root : string
  ; base_path : string
  ; config_dir : string
  ; store_path : string
  ; log_path : string
  ; zone : Authz_zone.t
  ; workspace_id : Workspace_id.t
  ; admin_user_id : User_id.t
  ; admin_session : Authz_browser_session.Cookie.t
  ; admin_pat : Authz_credential_token.Pat.t
  ; worker_user_id : User_id.t
  ; worker_session : Authz_browser_session.Cookie.t
  ; player_user_id : User_id.t
  ; player_session : Authz_browser_session.Cookie.t
  ; player_credential : Authz_credential_token.Player_credential.t
  ; worker_pat : Authz_credential_token.Pat.t
  ; service_credential : Authz_credential_token.Service_credential.t
  ; login_routes : Login_routes.t
  ; now_ms : unit -> int
  }

let default_now_ms = 1_700_000_000_000
let default_origin = "http://127.0.0.1:8935"

let get_ok ~label = function
  | Ok value -> value
  | Error detail -> failwith (Printf.sprintf "Masc_test_rbac_fixture: %s failed: %s" label detail)
;;

let get_id ~label = function
  | Ok value -> value
  | Error err ->
    failwith
      (Printf.sprintf
         "Masc_test_rbac_fixture: %s id rejected: %s"
         label
         (Authz_id.error_to_string err))
;;

let get_body ~label = function
  | Ok value -> value
  | Error err ->
    failwith
      (Printf.sprintf
         "Masc_test_rbac_fixture: %s body rejected: %s"
         label
         (Authz_body.error_to_string err))
;;

let rec remove_tree path =
  match Unix.lstat path with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> ()
  | { Unix.st_kind = Unix.S_DIR; _ } ->
    (try Unix.chmod path 0o700 with Unix.Unix_error _ -> ());
    Array.iter (fun name -> remove_tree (Filename.concat path name)) (Sys.readdir path);
    Unix.rmdir path
  | { Unix.st_kind = Unix.S_REG | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK; _ } ->
    Sys.remove path
;;

let commit_exn ~label zone ~author ~kind body =
  match Authz_zone.commit zone { Authz_zone.author; kind; body } with
  | Ok (_ : Authz_zone.committed) -> ()
  | Error err ->
    failwith
      (Printf.sprintf
         "Masc_test_rbac_fixture: commit %s refused: %s"
         label
         (Authz_zone.error_detail err))
;;

let ptime_of_ms ms =
  match Ptime.of_float_s (Float.of_int ms /. 1000.) with
  | Some instant -> instant
  | None -> failwith "Masc_test_rbac_fixture: timestamp outside Ptime range"
;;

let fresh_draw () = fun () -> Random_id.hex ~bytes:32

let admit_user
      zone
      ~now_ms
      ~workspace_id
      ~invite_author
      ~invite_id
      ~role
      ~user_id
      ~namespace
      ~identity
  =
  let invite_id = get_id ~label:"invite" (Invite_id.of_string invite_id) in
  let token = Random_id.hex ~bytes:32 in
  commit_exn
    ~label:"invite"
    zone
    ~author:invite_author
    ~kind:Authz_record.Kind.Invite
    (get_body
       ~label:"invite"
       (Authz_invite_event.to_body
          (Authz_invite_event.Issued
             { invite_id
             ; token_digest = Authz_invite_event.Token_digest.of_token token
             ; expires_at_ms = now_ms () + (24 * 60 * 60 * 1000)
             ; role
             })));
  let user_id = get_id ~label:"user" (User_id.of_string user_id) in
  let namespace = get_id ~label:"namespace" (Account_home_namespace.of_string namespace) in
  commit_exn
    ~label:"admission"
    zone
    ~author:(Author.Authenticated (Principal.Human user_id))
    ~kind:Authz_record.Kind.Admission
    (get_body
       ~label:"admission"
       (Authz_admission_event.to_body
          { Authz_admission_event.user_id
          ; identity
          ; through = Authz_admission_event.Invite invite_id
          ; membership = { Authz_admission_event.workspace_id; account_home_namespace = namespace }
          }));
  user_id
;;

let issue_session zone ~user_id ~draw =
  match Authz_browser_session.issue zone ~user_id ~draw ~replaces:None with
  | Ok cookie -> cookie
  | Error err ->
    failwith
      (Printf.sprintf
         "Masc_test_rbac_fixture: session issue failed: %s"
         (Authz_write.error_to_string err))
;;

let register_operator_keeper_on zone name =
  let engine_name = get_id ~label:"operator_keeper" (Engine_name.of_string name) in
  match Authz_keeper.register_operator zone ~author:Author.Local_operator engine_name with
  | Ok () -> ()
  | Error err ->
    failwith
      (Printf.sprintf
         "Masc_test_rbac_fixture: register_operator %S failed: %s"
         name
         (Authz_keeper.error_detail err))
;;

let register_operator_keeper t name = register_operator_keeper_on t.zone name

let slack_owner_link t ~keeper =
  let engine = get_id ~label:"keeper" (Engine_name.of_string keeper) in
  match Authz_state.slack_owner (Authz_zone.snapshot t.zone).state engine with
  | Some (binding, _) -> binding.owner_link
  | None -> failwith "expected an active Slack owner"
;;

let register_slack_owner t ~keeper ~owner ~team ~user ~app_id =
  let app_id = get_id ~label:"app" (Slack_app_id.of_string app_id) in
  let engine_name = get_id ~label:"keeper" (Engine_name.of_string keeper) in
  let team_id = get_id ~label:"team" (Slack_team_id.of_string team) in
  let slack_user_id = get_id ~label:"user" (Slack_user_id.of_string user) in
  let link_id = get_id ~label:"link" (Slack_link_id.of_string ("link-" ^ String.lowercase_ascii user)) in
  let event = Authz_slack_link_event.Registered { engine_name; app_id; link_id; user_id = owner; team_id; slack_user_id } in
  let label = "Slack owner" in
  commit_exn ~label t.zone ~author:(Author.Authenticated (Principal.Human owner))
    ~kind:Authz_record.Kind.Slack_link (get_body ~label (Authz_slack_link_event.to_body event));
  link_id
;;

let create_person_keeper t ~owner ~keeper_id ~engine_name =
  let keeper_id = get_id ~label:"keeper_id" (Keeper_id.of_string keeper_id) in
  let turn_scope =
    { Authorization_scope.runtimes = Runtime_scope.all
    ; channels = Channel_scope.only (Channel.Set.of_list Channel.[ Autonomous; Direct ])
    ; allowed_effects = Effect_scope.all
    }
  in
  let draw = fresh_draw () in
  match
    Authz_keeper.make
      t.zone
      ~user_id:owner
      ~keeper_id
      ~turn_scope
      ~draw:(fun () -> "policy-" ^ String.sub (draw ()) 0 12)
      ~draw_engine_name:(fun () -> engine_name)
  with
  | Ok () -> ()
  | Error err ->
    failwith
      (Printf.sprintf
         "Masc_test_rbac_fixture: create_person_keeper %S failed: %s"
         engine_name
         (Authz_keeper.error_detail err))
;;

let assign_runtime t ~owner ~keeper_id ~runtime_id =
  let provider_account_id =
    get_id ~label:"provider_account" (Provider_account_id.of_string "account-fixture")
  in
  let integration_id = get_id ~label:"integration" (Integration_id.of_string "claude_code") in
  let runtime_id = get_id ~label:"runtime_id" (Runtime_id.of_string runtime_id) in
  let keeper_id = get_id ~label:"keeper_id" (Keeper_id.of_string keeper_id) in
  get_ok
    ~label:"provider account"
    (Result.map_error
       Authz_provider_account.error_to_string
       (Authz_provider_account.link t.zone ~user_id:owner ~provider_account_id ~integration_id));
  let (_ : Grant_id.t) =
    get_ok
      ~label:"runtime"
      (Result.map_error
         Authz_write.error_to_string
         (Authz_runtime.make
            t.zone
            ~user_id:owner
            ~provider_account_id
            ~runtime_id
            ~asked:{ Authz_runtime_event.model = "claude-sonnet-5"; effort = None; thinking = None }
            ~self_effects:Effect.(Set.of_list [ Read_state; Invoke_model; Use_tool ])
            ~draw:(fresh_draw ())))
  in
  get_ok
    ~label:"runtime assignment"
    (Result.map_error
       Authz_keeper.error_detail
       (Authz_keeper.assign t.zone ~user_id:owner ~keeper_id ~runtime_id))
;;

let with_fixture ?base_path ?(now_ms = fun () -> default_now_ms) ?(operator_keepers = []) f =
  let root = Filename.temp_dir "masc-rbac-fixture-" "" in
  Fun.protect
    ~finally:(fun () -> remove_tree root)
    (fun () ->
      let base_path =
        match base_path with
        | Some path -> path
        | None ->
          let path = Filename.concat root "base" in
          Unix.mkdir path 0o700;
          path
      in
      let config_dir = Filename.concat root "config" in
      let store_path = Filename.concat (Filename.concat root "store") "external.jsonl" in
      let workspace_id = get_id ~label:"workspace" (Workspace_id.of_string "workspace-test") in
      (match
         Authz_bootstrap.fresh_bootstrap
           { Authz_bootstrap.base_path
           ; config_dir = Some config_dir
           ; external_store = store_path
           ; workspace_id
           ; now_ms
           }
       with
       | Ok (_ : Authz_bootstrap.completed) -> ()
       | Error err ->
         failwith
           (Printf.sprintf
              "Masc_test_rbac_fixture: fresh_bootstrap failed: %s"
              (Authz_bootstrap.error_to_string err)));
      let log_path = Authz_log.path_of_base_path ~base_path in
      let zone =
        match Authz_zone.open_at_start ~changes:None ~now_ms ~log_path ~store_path with
        | Ok zone -> zone
        | Error err ->
          failwith
            (Printf.sprintf
               "Masc_test_rbac_fixture: open_at_start failed: %s"
               (Authz_zone.open_error_to_string err))
      in
      let draw = fresh_draw () in
      (* The agent rate limiter is one per process and counts requests by
         actor. Fixtures that admitted the same user ids shared one budget
         across a suite's cases, so a long suite met 429. Each fixture
         stands for its own server and admits its own users. *)
      let fixture_tag = Random_id.hex ~bytes:4 in
      let fixture_user_id role = Printf.sprintf "user-fixture-%s-%s" role fixture_tag in
      let admin_user_id =
        admit_user
          zone
          ~now_ms
          ~workspace_id
          ~invite_author:Author.Local_operator
          ~invite_id:"invite-fixture-admin"
          ~role:Authz_invite_event.Admin
          ~user_id:(fixture_user_id "admin")
          ~namespace:"ns-fixture-admin"
          ~identity:Authz_external_identity.local_operator
      in
      let admin_author = Author.Authenticated (Principal.Human admin_user_id) in
      let worker_identity =
        get_ok
          ~label:"worker_identity"
          (Result.map_error
             Authz_external_identity.error_to_string
             (Authz_external_identity.google ~sub:"fixture-worker-sub"))
      in
      let worker_user_id =
        admit_user
          zone
          ~now_ms
          ~workspace_id
          ~invite_author:admin_author
          ~invite_id:"invite-fixture-worker"
          ~role:Authz_invite_event.Member
          ~user_id:(fixture_user_id "worker")
          ~namespace:"ns-fixture-worker"
          ~identity:worker_identity
      in
      let player_identity =
        get_ok
          ~label:"player_identity"
          (Result.map_error
             Authz_external_identity.error_to_string
             (Authz_external_identity.google ~sub:"fixture-player-sub"))
      in
      let player_user_id =
        admit_user
          zone
          ~now_ms
          ~workspace_id
          ~invite_author:admin_author
          ~invite_id:"invite-fixture-player"
          ~role:Authz_invite_event.Player
          ~user_id:(fixture_user_id "player")
          ~namespace:"ns-fixture-player"
          ~identity:player_identity
      in
      List.iter (register_operator_keeper_on zone) operator_keepers;
      let admin_session = issue_session zone ~user_id:admin_user_id ~draw in
      let worker_session = issue_session zone ~user_id:worker_user_id ~draw in
      let player_session = issue_session zone ~user_id:player_user_id ~draw in
      let issue_pat ~label user_id =
        match
          Authz_pat.issue
            zone
            ~user_id
            ~draw
            ~scope:Authorization_scope.all
            ~expires_at_ms:(Some (now_ms () + (24 * 60 * 60 * 1000)))
        with
        | Ok pat -> pat
        | Error err ->
          failwith
            (Printf.sprintf
               "Masc_test_rbac_fixture: %s pat issue failed: %s"
               label
               (Authz_write.error_to_string err))
      in
      let admin_pat = issue_pat ~label:"admin" admin_user_id in
      let worker_pat = issue_pat ~label:"worker" worker_user_id in
      let service_credential =
        match
          Authz_service_credential.issue
            zone
            ~service_id:(get_id ~label:"service" (Service_id.of_string "fixture-service"))
            ~draw
        with
        | Ok cred -> cred
        | Error err ->
          failwith
            (Printf.sprintf
               "Masc_test_rbac_fixture: service credential issue failed: %s"
               (Authz_write.error_to_string err))
      in
      let player_credential =
        match
          Authz_player_credential.issue
            zone
            ~author:admin_author
            ~player_name:(get_id ~label:"player_name" (Player_name.of_string "fixture-guest"))
            ~expires_at_ms:(now_ms () + (24 * 60 * 60 * 1000))
            ~draw
        with
        | Ok cred -> cred
        | Error err ->
          failwith
            (Printf.sprintf
               "Masc_test_rbac_fixture: player credential issue failed: %s"
               (Authz_write.error_to_string err))
      in
      let unreachable ~url ~headers:_ =
        failwith (Printf.sprintf "Masc_test_rbac_fixture: unexpected network request to %s" url)
      in
      let login_routes =
        { Login_routes.zone
        ; transactions = Oidc_login_transaction.create ()
        ; google = None
        ; github = None
        ; get = unreachable
        ; post = (fun ~url ~headers ~body:_ -> unreachable ~url ~headers)
        ; now = (fun () -> ptime_of_ms (now_ms ()))
        ; draw
        }
      in
      let fixture =
        { root
        ; base_path
        ; config_dir
        ; store_path
        ; log_path
        ; zone
        ; workspace_id
        ; admin_user_id
        ; admin_session
        ; admin_pat
        ; worker_user_id
        ; worker_session
        ; player_user_id
        ; player_session
        ; player_credential
        ; worker_pat
        ; service_credential
        ; login_routes
        ; now_ms
        }
      in
      let access =
        Runtime_account_access.Multi_account
          { zone; base_path; now = (fun () -> Float.of_int (now_ms ()) /. 1000.) }
      in
      Runtime_account_access.For_testing.with_published access (fun () -> f fixture))
;;

let grant_worker_admin (installation : t) =
  let author =
    Authz_records.Author.Authenticated (Authz_types.Principal.Human installation.admin_user_id)
  in
  let body =
    Authz_admin_event.to_body (Granted { user_id = installation.worker_user_id }) |> Result.get_ok
  in
  Authz_zone.commit installation.zone { Authz_zone.author; kind = Authz_record.Kind.Admin_assignment; body }
;;

(* The next append observes another writer's bytes and stops the log. *)
let stop_log (stopped : t) =
  Out_channel.with_open_gen [ Open_append; Open_binary ] 0o600 stopped.log_path
    (fun out -> Out_channel.output_string out "{}\n");
  (match grant_worker_admin stopped with
   | Ok _ -> failwith "the moved log accepted a commit"
   | Error _ -> ());
  (match Authz_zone.read stopped.zone with
   | Ok _ -> failwith "the stopped log remained readable"
   | Error _ -> ())
;;

(* Publishing this zone for the check leaves the original fixture intact. *)
let with_unreadable_zone f =
  with_fixture @@ fun stopped ->
  stop_log stopped;
  f ()
;;

let with_fixture_eio ?base_path ?now_ms ?operator_keepers f =
  let sigchld_before = Sys.signal Sys.sigchld Sys.Signal_default in
  Fun.protect
    ~finally:(fun () -> Sys.set_signal Sys.sigchld sigchld_before)
    (fun () -> Eio_main.run (fun _env -> with_fixture ?base_path ?now_ms ?operator_keepers f))
;;

let session_headers ?origin ?(unsafe = false) cookie =
  let cookie_hdr =
    "cookie", Authz_browser_request.session_cookie ^ "=" ^ Authz_browser_session.Cookie.to_value cookie
  in
  let origin_hdrs =
    match origin, unsafe with
    | Some o, (true | false) -> [ "origin", o ]
    | None, true -> [ "origin", default_origin ]
    | None, false -> []
  in
  let csrf_hdrs =
    if unsafe
    then [ Authz_browser_request.csrf_header, Authz_browser_session.csrf_token cookie ]
    else []
  in
  (cookie_hdr :: origin_hdrs) @ csrf_hdrs
;;

let admin_headers ?origin ?unsafe t = session_headers ?origin ?unsafe t.admin_session
let worker_headers ?origin ?unsafe t = session_headers ?origin ?unsafe t.worker_session
let player_session_headers ?origin ?unsafe t = session_headers ?origin ?unsafe t.player_session

let pat_headers pat =
  [ "authorization", "Bearer " ^ Authz_credential_token.Pat.to_string pat ]
;;

let service_headers cred =
  [ "authorization", "Bearer " ^ Authz_credential_token.Service_credential.to_string cred ]
;;

let player_credential_headers cred =
  [ "authorization", "Bearer " ^ Authz_credential_token.Player_credential.to_string cred ]
;;

let admin_actor t = User_id.to_string t.admin_user_id
let worker_actor t = User_id.to_string t.worker_user_id

let issue_player_credential t ~player_name =
  let draw = fresh_draw () in
  let author = Author.Authenticated (Principal.Human t.admin_user_id) in
  let player_name = get_id ~label:"player_name" (Player_name.of_string player_name) in
  match
    Authz_player_credential.issue
      t.zone
      ~author
      ~player_name
      ~expires_at_ms:(t.now_ms () + (24 * 60 * 60 * 1000))
      ~draw
  with
  | Ok cred -> cred
  | Error err ->
    failwith
      (Printf.sprintf
         "Masc_test_rbac_fixture: issue_player_credential failed: %s"
         (Authz_write.error_to_string err))
;;
