open Masc

(* The dashboard's "new Keeper" writes the definition through the config patch
   route. A Keeper made there is an operator Keeper, and the engine runs one
   only when the authorization log names its owner, so the route records that
   owner before it writes the file. *)

module Patch = Server_dashboard_http_candle_config

let trusted_zone (fx : Masc_test_rbac_fixture.t) =
  match Authz_zone.read fx.zone with
  | Ok trusted -> trusted
  | Error _ -> Alcotest.fail "fixture zone uncertain"
;;

let admin_caller (fx : Masc_test_rbac_fixture.t) =
  let trusted = trusted_zone fx in
  let gate_req : Auth_gate.request =
    { credentials =
        { authorization = []
        ; internal_token = []
        ; session_cookies = [ Authz_browser_session.Cookie.to_value fx.admin_session ]
        ; query_credential = false
        }
    ; method_ = Authz_browser_request.Safe
    ; origin = Authz_browser_request.No_origin
    ; csrf = None
    }
  in
  match Auth_gate.decide trusted ~now_ms:(fx.now_ms ()) Route_access.Read_auth gate_req with
  | Ok (Auth_gate.Authenticated caller) ->
    { Server_auth_context.caller; state = (trusted :> Authz_zone.snapshot).Authz_zone.state }
  | Ok (Auth_gate.Anonymous | Auth_gate.Judged_by_route) | Error _ ->
    Alcotest.fail "fixture admin session refused by Auth_gate"
;;

let owner_label fx name =
  let state = (trusted_zone fx :> Authz_zone.snapshot).Authz_zone.state in
  match Authz_keeper_state.engine_owner state.Authz_state.keepers name with
  | None -> "none"
  | Some Authz_keeper_state.Operator -> "operator"
  | Some (Authz_keeper_state.Person _) -> "person"
;;

let create ~config ~caller ~dry_run name =
  Patch.config_patch_json
    ~config
    ~actor:"dashboard-test"
    ~caller
    ~body_str:
      (Yojson.Safe.to_string
         (`Assoc
             [ "target", `String "keeper_create"
             ; "keeper_name", `String name
             ; "dry_run", `Bool dry_run
             ; "changes", `List []
             ]))
    ()
;;

let status_of = function
  | Ok (_ : Yojson.Safe.t) -> 200
  | Error (status, (_ : Yojson.Safe.t)) -> Httpun.Status.to_code status
;;

let with_fixture f =
  let dir = Filename.temp_file "dashboard-keeper-create" ".dir" in
  Sys.remove dir;
  Unix.mkdir dir 0o700;
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Eio.Switch.run
  @@ fun sw ->
  Eio_context.with_test_env
    ~net:(Eio.Stdenv.net env)
    ~clock:(Eio.Stdenv.clock env)
    ~mono_clock:(Eio.Stdenv.mono_clock env)
    ~sw
    (fun () ->
      Masc_test_rbac_fixture.with_fixture ~base_path:dir (fun fx ->
        f ~config:(Workspace_utils.default_config dir) fx))
;;

let definition_exists ~config name =
  Sys.file_exists
    (Config_dir_resolver.keeper_toml_path_for_base_path
       ~base_path:config.Workspace.base_path
       name)
;;

let test_a_created_keeper_is_an_operator_keeper () =
  with_fixture (fun ~config fx ->
    let name = "dashboard-made" in
    let caller = Some (admin_caller fx) in
    Alcotest.(check int) "the preview answers" 200 (status_of (create ~config ~caller ~dry_run:true name));
    Alcotest.(check string) "a preview registers nobody" "none" (owner_label fx name);
    Alcotest.(check bool) "a preview writes no file" false (definition_exists ~config name);
    Alcotest.(check int) "the create answers" 200 (status_of (create ~config ~caller ~dry_run:false name));
    Alcotest.(check string)
      "the log names the created Keeper an operator Keeper"
      "operator"
      (owner_label fx name);
    Alcotest.(check bool) "the definition is written" true (definition_exists ~config name))
;;

let test_a_person_keepers_name_is_refused () =
  with_fixture (fun ~config fx ->
    let name = "kp-dashboard-person" in
    Masc_test_rbac_fixture.create_person_keeper
      fx
      ~owner:fx.worker_user_id
      ~keeper_id:"dashboard-person"
      ~engine_name:name;
    let caller = Some (admin_caller fx) in
    Alcotest.(check int)
      "a person's Keeper name is refused as a conflict"
      409
      (status_of (create ~config ~caller ~dry_run:false name));
    Alcotest.(check string) "the person still owns it" "person" (owner_label fx name);
    Alcotest.(check bool) "no operator definition is written" false (definition_exists ~config name))
;;

let () =
  Alcotest.run
    "dashboard_keeper_create_owner"
    [ ( "create"
      , [ Alcotest.test_case
            "a created Keeper is an operator Keeper"
            `Quick
            test_a_created_keeper_is_an_operator_keeper
        ; Alcotest.test_case
            "a person's Keeper name is refused"
            `Quick
            test_a_person_keepers_name_is_refused
        ] )
    ]
;;
