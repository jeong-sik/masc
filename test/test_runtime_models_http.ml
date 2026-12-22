(* The model settings are changed through the mounted route: who may change
   them, what the answer holds, and that a refusal leaves the file alone. What
   each change does to the file is in test_runtime_models_edit. *)

open Alcotest
open Masc
module Http = Http_server_eio
module Json = Yojson.Safe.Util

let () = Mirage_crypto_rng_unix.use_default ()

let path = "/api/v1/runtime/models"

(* The second step asks for an effort the catalog does not give the model, as a
   file saved under an older catalog can. *)
let file =
  {|[runtime]
default = "main"
max-context = 400000

[providers.own]
display-name = "Own server"
protocol = "openai-compatible-http"
endpoint = "https://example.invalid/v1"

[providers.first]
display-name = "First"
protocol = "claude-code"
command = "claude"

[runtime.services.own.models.small]
max-context = 32768
tools-support = true

[runtime.orders.main]
steps = [
  # the small one until January
  { service = "own", model = "small" },
  { service = "claude-code", model = "claude-opus-5-6", effort = "minimal" },
]
|}
;;

let loopback () =
  match Server_request_authority.of_host_port ~host:"127.0.0.1" ~port:8935 with
  | Ok authority -> authority
  | Error `Malformed -> fail "no loopback request authority"
;;

(* One request through an HTTP/1 server connection: the status and the JSON. *)
let post ~router ~headers body =
  let raw_request =
    Printf.sprintf
      "POST %s HTTP/1.1\r\nHost: 127.0.0.1:8935\r\n%sContent-Length: %d\r\n\r\n%s"
      path
      (String.concat "" (List.map (fun (name, value) -> name ^ ": " ^ value ^ "\r\n") headers))
      (String.length body)
      body
  in
  let output = Buffer.create 1024 in
  let connection =
    Httpun.Server_connection.create (fun reqd ->
      Http.Router.dispatch router (Httpun.Reqd.request reqd) (Http_reqd.of_httpun reqd))
  in
  let rec drain () =
    match Httpun.Server_connection.next_write_operation connection with
    | `Write iovecs ->
      let written =
        List.fold_left
          (fun total (iov : Bigstringaf.t Httpun.IOVec.t) ->
             Buffer.add_string output (Bigstringaf.substring iov.buffer ~off:iov.off ~len:iov.len);
             total + iov.len)
          0
          iovecs
      in
      Httpun.Server_connection.report_write_result connection (`Ok written);
      drain ()
    | `Yield | `Close _ -> ()
  in
  Server_request_authority.with_current (loopback ()) (fun () ->
    let input = Bigstringaf.of_string ~off:0 ~len:(String.length raw_request) raw_request in
    let (_ : int) =
      Httpun.Server_connection.read_eof connection input ~off:0 ~len:(Bigstringaf.length input)
    in
    drain ());
  let raw = Buffer.contents output in
  match Astring.String.cut ~sep:"\r\n\r\n" raw with
  | None -> failf "no HTTP answer: %S" raw
  | Some (head, body) ->
    int_of_string (List.nth (String.split_on_char ' ' head) 1), Yojson.Safe.from_string body
;;

let with_route use =
  Adopted_workspace.with_adopted None
  @@ fun () ->
  let base_path = Filename.temp_dir "runtime-models-http" "" in
  let server = Server_auth.For_testing.snapshot_server_state () in
  let runtime = Runtime.For_testing.snapshot () in
  Config_dir_resolver.reset ();
  Fun.protect
    ~finally:(fun () ->
      ignore (Runtime.unpublish_exact_output_registry () : (unit, _) result);
      Runtime.For_testing.restore runtime;
      Server_auth.For_testing.restore_server_state server;
      Config_dir_resolver.reset ();
      Fs_compat.clear_fs ();
      Fs_compat.remove_tree base_path)
    (fun () ->
       Eio_main.run
       @@ fun env ->
       Fs_compat.set_fs (Eio.Stdenv.fs env);
       Masc_test_rbac_fixture.with_fixture ~base_path
       @@ fun fx ->
       Eio.Switch.run
       @@ fun sw ->
       let state = Mcp_server.For_testing.create_state ~base_path in
       let (_ : string) = Workspace.init (Mcp_server.workspace_config state) ~agent_name:None in
       Server_auth.For_testing.restore_server_state (Some state);
       let config = Config_dir_resolver.runtime_toml_path_for_base_path ~base_path in
       Fs_compat.mkdir_p (Filename.dirname config);
       Out_channel.with_open_bin config (fun out -> output_string out file);
       (match Runtime.init_default_degraded_report ~config_path:config with
        | Ok (Runtime.Initialized | Initialized_degraded _) -> ()
        | Error error ->
          failf "the server did not come up: %s" (Runtime.strict_init_error_to_string error));
       Server_runtime_bootstrap.publish_exact_output_registry_from_file ~config_path:config;
       let router =
         Server_routes_http_routes_dashboard.add_routes
           ~sw
           ~clock:(Eio.Stdenv.clock env)
           (Http.Router.create ())
       in
       use
         ~fx
         ~post:(post ~router)
         ~on_disk:(fun () -> In_channel.with_open_bin config In_channel.input_all))
;;

let request ~on changes =
  Yojson.Safe.to_string
    (`Assoc
       [ ( "expected_revision"
         , `String Runtime.(config_source_revision_to_string (config_source_revision_of_text on)) )
       ; "changes", changes
       ])
;;

let cap tokens = Printf.sprintf {|[{"change":"set_context_cap","tokens":%d}]|} tokens
let changes text = Yojson.Safe.from_string text
let code json = Json.(member "code" json |> to_string)
let texts key json = Json.(member key json |> to_list |> filter_string)

let test_who_may_change_them () =
  with_route (fun ~fx ~post ~on_disk ->
    List.iter
      (fun (who, headers, status) ->
         check int who status (fst (post ~headers (request ~on:file (changes (cap 300000)))));
         check string (who ^ " changes nothing") file (on_disk ()))
      [ "nobody", [], 401
      ; "a worker", Masc_test_rbac_fixture.worker_headers ~unsafe:true fx, 403
      ; "a player", Masc_test_rbac_fixture.player_session_headers ~unsafe:true fx, 403
      ])
;;

let test_a_save_answers_with_the_way_back () =
  with_route (fun ~fx ~post ~on_disk ->
    let post = post ~headers:(Masc_test_rbac_fixture.admin_headers ~unsafe:true fx) in
    let saved label body =
      let status, answer = post body in
      check int (label ^ ": " ^ Yojson.Safe.to_string answer) 200 status;
      check string (label ^ " answers with the revision it wrote")
        Runtime.(config_source_revision_to_string (config_source_revision_of_text (on_disk ())))
        Json.(member "revision" answer |> to_string);
      answer
    in
    let narrow = saved "a cap" (request ~on:file (changes (cap 300000))) in
    check (list string) "a save that lost nothing warns of nothing" [] (texts "warnings" narrow);
    let undo = Json.member "undo" narrow in
    check string "the way back is a change" (cap 400000) (Yojson.Safe.to_string undo);
    let (_ : Yojson.Safe.t) = saved "the way back" (request ~on:(on_disk ()) undo) in
    check string "and it leads back" file (on_disk ());
    let repaired =
      saved
        "a repair"
        (request
           ~on:file
           (changes
              {|[{"change":"set_order","order":"main","max_context":null,"steps":[{"service":"own","model":"small"},{"service":"claude-code","model":"claude-opus-5-6","effort":"high"}]}]|}))
    in
    check bool "nothing takes the step at fault back" true (Json.member "undo" repaired = `Null);
    match texts "warnings" repaired with
    | [ warning ] ->
      check bool ("the comment is told: " ^ warning) true
        (String_util.contains_substring warning "Comments")
    | warnings -> failf "not one warning: %s" (String.concat " | " warnings))
;;

let test_a_refusal_leaves_the_file_alone () =
  with_route (fun ~fx ~post ~on_disk ->
    let post = post ~headers:(Masc_test_rbac_fixture.admin_headers ~unsafe:true fx) in
    let refused label ~status ~code:expected body =
      let answered, answer = post body in
      check int (label ^ ": " ^ Yojson.Safe.to_string answer) status answered;
      check string (label ^ " has a code") expected (code answer);
      check string (label ^ " changes nothing") file (on_disk ());
      answer
    in
    let (_ : Yojson.Safe.t) =
      refused "a file somebody changed" ~status:409 ~code:"revision_conflict"
        (request ~on:(file ^ "\n") (changes (cap 300000)))
    in
    let (_ : Yojson.Safe.t) =
      refused "a change nobody knows" ~status:400 ~code:"invalid_request"
        (request ~on:file (changes {|[{"change":"set_lane"}]|}))
    in
    let (_ : Yojson.Safe.t) =
      refused "a body without changes" ~status:400 ~code:"invalid_request"
        {|{"expected_revision":"x"}|}
    in
    let answer =
      refused "an order nobody made" ~status:400 ~code:"model_settings_refused"
        (request ~on:file (changes {|[{"change":"set_default","order":"gone"}]|}))
    in
    match Json.(member "refusals" answer |> to_list) with
    | [ refusal ] ->
      check string "the refusal has a kind" "order_absent" (code refusal);
      check string "and names the order" "gone" Json.(member "order" refusal |> to_string)
    | refusals -> failf "%d refusals" (List.length refusals))
;;

let () =
  run
    "runtime_models_http"
    [ ( "the model settings route"
      , [ test_case "who may change them" `Quick test_who_may_change_them
        ; test_case
            "a save answers with the way back"
            `Quick
            test_a_save_answers_with_the_way_back
        ; test_case
            "a refusal leaves the file alone"
            `Quick
            test_a_refusal_leaves_the_file_alone
        ] )
    ]
;;
