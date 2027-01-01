(* The model settings are changed through the mounted routes: who may change
   them, what the answer holds, and that a refusal leaves the file and the keys
   alone. What each change does to the file is in test_runtime_models_edit.
   The two routes that ask a service itself answer from a stand-in. *)

open Alcotest
open Masc
module Http = Http_server_eio
module Json = Yojson.Safe.Util

let () = Mirage_crypto_rng_unix.use_default ()

let path = "/api/v1/runtime/models"
let accounts = path ^ "/accounts"
let removes_a_login = path ^ "/logins/remove"
let asks = path ^ "/check"
let listed = path ^ "/listed"
let world_observer = "/api/v1/dashboard/world-observer"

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

(* One request through an HTTP/1 server connection: the head and the body of
   the answer. [to_the_end] waits for the parts of one that comes in parts. *)
let exchange ?(meth = "POST") ?(on_chunk = ignore) ?(disconnect = fun () -> false)
      ~to_the_end ~path ~router ~headers body =
  let raw_request =
    Printf.sprintf
      "%s %s HTTP/1.1\r\nHost: 127.0.0.1:8935\r\n%sContent-Length: %d\r\n\r\n%s"
      meth path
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
             let chunk = Bigstringaf.substring iov.buffer ~off:iov.off ~len:iov.len in
             Buffer.add_string output chunk;
             on_chunk chunk;
             total + iov.len)
          0
          iovecs
      in
      if disconnect () then Httpun.Server_connection.report_write_result connection `Closed
      else (
        Httpun.Server_connection.report_write_result connection (`Ok written);
        drain ())
    | `Yield when to_the_end ->
      let more, wake = Eio.Promise.create () in
      Httpun.Server_connection.yield_writer connection (Eio.Promise.resolve wake);
      Eio.Promise.await more;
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
  | Some answer -> answer
;;

(* The status and the JSON. *)
let post ?(meth = "POST") ?(path = path) ~router ~headers body =
  let head, body = exchange ~meth ~to_the_end:false ~path ~router ~headers body in
  int_of_string (List.nth (String.split_on_char ' ' head) 1), Yojson.Safe.from_string body
;;

(* What each event of a stream holds. *)
let events ?(on_frame = fun _ _ -> ()) ?disconnect ~clock ~path ~router ~headers body =
  let decoder = Sse_wire.create_decoder () and frames = ref [] in
  let on_chunk chunk =
    Sse_wire.feed_named decoder chunk
    |> List.iter (fun (name, (frame : Sse_wire.frame)) ->
      let payload = Yojson.Safe.from_string frame.data in
      frames := payload :: !frames;
      on_frame name payload)
  in
  let _, _ =
    Eio.Time.with_timeout_exn clock 30. (fun () ->
      exchange
        ~on_chunk
        ?disconnect
        ~to_the_end:true
        ~path
        ~router
        ~headers:(("Connection", "close") :: headers)
        body)
  in
  List.rev !frames
;;

type route =
  { fx : Masc_test_rbac_fixture.t
  ; get : path:string -> headers:(string * string) list -> int * Yojson.Safe.t
  ; post : ?path:string -> headers:(string * string) list -> string -> int * Yojson.Safe.t
  ; events : ?on_frame:(string option -> Yojson.Safe.t -> unit)
      -> ?disconnect:(unit -> bool)
      -> path:string -> headers:(string * string) list -> string -> Yojson.Safe.t list
  ; on_disk : unit -> string
  ; write : string -> unit
  ; base_path : string
  ; home : string  (** Where masc keeps what every workspace of the computer shares. *)
  ; serve : (string -> string -> int * string) -> string
    (** A server on this computer: what it answers for a path and a body, and
        its address. *)
  }

let serving ~sw ~net answer =
  Eio_context.set_net net;
  let callback _connection request body =
    let status, body = answer (Uri.path (Cohttp.Request.uri request)) (Eio.Flow.read_all body) in
    let headers = Cohttp.Header.of_list [ "content-type", "application/json" ] in
    Cohttp_eio.Server.respond_string ~headers ~status:(`Code status) ~body ()
  in
  let socket =
    Eio.Net.listen net ~sw ~backlog:8 ~reuse_addr:true (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0))
  in
  Eio.Fiber.fork_daemon ~sw (fun () ->
    Cohttp_eio.Server.run
      socket
      (Cohttp_eio.Server.make ~callback ())
      ~on_error:(fun exn -> fail (Printexc.to_string exn)));
  match Eio.Net.listening_addr socket with
  | `Tcp (_, port) -> Printf.sprintf "http://127.0.0.1:%d" port
  | `Unix _ -> fail "the server has no address"
;;

let with_variable name value = Masc_test_deps.with_process_env name (Some value)

let with_route ?now_ms ?stream_clock use =
  Adopted_workspace.with_adopted None
  @@ fun () ->
  let base_path = Filename.temp_dir "runtime-models-http" "" in
  let home = Filename.temp_dir "runtime-models-home" "" in
  with_variable "XDG_CONFIG_HOME" home
  @@ fun () ->
  let server = Server_auth.For_testing.snapshot_server_state () in
  let runtime = Runtime_config_commit.For_testing.snapshot () in
  let context = Eio_context.snapshot_state () in
  Config_dir_resolver.reset ();
  Fun.protect
    ~finally:(fun () ->
      ignore (Runtime_exact_output_registry.unpublish () : (unit, _) result);
      Runtime_config_commit.For_testing.restore runtime;
      Eio_context.restore_state context;
      Server_auth.For_testing.restore_server_state server;
      Config_dir_resolver.reset ();
      Fs_compat.clear_fs ();
      List.iter Fs_compat.remove_tree [ base_path; home ])
    (fun () ->
       Eio_main.run
       @@ fun env ->
       Fs_compat.set_fs (Eio.Stdenv.fs env);
       Eio_context.set_env env;
       Eio_context.set_clock (Eio.Stdenv.clock env);
       Eio_context.set_mono_clock (Eio.Stdenv.mono_clock env);
       Masc_test_rbac_fixture.with_fixture ?now_ms ~base_path
       @@ fun fx ->
       Eio.Switch.run
       @@ fun sw ->
       let state = Mcp_server.For_testing.create_state ~base_path in
       let (_ : string) = Workspace.init (Mcp_server.workspace_config state) ~agent_name:None in
       Server_auth.For_testing.restore_server_state (Some state);
       let config = Config_dir_resolver.runtime_toml_path_for_base_path ~base_path in
       Fs_compat.mkdir_p (Filename.dirname config);
       let write text = Out_channel.with_open_bin config (fun out -> output_string out text) in
       write file;
       (match Runtime.init_default_degraded_report ~config_path:config with
        | Ok () -> ()
        | Error error ->
          failf "the server did not come up: %s" error);
       Server_runtime_bootstrap.publish_exact_output_registry ();
       let router =
         Server_routes_http_routes_dashboard.add_routes
           ~sw
           ~clock:(Option.value stream_clock ~default:(Eio.Stdenv.clock env))
           (Http.Router.create ())
       in
       use
         { fx
         ; get = (fun ~path ~headers -> post ~meth:"GET" ~path ~router ~headers "")
         ; post = (fun ?path ~headers body -> post ?path ~router ~headers body)
         ; events =
             (fun ?on_frame ?disconnect ~path ~headers body ->
               events ?on_frame ?disconnect ~clock:(Eio.Stdenv.clock env) ~path ~router ~headers body)
         ; write
         ; on_disk = (fun () -> In_channel.with_open_bin config In_channel.input_all)
         ; base_path
         ; home
         ; serve = serving ~sw ~net:(Eio.Stdenv.net env)
         })
;;

let revision text =
  Runtime_config_projection.(config_source_revision_to_string (config_source_revision_of_text text))
;;

let request ~on changes =
  Yojson.Safe.to_string
    (`Assoc [ "expected_revision", `String (revision on); "changes", changes ])
;;

let cap tokens = Printf.sprintf {|[{"change":"set_context_cap","tokens":%d}]|} tokens
let changes text = Yojson.Safe.from_string text
let code json = Json.(member "code" json |> to_string)
let texts key json = Json.(member key json |> to_list |> filter_string)

let test_who_may_change_them () =
  with_route (fun { fx; get; post; on_disk; _ } ->
    List.iter
      (fun (who, headers, status) ->
         check int who status (fst (post ~headers (request ~on:file (changes (cap 300000)))));
         List.iter
           (fun path -> check int (who ^ " at " ^ path) status (fst (post ~path ~headers "{}")))
           [ accounts; removes_a_login; asks; listed; world_observer;
             Skill_marketplace_http_cases.path; Skill_marketplace_http_cases.inspect ];
         check int (who ^ " cannot read marketplace paths") status
           (fst (get ~path:Skill_marketplace_http_cases.path ~headers));
         check int (who ^ " cannot stream an observation") status
           (fst (post ~path:world_observer ~headers:(("Accept", "text/event-stream") :: headers) "{}"));
         check string (who ^ " changes nothing") file (on_disk ()))
      [ "nobody", [], 401
      ; "a worker", Masc_test_rbac_fixture.worker_headers ~unsafe:true fx, 403
      ; "a player", Masc_test_rbac_fixture.player_session_headers ~unsafe:true fx, 403
      ])
;;

let test_skill_marketplaces () =
  with_route (fun { fx; base_path; get; post; on_disk; _ } ->
    let headers = Masc_test_rbac_fixture.admin_headers ~unsafe:true fx in
    Skill_marketplace_http_cases.run ~base_path ~on_disk
      ~get:(fun path -> get ~path ~headers)
      ~post:(fun path body -> post ~path ~headers body))
;;

let test_observer ?now_ms ?clock (scenario : World_observer_http_cases.scenario) () =
  with_variable "OPENROUTER_API_KEY" "synthetic-loopback"
  @@ fun () ->
  (* No idle keepalive may be the reason a queued observation closes.
     The exchange itself keeps its independent real-time test deadline. *)
  let stream_clock = match scenario with
    | World_observer_http_cases.Waiting | Expiry _ ->
      Some (Eio_mock.Clock.make () :> float Eio.Time.clock_ty Eio.Resource.t)
    | Progress | Memory | Sources | Selection | Admission -> None
  in
  with_route ?now_ms ?stream_clock (fun { fx; post; events; write; serve; on_disk; base_path; _ } ->
    Masc_test_rbac_fixture.register_operator_keeper fx "writer";
    let prompts = Masc_test_deps.source_path "config/prompts" in
    Prompt_registry.set_markdown_dir prompts;
    Prompt_registry.load_prompts_from_directory prompts;
    let headers = Masc_test_rbac_fixture.admin_headers ~unsafe:true fx in
    let configure endpoint =
      let text = Printf.sprintf
        {|[runtime]
default = "main"
[providers.openrouter]
protocol = "openai-compatible-http"
endpoint = "%s/v1"
max-concurrent = 1
connect-timeout-s = 60.0
exact-body-timeout-s = 60.0
[providers.openrouter.credentials]
type = "env"
key = "OPENROUTER_API_KEY"
[runtime.services.openrouter.models."z-ai/glm-5.3-flash"]
tools-support = true
max-context = 128000
[runtime.services.openrouter.models."deepseek/deepseek-v4-flash"]
tools-support = true
max-context = 400000
[runtime.orders.main]
steps = [
  { service = "openrouter", model = "z-ai/glm-5.3-flash" },
  { service = "openrouter", model = "deepseek/deepseek-v4-flash" },
]
|} endpoint
      in
      write text;
      let status, published = post ~headers (request ~on:text (`List [])) in
      check int (Yojson.Safe.to_string published) 200 status
    in
    let ask = post ~headers ~path:world_observer in
    let stream ~disconnect ~on_frame body =
      let headers = ("Accept", "text/event-stream") :: headers in
      ignore (events ~path:world_observer ~headers ~disconnect ~on_frame body : Yojson.Safe.t list)
    in
    let saved = ref None in
    World_observer_http_cases.run scenario ~fx ~base_path ~serve ~ask ~stream ~configure:(fun endpoint ->
      configure endpoint;
      Option.iter Eio_context.set_clock clock;
      saved := Some (on_disk ()));
    check (option string) "observation leaves the model order alone" !saved (Some (on_disk ())))
;;

let test_observer_expiry () =
  (* Advance only the observer and authorization clocks. *)
  let clock = Eio_mock.Clock.make () in
  Eio_mock.Clock.set_time clock 0.;
  let now_ms () =
    Masc_test_rbac_fixture.default_now_ms + int_of_float (Eio.Time.now clock *. 1000.)
  in
  let expire () =
    Eio_mock.Clock.set_time clock (float_of_int Authz_session_state.lifetime_ms /. 1000.)
  in
  test_observer ~now_ms ~clock:(clock :> float Eio.Time.clock_ty Eio.Resource.t) (Expiry expire) ()
;;

let test_a_save_answers_with_the_way_back () =
  with_route (fun { fx; post; on_disk; _ } ->
    let post = post ~headers:(Masc_test_rbac_fixture.admin_headers ~unsafe:true fx) in
    let saved label body =
      let status, answer = post body in
      check int (label ^ ": " ^ Yojson.Safe.to_string answer) 200 status;
      check string (label ^ " answers with the revision it wrote") (revision (on_disk ()))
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
  with_route (fun { fx; post; on_disk; _ } ->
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
    List.iter
      (fun damaged ->
         let (_ : Yojson.Safe.t) =
           refused ("a revision no file has, " ^ damaged) ~status:400 ~code:"invalid_request"
             (Yojson.Safe.to_string
                (`Assoc [ "expected_revision", `String damaged; "changes", changes (cap 300000) ]))
         in
         ())
      [ "stale"; String.uppercase_ascii (revision file) ];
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

(* --- Accounts --- *)

let connection ~on fields =
  Yojson.Safe.to_string (`Assoc (("expected_revision", `String (revision on)) :: fields))
;;

let gets_in ?service ?label ?call way =
  let said key = Option.fold ~none:[] ~some:(fun value -> [ key, value ]) in
  said "service" (Option.map (fun name -> `String name) service)
  @ said "label" (Option.map (fun label -> `String label) label)
  @ said "call" call
  @ [ "with", `Assoc (List.map (fun (key, value) -> key, `String value) way) ]
;;

let rec files_under directory =
  Sys.readdir directory
  |> Array.to_list
  |> List.concat_map (fun name ->
    let path = Filename.concat directory name in
    if Sys.is_directory path then files_under path else [ path ])
;;

let holding text directory =
  List.filter
    (fun path ->
       String_util.contains_substring (In_channel.with_open_bin path In_channel.input_all) text)
    (files_under directory)
;;

let accounts_of text =
  match Runtime_toml.parse_string text with
  | Ok config -> List.map (fun (account : Runtime_schema.provider) -> account.id) config.providers
  | Error _ -> failf "the file does not load:\n%s" text
;;

(* Posts as the administrator, and what a refused connection leaves. *)
let connecting { fx; post; on_disk; home; _ } =
  let post ?path body =
    post ?path ~headers:(Masc_test_rbac_fixture.admin_headers ~unsafe:true fx) body
  in
  let connected label fields =
    let status, answer = post ~path:accounts (connection ~on:(on_disk ()) fields) in
    check int (label ^ ": " ^ Yojson.Safe.to_string answer) 200 status;
    answer
  in
  let refused label ~code:expected fields =
    let before = on_disk (), files_under home in
    let status, answer = post ~path:accounts (connection ~on:(fst before) fields) in
    check int (label ^ ": " ^ Yojson.Safe.to_string answer) 400 status;
    check string (label ^ " has a code") "model_settings_refused" (code answer);
    (match Json.(member "refusals" answer |> to_list) with
     | [ refusal ] -> check string (label ^ " has a kind") expected (code refusal)
     | refusals -> failf "%s has %d refusals" label (List.length refusals));
    check bool (label ^ " leaves the file and the keys as they were") true
      ((on_disk (), files_under home) = before)
  in
  post, connected, refused
;;

let test_account_receipt_matches_the_save () =
  List.iter (fun grouped ->
    with_route (fun ({ on_disk; home; _ } as route) ->
      let post, connected, _ = connecting route in
      let before = on_disk () in
      let files = files_under home in
      let secret = "fixture-key-not-in-receipt" in
      let target = gets_in ~service:"deepseek" [ "key", secret ] in
      let fields =
        if grouped then [ "accounts", `List [ `Assoc target ]; "changes", `List [] ] else target
      in
      let id = Random_id.uuid_v7 () in
      let tagged = ("connection_id", `String id) :: fields in
      let status, problem =
        post ~path:accounts (connection ~on:before (("connection_id", `String id) :: tagged))
      in
      check int "ambiguous identity refused" 400 status;
      check bool "no credentials in refusal" false
        (String_util.contains_substring (Yojson.Safe.to_string problem) secret);
      check bool "refused before writing anything" true
        (String.equal before (on_disk ()) && files = files_under home);
      let receipt = connected "paired account" tagged in
      let field key = Json.(member key receipt |> to_string) in
      check string "this attempt" id (field "connection_id");
      check string "original file" (revision before) (field "expected_revision");
      check string "resulting file" (revision (on_disk ())) (field "revision");
      check bool "no credentials in receipt" false
        (String_util.contains_substring (Yojson.Safe.to_string receipt) secret);
      let row =
        if grouped then
          match Json.(member "accounts" receipt |> to_list) with
          | [ one ] -> one
          | _ -> fail "missing or extra account"
        else receipt
      in
      check string "the saved account" "deepseek" Json.(member "account" row |> to_string)))
    [ false; true ]
;;

let test_a_second_media_account_is_not_named_as_seated () =
  with_route (fun ({ on_disk; write; _ } as route) ->
    let _, connected, _ = connecting route in
    let by_key key = gets_in ~service:"deepseek" [ "key", key ] in
    ignore (connected "the first account" (by_key "fixture-first-key") : Yojson.Safe.t);
    write
      (on_disk ()
       ^ {|
[runtime.services.deepseek.models.fixture-vision]
max-context = 200000
tools-support = true

[runtime.services.deepseek.models.fixture-vision.capabilities]
supports-image-input = true

[runtime.media]
vision_reader = { service = "deepseek", model = "fixture-vision" }
|});
    let answer =
      connected "the second account"
        (("connection_id", `String (Random_id.uuid_v7 ())) :: by_key "fixture-second-key")
    in
    let account = Json.(member "account" answer |> to_string) in
    check string "a new enabled account" "deepseek-2" account;
    check (list string) "its receipt lists no active seat" [] (texts "seats" answer);
    let config =
      match Runtime_toml.parse_string (on_disk ()) with
      | Ok config -> config
      | Error _ -> fail "the committed settings do not load"
    in
    match Runtime_schema.step_of_seat config.media Reads_images with
    | None -> fail "the vision seat was removed"
    | Some step ->
      check (list string) "the seat's step still names both accounts" [ "deepseek"; account ]
        (List.map (fun (call : Runtime_schema.step_call) -> call.account) step.calls);
      check (option string) "the first account still holds the seat"
        (Some (List.hd step.calls).runtime_id)
        (Runtime_schema.runtime_of_seat config.media Reads_images))
;;

let test_a_key_makes_an_account () =
  with_route (fun ({ on_disk; base_path; home; _ } as route) ->
    let post, connected, refused = connecting route in
    let secret = "not-a-real-key-1" in
    let with_key key = gets_in ~service:"deepseek" [ "key", key ] in
    let answer =
      connected
        "a key"
        (gets_in
           ~service:"deepseek"
           ~call:
             (`Assoc
                 [ "order", `String "main"
                 ; "model", `String "deepseek-flash"
                 ; "effort", `String "high"
                 ])
           [ "key", secret ])
    in
    check bool "no receipt invented for older clients" false
      (List.mem "connection_id" (Json.keys answer) || List.mem "expected_revision" (Json.keys answer));
    check string "the account has the name of its service" "deepseek"
      Json.(member "account" answer |> to_string);
    check (list string) "the answer says who calls it" [ "main" ] (texts "orders" answer);
    let kept =
      match holding secret home with
      | [ path ] -> path
      | paths -> failf "the key is in %d files" (List.length paths)
    in
    check int "only the operator reads the key" 0o600 ((Unix.stat kept).st_perm land 0o777);
    check (list string) "no file of the workspace holds it" [] (holding secret base_path);
    let said = Yojson.Safe.to_string answer in
    check bool "the answer has neither the key nor its file" false
      (String_util.contains_substring said secret
       || String_util.contains_substring said (Filename.basename kept));
    refused "the same key again" ~code:"already_connected" (with_key secret);
    refused "two lines" ~code:"not_a_key" (with_key "one\ntwo");
    refused "a variable the server does not have" ~code:"not_on_this_computer"
      (gets_in ~service:"deepseek" [ "variable", "MASC_TEST_NOBODY_SETS_THIS" ]);
    refused "a login nobody finished" ~code:"login_not_finished"
      (gets_in ~service:"codex" [ "login", "nobody" ]);
    let misplaced = "sk-not-a-real-key" in
    let status, told =
      post
        ~path:accounts
        (connection
           ~on:(on_disk ())
           (gets_in ~service:"deepseek" [ "variable", misplaced ]))
    in
    check int "a key where a variable is named" 400 status;
    check bool "it is not said back" false
      (String_util.contains_substring (Yojson.Safe.to_string told) misplaced);
    let status, told =
      post ~path:accounts (Printf.sprintf {|{"service": "deepseek", "with": {"key": %s}}|} misplaced)
    in
    check int "a key without its quotes" 400 status;
    check bool "it is not said back either" false
      (String_util.contains_substring (Yojson.Safe.to_string told) misplaced);
    let status, gone = post (request ~on:(on_disk ()) (Json.member "undo" answer)) in
    check int ("the way back: " ^ Yojson.Safe.to_string gone) 200 status;
    check (list string) "the account is gone" [ "own"; "first" ] (accounts_of (on_disk ()));
    check bool "its key is not" true (Sys.file_exists kept);
    check (list string) "it says whose key it is" [ "DeepSeek API" ] (texts "keys_left" gone);
    check (list string) "and in no sentence of its own" [] (texts "warnings" gone))
;;

let test_only_a_file_that_holds_a_key_is_told () =
  with_route (fun { fx; post; on_disk; write; _ } ->
    let saved changes =
      let status, answer =
        post
          ~headers:(Masc_test_rbac_fixture.admin_headers ~unsafe:true fx)
          (request ~on:(on_disk ()) changes)
      in
      check int (Yojson.Safe.to_string answer) 200 status;
      answer
    in
    write
      (file
       ^ {|
[providers.spare]
display-name = "Spare"
protocol = "claude-code"
command = "claude"
credentials = { type = "file", path = "/nowhere/key" }

[providers.helper]
display-name = "Helper"
protocol = "acp"
driver = "antigravity"
command = "agy"
credentials = { type = "file", path = "/nowhere/login" }

[runtime.services.claude-code]
accounts = ["first", "spare"]
|});
    let (_ : Yojson.Safe.t) = saved (`List []) in
    let keys_left account =
      saved
        (`List
            [ `Assoc
                [ "change", `String "disconnect_account"
                ; "account", `String account
                ; "with_steps", `List []
                ]
            ])
      |> texts "keys_left"
    in
    check (list string) "the login a client keeps is no key" [] (keys_left "helper");
    check (list string) "it says whose key it is" [ "Spare" ] (keys_left "spare"))
;;

let test_an_address_makes_an_account () =
  with_route (fun ({ on_disk; serve; _ } as route) ->
    let _, connected, refused = connecting route in
    let at ?key address =
      let key = match key with None -> `Null | Some key -> `String key in
      [ "with", `Assoc [ "address", `String address; "key", key ]; "label", `String "Study PC" ]
    in
    let address =
      serve (fun path _ ->
        match path with
        | "/v1/models" -> 200, {|{"data":[{"id":"tiny"}]}|}
        | _ -> 404, "")
    in
    let answer = connected "an address" (at (address ^ "/")) in
    let account = Json.(member "account" answer |> to_string) in
    check string "a server of their own" "own-server" account;
    check (list string) "nothing calls it yet" [] (texts "orders" answer);
    let endpoint =
      match Runtime_toml.parse_string (on_disk ()) with
      | Error _ -> fail "the file does not load"
      | Ok config ->
        List.find_map
          (fun (known : Runtime_schema.provider) ->
             match known.transport with
             | Http endpoint when String.equal known.id account -> Some endpoint
             | Http _ | Cli _ -> None)
          config.providers
    in
    check (option string) "at the address that lists its models" (Some (address ^ "/v1")) endpoint;
    refused "the same address again" ~code:"already_connected" (at address);
    refused "a server that wants a key" ~code:"key_refused"
      (at ~key:"not-a-real-key-2" (serve (fun _ _ -> 401, "")));
    refused "a server of something else" ~code:"not_a_model_server"
      (at ~key:"not-a-real-key-3" (serve (fun _ _ -> 200, "<html></html>")));
    refused "an address of no server" ~code:"not_a_model_server" (at "ftp://127.0.0.1/"))
;;

(* An address can hold a password, and can be pasted where the name goes. *)
let test_a_refused_server_is_not_named_in_the_audit () =
  with_route (fun ({ base_path; serve; _ } as route) ->
    let _, _, refused = connecting route in
    let secret = "not-a-real-key-4" in
    let address = serve (fun _ _ -> 200, "<html></html>") in
    refused "a server called by its address" ~code:"not_a_model_server"
      [ "with", `Assoc [ "address", `String address; "key", `Null ]
      ; "label", `String ("http://me:" ^ secret ^ "@127.0.0.1/v1")
      ];
    check
      (list (list string))
      "the audit says that it was a server of their own"
      [ [ "own-server" ] ]
      (Masc_test_deps.Audit_rows.read (Workspace.default_config base_path)
       |> List.filter (Masc_test_deps.Audit_rows.has_action Audit_log.RuntimeConfigWrite)
       |> List.map (fun (row : Masc_test_deps.Audit_rows.row) -> texts "accounts" row.details));
    check (list string) "and no file of the workspace holds what was typed" []
      (holding secret base_path))
;;

(* A login somebody made through masc: the folder its client signed in on, and
   the client itself. The name of a client is that of its folders too. *)
let with_login { base_path; home; _ } ~client id use =
  let bin = Filename.concat home "bin" in
  Unix.mkdir bin 0o700;
  let program = Filename.concat bin client in
  Out_channel.with_open_bin program (fun out -> output_string out "#!/bin/sh\n");
  Unix.chmod program 0o700;
  let folder =
    List.fold_left
      (fun parent name ->
         let folder = Filename.concat parent name in
         Fs_compat.mkdir_p parent;
         Unix.mkdir folder 0o700;
         folder)
      (Common.masc_dir_from_base_path ~base_path)
      [ Runtime_account_home_layout.clients_dir; client; id ]
  in
  with_variable "PATH" (bin ^ ":" ^ Option.value (Sys.getenv_opt "PATH") ~default:"")
  @@ fun () -> use folder
;;

let test_a_kept_login_makes_an_account () =
  with_route (fun ({ on_disk; _ } as route) ->
    with_login route ~client:"codex" "one"
    @@ fun folder ->
    let _, connected, refused = connecting route in
    let kept id = gets_in ~service:"codex" [ "kept_login", id ] in
    refused "a login nobody made" ~code:"not_on_this_computer" (kept "two");
    let answer = connected "a kept login" (kept "one") in
    check string "the account has the name of its service" "codex"
      Json.(member "account" answer |> to_string);
    check bool "and runs on the folder" true
      (String_util.contains_substring (on_disk ()) (Unix.realpath folder));
    refused "the same login again" ~code:"already_connected" (kept "one"))
;;

let removing_a_login route ?(service = "claude-code") id =
  let post, _, _ = connecting route in
  post
    ~path:removes_a_login
    (Yojson.Safe.to_string (`Assoc [ "service", `String service; "kept_login", `String id ]))
;;

let test_a_login_nothing_uses_is_removed () =
  with_route (fun ({ on_disk; base_path; _ } as route) ->
    with_login route ~client:"claude" "one"
    @@ fun folder ->
    Out_channel.with_open_bin (Filename.concat folder ".claude.json") (fun out ->
      output_string out {|{"oauthAccount":{"emailAddress":"ann@example.com"}}|});
    let kept () =
      match Runtime_toml.parse_string (on_disk ()) with
      | Error _ -> fail "the file does not load"
      | Ok config ->
        let { Models_connect_view.found; services = _ } =
          Models_connect_view.load ~base_path config
        in
        List.filter_map
          (fun ({ source; _ } : Models_connect_view.found) ->
             match source with
             | Kept_login id -> Some id
             | Own_login _ | Environment _ | Local_server _ -> None)
          found
    in
    check (list string) "it is found on the computer" [ "one" ] (kept ());
    let status, answer = removing_a_login route "one" in
    check int (Yojson.Safe.to_string answer) 200 status;
    check bool "removal committed" true Json.(member "ok" answer |> to_bool);
    check string "only the home" "account_home" Json.(member "removed" answer |> to_string);
    check string "the service, not its directory name" "claude-code"
      Json.(member "service" answer |> to_string);
    check string "the login" "one" Json.(member "kept_login" answer |> to_string);
    check (list string) "it is found no more" [] (kept ());
    check bool "its folder is gone" false (Sys.file_exists folder);
    check
      (list (pair string bool))
      "the audit says which login went"
      [ {|{"client":"claude","account_id":"one"}|}, true ]
      (Masc_test_deps.Audit_rows.read (Workspace.default_config base_path)
       |> List.filter
            (Masc_test_deps.Audit_rows.has_action (Audit_log.Custom "account_home_removed"))
       |> List.map (fun (row : Masc_test_deps.Audit_rows.row) ->
         Yojson.Safe.to_string row.details, row.outcome = Audit_log.Success));
    check string "the settings are as they were" file (on_disk ());
    let status, again = removing_a_login route "one" in
    check int "nor can it go twice" 404 status;
    check bool "no removal receipt on a refusal" true (Json.member "removed" again = `Null))
;;

let test_a_login_an_account_uses_stays () =
  with_route (fun ({ on_disk; _ } as route) ->
    with_login route ~client:"claude" "one"
    @@ fun folder ->
    let _, connected, _ = connecting route in
    let (_ : Yojson.Safe.t) =
      connected "the login" (gets_in ~service:"claude-code" [ "kept_login", "one" ])
    in
    let before = on_disk () in
    let status, answer = removing_a_login route "one" in
    let said = Yojson.Safe.to_string answer in
    check int said 409 status;
    check bool "the refusal does not say where it is kept" false
      (String_util.contains_substring said folder);
    check bool "its folder stays" true (Sys.file_exists folder);
    check string "and so does the account" before (on_disk ());
    let status, answer = removing_a_login route ~service:"deepseek" "one" in
    check int "a service that has no logins here" 400 status;
    check string "says so" "invalid_request" (code answer))
;;

(* --- Asking a service itself --- *)

(* The settings with the operator's own server at the address. *)
let file_at address =
  match Astring.String.cut ~sep:"https://example.invalid/v1" file with
  | Some (before, after) -> before ^ address ^ after
  | None -> fail "the settings have no server of the operator's own"
;;

(* A model as the check wants it: it calls the one tool it is given and then
   repeats what the tool said. *)
let model path body =
  let answer reason said =
    ( 200
    , Yojson.Safe.to_string
        (`Assoc
            [ "id", `String "1"
            ; "object", `String "chat.completion"
            ; "model", `String "small-9b"
            ; ( "choices"
              , `List
                  [ `Assoc
                      [ "index", `Int 0
                      ; "finish_reason", `String reason
                      ; "message", `Assoc (("role", `String "assistant") :: said)
                      ]
                  ] )
            ; ( "usage"
              , `Assoc
                  [ "prompt_tokens", `Int 15; "completion_tokens", `Int 10; "total_tokens", `Int 25 ] )
            ]) )
  in
  match path with
  | "/v1/chat/completions" ->
    let request = Yojson.Safe.from_string body in
    let said = Json.(member "messages" request |> to_list) in
    (match List.find_opt (fun message -> Json.member "role" message = `String "tool") said with
     | Some result -> answer "stop" [ "content", Json.member "content" result ]
     | None ->
       let tool = Json.(member "tools" request |> index 0 |> member "function" |> member "name") in
       let call =
         `Assoc
           [ "id", `String "call_1"
           ; "type", `String "function"
           ; "function", `Assoc [ "name", tool; "arguments", `String "{}" ]
           ]
       in
       answer "tool_calls" [ "content", `Null; "tool_calls", `List [ call ] ])
  | _ -> 404, "{}"
;;

let test_a_nameless_answer_still_has_to_return_the_tool_result () =
  with_route (fun { fx; events; write; serve; _ } ->
    (* Both runs call the tool. Only the first returns the value it just
       received. The second repeats the previous answer, without a model name. *)
    let previous = ref None in
    let replies = ref 0 in
    let provider path body =
      let status, response = model path body in
      let parsed = Yojson.Safe.from_string response in
      let choice = Json.(member "choices" parsed |> index 0) in
      if Json.member "finish_reason" choice <> `String "stop"
      then status, response
      else (
        incr replies;
        let message = Json.member "message" choice in
        let content = Json.member "content" message in
        let repeated = Option.value !previous ~default:content in
        previous := Some content;
        let replace key value json =
          `Assoc ((key, value) :: List.remove_assoc key (Json.to_assoc json))
        in
        let message = replace "content" repeated message in
        let choice = replace "message" message choice in
        let answer = replace "choices" (`List [ choice ]) parsed in
        status, Yojson.Safe.to_string (`Assoc (List.remove_assoc "model" (Json.to_assoc answer))))
    in
    write (file_at (serve provider ^ "/v1"));
    let ask () =
      match
        events ~path:asks ~headers:(Masc_test_rbac_fixture.admin_headers ~unsafe:true fx)
          {|{"steps":[{"service":"own","model":"small"}]}|}
      with
      | [ answer ] -> answer
      | many -> failf "expected one result, received %d" (List.length many)
    in
    let first = ask () in
    check bool "actual tool result accepted" true Json.(member "answered" first |> to_bool);
    check bool "the account works" true Json.(member "usable" first |> to_bool);
    check bool "no model name invented" true (List.assoc_opt "model" (Json.to_assoc first) = Some `Null);
    let second = ask () in
    check int "both questions reached the tool response" 2 !replies;
    check bool "a call alone cannot answer" false Json.(member "answered" second |> to_bool);
    check bool "the old value cannot establish readiness" false Json.(member "usable" second |> to_bool);
    check string "why it failed" "tool_result_not_consumed" Json.(member "code" second |> to_string))
;;

let test_a_step_is_asked_before_it_is_used () =
  with_variable "MASC_TEST_A_KEY_NOBODY_TAKES" "not-a-real-key"
  @@ fun () ->
  with_route (fun { fx; events; write; serve; _ } ->
    let text =
      file_at (serve model ^ "/v1")
      ^ Printf.sprintf
          {|
[providers.shut]
display-name = "Shut"
protocol = "openai-compatible-http"
endpoint = "%s/v1"
credentials = { type = "env", key = "MASC_TEST_A_KEY_NOBODY_TAKES" }

[providers.lost]
display-name = "Lost its key"
protocol = "openai-compatible-http"
endpoint = "https://example.invalid/v1"
credentials = { type = "file", path = "/nowhere/masc-test-key" }

[runtime.services.shut.models.small]
max-context = 32768
tools-support = true

[runtime.services.lost.models.small]
max-context = 32768
tools-support = true
|}
          (serve (fun _ _ -> 401, {|{"error":{"message":"who are you"}}|}))
    in
    write text;
    let scope =
      let step : Runtime_schema.order_step =
        { service = Runtime_service.of_name "own"
        ; model = "small"
        ; effort = None
        ; thinking = None
        ; accounts = None
        ; request = []
        }
      in
      match Runtime_toml.parse_string text with
      | Error _ -> fail "the settings do not load"
      | Ok config ->
        let plan = Runtime_models_commit.plan_checks ~content:text config in
        (match Runtime_models_commit.runtime_of_step plan step with
         | Ok { runtime; _ } -> Runtime_instance.quota_scope_of_runtime runtime
         | Error _ -> fail "the step comes to no runtime")
    in
    Runtime_credential_refusal.note_refused
      ~scope
      ~at:(Unix.gettimeofday ())
      Runtime_credential_refusal.Credential_rejected;
    let answers =
      events
        ~path:asks
        ~headers:(Masc_test_rbac_fixture.admin_headers ~unsafe:true fx)
        {|{"steps":[
            {"service":"own","model":"small"},
            {"service":"claude-code","model":"claude-opus-5-6","effort":"minimal"},
            {"service":"codex","model":"gpt-6.2-sol"},
            {"service":"shut","model":"small"},
            {"service":"lost","model":"small"}]}|}
    in
    let answer step =
      match List.filter (fun answer -> Json.member "step" answer = `Int step) answers with
      | [ answer ] -> answer
      | several -> failf "step %d has %d answers" step (List.length several)
    in
    let says step expected =
      check
        (list string)
        (Printf.sprintf "step %d: %s" step (Yojson.Safe.to_string (answer step)))
        expected
        (List.map
           (fun key -> Yojson.Safe.to_string (Json.member key (answer step)))
           [ "account"; "answered"; "model"; "code" ])
    in
    let refusals step = List.map code Json.(member "refusals" (answer step) |> to_list) in
    says 0 [ {|"own"|}; "true"; {|"small-9b"|}; "null" ];
    check bool "the answer took some time" true
      Json.(member "seconds" (answer 0) |> to_number >= 0.);
    check bool "an account that answers is not blocked any more" true
      (Option.is_none (Runtime_credential_refusal.refused ~scope));
    says 1 [ "null"; "false"; "null"; "null" ];
    check (list string) "a step that cannot be asked says why" [ "effort_not_taken" ] (refusals 1);
    says 2 [ "null"; "false"; "null"; "null" ];
    check (list string) "nor can one without an account" [ "nobody_answers" ] (refusals 2);
    says 3 [ {|"shut"|}; "false"; "null"; {|"key_refused"|} ];
    says 4 [ {|"lost"|}; "false"; "null"; {|"invalid_credential"|} ])
;;

let check_id = "019ae144-abc1-7012-9012-abcdef987654"

let check_own text =
  Printf.sprintf
    {|{"check_id":%S,"expected_revision":%S,"steps":[{"service":"own","model":"small"}]}|}
    check_id
    (revision text)
;;

(* An order with a window of its own calls the account by another id, and that
   id has a mark of its own. *)
let test_an_answer_lifts_the_mark_in_every_order () =
  with_route (fun { fx; post; events; write; serve; on_disk; _ } ->
    let headers = Masc_test_rbac_fixture.admin_headers ~unsafe:true fx in
    let text =
      file_at (serve model ^ "/v1")
      ^ {|
[runtime.orders.narrow]
max-context = 16384
steps = [{ service = "own", model = "small" }]
|}
    in
    write text;
    let status, loaded = post ~headers (request ~on:text (`List [])) in
    check int (Yojson.Safe.to_string loaded) 200 status;
    let called = [ "own.small"; "own.small-max-context-16384" ] in
    let candidate id =
      match Runtime.get_runtime_by_id id with
      | Some runtime -> runtime.Runtime_instance.candidate_backpressure
      | None -> failf "%s is not loaded" id
    in
    let failed id =
      Option.is_some
        (Option.bind
           (Runtime_candidate_backpressure.candidate_backpressure
              ~now:(Unix.gettimeofday ())
              ~candidate:(candidate id))
           (fun evidence -> evidence.failed_attempt))
    in
    List.iter
      (fun id ->
         Runtime_candidate_backpressure.note_failed_attempt
           ~candidate:(candidate id)
           ~failure:Server_error
           ~recorded_by:(Runtime_candidate_backpressure.keeper_recorder ~keeper_name:"somebody"))
      called;
    check (list bool) "both orders saw it fail" [ true; true ] (List.map failed called);
    let saved = on_disk () in
    let answers = events ~path:asks ~headers (check_own saved) in
    List.iter
      (fun event ->
         check string "the submitted check" check_id Json.(member "check_id" event |> to_string);
         check string "the file in use" (revision saved) Json.(member "source_revision" event |> to_string))
      answers;
    check
      (list string)
      "the account answers"
      [ "true" ]
      (List.map (fun answer -> Yojson.Safe.to_string (Json.member "answered" answer)) answers);
    check (list bool) "and neither has it blocked" [ false; false ] (List.map failed called))
;;

let test_pinned_check_keeps_replacement_refusal () =
  with_variable "MASC_TEST_OLD_CHECK_KEY" "old-fixture-key"
  @@ fun () ->
  with_variable "MASC_TEST_NEW_CHECK_KEY" "new-fixture-key"
  @@ fun () ->
  with_route (fun { fx; post; write; serve; base_path; on_disk; _ } ->
    let old_calls = ref 0 in
    let old_endpoint = serve (fun path body -> incr old_calls; model path body) in
    let new_endpoint = serve (fun _ _ -> fail "the replacement must not be called") in
    let settings_at endpoint key =
      match Astring.String.cut ~sep:"\n[providers.first]" (file_at (endpoint ^ "/v1")) with
      | Some (own, rest) ->
        Printf.sprintf "%s\ncredentials = { type = \"env\", key = \"%s\" }\n\n[providers.first]%s"
          own key rest
      | None -> fail "the fixture has no first provider"
    in
    let before = settings_at old_endpoint "MASC_TEST_OLD_CHECK_KEY" in
    write before;
    let headers = Masc_test_rbac_fixture.admin_headers ~unsafe:true fx in
    let status, loaded = post ~headers (request ~on:before (`List [])) in
    check int (Yojson.Safe.to_string loaded) 200 status;
    let current () =
      match Runtime.get_runtime_by_id "own.small" with
      | Some runtime -> runtime
      | None -> fail "own.small must be live"
    in
    let original_scope = Runtime_instance.quota_scope_of_runtime (current ()) in
    let saved = on_disk () in
    let settings = match Server_model_check.settings ~base_path with
      | Ok settings -> settings
      | Error why -> fail why
    in
    let body = check_own saved in
    let check_request = match Server_model_check.request_of_body body with
      | Ok request -> request
      | Error why -> fail why
    in
    let prepared = match Server_model_check.prepare settings check_request with
      | Some prepared -> prepared
      | None -> fail "the original revision must prepare"
    in
    let after = settings_at new_endpoint "MASC_TEST_NEW_CHECK_KEY" in
    write after;
    (* Reload the live registry after preparation, before any step is planned. *)
    let status, loaded = post ~headers (request ~on:after (`List [])) in
    check int (Yojson.Safe.to_string loaded) 200 status;
    let status, conflict = post ~path:asks ~headers body in
    check int "the previous revision cannot start another check" 409 status;
    check string "settings conflict" "revision_conflict" (code conflict);
    check int "not even the original was called" 0 !old_calls;
    let loaded = current () in
    let scope = Runtime_instance.quota_scope_of_runtime loaded in
    let candidate = loaded.candidate_backpressure in
    Runtime_candidate_backpressure.note_failed_attempt ~candidate ~failure:Server_error
      ~recorded_by:(Runtime_candidate_backpressure.keeper_recorder ~keeper_name:"somebody");
    let marked () =
      Option.is_some (Runtime_candidate_backpressure.candidate_backpressure
        ~now:(Unix.gettimeofday ()) ~candidate)
    in
    check bool "the new connection has a failure" true (marked ());
    check bool "the same binding now uses a different credential scope" false
      (Runtime_quota_window.scope_equal original_scope scope);
    Runtime_credential_refusal.note_refused ~scope ~at:(Unix.gettimeofday ())
      Runtime_credential_refusal.Credential_rejected;
    Fun.protect ~finally:(fun () -> Runtime_credential_refusal.note_answered ~scope)
    @@ fun () ->
    let answers = ref [] in
    let env =
      match Eio_context.get_env_opt () with Some env -> env | None -> fail "no route environment"
    in
    Server_model_check.run ~env ~say:(fun answer -> answers := answer :: !answers) prepared;
    check bool "the old endpoint was called" true (!old_calls > 0);
    (match !answers with
     | [ answer ] ->
       check bool "the original connection answered" true Json.(member "answered" answer |> to_bool);
       check string "the answer names the original revision" (revision saved)
         Json.(member "source_revision" answer |> to_string)
     | _ -> fail "expected one check result");
    check bool "the new connection keeps its own failure" true (marked ());
    check bool "the replacement remains refused" true
      (Option.is_some (Runtime_credential_refusal.refused ~scope)))
;;

let test_listing_follows_the_selected_settings () =
  with_route (fun { fx; post; write; serve; _ } ->
    let headers = Masc_test_rbac_fixture.admin_headers ~unsafe:true fx in
    let calls = ref [] in
    let selected = file_at "https://example.invalid/v1" in
    let current =
      file_at
        (serve (fun path _ ->
           calls := path :: !calls;
           200, {|{"data":[{"id":"new"}]}|})
         ^ "/v1")
    in
    write current;
    let listing_id = "019ae144-abc1-7012-9012-abcdef987651" in
    let id = "listing_id", `String listing_id in
    let on text = "expected_revision", `String (revision text) in
    let ask fields =
      let request = `Assoc (("account", `String "own") :: fields) in
      post ~path:listed ~headers (Yojson.Safe.to_string request)
    in
    List.iter
      (fun fields ->
         let status, answer = ask fields in
         check int (Yojson.Safe.to_string answer) 400 status)
      [ [ id ]
      ; [ on current ]
      ; [ id; id; on current ]
      ; [ id; on current; on current ]
      ; [ "listing_id", `String (String.uppercase_ascii listing_id); on current ]
      ; [ "listing_id", `Null; on current ]
      ];
    let status, conflict = ask [ id; on selected ] in
    check int "the same name now belongs to a different server" 409 status;
    check string "read settings again" "revision_conflict" (code conflict);
    check (list string) "no list request reached that server" [] !calls;
    let status, answer = ask [ id; on current ] in
    check int (Yojson.Safe.to_string answer) 200 status;
    check (list string) "one provider request" [ "/v1/models" ] !calls;
    check bool "successful listing" true Json.(member "ok" answer |> to_bool);
    check string "the same request" listing_id Json.(member "listing_id" answer |> to_string);
    check string "selected account" "own" Json.(member "account" answer |> to_string);
    check string "actual file" (revision current) Json.(member "source_revision" answer |> to_string);
    check (list string) "the current models" [ "new" ]
      Json.(member "models" answer |> to_list |> List.map (fun row -> member "model" row |> to_string)))
;;

let test_a_provider_must_confirm_the_whole_list () =
  with_route (fun { fx; post; write; serve; on_disk; _ } ->
    let headers = Masc_test_rbac_fixture.admin_headers ~unsafe:true fx in
    let returns = ref (200, {|{"data":[]}|}) in
    let address = serve (fun _ _ -> !returns) ^ "/v1" in
    write (file_at address);
    let before = on_disk () in
    let request =
      Printf.sprintf
        {|{"account":"own","listing_id":"019ae144-abc1-7012-9012-abcdef987651","expected_revision":%S}|}
        (revision before)
    in
    let list_models () = post ~path:listed ~headers request in
    let complete = {|{"data":[{"id":"one"}]}|} in
    List.iter
      (fun reply ->
        returns := reply;
        let status, answer = list_models () in
        check int (Yojson.Safe.to_string answer) 400 status;
        check string "refused" "model_settings_refused" (code answer);
        check bool "no list to use" true Json.(member "models" answer = `Null))
      [ 202, complete
      ; 206, complete
      ; 200, {|{"error":"unavailable","data":[]}|}
      ; 200, {|{"errors":[{"message":"partial"}],"data":[{"id":"one"}]}|}
      ; 200, {|{"ok":false,"data":[{"id":"one"}]}|}
      ; 200, {|{"success":false,"data":[]}|}
      ; 200, {|{"data":[],"data":[{"id":"other"}]}|}
      ; 200, {|{"data":[{"id":"one","id":"other"}]}|}
      ; 200, {|{"data":[{"id":"one"},{"id":"one","context_length":1024}]}|}
      ; 200, {|{"data":[{"id":"one","error":"failed"}]}|}
      ; 200, {|{"data":[{"id":"one","context_length":true}]}|}
      ; 200, {|{"data":[{"id":"one","max_model_len":-1}]}|}
      ; 200, {|{"data":[{"id":"one","supported_parameters":["tools",null]}]}|}
      ; 200, {|{"data":[{"id":"one","supported_parameters":["tools"],"supported_parameters":[]}]}|}
      ; 200, {|{"data":[{"id":"one","architecture":{"input_modalities":["image"],"input_modalities":[]}}]}|}
      ];
    returns := (200, {|{"data":[]}|});
    let status, empty = list_models () in
    check int "an empty list was received" 200 status;
    check int "zero offered" 0 (List.length Json.(member "models" empty |> to_list));
    returns := (200, {|{"data":[{"id":"one","context_length":null,"supported_parameters":null}]}|});
    let status, plain = list_models () in
    check int "unknown capabilities are allowed" 200 status;
    (match Json.(member "models" plain |> to_list) with
     | [ item ] ->
         check string "the returned model" "one" Json.(member "model" item |> to_string);
         check bool "unknown tool support" true Json.(member "takes_tools" item = `Null)
     | _ -> fail "expected the single model");
    check string "reading does not change the settings" before (on_disk ()))
;;

let test_a_model_is_unique_across_pages () =
  let module D = Runtime_model_discovery in
  let connection : D.connection =
    { protocol = Anthropic; endpoint = "https://example.invalid"; provider = Anonymous_endpoint;
      credential = None }
  in
  let list_with last =
    let get ~url =
      match Uri.get_query_param (Uri.of_string url) "after_id" with
      | None -> Ok {|{"data":[{"id":"one"}],"has_more":true,"last_id":"one"}|}
      | Some "one" -> Ok last
      | Some _ -> fail "unexpected page"
    in
    D.discover_with ~get connection
  in
  check bool "a second page cannot redefine an earlier model" true
    (list_with {|{"data":[{"id":"one"}]}|} = Error D.Invalid_response);
  match list_with {|{"data":[{"id":"two"}],"has_more":false}|} with
  | Ok models ->
      check (list string) "in provider order" [ "one"; "two" ]
        (List.map (fun (model : D.model) -> model.id) models)
  | Error reason -> fail (D.error_message reason)
;;

let test_an_account_lists_its_models () =
  with_route (fun { fx; post; write; serve; _ } ->
    let ask account =
      post
        ~path:listed
        ~headers:(Masc_test_rbac_fixture.admin_headers ~unsafe:true fx)
        (Printf.sprintf {|{"account":"%s"}|} account)
    in
    write
      (file_at
         (serve (fun path _ ->
            match path with
            | "/v1/models" ->
              ( 200
              , {|{"data":[{"id":"tiny","context_length":32768,"supported_parameters":["tools"],"supports_image_input":true},{"id":"plain"}]}|}
              )
            | _ -> 404, "")));
    let status, answer = ask "own" in
    check int (Yojson.Safe.to_string answer) 200 status;
    check
      string
      "under the version its address leaves out"
      {|{"models":[{"model":"tiny","window":32768,"takes_tools":true,"takes_images":true,"efforts":null,"thinking_switch":false},{"model":"plain","window":null,"takes_tools":null,"takes_images":null,"efforts":null,"thinking_switch":false}]}|}
      (Yojson.Safe.to_string answer);
    let status, answer = ask "first" in
    check int "an official client has no list" 400 status;
    check string "and says so" "invalid_request" (code answer))
;;

(* A service is called over two APIs, and only one has a field for a level. The
   list of an account goes by its own, as a step that names the account does. *)
let test_an_account_lists_the_levels_of_a_step_there () =
  with_variable "MASC_TEST_A_KEY_NOBODY_TAKES" "not-a-real-key"
  @@ fun () ->
  with_route (fun { fx; post; write; serve; _ } ->
    let post = post ~headers:(Masc_test_rbac_fixture.admin_headers ~unsafe:true fx) in
    let model = "gpt-oss:20b" in
    let address =
      serve (fun path _ ->
        match path with
        | "/v1/models" -> 200, Printf.sprintf {|{"data":[{"id":%S}]}|} model
        | "/api/tags" -> 200, Printf.sprintf {|{"models":[{"name":%S}]}|} model
        | _ -> 404, "")
    in
    let text =
      Printf.sprintf
        {|%s
[providers.ollama_cloud]
protocol = "openai-compatible-http"
endpoint = "%s/v1"
credentials = { type = "env", key = "MASC_TEST_A_KEY_NOBODY_TAKES" }

[providers.ollama_cloud-2]
protocol = "ollama-http"
endpoint = "%s"
catalog-provider = "ollama_cloud"
credentials = { type = "env", key = "MASC_TEST_A_KEY_NOBODY_TAKES" }
|}
        file
        address
        address
    in
    let listed_by account =
      write text;
      let status, answer = post ~path:listed (Printf.sprintf {|{"account":%S}|} account) in
      check int (Yojson.Safe.to_string answer) 200 status;
      texts "efforts" Json.(member "models" answer |> index 0)
    in
    let is_saved account level =
      write text;
      let asked =
        Printf.sprintf
          {|[{"change":"set_order","order":"main","max_context":null,"steps":[{"service":"ollama_cloud","model":%S,"effort":%S,"accounts":[%S]},{"service":"own","model":"small"}]}]|}
          model
          level
          account
      in
      match post (request ~on:text (changes asked)) with
      | 200, (_ : Yojson.Safe.t) -> true
      | 400, answer ->
        check
          (list string)
          (Printf.sprintf "%s at %s is refused for its level" level account)
          [ "effort_not_taken" ]
          (List.map code Json.(member "refusals" answer |> to_list));
        false
      | status, answer -> failf "%d: %s" status (Yojson.Safe.to_string answer)
    in
    let lists =
      List.map (fun account -> account, listed_by account) [ "ollama_cloud"; "ollama_cloud-2" ]
    in
    check int "the two APIs differ" 2 (List.length (List.sort_uniq compare (List.map snd lists)));
    let module Effort = Llm_provider.Reasoning_effort in
    (* Over an API [none] is the switch turned off, which is no level. *)
    let asked = List.filter (fun level -> not (Effort.equal level None_)) Effort.all in
    List.iter
      (fun (account, listed) ->
         List.iter
           (fun level ->
              let level = Effort.to_string level in
              check
                bool
                (Printf.sprintf "%s takes %s" account level)
                (List.mem level listed)
                (is_saved account level))
           asked)
      lists)
;;

let () =
  run
    "runtime_models_http"
    [ "marketplaces",
      [ test_case "register and publish only selected local Skills" `Quick test_skill_marketplaces ]
    ; "world",
      [ test_case "reject invalid observations before dispatch" `Quick (test_observer Admission)
      ; test_case "deliver the World stage before each provider answers" `Quick (test_observer Progress)
      ; test_case "retire a queued question only if the change affects it" `Quick (test_observer Waiting)
      ; test_case "expire a queued session without a write" `Quick test_observer_expiry
      ; test_case "select, cite and review the offered records" `Quick (test_observer Selection)
      ; test_case "reread memory rights, versions and conflicts between calls" `Quick (test_observer Memory)
      ; test_case "recheck Curator membership and visibility across model calls" `Quick (test_observer Sources)
      ]
    ; ( "the model settings route"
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
    ; ( "the accounts route"
      , [ test_case "an account names its connection request and both files" `Quick test_account_receipt_matches_the_save
        ; test_case "a key makes an account" `Quick test_a_key_makes_an_account
        ; test_case "the second account is not named in the media seat receipt"
            `Quick test_a_second_media_account_is_not_named_as_seated
        ; test_case
            "only a file that holds a key is told"
            `Quick
            test_only_a_file_that_holds_a_key_is_told
        ; test_case "an address makes an account" `Quick test_an_address_makes_an_account
        ; test_case
            "a refused server is not named in the audit"
            `Quick
            test_a_refused_server_is_not_named_in_the_audit
        ; test_case "a kept login makes an account" `Quick test_a_kept_login_makes_an_account
        ] )
    ; ( "the logins route"
      , [ test_case "a login nothing uses is removed" `Quick test_a_login_nothing_uses_is_removed
        ; test_case "a login an account uses stays" `Quick test_a_login_an_account_uses_stays
        ] )
    ; ( "asking a service itself"
      , [ test_case
            "a step is asked before it is used"
            `Quick
            test_a_step_is_asked_before_it_is_used
        ; test_case
            "an unnamed answer must still return the tool result of that check"
            `Quick
            test_a_nameless_answer_still_has_to_return_the_tool_result
        ; test_case
            "an answer lifts the mark in every order"
            `Quick
            test_an_answer_lifts_the_mark_in_every_order
        ; test_case "a pinned check keeps a replacement refusal" `Quick test_pinned_check_keeps_replacement_refusal
        ; test_case "a listing follows the selected settings" `Quick test_listing_follows_the_selected_settings
        ; test_case "a provider confirms the complete list" `Quick test_a_provider_must_confirm_the_whole_list
        ; test_case "a model is unique across pages" `Quick test_a_model_is_unique_across_pages
        ; test_case "an account lists its models" `Quick test_an_account_lists_its_models
        ; test_case
            "an account lists the levels of a step there"
            `Quick
            test_an_account_lists_the_levels_of_a_step_there
        ] )
    ]
;;
