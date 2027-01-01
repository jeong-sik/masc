(* Through the real router: a person's press, type, step and pass reach the
   same DOS tools a Keeper calls, under the credential's name, and wait for
   their turn like one. *)

open Alcotest

let seats ~base_path =
  match Masc.Play_seat.participants ~base_path ~keepers:[] with
  | Ok names -> names
  | Error detail -> fail detail

let with_dir prefix f =
  let dir = Filename.temp_dir prefix "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree dir) (fun () -> f dir)

(* Only process/container creation is replaced; HTTP effects use the attached
   worker's SDK transport and host controller admission. *)
let with_worker ?now_ms ~base_path f =
  Eio_main.run (fun env ->
    let previous_runtime = Runtime_config_commit.For_testing.snapshot () in
    Fs_compat.set_fs (Eio.Stdenv.fs env);
    Fun.protect ~finally:(fun () ->
      Runtime_config_commit.For_testing.restore previous_runtime;
      Server_auth.clear_server_state ();
      Fs_compat.clear_fs ()) (fun () ->
      Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 30. (fun () ->
        Eio.Switch.run (fun sw ->
          Eio_context.with_test_env ~sw ~net:(Eio.Stdenv.net env)
            ~clock:(Eio.Stdenv.clock env) ~mono_clock:(Eio.Stdenv.mono_clock env) (fun () ->
            Masc_test_rbac_fixture.with_fixture ~base_path ?now_ms (fun fx ->
              let runtime_path = Filename.concat base_path "runtime.toml" in
              Out_channel.with_open_bin runtime_path (fun channel -> output_string channel {|[providers.local]
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1/v1"
[runtime]
default = "main"
[runtime.orders.main]
steps = [{ service = "local", model = "sample" }]
[runtime.services.local.models.sample]
max-context = 1024
tools-support = false
|});
              (match Runtime.init_default ~config_path:runtime_path with
               | Ok () -> () | Error detail -> fail detail);
              Masc.Lane_addon_runtime.For_testing.reset ();
              Machine_worker_fixture.with_dos ~clock:(Eio.Stdenv.clock env) ~sw ~base_path
                (fun ~invoke:_ ~detach -> f ~fx ~detach)))))))

let loopback_request_authority () =
  match Server_request_authority.of_host_port ~host:"127.0.0.1" ~port:8935 with
  | Ok authority -> authority
  | Error `Malformed -> fail "failed to construct loopback request authority"

let dispatch ~state ~target ?(headers = []) ~body () =
  Server_request_authority.with_current (loopback_request_authority ()) (fun () ->
    let router = Server_routes_http_routes_dos.add_routes (Masc.Http_server_eio.Router.create ()) in
    Server_auth.publish_server_state state;
    Fun.protect ~finally:Server_auth.clear_server_state (fun () ->
      let response_buf = Buffer.create 1024 in
      let conn =
        Httpun.Server_connection.create (fun reqd ->
          Masc.Http_server_eio.Router.dispatch router (Httpun.Reqd.request reqd) (Masc.Http_reqd.of_httpun reqd))
      in
      let has_origin =
        List.exists (fun (k, _) -> String.equal (String.lowercase_ascii k) "origin") headers
      in
      let origin_header = if has_origin then "" else "Origin: http://127.0.0.1:8935\r\n" in
      let extra_headers =
        String.concat "" (List.map (fun (k, v) -> Printf.sprintf "%s: %s\r\n" k v) headers)
      in
      let request_str =
        Printf.sprintf
          "POST %s HTTP/1.1\r\n\
           Host: 127.0.0.1:8935\r\n\
           %s%sContent-Type: application/json\r\n\
           Content-Length: %d\r\n\
           \r\n\
           %s"
          target
          origin_header
          extra_headers
          (String.length body) body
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
      Buffer.contents response_buf))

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

let message_of response =
  match body_of response with
  | `Assoc fields ->
    (match List.assoc_opt "message" fields with Some (`String m) -> m | _ -> "")
  | _ -> ""

(* Waits for a key, then exits: every press runs until it is ready again. *)
let hello_com = "\xb4\x09\xba\x11\x01\xcd\x21\xb4\x00\xcd\x16\x09\xc0\x74\xf8\xcd\x20HI$"

let dos_ok what = function
  | Ok _ -> ()
  | Error e -> fail (what ^ ": " ^ Dos_lane.error_to_string e)

let controller () =
  match Dos_lane.screen () with
  | Ok { Dos_lane.controller; _ } -> controller
  | Error e -> fail ("screen: " ^ Dos_lane.error_to_string e)

let controller_opt () =
  match Dos_lane.screen () with
  | Ok { Dos_lane.controller; _ } -> controller
  | Error _ -> None

let contains ~sub s =
  let n = String.length sub and m = String.length s in
  let rec at i = i + n <= m && (String.sub s i n = sub || at (i + 1)) in
  at 0

let change_count () =
  match Dos_lane.live ~since:None with
  | Dos_lane.Changed (mark, _) -> mark.Dos_lane.count
  | Dos_lane.Unchanged _ | Dos_lane.Nothing_loaded -> fail "no DOS machine is loaded"

let newest_activity () =
  match Dos_lane.recent_activity () with
  | entry :: _ -> entry.Machine_action_feed.who, entry.Machine_action_feed.action
  | [] -> fail "no activity"

let starts_with ~prefix s = String.length s >= String.length prefix && String.sub s 0 (String.length prefix) = prefix

let issue_expiring_holder_headers (fx : Masc_test_rbac_fixture.t) ~role ~name ~expires_at_ms =
  let draw () = Random_id.hex ~bytes:32 in
  let admin_author =
    Authz_records.Author.Authenticated (Authz_types.Principal.Human fx.admin_user_id)
  in
  match role with
  | Masc_domain.Player ->
    let player_name =
      match Authz_types.Player_name.of_string name with
      | Ok value -> value
      | Error err -> fail (Authz_id.error_to_string err)
    in
    let cred =
      match Authz_player_credential.issue fx.zone ~author:admin_author ~player_name ~expires_at_ms ~draw with
      | Ok cred -> cred
      | Error err -> fail (Authz_write.error_to_string err)
    in
    Masc_test_rbac_fixture.player_credential_headers cred
  | Masc_domain.Admin | Masc_domain.Worker ->
    let invite_role =
      match role with
      | Masc_domain.Admin -> Authz_invite_event.Admin
      | Masc_domain.Worker -> Authz_invite_event.Member
      | Masc_domain.Player -> assert false
    in
    let invite_id =
      match Authz_types.Invite_id.of_string ("invite-dos-" ^ name) with
      | Ok value -> value
      | Error err -> fail (Authz_id.error_to_string err)
    in
    let invite_body =
      match
        Authz_invite_event.to_body
          (Authz_invite_event.Issued
             { invite_id
             ; token_digest = Authz_invite_event.Token_digest.of_token (draw ())
             ; expires_at_ms = fx.now_ms () + (24 * 60 * 60 * 1000)
             ; role = invite_role
             })
      with
      | Ok body -> body
      | Error err -> fail (Authz_body.error_to_string err)
    in
    (match
       Authz_zone.commit
         fx.zone
         { Authz_zone.author = admin_author
         ; kind = Authz_record.Kind.Invite
         ; body = invite_body
         }
     with
     | Ok (_ : Authz_zone.committed) -> ()
     | Error err -> fail (Authz_zone.error_detail err));
    let user_id =
      match Authz_types.User_id.of_string name with
      | Ok value -> value
      | Error err -> fail (Authz_id.error_to_string err)
    in
    let namespace =
      match Authz_types.Account_home_namespace.of_string ("ns-" ^ name) with
      | Ok value -> value
      | Error err -> fail (Authz_id.error_to_string err)
    in
    let identity =
      match Authz_external_identity.google ~sub:("sub-dos-" ^ name) with
      | Ok value -> value
      | Error err -> fail (Authz_external_identity.error_to_string err)
    in
    let admission_body =
      match
        Authz_admission_event.to_body
          { Authz_admission_event.user_id
          ; identity
          ; through = Authz_admission_event.Invite invite_id
          ; membership =
              { Authz_admission_event.workspace_id = fx.workspace_id
              ; account_home_namespace = namespace
              }
          }
      with
      | Ok body -> body
      | Error err -> fail (Authz_body.error_to_string err)
    in
    (match
       Authz_zone.commit
         fx.zone
         { Authz_zone.author =
             Authz_records.Author.Authenticated (Authz_types.Principal.Human user_id)
         ; kind = Authz_record.Kind.Admission
         ; body = admission_body
         }
     with
     | Ok (_ : Authz_zone.committed) -> ()
     | Error err -> fail (Authz_zone.error_detail err));
    let pat =
      match
        Authz_pat.issue
          fx.zone
          ~user_id
          ~draw
          ~scope:Authz_types.Authorization_scope.all
          ~expires_at_ms:(Some expires_at_ms)
      with
      | Ok pat -> pat
      | Error err -> fail (Authz_write.error_to_string err)
    in
    Masc_test_rbac_fixture.pat_headers pat

let test_a_person_plays_in_turn () =
  with_dir "dos-input-routes-" (fun base_path ->
    let state = Masc.Mcp_server.For_testing.create_state ~base_path in
    with_worker ~base_path (fun ~fx ~detach ->
      let operator_actor = Masc_test_rbac_fixture.admin_actor fx in
      let operator =
        Masc_test_rbac_fixture.admin_headers ~origin:"http://127.0.0.1:8935" ~unsafe:true fx
      in
      let player =
        Masc_test_rbac_fixture.player_credential_headers
          (Masc_test_rbac_fixture.issue_player_credential fx ~player_name:"minsu")
      in
      let post ?(headers = []) target body = dispatch ~state ~target ~headers ~body () in
      let dir = Filename.temp_dir "dos-input-machine-" "" in
      Fun.protect
        ~finally:(fun () ->
          Dos_lane.install_activity_observer None;
          (match Dos_lane.eject ~who:(Option.value (controller_opt ()) ~default:operator_actor) ~announce:ignore () with
           | Ok () | Error _ -> ());
          Fs_compat.remove_tree dir)
        (fun () ->
          Dos_lane.install_activity_observer (Some (fun () -> Machine_configuration.Enabled));
          dos_ok "load"
            (Dos_lane.load ~who:operator_actor ~ledger_dir:(Filename.concat dir "ledger")
               ~saves_dir:(Filename.concat dir "saves")
               ~checkpoint_dir:(Filename.concat dir "checkpoints") ~previous_autosave:Dos_lane.Keep_previous_autosave ~program_name:"game.com"
               ~program_bytes:hello_com ~files:[] ~announce:ignore);
          check (option string) "the loader holds the controller" (Some operator_actor) (controller ());
          check int "no bearer is refused" 401
            (status_of (post "/api/v1/dos/press" {|{"keys":["x"]}|}));
          let before = change_count () in
          let early = post ~headers:player "/api/v1/dos/press" {|{"keys":["x"]}|} in
          let check_rejection reply =
            check string "the caller can distinguish refusal from a lost outcome" "proven_pre_effect"
              Yojson.Safe.Util.(body_of reply |> member "effect_disposition" |> to_string)
          in
          check int "a press out of turn is refused" 400 (status_of early);
          check_rejection early;
          check bool "and the refusal names who holds it" true (contains ~sub:operator_actor (message_of early));
          check int "and the machine did not move" before (change_count ());
          List.iter
            (fun (target, body, what) ->
              let refused = post ~headers:operator target body in
              check int what 400 (status_of refused);
              check_rejection refused;
              check int (what ^ " moves nothing") before (change_count ()))
            [ "/api/v1/dos/press", {|{"keys":"x"}|}, "keys as a string is a 400"
            ; "/api/v1/dos/press", {|{"keys":["x"],"steps":"100"}|}, "text steps is a 400"
            ; "/api/v1/dos/press", {|{"keys":["x"],"hold":1}|}, "an unknown field is a 400"
            ; "/api/v1/dos/type", {|{}|}, "type without text is a 400"
            ; "/api/v1/dos/step", {|{"until_ready":"yes"}|}, "a text until_ready is a 400"
            ; "/api/v1/dos/press", {|not json|}, "a body that is not JSON is a 400"
            ];
          let stray = post ~headers:operator "/api/v1/dos/pass" {|{"to":"nobody"}|} in
          check int "a pass to a name not at the machine is a 400" 400 (status_of stray);
          check bool "and says so" true (contains ~sub:"not at the DOS machine" (message_of stray));
          check (option string) "and the operator keeps the controller" (Some operator_actor)
            (controller ());
          check int "the operator passes to the invite" 200
            (status_of (post ~headers:operator "/api/v1/dos/pass" {|{"to":"minsu"}|}));
          check (option string) "the invite holds the controller" (Some "minsu") (controller ());
          check int "begin a viewer hold" 200
            (status_of (post ~headers:player "/api/v1/dos/press"
               {|{"keys":["shift"],"hold_frames":5,"frames":5,"hold_id":"view-1"}|}));
          let release headers id =
            post ~headers "/api/v1/dos/press" (Printf.sprintf {|{"keys":[],"hold_id":"%s"}|} id)
          in
          check int "another controller cannot end it" 400 (status_of (release operator "view-1"));
          check int "a stale hold cannot end it" 400 (status_of (release player "old"));
          let released = release player "view-1" in
          check int "release without another key" 200 (status_of released);
          check bool "the game did not run" true
            (Yojson.Safe.Util.(body_of released |> member "data" |> member "steps_run") = `Int 0);
          check (option string) "release preserves control" (Some "minsu") (controller ());
          let pressed = post ~headers:player "/api/v1/dos/press" {|{"keys":["x"]}|} in
          check int "the invite presses on its turn" 200 (status_of pressed);
          let receipt = body_of pressed in
          let field = Yojson.Safe.Util.member in
          let data = field "data" receipt in
          check bool "the machine confirmed the press" true (field "ok" receipt = `Bool true);
          check bool "the count also covers a single key" true (field "keys_pressed" data = `Int 1);
          check bool "the reply accounts for unsaved writes" true (field "unsaved" data = `List []);
          let who, action = newest_activity () in
          check string "the press is the invite's in the activity" "minsu" who;
          check bool "and names the press" true (starts_with ~prefix:"press" action);
          check bool "the machine moved" true (change_count () > before);
          check int "the invite steps" 200
            (status_of (post ~headers:player "/api/v1/dos/step" {|{"steps":1000,"until_ready":false}|}));
          check int "the invite types" 200
            (status_of (post ~headers:player "/api/v1/dos/type" {|{"text":"y"}|}));
          check int "the invite holds a key" 200
            (status_of (post ~headers:player "/api/v1/dos/press" {|{"keys":["right"],"hold_frames":5,"frames":10}|}));
          check int "a press by the operator out of turn is refused" 400
            (status_of (post ~headers:operator "/api/v1/dos/press" {|{"keys":["x"]}|}));
          check int "the invite passes back" 200
            (status_of
               (post ~headers:player "/api/v1/dos/pass" (Printf.sprintf {|{"to":%S}|} operator_actor)));
          check (option string) "the operator holds it again" (Some operator_actor) (controller ());
          let before_detach = change_count () in
          detach ();
          let missing = post ~headers:operator "/api/v1/dos/step" {|{"steps":1}|} in
          check int "detached worker input is unavailable" 503 (status_of missing);
          check_rejection missing;
          check int "host does not fall back to the process-local machine" before_detach (change_count ()))))

(* A machine loaded by the operator, with [holder_headers] for "minsu" and
   the clock the authorization log reads. *)
let with_loaded_machine ~prefix ~role f =
  with_dir prefix (fun base_path ->
    let clock_ms = ref Masc_test_rbac_fixture.default_now_ms in
    let state = Masc.Mcp_server.For_testing.create_state ~base_path in
    with_worker ~now_ms:(fun () -> !clock_ms) ~base_path (fun ~fx ~detach ->
      let operator_actor = Masc_test_rbac_fixture.admin_actor fx in
      let operator =
        Masc_test_rbac_fixture.admin_headers ~origin:"http://127.0.0.1:8935" ~unsafe:true fx
      in
      let holder_headers =
        issue_expiring_holder_headers fx ~role ~name:"minsu"
          ~expires_at_ms:(!clock_ms + (60 * 60 * 1000))
      in
      let post ~headers target body = dispatch ~state ~target ~headers ~body () in
      let holder_left () =
        match Masc.Play_participation.with_lock ~base_path (fun lock ->
          Machine_pad_laws.gone
            (Masc.Keeper_machine_controller_authority.eyes ~lock
               ~config:(Masc.Mcp_server.workspace_config state)) "minsu") with
        | Ok departure -> departure
        | Error error -> fail error
      in
      let dir = Filename.temp_dir "dos-expiry-machine-" "" in
      Fun.protect
        ~finally:(fun () ->
          Dos_lane.install_activity_observer None;
          (match Dos_lane.eject ~who:(Option.value (controller_opt ()) ~default:operator_actor) ~announce:ignore () with
           | Ok () | Error _ -> ());
          Fs_compat.remove_tree dir)
        (fun () ->
          Dos_lane.install_activity_observer (Some (fun () -> Machine_configuration.Enabled));
          dos_ok "load"
            (Dos_lane.load ~who:operator_actor ~ledger_dir:(Filename.concat dir "ledger")
               ~saves_dir:(Filename.concat dir "saves")
               ~checkpoint_dir:(Filename.concat dir "checkpoints") ~previous_autosave:Dos_lane.Keep_previous_autosave ~program_name:"game.com"
               ~program_bytes:hello_com ~files:[] ~announce:ignore);
          check int "the operator passes to minsu" 200
            (status_of (post ~headers:operator "/api/v1/dos/pass" {|{"to":"minsu"}|}));
          check int "minsu moves on its turn" 200
            (status_of (post ~headers:holder_headers "/api/v1/dos/step" {|{"steps":1,"until_ready":false}|}));
          check int "the valid holder still owns the controller" 400
            (status_of
               (post ~headers:operator "/api/v1/dos/pass" (Printf.sprintf {|{"to":%S}|} operator_actor)));
          check (option string) "the valid holder keeps its turn" (Some "minsu") (controller ());
          check bool "the holder has not left" true (Option.is_none (holder_left ()));
          clock_ms := !clock_ms + (2 * 60 * 60 * 1000);
          check int "the router rejects the expired bearer" 401
            (status_of (post ~headers:holder_headers "/api/v1/dos/step" {|{"steps":1,"until_ready":false}|}));
          f ~base_path ~operator ~operator_actor ~post ~holder_left;
          detach ())))

let test_an_expired_invite_releases_its_turn_on_the_next_move () =
  with_loaded_machine ~prefix:"dos-expired-invite-" ~role:Masc_domain.Player
    (fun ~base_path ~operator ~operator_actor ~post ~holder_left ->
      check bool "the invite has left once its credential expired" true
        (match holder_left () with
         | Some Machine_controller_contract.Credential_expired -> true
         | Some (Machine_controller_contract.Keeper_stopped | Machine_controller_contract.No_credential
                | Machine_controller_contract.Participant_departed)
         | None -> false);
      check bool "the expired invite is absent from handoff targets" false
        (List.mem "minsu" (seats ~base_path));
      check int "a stale handoff to the expired invite is refused" 400
        (status_of (post ~headers:operator "/api/v1/dos/pass" {|{"to":"minsu"}|}));
      check (option string) "refusing the stale target leaves ownership unchanged"
        (Some "minsu") (controller ());
      check int "the operator moves after expiry without a manual revoke" 200
        (status_of
           (post ~headers:operator "/api/v1/dos/pass" (Printf.sprintf {|{"to":%S}|} operator_actor)));
      check (option string) "the operator now holds the controller" (Some operator_actor) (controller ());
      check bool "the expired turn was released in the lane ledger" true
        (List.exists
           (fun entry ->
             String.equal entry.Machine_action_feed.who "minsu"
             && String.equal entry.Machine_action_feed.action "released (idle)")
           (Dos_lane.recent_activity ())))

(* A person does not expire with its PAT: an active person keeps the
   controller until it is disabled or deleted (#56848). A Member is a seat a
   pass can reach, as an Admin is. *)
let test_a_person_keeps_its_turn_after_its_pat_expires role () =
  with_loaded_machine ~prefix:"dos-person-turn-" ~role
    (fun ~base_path ~operator ~operator_actor ~post ~holder_left ->
      check bool "the person has not left" true (Option.is_none (holder_left ()));
      check bool "the person is still a handoff target" true
        (List.mem "minsu" (seats ~base_path));
      check int "the operator cannot take the person's turn" 400
        (status_of
           (post ~headers:operator "/api/v1/dos/pass" (Printf.sprintf {|{"to":%S}|} operator_actor)));
      check (option string) "the person keeps the controller" (Some "minsu") (controller ()))

(* An agent's MCP client takes a free controller under its service credential,
   which has no expiry: its turn ends with a pass or a revoke. *)
let test_a_service_keeps_its_turn_until_it_is_revoked () =
  with_dir "dos-service-turn-" (fun base_path ->
    let state = Masc.Mcp_server.For_testing.create_state ~base_path in
    with_worker ~base_path (fun ~fx ~detach ->
      let operator_actor = Masc_test_rbac_fixture.admin_actor fx in
      let operator =
        Masc_test_rbac_fixture.admin_headers ~origin:"http://127.0.0.1:8935" ~unsafe:true fx
      in
      let service = Masc_test_rbac_fixture.service_headers fx.service_credential in
      let post headers target body = status_of (dispatch ~state ~target ~headers ~body ()) in
      let step headers =
        post headers "/api/v1/dos/step" {|{"steps":1,"until_ready":false}|}
      in
      let dir = Filename.temp_dir "dos-service-machine-" "" in
      Fun.protect
        ~finally:(fun () ->
          Dos_lane.install_activity_observer None;
          (match Dos_lane.eject ~who:(Option.value (controller_opt ()) ~default:operator_actor) ~announce:ignore () with
           | Ok () | Error _ -> ());
          Fs_compat.remove_tree dir)
        (fun () ->
          Dos_lane.install_activity_observer (Some (fun () -> Machine_configuration.Enabled));
          dos_ok "load"
            (Dos_lane.load ~who:operator_actor ~ledger_dir:(Filename.concat dir "ledger")
               ~saves_dir:(Filename.concat dir "saves")
               ~checkpoint_dir:(Filename.concat dir "checkpoints") ~previous_autosave:Dos_lane.Keep_previous_autosave ~program_name:"game.com"
               ~program_bytes:hello_com ~files:[] ~announce:ignore);
          check int "the operator frees the controller" 200
            (post operator "/api/v1/dos/pass" "{}");
          check int "the service moves and takes it" 200 (step service);
          check int "the operator does not move on the service's turn" 400 (step operator);
          check (option string) "the service keeps the controller" (Some "fixture-service")
            (controller ());
          (match
             Authz_service_credential.revoke fx.zone
               (Authz_credential_token.Service_credential.id fx.service_credential)
           with
           | Ok () -> ()
           | Error error -> fail (Authz_write.error_to_string error));
          check int "the operator moves after the revoke" 200 (step operator);
          check (option string) "and holds the controller" (Some operator_actor) (controller ());
          detach ())))

let () =
  run "dos-input-routes"
    [ ("routes",
       [ test_case "a person presses, types, steps and passes in turn" `Quick test_a_person_plays_in_turn
       ; test_case "an expired invite releases its turn on the next move" `Quick
           test_an_expired_invite_releases_its_turn_on_the_next_move
       ; test_case "an Admin keeps its turn after its PAT expires" `Quick
           (test_a_person_keeps_its_turn_after_its_pat_expires Masc_domain.Admin)
       ; test_case "a Member keeps its turn after its PAT expires" `Quick
           (test_a_person_keeps_its_turn_after_its_pat_expires Masc_domain.Worker)
       ; test_case "a service keeps its turn until it is revoked" `Quick
           test_a_service_keeps_its_turn_until_it_is_revoked
       ]) ]
