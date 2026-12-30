(** The installation question routes (RFC operator-quiz §4.6) through the real
    lane add-on router and token auth: the list beside the Keeper questions and
    the operator's answer. The questions are recorded in the Lane store the
    routes read; no worker runs. *)
open Alcotest
module Routes = Server_routes_http_routes_lane_addons
module Asks = Masc.Lane_addon_asks
module Ask = Masc.Keeper_ask

let require = function Ok value -> value | Error detail -> fail detail

let loopback () =
  match Server_request_authority.of_host_port ~host:"127.0.0.1" ~port:8935 with
  | Ok authority -> authority
  | Error `Malformed -> fail "failed to construct loopback request authority"

let dispatch ~sw ~clock ~state ~headers ?body target =
  Server_request_authority.with_current (loopback ()) (fun () ->
    let router = Routes.add_routes ~sw ~clock (Masc.Http_server_eio.Router.create ()) in
    Server_auth.publish_server_state state;
    Fun.protect ~finally:Server_auth.clear_server_state (fun () ->
      let output = Buffer.create 4096 in
      let connection = Httpun.Server_connection.create (fun reqd ->
        Masc.Http_server_eio.Router.dispatch router (Httpun.Reqd.request reqd) (Masc.Http_reqd.of_httpun reqd)) in
      let meth, payload = match body with None -> "GET", "" | Some json -> "POST", Yojson.Safe.to_string json in
      let has_origin =
        List.exists (fun (k, _) -> String.equal (String.lowercase_ascii k) "origin") headers
      in
      let origin_header = if has_origin then "" else "Origin: http://127.0.0.1:8935\r\n" in
      let extra_headers =
        String.concat "" (List.map (fun (k, v) -> Printf.sprintf "%s: %s\r\n" k v) headers)
      in
      let raw = Printf.sprintf
          "%s %s HTTP/1.1\r\nHost: 127.0.0.1:8935\r\n%s%sContent-Type: application/json\r\nContent-Length: %d\r\n\r\n%s"
          meth target origin_header extra_headers (String.length payload) payload in
      let input = Bigstringaf.of_string ~off:0 ~len:(String.length raw) raw in
      ignore (Httpun.Server_connection.read_eof connection input ~off:0 ~len:(Bigstringaf.length input));
      let rec drain () = match Httpun.Server_connection.next_write_operation connection with
        | `Write iovecs ->
            let written = List.fold_left (fun total (iov : Bigstringaf.t Httpun.IOVec.t) ->
              Buffer.add_string output (Bigstringaf.substring iov.buffer ~off:iov.off ~len:iov.len);
              total + iov.len) 0 iovecs in
            Httpun.Server_connection.report_write_result connection (`Ok written);
            drain ()
        | `Yield when Buffer.length output = 0 ->
            let ready, resolve = Eio.Promise.create () in
            Httpun.Server_connection.yield_writer connection (fun () -> Eio.Promise.resolve resolve ());
            Eio.Promise.await ready;
            drain ()
        | `Yield | `Close _ -> () in
      drain ();
      let raw = Buffer.contents output in
      let boundary = Str.search_forward (Str.regexp_string "\r\n\r\n") raw 0 in
      let status = int_of_string (List.nth (String.split_on_char ' ' raw) 1) in
      status, Yojson.Safe.from_string (String.sub raw (boundary + 4) (String.length raw - boundary - 4))))

let member = Yojson.Safe.Util.member
let text key json = member key json |> Yojson.Safe.Util.to_string
let rows json = member "asks" json |> Yojson.Safe.Util.to_list
let row_ids json = List.map (text "ask_id") (rows json)

let questions =
  require
    (Asks.questions_of_json
       (`List
          [ `Assoc
              [ "question_id", `String "q1"; "header", `String "Ledger"; "prompt", `String "What does the ledger record?"
              ; "choices", `List [ `Assoc [ "choice_id", `String "a"; "label", `String "Facts"; "description", `Null ]
                                 ; `Assoc [ "choice_id", `String "b"; "label", `String "Plans"; "description", `Null ] ]
              ; "mode", `String "single"; "free_text", `Assoc [ "kind", `String "choices_only" ] ] ]))

let ask ?(declaration_id = "quiz") ?asked_for ?visibility id =
  require (Asks.ask ~ask_id:id ~declaration_id ~title:"Operator quiz" ~questions
             ~context:"From the ledger" ?asked_for ?visibility ~asked_at:1.0 ())

let keeper ~called name = { Asks.keeper = require (Keeper_id.Keeper_name.of_string name); called }

let answer_body ?(declaration_id = "quiz") ?(extra = []) ~ask_id choice =
  `Assoc ([ "declaration_id", `String declaration_id; "ask_id", `String ask_id
          ; "answers", `List [ `Assoc [ "question_id", `String "q1"
                                      ; "response", `Assoc [ "kind", `String "chose"
                                                           ; "choice_ids", `List [ `String choice ] ] ] ] ]
          @ extra)

(* The real chat queue of each Keeper, from which no turn takes anything. *)
let start_keepers ~sw ~clock ~state names =
  let config = Masc.Mcp_server.workspace_config state in
  ignore (Masc.Workspace.init config ~agent_name:None : string);
  List.iter (fun name ->
      Masc_test_deps.meta_of_json_fixture (`Assoc [ "name", `String name; "trace_id", `String (name ^ "-trace") ])
      |> require |> Masc.Keeper_meta_store.replace_snapshot config |> require) names;
  let runner = Server_keeper_chat_operation_runner.operation_runner ~state ~clock
      ~turn_reactions:(Server_slack_turn_reactions.start ~sw ~clock) in
  match Masc.Keeper_owner_registry.install_from_store ~sw
          ~operation_runner:(Some { runner with ready = (fun ~keeper_name:_ -> false) }) config with
  | Ok (_ : int) -> ()
  | Error error -> fail (Masc.Keeper_owner_registry.install_error_to_string error)

(* One workspace with Multi_account RBAC, an operator session, a worker PAT,
   the installation's store holding [ids] as open questions, and [keepers] as
   Operator Keepers with a chat queue. *)
let with_routes ?(keepers = []) ids f =
  let base_path = Filename.temp_file "lane-ask-routes-" "" in
  Sys.remove base_path; Unix.mkdir base_path 0o700;
  let base_path = Unix.realpath base_path in
  Fun.protect ~finally:(fun () -> Masc_test_deps.cleanup_test_workspace base_path) (fun () ->
    Eio_main.run (fun env ->
      Fs_compat.set_fs (Eio.Stdenv.fs env);
      Fun.protect ~finally:Fs_compat.clear_fs (fun () ->
        Masc_test_rbac_fixture.with_fixture ~base_path ~operator_keepers:keepers (fun fx ->
          let state = Masc.Mcp_server.For_testing.create_state ~base_path in
          Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 30. (fun () ->
          Eio.Switch.run (fun sw ->
          Eio_context.with_test_env ~sw ~net:(Eio.Stdenv.net env)
            ~clock:(Eio.Stdenv.clock env) ~mono_clock:(Eio.Stdenv.mono_clock env) (fun () ->
            Masc.Lane_addon_runtime.For_testing.reset ();
            let config = Masc.Mcp_server.workspace_config state in
            let store = Masc.Lane_addon_store.create
                ~root:(Filename.concat (Masc.Workspace.masc_dir config) "lane-addons") in
            List.iter (fun id -> check bool ("asked " ^ id) true (Asks.record store (ask id) = Ok Asks.Recorded)) ids;
            let clock = (Eio.Stdenv.clock env :> float Eio.Time.clock_ty Eio.Resource.t) in
            if keepers <> [] then start_keepers ~sw ~clock ~state keepers;
            let operator_get = Masc_test_rbac_fixture.admin_headers fx in
            let operator_post =
              Masc_test_rbac_fixture.admin_headers ~origin:"http://127.0.0.1:8935" ~unsafe:true fx
            in
            let worker = Masc_test_rbac_fixture.pat_headers fx.worker_pat in
            f ~config ~store ~fx
              ~call:(fun ?headers ?body target ->
                let headers =
                  match headers with
                  | Some h -> h
                  | None -> (match body with Some _ -> operator_post | None -> operator_get)
                in
                dispatch ~sw ~clock ~state ~headers ?body target)
              ~worker)))))))

let test_the_list_shows_open_questions_in_the_keeper_form () =
  with_routes [ "quiz-1" ] (fun ~config ~store:_ ~fx ~call ~worker ->
    let status, body = call "/api/v1/lane-addons/asks" in
    check int "listed" 200 status;
    (match rows body with
     | [ row ] ->
         check string "the installation" "quiz" (text "declaration_id" row);
         check string "asked by its title" "Operator quiz" (text "title" row);
         check bool "a stopped installation has no package screen" true (member "addon_id" row = `Null);
         check bool "no study affordance from the package title alone" true (member "study" row = `Null);
         let waiting = Routes.installation_ask_json
             ~target:Masc.Lane_addon_host_cycle.Study_waiting
             ~declaration_id:"quiz" ("q", (ask "q", Ask.Open)) in
         check string "the operator can still open the quiz" "waiting_for_worker"
           (text "state" (member "study" waiting));
         check bool "no address to read until the worker is ready" true
           (member "instance_id" (member "study" waiting) = `Null);
         let disabled = Routes.installation_ask_json
             ~target:Masc.Lane_addon_host_cycle.Study_disabled
             ~declaration_id:"quiz" ("q", (ask "q", Ask.Open)) in
         check string "an operator must restart a disabled installation" "disabled"
           (text "state" (member "study" disabled));
         let at_board = Routes.installation_ask_json
             ~target:(Masc.Lane_addon_host_cycle.Package
               {addon_id = "design-studio"; answer_instance_id = Some "studio-live"})
             ~declaration_id:"studio" ("q", (ask ~declaration_id:"studio" "q", Ask.Open)) in
         check string "the running package, not a guess from the title" "design-studio" (text "addon_id" at_board);
         check string "the worker serving this question" "studio-live" (text "answer_instance_id" at_board);
         let shared = Routes.installation_ask_json
             ~target:(Masc.Lane_addon_host_cycle.Package
               {addon_id = "design-studio"; answer_instance_id = None})
             ~declaration_id:"studio" ("q", (ask ~declaration_id:"studio" "q", Ask.Open)) in
         check string "a shared link keeps its destination" "design-studio" (text "addon_id" shared);
         check bool "shared links omit the receiver identity" false
           (List.mem_assoc "answer_instance_id" (Yojson.Safe.Util.to_assoc shared));
         check bool "a package link has no study result" true (member "study" at_board = `Null);
         check string "with its context" "From the ledger" (text "context" row);
         check string "open" "open" (text "state" (member "resolution" row));
         let question = match member "questions" row |> Yojson.Safe.Util.to_list with
           | [ question ] -> question | _ -> fail "one question" in
         check bool "the Keeper question form" true
           (Yojson.Safe.equal question (Masc.Keeper_ask_operator_projection.ask_question_json (List.hd questions)))
     | _ -> fail "one open question");
    let admin_pat = Masc_test_rbac_fixture.pat_headers fx.admin_pat in
    List.iter (fun headers ->
      let status, response = call ~headers "/api/v1/lane-addons/asks?include_resolved=true" in
      check int "may ask for the list" 200 status;
      check (list string) "cannot see the operator's installation history" [] (row_ids response))
      [worker; admin_pat];
    let player = Masc_test_rbac_fixture.player_credential_headers fx.player_credential in
    check int "a player may not list asks" 403 (fst (call ~headers:player "/api/v1/lane-addons/asks"));
    check int "anonymous may not list asks" 401 (fst (call ~headers:[] "/api/v1/lane-addons/asks"));
    let encode = Uri.pct_encode ~component:`Query_value in
    let base = config.Masc.Workspace.base_path and root = Unix.realpath (Masc.Workspace.masc_dir config) in
    let bound other = Printf.sprintf "/api/v1/lane-addons/asks?expected_base_path=%s&expected_masc_root=%s"
        (encode (base ^ other)) (encode root) in
    check int "bound to this workspace" 200 (fst (call (bound "")));
    check int "bound to another workspace" 409 (fst (call (bound "-other")));
    check int "an unknown parameter" 400 (fst (call "/api/v1/lane-addons/asks?unexpected=quiz")))

let test_open_book_uses_the_recorded_ask () =
  let module Host = Masc.Lane_addon_host_request in
  let note id summary = `Assoc [
      "question_id", `String id; "topic", `String "Ledger"; "summary", `String summary;
      "quotes", `List [ `String "Only facts go in the ledger." ] ] in
  let request notes =
    Host.listing_of_json (`Assoc ["requests", `List [`Assoc [
        "kind", `String "ask"; "request_id", `String "round"; "study_notes", `List notes;
        "questions", `List (List.map Ask.question_to_json questions) ]]]) in
  let original = note "q1" "Plans are separate." in
  List.iter (fun notes -> check bool "reject unbound or incomplete notes" true (Result.is_error (request notes)))
    [ []; [note "other" "different"]; [original; original]; [note "q1" "   "] ];
  let make ?visibility ?asked_for section = match require (request [section]) with
    | [ Host.Ask { request_id; questions; study_notes; _ } as parsed ] ->
        check bool "retained host request identity includes the study material" true
          (Yojson.Safe.equal (member "study_notes" (Host.to_json parsed)) (`List [section]));
        Asks.ask ~ask_id:request_id ~declaration_id:"quiz" ~title:"Quiz" ~questions ~study_notes
          ?asked_for ?visibility ~asked_at:1. ()
    | _ -> fail "missing operator ask" in
  check bool "no shared note" true (Result.is_error (make ~visibility:Masc.Lane_addon_visibility.Shared original));
  check bool "no Keeper relay" true (Result.is_error (make ~asked_for:(keeper ~called:true "planner") original));
  with_routes [] (fun ~config:_ ~store ~fx:_ ~call ~worker ->
    let recorded = require (make original) in
    check bool "record" true (Asks.record store recorded = Ok Asks.Recorded);
    check bool "replay" true (Asks.record store recorded = Ok Asks.Already_recorded);
    let replacement = require (make (note "q1" "A later revision.")) in
    check bool "the same id cannot swap reading material" true (Asks.record store replacement = Ok Asks.Id_reused);
    let endpoint = "/api/v1/lane-addons/asks" in
    let _, listed = call endpoint in
    check bool "read the original section back through the operator API" true
      (match rows listed with
       | [ row ] -> Yojson.Safe.equal (member "study_notes" row) (`List [ original ])
       | _ -> false);
    check (list string) "a member cannot read notes" [] (row_ids (snd (call ~headers:worker endpoint)));
    let status, _ = call ~body:(answer_body ~ask_id:"round" "a") "/api/v1/lane-addons/ask-answer" in
    check int "answer without resending notes" 200 status;
    check (list string) "no longer pending" [] (row_ids (snd (call endpoint))))

let test_scoped_status_is_private_and_closed () =
  with_routes ["first"] (fun ~config ~store:_ ~fx ~call ~worker ->
    let path query = "/api/v1/lane-addons/asks?" ^ query in
    let admin_pat = Masc_test_rbac_fixture.pat_headers fx.admin_pat in
    let player = Masc_test_rbac_fixture.player_credential_headers fx.player_credential in
    List.iter (fun query ->
      let route = path query in
      check int "anonymous" 401 (fst (call ~headers:[] route));
      List.iter (fun headers ->
        check int "only an operator session" 403 (fst (call ~headers route)))
        [worker; admin_pat; player]) ["declaration_id=quiz"; "declaration_id=quiz&ask_id=first"];
    List.iter (fun query -> check int query 400 (fst (call (path query))))
      ["declaration_id="; "declaration_id=%20"; "ask_id=first"; "declaration_id=quiz&ask_id=%20";
       "declaration_id=quiz&ask_id"; "declaration_id=quiz&declaration_id=other";
       "declaration_id=quiz&ask_id=first&ask_id=second"; "include_resolved=false&declaration_id=quiz";
       "declaration_id=quiz&ask_id=first&include_resolved=true"; "declaration_id=quiz&extra=x"];
    let encode = Uri.pct_encode ~component:`Query_value in
    let root = Unix.realpath (Masc.Workspace.masc_dir config) in
    let bound other = path (Printf.sprintf
      "declaration_id=quiz&ask_id=first&expected_base_path=%s&expected_masc_root=%s"
      (encode (config.base_path ^ other)) (encode root)) in
    check int "workspace matches" 200 (fst (call (bound "")));
    check int "workspace changed" 409 (fst (call (bound "-other"))))

let test_scoped_status_never_returns_the_question_or_answer () =
  with_routes ["same"; "retired"] (fun ~config:_ ~store ~fx:_ ~call ~worker:_ ->
    check bool "a second installation reuses the question id" true
      (Asks.record store (ask ~declaration_id:"second" "same") = Ok Asks.Recorded);
    let expect declaration_id ask_id resolution query =
      let status, body = call ("/api/v1/lane-addons/asks?" ^ query) in
      check int query 200 status;
      let expected = `Assoc [
        "declaration_id", `String declaration_id; "ask_id", ask_id;
        "study", `Null; "resolution", resolution ] in
      check bool "only the requested keys and status" true (Yojson.Safe.equal expected body) in
    let state name = `Assoc ["state", `String name] in
    expect "quiz" `Null `Null "declaration_id=quiz";
    expect "quiz" (`String "unknown") `Null "declaration_id=quiz&ask_id=unknown";
    expect "quiz" (`String "same") (state "open") "ask_id=same&declaration_id=quiz";
    check int "answer recorded" 200
      (fst (call ~body:(answer_body ~ask_id:"same" "a") "/api/v1/lane-addons/ask-answer"));
    expect "quiz" (`String "same") (state "answered") "declaration_id=quiz&ask_id=same";
    expect "second" (`String "same") (state "open") "declaration_id=second&ask_id=same";
    check bool "another question was withdrawn" true
      (Asks.withdraw store ~declaration_id:"quiz" ~ask_id:"retired" ~reason:"private reason" ~now:2.0
       = Ok Asks.Withdrawn);
    expect "quiz" (`String "retired") (state "withdrawn") "declaration_id=quiz&ask_id=retired")

let test_a_scoped_lookup_reads_only_its_own_log () =
  with_routes ["one"] (fun ~config:_ ~store ~fx:_ ~call ~worker:_ ->
    let folder = Filename.concat (Masc.Lane_addon_store.root store) Asks.dirname in
    let path = match Array.to_list (Sys.readdir folder)
        |> List.filter (fun name -> Filename.check_suffix name ".jsonl") with
      | [name] -> Filename.concat folder name
      | _ -> fail "expected one question log" in
    Fs_compat.save_file path "invalid event\n{}\n";
    check bool "different log" true
      (Asks.record store (ask ~declaration_id:"healthy" "one") = Ok Asks.Recorded);
    let get query = call ("/api/v1/lane-addons/asks?" ^ query) in
    check int "listing observes the corruption" 500 (fst (get "include_resolved=true"));
    check int "target corruption remains an error" 500 (fst (get "declaration_id=quiz&ask_id=one"));
    check int "a worker address needs no log" 200 (fst (get "declaration_id=quiz"));
    let status, body = get "declaration_id=healthy&ask_id=one" in
    check int "only the chosen log was read" 200 status;
    check string "the other question is open" "open" (text "state" (member "resolution" body)))

let test_the_operator_answers_once () =
  with_routes [ "quiz-1" ] (fun ~config:_ ~store:_ ~fx ~call ~worker ->
    let post ?headers body = call ?headers ~body "/api/v1/lane-addons/ask-answer" in
    check int "anonymous may not answer" 401 (fst (post ~headers:[] (answer_body ~ask_id:"quiz-1" "a")));
    check int "a Keeper may not answer for the operator" 403 (fst (post ~headers:worker (answer_body ~ask_id:"quiz-1" "a")));
    let admin_pat = Masc_test_rbac_fixture.pat_headers fx.admin_pat in
    check int "an admin PAT may not answer for the operator" 403 (fst (post ~headers:admin_pat (answer_body ~ask_id:"quiz-1" "a")));
    let status, body = post (answer_body ~ask_id:"quiz-1" "c") in
    check int "an answer that fits no choice" 400 status;
    check int "with its reason" 1 (List.length (member "invalid_answers" body |> Yojson.Safe.Util.to_list));
    check int "an unknown field" 400 (fst (post (answer_body ~extra:[ "name", `String "x" ] ~ask_id:"quiz-1" "a")));
    check int "an unknown question" 404 (fst (post (answer_body ~ask_id:"quiz-9" "a")));
    check int "another installation's question" 404 (fst (post (answer_body ~declaration_id:"other" ~ask_id:"quiz-1" "a")));
    let status, body = post (answer_body ~extra:[ "session_id", `String "tui-1" ] ~ask_id:"quiz-1" "a") in
    check int "recorded" 200 status;
    check int "one answer" 1 (member "answer_count" body |> Yojson.Safe.Util.to_int);
    check bool "asked for nobody in particular, so nobody is told" true
      (List.assoc_opt "told" (Yojson.Safe.Util.to_assoc body) = Some `Null);
    let status, body = post (answer_body ~ask_id:"quiz-1" "b") in
    check int "a second answer" 409 status;
    check string "says it was answered" "answered" (text "state" body);
    check (list string) "no longer open" [] (row_ids (snd (call "/api/v1/lane-addons/asks")));
    match rows (snd (call "/api/v1/lane-addons/asks?include_resolved=true")) with
    | [ row ] ->
        let resolution = member "resolution" row in
        check string "answered" "answered" (text "state" resolution);
        check (list string) "which question" [ "q1" ]
          (member "answered_question_ids" resolution |> Yojson.Safe.Util.to_list |> List.map Yojson.Safe.Util.to_string)
    | _ -> fail "the answered question with include_resolved")

let test_a_withdrawn_question_refuses_its_answer () =
  with_routes [ "quiz-1"; "quiz-2" ] (fun ~config:_ ~store ~fx:_ ~call ~worker:_ ->
    check bool "withdrawn" true
      (Asks.withdraw store ~declaration_id:"quiz" ~ask_id:"quiz-1" ~reason:"session ended" ~now:2.0 = Ok Asks.Withdrawn);
    let status, body = call ~body:(answer_body ~ask_id:"quiz-1" "a") "/api/v1/lane-addons/ask-answer" in
    check int "refused" 409 status;
    check string "says it was withdrawn" "withdrawn" (text "state" body);
    check (list string) "the open one stays listed" [ "quiz-2" ] (row_ids (snd (call "/api/v1/lane-addons/asks"))))

let queued ~config keeper_name =
  match Masc.Keeper_owner_registry.list_queued_operations ~base_path:config.Masc.Workspace.base_path
          ~keeper_name ~after_sequence:None ~limit:10 with
  | Ok operations -> operations
  | Error error -> fail (Masc.Keeper_owner_registry.command_error_to_string error)

(* What a turn may do without asking depends on whose words it begins with. *)
let test_the_answer_reaches_the_keeper_as_the_persons_message () =
  with_routes ~keepers:[ "alpha" ] [] (fun ~config ~store ~fx ~call ~worker:_ ->
    let asked_for = keeper ~called:true "alpha" in
    List.iter (fun id -> check bool ("asked " ^ id) true (Asks.record store (ask ~asked_for id) = Ok Asks.Recorded))
      [ "quiz-1"; "quiz-2" ];
    check (list string) "the list names the Keeper before the answer" [ "alpha"; "alpha" ]
      (rows (snd (call "/api/v1/lane-addons/asks")) |> List.map (fun row -> text "name" (member "keeper" row)));
    let post ~ask_id = call ~body:(answer_body ~ask_id "a") "/api/v1/lane-addons/ask-answer" in
    let status, body = post ~ask_id:"quiz-1" in
    check int "recorded" 200 status;
    check bool "and told" true
      (Yojson.Safe.equal (member "told" body) (`Assoc [ "keeper", `String "alpha"; "delivered", `Bool true ]));
    (match queued ~config "alpha" with
     | [ { Keeper_chat_operation.source; input = Some input; _ } ] ->
         let source = require (Masc.Keeper_chat_operation_payload.source_of_json source) in
         check bool "from the person who answered" true
           (Option.equal Authz_types.User_id.equal (Masc.Keeper_chat_operation_payload.dashboard_writer source)
              (Some fx.Masc_test_rbac_fixture.admin_user_id));
         let input = require (Masc.Keeper_chat_operation_payload.input_of_json input) in
         check bool "with what they chose" true (String_util.contains_substring input.message "Facts")
     | [] | _ :: _ -> fail "one message must wait for the Keeper");
    check int "a second answer is refused" 409 (fst (post ~ask_id:"quiz-1"));
    check bool "withdrawn" true
      (Asks.withdraw store ~declaration_id:"quiz" ~ask_id:"quiz-2" ~reason:"no longer needed" ~now:2.0 = Ok Asks.Withdrawn);
    check int "so is an answer to a withdrawn question" 409 (fst (post ~ask_id:"quiz-2"));
    check int "neither sends a message" 1 (List.length (queued ~config "alpha")))

let test_an_answer_that_cannot_reach_the_keeper_is_kept () =
  with_routes ~keepers:[ "alpha" ] [] (fun ~config ~store ~fx ~call ~worker:_ ->
    Masc_test_rbac_fixture.create_person_keeper fx ~owner:fx.Masc_test_rbac_fixture.worker_user_id
      ~keeper_id:"workers-own" ~engine_name:"workers-keeper";
    List.iter (fun (id, asked_for) ->
        check bool ("asked " ^ id) true (Asks.record store (ask ~asked_for id) = Ok Asks.Recorded);
        let status, body = call ~body:(answer_body ~ask_id:id "a") "/api/v1/lane-addons/ask-answer" in
        check int (id ^ ": recorded") 200 status;
        check bool (id ^ ": not delivered") true (member "delivered" (member "told" body) = `Bool false);
        check bool (id ^ ": with the reason") false (String.equal "" (text "detail" (member "told" body))))
      [ "a-keeper-that-did-not-call", keeper ~called:false "alpha"
      ; "a-keeper-that-is-gone", keeper ~called:true "beta"
      ; "another-persons-keeper", keeper ~called:true "workers-keeper" ];
    check (list string) "every question is answered" [] (row_ids (snd (call "/api/v1/lane-addons/asks")));
    check int "and no message was sent" 0 (List.length (queued ~config "alpha")))

(* docs/guides/lane-declaration-editor.md: the edit route
   answers a declaration text with one binding.sources or binding.records
   entry changed. It is
   given the text and reads no file; the declaration file this writes is there
   to see that the route leaves it alone. *)
let test_the_declaration_edit_answers_a_text () =
  with_routes [] (fun ~config ~store:_ ~fx:_ ~call ~worker ->
    let post ?headers body = call ?headers ~body "/api/v1/lane-addons/declaration/edit" in
    let declaration =
      "id = \"consumer\"\nrun_id = \"world\"\nmanifest_path = \"package/lane.toml\"\n\n[binding]\n# inputs\nsources = []\n" in
    (* The same text stands as a declaration file, to see that the route leaves it and its directory alone. *)
    let directory = Masc.Lane_addon_declaration_files.configuration_directory config in
    let rec make_directory path =
      if not (Sys.file_exists path) then (make_directory (Filename.dirname path); Unix.mkdir path 0o700) in
    make_directory directory;
    let file = Filename.concat directory "consumer.toml" in
    let lookup = "/api/v1/lane-addons/declaration?file_name=consumer.toml" in
    let absent, refusal = call lookup in
    check int "an unpublished name has an HTTP absence result" 404 absent;
    check string "absence is a declaration error" "not_found" (text "code" refusal);
    check int "a worker cannot inspect a missing name" 403 (fst (call ~headers:worker lookup));
    Out_channel.with_open_bin file (fun channel -> output_string channel declaration);
    let found, document = call lookup in
    check int "a file waiting for its package is visible by name" 200 found;
    check string "the server resolved the direct path" file (text "source_path" document);
    check string "the operator can compare the exact bytes" declaration (text "source_text" document);
    check int "a worker cannot inspect an existing name" 403 (fst (call ~headers:worker lookup));
    check int "ambiguous HTTP query refused" 400 (fst (call (lookup ^ "&file_name=consumer.toml")));
    let request source_text kind fields =
      `Assoc [ "source_text", `String source_text
             ; "change", `Assoc ([ "kind", `String kind; "source_id", `String "first" ] @ fields) ] in
    let lane_output =
      [ "fields", `Assoc [ "kind", `String "lane_output"; "installation_id", `String "producer"
                         ; "selection", `String "latest_completed" ] ] in
    let contains needle haystack =
      match Str.search_forward (Str.regexp_string needle) haystack 0 with
      | _ -> true
      | exception Not_found -> false in
    check int "anonymous may not edit" 401 (fst (post ~headers:[] (request declaration "add_source" lane_output)));
    check int "a worker token may not edit" 403 (fst (post ~headers:worker (request declaration "add_source" lane_output)));
    let status, body = post (request declaration "add_source" lane_output) in
    check int "the edited text is answered" 200 status;
    let added = text "source_text" body in
    check bool "the entry is written as a table" true
      (contains "[[binding.sources]]\nsource_id = \"first\"\n" added);
    check bool "the comment above the key it replaced stays" true (contains "# inputs\n" added);
    let status, body = post (request added "add_source" lane_output) in
    check int "an id the text holds is not added again" 409 status;
    check string "and says so" "source_exists" (text "code" body);
    let status, body = post (request declaration "replace_source" lane_output) in
    check int "an id the text does not hold is not replaced" 404 status;
    check string "and says so" "no_such_source" (text "code" body);
    let status, body = post (request added "remove_source" []) in
    check int "the entry is taken out again" 200 status;
    check bool "and the entry is gone" false (contains "[[binding.sources]]" (text "source_text" body));
    let status, body = post (request "id = \"consumer\"\nbinding.sources = []\n" "add_source" lane_output) in
    check int "a spelling that is not edited" 422 status;
    check string "is named as such" "uneditable_form" (text "code" body);
    let status, body = post (request declaration "put_source" lane_output) in
    check int "an unknown change" 400 status;
    check string "is an invalid request" "invalid_request" (text "code" body);
    let board =
      [ "fields", `Assoc [ "kind", `String "board"; "visibilities", `List [ `String "public" ] ] ] in
    let status, body = post (request declaration "add_record" board) in
    check int "a grant is answered" 200 status;
    let granted = text "source_text" body in
    check bool "the grant is written as a table, its array on one line" true
      (contains "[[binding.records]]\nsource_id = \"first\"\nkind = \"board\"\nvisibilities = [\"public\"]\n" granted);
    let status, body = post (request granted "add_record" board) in
    check int "a grant id the text holds is not added again" 409 status;
    check string "and says so" "record_exists" (text "code" body);
    let status, body = post (request declaration "replace_record" board) in
    check int "a grant id the text does not hold is not replaced" 404 status;
    check string "and says so" "no_such_record" (text "code" body);
    let status, body = post (request granted "remove_record" []) in
    check int "the grant is taken out again" 200 status;
    check bool "and the grant is gone" false (contains "[[binding.records]]" (text "source_text" body));
    check bool "emptied records is written on one line" true
      (contains "records = []\n" (text "source_text" body));
    let root_request source_text change =
      `Assoc [ "source_text", `String source_text; "change", `Assoc change ] in
    let status, body = post (root_request declaration [ "kind", `String "set_enabled"; "enabled", `Bool true ]) in
    check int "absent enabled set to true is a no-op" 200 status;
    check string "and leaves the declaration bytes alone" declaration (text "source_text" body);
    let status, body = post (root_request declaration [ "kind", `String "set_enabled"; "enabled", `Bool false ]) in
    check int "absent enabled set to false inserts the key" 200 status;
    let disabled = text "source_text" body in
    check bool "enabled = false is written" true (contains "enabled = false\n" disabled);
    let status, body = post (root_request disabled [ "kind", `String "set_enabled"; "enabled", `Bool true ]) in
    check int "present enabled is flipped back to true" 200 status;
    check bool "enabled = true is written" true (contains "enabled = true\n" (text "source_text" body));
    let status, body = post (root_request "id = \"consumer\"\nenabled = \"yes\"\nrun_id = \"world\"\n"
      [ "kind", `String "set_enabled"; "enabled", `Bool false ]) in
    check int "non-boolean enabled is uneditable" 422 status;
    check string "and carries uneditable_form" "uneditable_form" (text "code" body);
    let status, body = post (root_request declaration [ "kind", `String "set_enabled"; "enabled", `String "false" ]) in
    check int "non-boolean request enabled is rejected" 400 status;
    check string "as invalid_request" "invalid_request" (text "code" body);
    let status, body = post (root_request declaration [ "kind", `String "set_run_id"; "run_id", `String "next" ]) in
    check int "run_id is replaced in place" 200 status;
    check bool "run_id = \"next\" is written" true (contains "run_id = \"next\"\n" (text "source_text" body));
    let status, body = post (root_request declaration [ "kind", `String "set_run_id"; "run_id", `String "   " ]) in
    check int "blank run_id is rejected" 400 status;
    check string "as invalid_request" "invalid_request" (text "code" body);
    let status, body = post (root_request "id = \"consumer\"\n" [ "kind", `String "set_run_id"; "run_id", `String "next" ]) in
    check int "missing run_id is uneditable" 422 status;
    check string "and carries uneditable_form" "uneditable_form" (text "code" body);
    check string "the declaration file is as it was" declaration (In_channel.with_open_bin file In_channel.input_all);
    check (list string) "and nothing else was written beside it" [ "consumer.toml" ] (Array.to_list (Sys.readdir directory)))

let write_file path content =
  Out_channel.with_open_bin path (fun channel -> output_string channel content)

(* Two installations that are switched off. Everybody reads [shared-http]. The
   record grant of [granted-http] makes it the operator's alone. *)
let declare_shared_and_granted config ~granted_path =
  let base = config.Masc.Workspace.base_path in
  let manifest_path = Filename.concat base "package.toml" in
  write_file manifest_path
    {|id = "http-scope-pkg"
revision = "1"
title = "HTTP Scope Fixture"
contributions = ["observe"]
image = "fixture/image"
command = ["fixture"]
[resources]
cpus = 0.5
memory_bytes = 67108864
pids = 16
max_reply_bytes = 4096
|};
  let directory = Masc.Lane_addon_declaration_files.configuration_directory config in
  Fs_compat.mkdir_p directory;
  write_file (Filename.concat directory "shared.toml")
    (Printf.sprintf
       {|id = "shared-http"
enabled = false
run_id = "http-world"
manifest_path = %S
[binding]
secret_token = "http-secret"
[[binding.sources]]
source_id = "snap"
kind = "snapshot_file"
path = %S
|} manifest_path (Filename.concat base "private-snap.json"));
  write_file (Filename.concat directory "granted.toml")
    (Printf.sprintf
       {|id = "granted-http"
enabled = false
operator_authority = true
run_id = "http-world"
manifest_path = %S
[binding]
sources = []
[[binding.records]]
source_id = "repo"
kind = "repository"
repository_id = "private-repo"
paths = [%S]
|} manifest_path granted_path);
  require (Masc.Lane_addon_configuration_pass.reconcile_configuration ~config ~directory)

(* An installation that is switched off. Its webhook connection is [keeper]'s,
   so the readers of [keeper] read it. *)
let declare_for_a_keeper config ~id ~keeper =
  let manifest_path = Filename.concat config.Masc.Workspace.base_path "acting-package.toml" in
  write_file manifest_path
    {|id = "http-keeper-pkg"
revision = "1"
title = "HTTP Keeper Fixture"
contributions = ["observe", "act"]
image = "fixture/image"
command = ["fixture"]
[world.actions]
tool = "lane_act"
[resources]
cpus = 0.5
memory_bytes = 67108864
pids = 16
max_reply_bytes = 4096
|};
  let directory = Masc.Lane_addon_declaration_files.configuration_directory config in
  Fs_compat.mkdir_p directory;
  write_file (Filename.concat directory (id ^ ".toml"))
    (Printf.sprintf
       {|id = %S
enabled = false
run_id = "http-world"
manifest_path = %S
[binding]
sources = []
[[webhooks]]
id = "send"
protocol = "masc_v1"
direction = "outbound"
action_id = "lane_act"
destination = "https://receiver.example.test/events"
secret_name = "signing"
identity = { kind = "keeper", keeper = %S }
|} id manifest_path keeper)

let test_a_member_lists_the_questions_of_what_they_may_read () =
  with_routes [] (fun ~config ~store ~fx ~call ~worker ->
    let own_keeper = "kp-" ^ String.make 32 'a' in
    Masc_test_rbac_fixture.create_person_keeper fx ~owner:fx.worker_user_id ~keeper_id:"own"
      ~engine_name:own_keeper;
    Masc_test_rbac_fixture.register_operator_keeper fx "planner";
    declare_for_a_keeper config ~id:"own-http" ~keeper:own_keeper;
    declare_for_a_keeper config ~id:"planner-http" ~keeper:"planner";
    declare_shared_and_granted config ~granted_path:"lib/private/";
    let shared = "The harbour bell rings at seven" in
    let own = "The rower keeps two dry oars" in
    let planner = "The pilot reads the third chart" in
    let granted = "The ferryman counts nine lanterns" in
    let removed = "The lighthouse stands on a moved rock" in
    List.iter (fun (declaration_id, context, visibility) ->
      let ask = require (Asks.ask ~ask_id:"session-1" ~declaration_id ~title:"HTTP Scope Fixture" ~questions
                           ~context ~visibility ~asked_at:1.0 ()) in
      check bool ("asked by " ^ declaration_id) true (Asks.record store ask = Ok Asks.Recorded))
      Masc.Lane_addon_visibility.[ "shared-http", shared, Shared; "own-http", own, Keeper_only own_keeper
      ; "planner-http", planner, Keeper_only "planner"; "granted-http", granted, Operator_only
      ; "removed-http", removed, Shared ];
    let listed ?headers () = call ?headers "/api/v1/lane-addons/asks" in
    let holds (_, body) =
      List.map (String_util.contains_substring (Yojson.Safe.to_string body))
        [ shared; own; planner; granted; removed ] in
    check (list bool) "the operator lists them all" [ true; true; true; true; true ] (holds (listed ()));
    let status, body = listed ~headers:worker () in
    check int "a member may list" 200 status;
    check (list bool) "what is everyone's and their own Keeper's, and nothing else"
      [ true; true; false; false; false ] (holds (status, body));
    (* The error of a damaged log quotes the broken line. *)
    let read path = In_channel.with_open_bin path In_channel.input_all in
    let logs = Filename.concat (Masc.Lane_addon_store.root store) Asks.dirname in
    let hidden = Sys.readdir logs |> Array.to_list |> List.map (Filename.concat logs)
      |> List.find (fun path -> String_util.contains_substring (read path) granted) in
    write_file hidden (Printf.sprintf "{ %s }\n%s" granted (read hidden));
    check int "the operator learns that a log is damaged" 500 (fst (listed ()));
    let after_status, after_body = listed ~headers:worker () in
    check int "a member still lists" 200 after_status;
    check string "what they listed before" (Yojson.Safe.to_string body) (Yojson.Safe.to_string after_body))

let test_replacing_an_installation_respects_both_question_audiences () =
  with_routes [] (fun ~config ~store ~fx:_ ~call ~worker ->
    declare_shared_and_granted config ~granted_path:"lib/private/";
    let directory = Masc.Lane_addon_declaration_files.configuration_directory config in
    let source = Filename.concat directory "shared.toml" in
    let declaration = In_channel.with_open_bin source In_channel.input_all in
    let record id visibility =
      check bool "record question" true
        (Asks.record store (ask ~declaration_id:"shared-http" ~visibility id) = Ok Asks.Recorded) in
    record "previous-quiz" Masc.Lane_addon_visibility.Operator_only;
    record "shared-question" Masc.Lane_addon_visibility.Shared;
    let listed ?headers () =
      let status, response = call ?headers "/api/v1/lane-addons/asks" in
      check int "listed" 200 status;
      row_ids response in
    check (list string) "the operator sees both questions" ["previous-quiz"; "shared-question"] (listed ());
    check (list string) "the public replacement keeps previous questions private"
      ["shared-question"] (listed ~headers:worker ());
    write_file source ("operator_authority = true\n" ^ declaration ^ {|[[binding.records]]
source_id = "repo"
kind = "repository"
repository_id = "private-repo"
paths = ["lib/private/"]
|});
    ignore (require (Masc.Lane_addon_configuration_pass.reconcile_configuration ~config ~directory));
    check (list string) "a new record grant restricts the existing shared question" []
      (listed ~headers:worker ());
    check (list string) "the operator retains the complete history"
      ["previous-quiz"; "shared-question"] (listed ()))

let test_lane_addons_inspect_projects_binding_by_role () =
  with_routes [] (fun ~config ~store:_ ~fx:_ ~call ~worker ->
    let granted_path = "the-ferryman-counts-nine-lanterns/" in
    declare_shared_and_granted config ~granted_path;
    let decl_of body =
      let declarations = member "configuration" body |> member "declarations" |> Yojson.Safe.Util.to_list in
      match List.filter (fun declaration -> String.equal (text "id" declaration) "shared-http") declarations with
      | [ d ] -> d
      | other -> failf "expected shared-http once, got %d" (List.length other) in
    let status, admin_body = call "/api/v1/lane-addons" in
    check int "admin inspect ok" 200 status;
    let admin_decl = decl_of admin_body in
    check string "admin sees title" "HTTP Scope Fixture" (text "title" admin_decl);
    check string "admin sees run_id" "http-world" (text "run_id" admin_decl);
    check string "admin sees package id" "http-scope-pkg" (text "id" (member "package" admin_decl));
    check string "admin sees full binding secret" "http-secret" (text "secret_token" (member "binding" admin_decl));
    let status, worker_body = call ~headers:worker "/api/v1/lane-addons" in
    check int "worker inspect ok" 200 status;
    let worker_decl = decl_of worker_body in
    check string "worker sees title" "HTTP Scope Fixture" (text "title" worker_decl);
    check string "worker sees run_id" "http-world" (text "run_id" worker_decl);
    check string "worker sees package id" "http-scope-pkg" (text "id" (member "package" worker_decl));
    check bool "worker sees shared visibility" true
      (Yojson.Safe.equal (`Assoc [ "kind", `String "shared" ]) (member "visibility" worker_decl));
    let expected_binding =
      `Assoc [ "sources", `List [ `Assoc [ "source_id", `String "snap"; "kind", `String "snapshot_file" ] ] ] in
    check string "worker receives projected wiring-only binding"
      (Yojson.Safe.to_string (Yojson.Safe.sort expected_binding))
      (Yojson.Safe.to_string (Yojson.Safe.sort (member "binding" worker_decl)));
    let names_the_grant body = String_util.contains_substring (Yojson.Safe.to_string body) granted_path in
    check bool "admin sees the declaration with a record grant" true (names_the_grant admin_body);
    check bool "worker does not" false (names_the_grant worker_body))

let () =
  run "Lane_addon_ask_routes"
    [ "routes",
      [ test_case "the list shows open questions in the Keeper form" `Quick
          test_the_list_shows_open_questions_in_the_keeper_form
      ; test_case "operator open book is immutable and private" `Quick test_open_book_uses_the_recorded_ask
      ; test_case "scoped reads check the operator, query and workspace" `Quick test_scoped_status_is_private_and_closed
      ; test_case "a scoped status omits the private bodies" `Quick test_scoped_status_never_returns_the_question_or_answer
      ; test_case "a scoped read skips other logs" `Quick test_a_scoped_lookup_reads_only_its_own_log
      ; test_case "the operator answers once" `Quick test_the_operator_answers_once
      ; test_case "a withdrawn question refuses its answer" `Quick test_a_withdrawn_question_refuses_its_answer
      ; test_case "the answer reaches the Keeper as the person's message" `Quick
          test_the_answer_reaches_the_keeper_as_the_persons_message
      ; test_case "an answer that cannot reach the Keeper is kept" `Quick
          test_an_answer_that_cannot_reach_the_keeper_is_kept
      ; test_case "the declaration edit answers a text" `Quick test_the_declaration_edit_answers_a_text
      ; test_case "a member lists the questions of what they may read" `Quick
          test_a_member_lists_the_questions_of_what_they_may_read
      ; test_case "a replacement must still respect the original and current audiences" `Quick
          test_replacing_an_installation_respects_both_question_audiences
      ; test_case "GET /api/v1/lane-addons projects declaration binding by role" `Quick
          test_lane_addons_inspect_projects_binding_by_role ] ]
