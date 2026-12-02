(* Invites through the real router: who may issue, what the answer carries,
   and that revoking a name that holds the DOS controller frees it. *)

open Alcotest
module Routes = Server_routes_http_routes_play

let remove_tree path =
  let rec go path =
    if (Unix.lstat path).Unix.st_kind = Unix.S_DIR then begin
      Array.iter (fun name -> go (Filename.concat path name)) (Sys.readdir path);
      Unix.rmdir path
    end
    else Unix.unlink path
  in
  go path

let with_dir prefix f =
  let dir = Filename.temp_dir prefix "" in
  Fun.protect ~finally:(fun () -> remove_tree dir) (fun () -> f dir)

(* Only process/container creation is replaced; HTTP effects use the attached
   worker's SDK transport and host controller admission. *)
let with_worker ~base_path f =
  Eio_main.run (fun env ->
    let previous_runtime = Runtime.For_testing.snapshot () in
    Fs_compat.set_fs (Eio.Stdenv.fs env);
    Fun.protect ~finally:(fun () ->
      Runtime.For_testing.restore previous_runtime;
      Server_auth.clear_server_state ();
      Fs_compat.clear_fs ()) (fun () ->
      Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 30. (fun () ->
        Eio.Switch.run (fun sw ->
          Eio_context.with_test_env ~sw ~net:(Eio.Stdenv.net env)
            ~clock:(Eio.Stdenv.clock env) ~mono_clock:(Eio.Stdenv.mono_clock env) (fun () ->
            let runtime_path = Filename.concat base_path "runtime.toml" in
            Out_channel.with_open_bin runtime_path (fun channel -> output_string channel {|[providers.local]
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1/v1"
[models.sample]
api-name = "sample"
max-context = 1024
[local.sample]
[runtime]
default = "local.sample"
|});
            (match Runtime.init_default ~config_path:runtime_path with
             | Ok () -> () | Error detail -> fail detail);
            Masc.Lane_addon_runtime.For_testing.reset ();
            Masc_test_rbac_fixture.with_fixture ~base_path (fun fx ->
              Machine_worker_fixture.with_dos ~clock:(Eio.Stdenv.clock env) ~sw ~base_path
                (fun ~invoke:_ ~detach -> f ~fx ~detach)))))))

let loopback_request_authority () =
  match Server_request_authority.of_host_port ~host:"127.0.0.1" ~port:8935 with
  | Ok authority -> authority
  | Error `Malformed -> fail "failed to construct loopback request authority"

let dispatch ~state ~meth ~target ~headers ~body =
  Server_request_authority.with_current (loopback_request_authority ()) (fun () ->
    let router = Routes.add_routes (Masc.Http_server_eio.Router.create ()) in
    Server_auth.publish_server_state state;
    let response_buf = Buffer.create 1024 in
    let conn =
      Httpun.Server_connection.create (fun reqd ->
        Masc.Http_server_eio.Router.dispatch router (Httpun.Reqd.request reqd) (Masc.Http_reqd.of_httpun reqd))
    in
    let extra_headers =
      List.map (fun (k, v) -> Printf.sprintf "%s: %s\r\n" k v) headers |> String.concat ""
    in
    let request_str =
      Printf.sprintf
        "%s %s HTTP/1.1\r\n\
         Host: 127.0.0.1:8935\r\n\
         %s\
         Content-Type: application/json\r\n\
         Content-Length: %d\r\n\
         \r\n\
         %s"
        meth target extra_headers (String.length body) body
    in
    let bytes = Bigstringaf.of_string ~off:0 ~len:(String.length request_str) request_str in
    ignore (Httpun.Server_connection.read_eof conn bytes ~off:0 ~len:(Bigstringaf.length bytes));
    let rec flush () =
      match Httpun.Server_connection.next_write_operation conn with
      | `Write iovecs ->
        let written =
          List.fold_left
            (fun total (iov : Bigstringaf.t Httpun.IOVec.t) ->
              Buffer.add_string response_buf
                (Bigstringaf.substring iov.buffer ~off:iov.off ~len:iov.len);
              total + iov.len)
            0 iovecs
        in
        Httpun.Server_connection.report_write_result conn (`Ok written);
        flush ()
      | `Yield | `Close _ -> ()
    in
    flush ();
    Server_auth.clear_server_state ();
    Buffer.contents response_buf)

let status_of response =
  match String.split_on_char ' ' response with
  | _ :: status :: _ -> int_of_string status
  | _ -> failf "could not parse response status: %S" response

let body_of response =
  let separator = "\r\n\r\n" in
  let rec find i =
    if i + 4 > String.length response then failf "no body in %S" response
    else if String.sub response i 4 = separator then i + 4
    else find (i + 1)
  in
  let start = find 0 in
  Yojson.Safe.from_string (String.sub response start (String.length response - start))

let member name = function
  | `Assoc fields -> List.assoc_opt name fields
  | _ -> None

let string_member name json =
  match member name json with Some (`String s) -> s | _ -> failf "no string %s in %s" name (Yojson.Safe.to_string json)

let bool_member name json =
  match member name json with Some (`Bool b) -> b | _ -> failf "no bool %s in %s" name (Yojson.Safe.to_string json)

let hello_com = "\xb4\x09\xba\x11\x01\xcd\x21\xb4\x00\xcd\x16\x09\xc0\x74\xf8\xcd\x20HI$"

let dos_ok what = function
  | Ok _ -> ()
  | Error e -> fail (what ^ ": " ^ Dos_lane.error_to_string e)

let controller () =
  match Dos_lane.screen () with
  | Ok { Dos_lane.controller; _ } -> controller
  | Error e -> fail ("screen: " ^ Dos_lane.error_to_string e)

let find_invite name body =
  match member "invites" body with
  | Some (`List entries) ->
    List.find_opt (fun entry -> member "name" entry = Some (`String name)) entries
  | _ -> fail "invite list missing"

let test_invite_routes () =
  with_dir "play-invite-routes-" (fun base_path ->
    let state = Masc.Mcp_server.For_testing.create_state ~base_path in
    Masc_test_deps.with_process_env "MASC_HTTP_BASE_URL" (Some "http://127.0.0.1:8935") (fun () ->
      with_worker ~base_path (fun ~fx ~detach ->
        let admin_get = Masc_test_rbac_fixture.admin_headers fx in
        let admin_unsafe =
          Masc_test_rbac_fixture.admin_headers ~origin:"http://127.0.0.1:8935" ~unsafe:true fx
        in
        let worker = Masc_test_rbac_fixture.pat_headers fx.worker_pat in
        let call ?(body = "") ~headers meth target = dispatch ~state ~meth ~target ~headers ~body in
        let invites = Routes.invites_path in
        let issue_body = {|{"name":"minsu","hours":2}|} in
        check int "a worker cannot issue" 403 (status_of (call ~headers:worker "POST" invites ~body:issue_body));
        let foreign_issue = {|{"name":"minsu","hours":2,"expected_workspace":{"base_path":"/foreign","masc_root":"/foreign/.masc"}}|} in
        check int "foreign workspace cannot issue credential" 409
          (status_of (call ~headers:admin_unsafe "POST" invites ~body:foreign_issue));
        List.iter (fun invalid_base ->
        Masc_test_deps.with_process_env "MASC_HTTP_BASE_URL" (Some invalid_base) (fun () ->
          let unready = call ~headers:admin_unsafe "POST" invites ~body:issue_body in
          check int "invalid MASC_HTTP_BASE_URL is not ready" 409 (status_of unready);
          let unready_json = body_of unready in
          check string "not_ready code" "not_ready" (string_member "code" unready_json);
          check bool "missing names public_base_url_not_http" true
            (member "missing" unready_json = Some (`List [ `String "public_base_url_not_http" ]));
          let listed = call ~headers:admin_get "GET" invites in
          check int "invite list answers after refusal" 200 (status_of listed);
          check bool "no invite was created on refusal" true
            (Option.is_none (find_invite "minsu" (body_of listed)))))
          [ "masc.example.com"; "http://256.256.256.256" ];
        let issued = call ~headers:admin_unsafe "POST" invites ~body:issue_body in
        check int "the operator issues" 201 (status_of issued);
        let issued = body_of issued in
        check string "the answer names the invite" "minsu" (string_member "name" issued);
        let link = string_member "link" issued in
        let prefix = "http://127.0.0.1:8935/play#" in
        check string "the link opens the play page" prefix (String.sub link 0 (String.length prefix));
        let player = String.sub link (String.length prefix) (String.length link - String.length prefix) in
        let player_headers = [ "authorization", "Bearer " ^ player ] in
        check int "a player cannot issue" 403 (status_of (call ~headers:player_headers "POST" invites ~body:issue_body));
        check int "a player cannot list" 403 (status_of (call ~headers:player_headers "GET" invites));
        (* The controller is reported once for the list, as its state and,
           when someone holds it, their name. *)
        let listed_controller what =
          let listed = call ~headers:admin_get "GET" invites in
          check int (what ^ ": the list answers") 200 (status_of listed);
          let body = body_of listed in
          (match find_invite "minsu" body with
           | Some entry ->
             check string (what ^ ": listed by name") "minsu" (string_member "name" entry);
             check bool (what ^ ": not expired") false (bool_member "expired" entry)
           | None -> failf "%s: minsu missing from invite list" what);
          match member "controller" body with
          | Some controller ->
            ( string_member "state" controller
            , match member "name" controller with Some (`String name) -> Some name | _ -> None )
          | None -> failf "%s: the list carries no controller" what
        in
        let controller_state = pair string (option string) in
        (* No DOS program is loaded, as right after a server restart: the
           invite stays listed, and nobody holds the controller. *)
        check controller_state "no machine loaded" ("no_machine", None)
          (listed_controller "no machine loaded");
        check int "foreign workspace cannot revoke issued credential" 409
          (status_of (call ~headers:admin_unsafe "DELETE"
            (invites ^ "/minsu?expected_base_path=%2Fforeign&expected_masc_root=%2Fforeign%2F.masc")));
        let again = call ~headers:admin_unsafe "POST" invites ~body:issue_body in
        check int "the same name again is a conflict" 409 (status_of again);
        check string "because an invite has it" "invite" (string_member "taken_by" (body_of again));
        (* Server_refusal: [code] is what a client branches on, [error] the
           sentence a person reads. *)
        check string "named by its code" "name_taken" (string_member "code" (body_of again));
        check string "and said in a sentence" "another participant already has this name"
          (string_member "error" (body_of again));
        List.iter
          (fun (body, what) ->
            check int what 400 (status_of (call ~headers:admin_unsafe "POST" invites ~body)))
          [ {|{"name":"Minsu","hours":2}|}, "an uppercase name is a 400"
          ; {|{"name":"min-su","hours":2}|}, "a hyphenated name is a 400"
          ; {|{"name":"minji"}|}, "no hours is a 400: an invite always expires"
          ; {|{"name":"minji","hours":"2"}|}, "text hours is a 400"
          ; {|{"name":"minji","hours":0}|}, "zero hours is a 400"
          ; {|not json|}, "a body that is not JSON is a 400"
          ];
        let dir = Filename.temp_dir "play-invite-dos-" "" in
        Fun.protect
          ~finally:(fun () ->
            Dos_lane.install_activity_observer None;
            (match Dos_lane.eject ~who:"operator" ~announce:ignore () with
             | Ok () | Error _ -> ());
            remove_tree dir)
          (fun () ->
            Dos_lane.install_activity_observer (Some (fun () -> Machine_configuration.Enabled));
            dos_ok "load"
              (Dos_lane.load ~who:"operator" ~ledger_dir:(Filename.concat dir "ledger")
                 ~saves_dir:(Filename.concat dir "saves")
                 ~checkpoint_dir:(Filename.concat dir "checkpoints") ~previous_autosave:Dos_lane.Keep_previous_autosave ~program_name:"game.com"
                 ~program_bytes:hello_com ~files:[] ~announce:ignore);
            check controller_state "loading gives the controller to the loader" ("held", Some "operator")
              (listed_controller "loaded by the operator");
            dos_ok "free" (Dos_lane.pass ~who:"operator" ~to_:None ~announce:ignore);
            check controller_state "a loaded machine nobody controls" ("free", None)
              (listed_controller "loaded, freed");
            dos_ok "pass" (Dos_lane.pass ~who:"operator" ~to_:(Some "minsu") ~announce:ignore);
            check (option string) "the invite holds the controller" (Some "minsu") (controller ());
            check controller_state "holding the controller" ("held", Some "minsu")
              (listed_controller "passed to the invite");
            let revoked = call ~headers:admin_unsafe "DELETE" (invites ^ "/minsu") in
            check int "the operator revokes" 200 (status_of revoked);
            check bool "and the controller it held is freed" true
              (bool_member "released_controller" (body_of revoked));
            check (option string) "nobody holds the controller" None (controller ()));
        check int "the revoked bearer stops authenticating" 401
          (status_of (call ~headers:player_headers "GET" invites));
        let gone = call ~headers:admin_unsafe "DELETE" (invites ^ "/minsu") in
        check int "revoking it again finds nothing" 404 (status_of gone);
        check string "the code the TUI reads as already gone" "no_such_invite"
          (string_member "code" (body_of gone));
        (* A request the invitee sent before the delete can take the freed
           controller after it. Revoking again frees it. *)
        let dir = Filename.temp_dir "play-invite-retake-" "" in
        Fun.protect
          ~finally:(fun () ->
            Dos_lane.install_activity_observer None;
            (match Dos_lane.eject ~who:"operator" ~announce:ignore () with
             | Ok () | Error _ -> ());
            remove_tree dir)
          (fun () ->
            Dos_lane.install_activity_observer (Some (fun () -> Machine_configuration.Enabled));
            dos_ok "load"
              (Dos_lane.load ~who:"operator" ~ledger_dir:(Filename.concat dir "ledger")
                 ~saves_dir:(Filename.concat dir "saves")
                 ~checkpoint_dir:(Filename.concat dir "checkpoints") ~previous_autosave:Dos_lane.Keep_previous_autosave ~program_name:"game.com"
                 ~program_bytes:hello_com ~files:[] ~announce:ignore);
            dos_ok "the late request" (Dos_lane.pass ~who:"operator" ~to_:(Some "minsu") ~announce:ignore);
            let freed = call ~headers:admin_unsafe "DELETE" (invites ^ "/minsu") in
            check int "revoking a gone invite that holds the controller frees it" 200 (status_of freed);
            check bool "it says nothing was revoked" false (bool_member "revoked" (body_of freed));
            check bool "and that the controller was freed" true
              (bool_member "released_controller" (body_of freed));
            check (option string) "nobody holds the controller" None (controller ()));
        let unknown_invite = call ~headers:admin_unsafe "DELETE" (invites ^ "/codex") in
        check int "an unknown name is not an invite" 404 (status_of unknown_invite);
        check string "named no_such_invite" "no_such_invite"
          (string_member "code" (body_of unknown_invite));
        check int "and the worker keeps its credential" 403
          (status_of (call ~headers:worker "POST" invites ~body:issue_body));
        detach ())))

let test_invalid_persisted_invite_is_unavailable () =
  with_dir "play-invalid-expiry-route-" (fun base_path ->
    Auth.save_auth_config base_path
      { Masc_domain.default_auth_config with enabled = true; require_token = true };
    let player =
      match Auth.create_token base_path ~agent_name:"visitor" ~role:Masc_domain.Player with
      | Ok (token, _) -> token
      | Error err -> failf "create_token failed: %s" (Masc_domain.masc_error_to_string err)
    in
    let credential = match Auth.load_credential base_path "visitor" with
      | Some value -> value | None -> fail "fixture Player is missing" in
    Auth.save_credential base_path { credential with expires_at = Some "invalid-expiry" };
    Eio_main.run (fun env ->
      Masc_test_deps.init_eio_clock env;
      (match Masc.Play_invite.list ~base_path ~now:(Time_compat.now ()) with
       | Error (Masc.Play_invite.Invalid_expiry (Masc_domain.Credential_expiry.Invalid_timestamp "invalid-expiry")) -> ()
       | Error (Masc.Play_invite.Invalid_expiry _) -> fail "unexpected invalid expiry detail"
       | Error (Masc.Play_invite.Credentials_unavailable err) ->
         failf "unexpected credentials unavailable: %s" (Masc_domain.masc_error_to_string err)
       | Ok _ -> fail "persisted malformed invite must fail closed");
      check bool "invalid bearer remains denied" true
        (Result.is_error (Auth.find_static_credential_by_token base_path ~token:player))))

(* With no DOS add-on attached the machine cannot be asked at all. The
   invites stay listed and the list says why the controller is unknown. *)
let test_list_without_machine_worker_is_unobserved () =
  with_dir "play-invite-unobserved-" (fun base_path ->
    let state = Masc.Mcp_server.For_testing.create_state ~base_path in
    Eio_main.run (fun env ->
      Masc_test_deps.init_eio_clock env;
      Masc_test_rbac_fixture.with_fixture ~base_path (fun fx ->
        ignore
          (Masc_test_rbac_fixture.issue_player_credential fx ~player_name:"visitor"
            : Authz_credential_token.Player_credential.t);
        Masc.Lane_addon_runtime.For_testing.reset ();
        let result =
          dispatch ~state ~meth:"GET" ~target:Routes.invites_path
            ~headers:(Masc_test_rbac_fixture.admin_headers fx) ~body:""
        in
        check int "the list answers without a machine worker" 200 (status_of result);
        let body = body_of result in
        (match find_invite "visitor" body with
         | Some entry -> check string "the invite is listed" "visitor" (string_member "name" entry)
         | None -> fail "visitor missing from invite list");
        match member "controller" body with
        | Some controller ->
          check string "the controller is unobserved" "unobserved" (string_member "state" controller);
          check bool "and the list says why" true (string_member "reason" controller <> "")
        | None -> fail "the list carries no controller")))

let () =
  run "play-invite-routes"
    [ ("routes", [ test_case "persisted malformed invite returns 503" `Quick test_invalid_persisted_invite_is_unavailable
      ; test_case "list without a machine worker reports why" `Quick
          test_list_without_machine_worker_is_unobserved
      ; test_case "issue, list and revoke through the router" `Quick test_invite_routes ]) ]
