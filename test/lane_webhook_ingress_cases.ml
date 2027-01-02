open Alcotest
open Masc
module Store = Lane_webhook_ingress_store
module H = Http_server_eio
module Config = Lane_webhook_config

let ok show = function Ok value -> value | Error error -> fail (show error)
let write path bytes =
  Fs_compat.mkdir_p (Filename.dirname path);
  Out_channel.with_open_bin path (fun ch -> output_string ch bytes)

let request_fields headers =
  let headers =
    if List.exists (fun (k,_) -> String.lowercase_ascii k = "content-type") headers
    then headers else ("Content-Type", "application/json") :: headers in
  headers |> List.map (fun (key,value) -> key ^ ": " ^ value ^ "\r\n") |> String.concat ""

(* Parse the real HTTP/1 wire and dispatch through the same self-authenticated
   route used by the production H1/H2 router; no listening socket is opened. *)
let request ~router ~meth ~path ~headers ~body =
  let authority = Server_request_authority.of_host_port ~host:"localhost" ~port:8935
    |> ok (fun `Malformed -> "invalid test authority") in
  Server_request_authority.with_current authority (fun () ->
    let response = Buffer.create 512 in
    let connection = Httpun.Server_connection.create (fun reqd ->
      H.Router.dispatch router (Httpun.Reqd.request reqd) (Http_reqd.of_httpun reqd)) in
    let fields = request_fields headers in
    let wire = Printf.sprintf "%s %s HTTP/1.1\r\nHost: localhost:8935\r\nConnection: close\r\n%sContent-Length: %d\r\n\r\n%s"
      meth path fields (String.length body) body in
    let input = Bigstringaf.of_string ~off:0 ~len:(String.length wire) wire in
    ignore (Httpun.Server_connection.read_eof connection input ~off:0 ~len:(Bigstringaf.length input));
    let rec drain () = match Httpun.Server_connection.next_write_operation connection with
      | `Write iovecs ->
          let count = List.fold_left (fun n (iov:Bigstringaf.t Httpun.IOVec.t) ->
            Buffer.add_string response (Bigstringaf.substring iov.buffer ~off:iov.off ~len:iov.len); n+iov.len) 0 iovecs in
          Httpun.Server_connection.report_write_result connection (`Ok count); drain ()
      | `Yield when Buffer.length response=0 ->
          let received,resolve = Eio.Promise.create () in
          Httpun.Server_connection.yield_writer connection (fun () -> Eio.Promise.resolve resolve ());
          Eio.Promise.await received; drain ()
      | `Yield | `Close _ -> () in
    drain ();
    let raw = Buffer.contents response in
    let status = int_of_string (List.nth (String.split_on_char ' ' raw) 1) in
    let start = Str.search_forward (Str.regexp_string "\r\n\r\n") raw 0 + 4 in
    status,String.sub raw start (String.length raw-start))

let with_transport ~protocol ~clock ~router use =
  match protocol with
  | Config.Masc_v1 -> use (request ~router)
  | Standard_v1 | Github_v1 | Stripe_v1 | Slack_v1 | Discord_v1 | Linear_v1 | Vercel_v1 | Cloudevents_v1 | Cloudevents_hmac_v1 | Hmac_sha256_v1 | Bearer_v1 ->
      Eio.Switch.run (fun sw ->
        let net = Eio_context.get_net_opt () |> Option.get in
        let host = "127.0.0.1" in
        let listener = Eio.Net.listen ~sw ~reuse_addr:true ~backlog:1 net (`Tcp (Eio.Net.Ipaddr.V4.loopback,0)) in
        let addr = Eio.Net.listening_addr listener in
        let port = match addr with `Tcp (_,port) -> port | `Unix _ -> fail "expected a loopback TCP listener" in
        let trust_policy = Server_request_authority.make_trust_policy ~bind_host:host ~bind_port:port
            ~https_port:None ~explicit_base_url:None |> ok Server_request_authority.trust_policy_error_to_string in
        Eio.Fiber.fork_daemon ~sw (fun () ->
          Server_bootstrap_http.serve ~sw ~clock ~socket:listener ~addr_label:"webhook ingress fixture"
            ~request_handler:(Server_http_ingress.http1_handler ~trust_policy router);
          `Stop_daemon);
        let send ~meth ~path ~headers ~body = Eio.Switch.run (fun client ->
          let flow = Eio.Net.connect ~sw:client net addr in
          let fields = request_fields headers in
          Eio.Flow.copy_string (Printf.sprintf
            "%s %s HTTP/1.1\r\nHost: %s:%d\r\nConnection: close\r\n%sContent-Length: %d\r\n\r\n%s"
            meth path host port fields (String.length body) body) flow;
          let reader = Eio.Buf_read.of_flow ~max_size:(H.Request.max_body_bytes ()) flow in
          let status = int_of_string (List.nth (String.split_on_char ' ' (Eio.Buf_read.line reader)) 1) in
          let rec read_headers size = match Eio.Buf_read.line reader with
            | "" -> (match size with Some n -> n | None -> fail "webhook response lacks a content length")
            | field ->
                let size = match String.index_opt field ':' with
                  | Some colon when String.lowercase_ascii (String.sub field 0 colon)="content-length" ->
                      int_of_string_opt (String.trim (String.sub field (colon+1) (String.length field-colon-1)))
                  | Some _ | None -> size in
                read_headers size in
          let length = read_headers None in
          status, Eio.Buf_read.take length reader) in
        use send)

let wire ?(github_event="release") protocol ~key ~delivery_id ~body ~timestamp =
  match protocol with
  | Config.Masc_v1 -> ["X-MASC-Signature","sha256=" ^ Digestif.SHA256.(to_hex (hmac_string ~key body))]
  | Standard_v1 ->
      let time = string_of_int timestamp in
      let signed = String.concat "." [delivery_id;time;body] in
      let signature = Digestif.SHA256.(to_raw_string (hmac_string ~key signed)) |> Base64.encode_string in
      ["webhook-id",delivery_id;"webhook-timestamp",time;"webhook-signature","v1," ^ signature]
  | Github_v1 ->
      ["X-GitHub-Delivery",delivery_id;"X-GitHub-Event",github_event;
       "X-Hub-Signature-256","sha256=" ^ Digestif.SHA256.(to_hex (hmac_string ~key body))]
  | Stripe_v1 ->
      let time = string_of_int timestamp in
      let sig_hex = Digestif.SHA256.(to_hex (hmac_string ~key (time ^ "." ^ body))) in
      ["Stripe-Signature","t=" ^ time ^ ",v1=" ^ sig_hex]
  | Slack_v1 ->
      let time = string_of_int timestamp in
      let sig_hex = Digestif.SHA256.(to_hex (hmac_string ~key ("v0:" ^ time ^ ":" ^ body))) in
      ["X-Slack-Request-Timestamp",time;"X-Slack-Signature","v0=" ^ sig_hex]
  | Linear_v1 ->
      ["Linear-Delivery",delivery_id;
       "Linear-Signature",Digestif.SHA256.(to_hex (hmac_string ~key body))]
  | Cloudevents_v1 ->
      ["Content-Type","application/cloudevents+json";"Authorization","Bearer " ^ key]
  | Cloudevents_hmac_v1 ->
      ["Content-Type","application/cloudevents+json";
       "X-Signature-256","sha256=" ^ Digestif.SHA256.(to_hex (hmac_string ~key body))]
  | Vercel_v1 ->
      ["X-Vercel-Signature",Digestif.SHA1.(to_hex (hmac_string ~key body))]
  | Hmac_sha256_v1 ->
      ["X-Delivery-Id",delivery_id;
       "X-Signature-256","sha256=" ^ Digestif.SHA256.(to_hex (hmac_string ~key body))]
  | Bearer_v1 ->
      ["Idempotency-Key",delivery_id;"Authorization","Bearer " ^ key]
  | Discord_v1 -> fail "discord_v1 is outbound-only"

let body_for protocol id payload =
  match protocol with
  | Config.Masc_v1 -> Printf.sprintf "{ \"delivery_id\" : %S, \"payload\" : %s }" id payload
  | Standard_v1 | Github_v1 | Stripe_v1 | Slack_v1 | Discord_v1 | Linear_v1 | Vercel_v1 | Cloudevents_v1 | Cloudevents_hmac_v1 | Hmac_sha256_v1 | Bearer_v1 -> payload

let with_inbox_db config f =
  let module Db = Masc_sqlite3.Sqlite3 in
  let db = Db.db_open ~mode:`NO_CREATE (Store.database_path config) in
  Fun.protect ~finally:(fun () -> ignore (Db.db_close db : bool)) (fun () ->
    Sqlite_file.configure_lock_wait db |> ok Fun.id;
    f db)

let inbox_sql config sql =
  let module Db = Masc_sqlite3.Sqlite3 in
  with_inbox_db config (fun db ->
    let rc = Db.exec db sql in
    if not (Db.Rc.is_success rc) then fail (Db.errmsg db))

let check_slack ~config ~send ~url ~key ~now ~admin ~await ~queued =
  let open Yojson.Safe.Util in
  let call ?(timestamp=now) ?(headers=[]) ?signed body =
    let signature = wire Config.Slack_v1 ~key ~delivery_id:"unused"
      ~body:(Option.value signed ~default:body) ~timestamp in
    send ~meth:"POST" ~path:url ~headers:(signature @ headers) ~body in
  let content = ["Content-Type", "application/x-www-form-urlencoded; charset=UTF-8"] in
  let status, reply = call {|{"type":"url_verification","challenge":"challenge-value"}|} in
  check int "Events API verification" 200 status;
  check string "challenge is still echoed" "challenge-value" (Yojson.Safe.from_string reply |> member "challenge" |> to_string);
  let probe = "ssl_check=1&token=private" in
  check int "SSL check requires a valid signature" 401 (fst (call ~headers:content ~signed:"ssl_check=1" probe));
  check int "stale SSL check" 401 (fst (call ~timestamp:(now-600) ~headers:content probe));
  check int "SSL check requires form media" 400 (fst (call probe));
  List.iter (fun candidate ->
    let status, reply = call ~headers:content candidate in
    check int "signed SSL check" 200 status;
    check string "empty SSL confirmation" "" reply)
    [probe; "token=private&ssl_check=1"];
  check bool "confirmation never creates a source" false (Sys.file_exists (Store.database_path config));
  let slash = "token=private&command=%2Fstatus&text=a%2Bb+%26+c%2Cd&team_id=T1&channel_id=C1&user_id=U1&trigger_id=temp&response_url=private" in
  check int "forms require the declared media type" 400 (fst (call slash));
  check int "MAC covers exact form encoding" 401 (fst (call ~headers:content ~signed:slash (slash ^ "&x=a")));
  List.iter (fun body ->
    check int "reject ambiguous form" 400 (fst (call ~headers:content body)))
    [probe ^ "&command=%2Fx"; probe ^ "&ssl_check=1"; "ssl_check=0"; slash ^ "&%63ommand=%2Fother"; slash ^ "&payload=%7B%7D"; "command=%2Fx&text=%FF";
     "command=%2Fx&text=%2"; "payload=%7B%22type%22%3A%22url_verification%22%7D"];
  let receive ?timestamp body =
    let status, reply = call ?timestamp ~headers:content body in
    check int "HTTP 200 after retention" 200 status;
    check string "no message posted back" "" reply in
  receive slash;
  receive ~timestamp:(now+1) slash;
  await (fun () -> queued () <> []);
  let original = match queued () with
    | [id,_,_] -> id
    | _ -> fail "one command expected" in
  let payload id =
    let path = "/api/v1/lane-webhook-receipts/" ^ id in
    let read suffix = send ~meth:"GET" ~path:(path ^ suffix) ~headers:admin ~body:"" in
    check int "raw Slack callback credentials stay private" 404 (fst (read "/body"));
    let status, data = read "" in
    check int "the operator can read safe fields" 200 status;
    let result = Yojson.Safe.from_string data |> member "payload" in
    List.iter (fun name -> check bool name true (member name result = `Null))
      ["token"; "response_url"; "trigger_id"; "message"; "state"; "bot_access_token"];
    result in
  let command = payload original in
  check string "decoded form text" "a+b & c,d" (member "text" command |> to_string);
  check string "explicit team" "T1" (member "team_id" command |> to_string);
  let action = {|{"type":"block_actions","team":null,"user":{"id":"U1","team_id":"OTHER"},"channel":{"id":"C2"},"response_url":"private","bot_access_token":"private","message":{"text":"other"},"actions":[{"type":"button","action_id":"show","block_id":"buttons","action_ts":"1700000000.123","value":"details"},{"action_id":"deselect","selected_option":null},{"action_id":"empty","selected_options":[]},{"action_id":"malformed","selected_options":[{}]}]}|} in
  receive ("payload=" ^ Uri.pct_encode action);
  await (fun () -> List.length (queued ()) >= 2);
  let ids = List.map (fun (id,_,_) -> id) (queued ()) in
  check int "no extra rows for verification, invalid forms or retry" 2 (List.length ids);
  let click = payload (List.find (fun id -> id <> original) ids) in
  check bool "no workspace inferred from the user" true (member "team" click = `Null);
  check string "channel identity" "C2" (click |> member "channel" |> member "id" |> to_string);
  let actions = member "actions" click in
  check string "button identity" "show" (actions |> index 0 |> member "action_id" |> to_string);
  let selection i key = List.assoc_opt key (actions |> index i |> to_assoc) in
  check bool "explicit null is a deselection" true (selection 1 "selected_option" = Some `Null);
  check bool "empty list is a deselection" true (selection 2 "selected_options" = Some (`List []));
  check bool "invalid list is not a deselection" true (selection 3 "selected_options" = None);
  (* A form without a trigger or action time names no delivery. The same
     signed bytes under one timestamp arrive twice and are two events, and
     both reach the Keeper. The activity row is written before the reply. *)
  let inbound_events () =
    let status, body = send ~meth:"GET" ~path:"/api/v1/external-activity" ~headers:admin ~body:"" in
    check int "admin reads inbound activity" 200 status;
    Yojson.Safe.from_string body |> member "entries" |> to_list
    |> List.filter (fun row -> member "kind" row = `String "webhook_in") |> List.length in
  let before = inbound_events () in
  let untimed = "command=%2Fstatus&text=again&team_id=T1&channel_id=C1&user_id=U1" in
  receive untimed;
  receive untimed;
  check int "each arrival of an unnamed form is its own event" (before + 2) (inbound_events ());
  await (fun () -> List.length (queued ()) >= 4);
  check int "each unnamed arrival reaches the Keeper" 4 (List.length (queued ()))

let check_answer_scope ~base_path ~workspace ~mine ~worker ~admin ~pat ~target ~stranger =
  let open Keeper_ask in
  let option = choice ~choice_id:"c1" ~label:"Choice" () |> ok invalid_choice_to_string in
  let make_question label =
    question ~question_id:label ~header:label ~prompt:"Choose"
      ~choices:[option] ~mode:Single ~free_text:(Free_text_allowed { hint = None })
    |> ok invalid_question_to_string in
  let continuation = Keeper_continuation_channel.dashboard ~thread_id:"thread-timeline" |> ok Fun.id in
  let record keeper_name ask_id =
    let prompt = ask ~ask_id ~keeper_name ~asked_at:100.
        ~questions:(List.map make_question ["first"; "second"; "third"]) ~continuation ()
      |> ok invalid_ask_to_string in
    Keeper_ask_store.record_ask ~base_path prompt |> ok Fun.id in
  let ask_id = "timeline-answer" in
  let request keeper = "/answer?keeper=" ^ keeper ^ "&ask=" ^ ask_id in
  check int "missing question" 404 (fst (mine (request target) worker));
  record target ask_id;
  check int "no open answer" 404 (fst (mine (request target) worker));
  let withdrawn = "timeline-withdrawn" in
  record target withdrawn;
  Keeper_ask_store.withdraw ~base_path ~keeper_name:target ~ask_id:withdrawn ~reason:"superseded" ~now:105.
  |> ok Keeper_ask_store.withdraw_failure_to_string;
  check int "no withdrawn answer" 404
    (fst (mine ("/answer?ask=" ^ withdrawn ^ "&keeper=" ^ target) worker));
  let responder = { surface = Surface_ref.Dashboard { session_id = Some "not-exposed" };
                    actor_id = Some "private-actor"; display_name = Some "private-name" } in
  let submissions = ["first", Chose {choice_ids=["c1"]}; "second", Wrote "not-exposed"; "third", Skipped] in
  let respond keeper_name =
    Keeper_ask_store.answer ~admit:(fun _ -> Ok ()) ~base_path
      ~keeper_name ~ask_id ~submissions ~responder ~now:110.
    |> ok Keeper_ask_store.answer_failure_to_string |> ignore in
  respond target;
  (* Identical ask IDs on two Keepers must not share an authorization decision. *)
  record stranger ask_id;
  respond stranger;
  check int "member cannot read workspace answers" 403 (fst (workspace (request target) worker));
  check int "no cross-owner ask on workspace page" 403 (fst (workspace (request target) admin));
  check int "admin reads operator answers" 200 (fst (workspace (request stranger) admin));
  check int "no operator ask on personal page" 403 (fst (mine (request stranger) worker));
  check int "admin personal page excludes operator answers" 403 (fst (mine (request stranger) admin));
  check int "no cross-owner ask for an admin" 403 (fst (mine (request target) admin));
  check int "a PAT cannot read personal answers" 403 (fst (mine (request target) pat));
  check int "ambiguous keeper" 400 (fst (mine (request target ^ "&keeper=" ^ stranger) worker));
  check int "ambiguous question" 400 (fst (mine (request target ^ "&ask=" ^ withdrawn) worker));
  let status, body = mine (request target) worker in
  check int "owner answer" 200 status;
  let json = Yojson.Safe.from_string body in
  let open Yojson.Safe.Util in
  check (list string) "answer metadata only"
    ["answered_at";"ask_id";"asked_at";"keeper";"selections"] (List.sort String.compare (keys json));
  check string "answer Keeper" target (member "keeper" json |> to_string);
  check string "answer request" ask_id (member "ask_id" json |> to_string);
  let selections = member "selections" json |> to_list in
  check (list string) "question identities" ["first"; "second"; "third"]
    (List.map (fun selection -> member "question_id" selection |> to_string) selections);
  check (list string) "answer kinds" ["chose";"wrote";"skipped"]
    (List.map (fun selection -> member "kind" selection |> to_string) selections);
  check (list (list string)) "only choice ids" [["c1"]; []; []]
    (List.map (fun s ->
       check (list string) "never free text" ["choice_ids";"kind";"question_id"] (List.sort String.compare (keys s));
       member "choice_ids" s |> to_list |> List.map to_string) selections)

let check_gate_scope ~base_path ~(fx : Masc_test_rbac_fixture.t) ~send ~target ~stranger =
  let module Queue = Keeper_approval_queue in
  let module Outcome = Keeper_approval_queue_result in
  let personal = "/api/v1/external-activity/mine/gate" in
  let operators = "/api/v1/external-activity/gate" in
  let worker = Masc_test_rbac_fixture.worker_headers fx in
  let admin = Masc_test_rbac_fixture.admin_headers fx in
  let admin_keeper = "admin-private" in
  Masc_test_rbac_fixture.create_person_keeper fx ~owner:fx.admin_user_id
    ~keeper_id:"private-gate-owner" ~engine_name:admin_keeper;
  let get path headers = send ~meth:"GET" ~path ~headers ~body:"" in
  let read path headers =
    let status, body = get path headers in
    check int ("read " ^ path) 200 status;
    Yojson.Safe.from_string body
  in
  (* [originals]: the Keepers whose requests the caller decides. *)
  let check_rows ?(originals = []) expected json =
    let open Yojson.Safe.Util in
    let rows = member "approval_queue" json |> to_list in
    let names = List.map (fun row -> member "keeper_name" row |> to_string) rows in
    check (list string) "only selected Gate rows"
      (List.sort String.compare expected) (List.sort String.compare names);
    List.iter (fun row ->
      let fields = to_assoc row in
      List.iter (fun key -> check bool key true (List.mem_assoc key fields))
        ["input"; "input_preview"; "input_masked"; "original_input"];
      let password key =
        String_util.contains_substring
          (member key row |> member "arguments" |> member "command" |> to_string) "Hunter2" in
      check bool "the input is masked" false (password "input");
      let keeper = member "keeper_name" row |> to_string in
      if List.mem keeper originals
      then check bool ("one that decides gets the original of " ^ keeper) true (password "original_input")
      else check bool ("no original of " ^ keeper) true (member "original_input" row = `Null);
      List.iter (fun key -> check bool key true (List.mem_assoc key fields))
        ["input_hash"; "origin"; "continuation_channel"; "exact_attempt"; "summary_attempt_disposition"])
      rows
  in
  let submit keeper_name =
    let input = `Assoc
        [ "provider_id", `String "atlassian"
        ; "remote_name", `String "addCommentToJiraIssue"
        ; "arguments", `Assoc [ "provider_id", `String "unrelated"; "private", `String keeper_name
            ; "command", `String "deploy --password Hunter2; ./evil.sh" ]
        ] in
    let tool_name = if String.equal keeper_name admin_keeper then "publish" else "identity_call" in
    Queue.submit_pending ~origin:Keeper_approval_origin.unavailable
      ~keeper_name ~tool_name ~base_path ~call_summary:None ~input ()
    |> ok Outcome.storage_error_to_string |> ignore
  in
  Fun.protect ~finally:Queue.For_testing.reset_runtime_state (fun () ->
    Queue.install_persistence ~base_path |> ok Outcome.install_error_to_string |> ignore;
    List.iter submit [target; stranger; admin_keeper];
    check int "worker cannot request operator Gate" 403 (fst (get operators worker));
    check int "a query cannot add another Keeper" 400 (fst (get (personal ^ "?keeper=" ^ stranger) worker));
    check int "a PAT cannot impersonate a browser session" 403
      (fst (get personal (Masc_test_rbac_fixture.pat_headers fx.worker_pat)));
    (* The owner of a Keeper reads what waits, masked, and may not decide it. *)
    let own = read (personal ^ "?force=1") worker in
    check_rows [target] own;
    check int "no new Gate authority" 403 (fst (get (operators ^ "?resolution=reject") worker));
    List.iter (fun query ->
      check int "refuse unknown or repeated selection" 400 (fst (get (personal ^ query) worker)))
      [ "?resolution=unknown"; "?resolution=reject&resolution=reject"; "?resolution=reject&keeper=other" ];
    let rejected = read (personal ^ "?resolution=reject&force=1") worker in
    check_rows [target] rejected;
    check string "scope echoed" "reject" Yojson.Safe.Util.(rejected |> member "resolution_scope" |> to_string);
    let check_identity expected json =
      let open Yojson.Safe.Util in
      let targets = member "identity_operations" json |> to_list in
      check (list string) "visible identity operation" [expected]
        (List.map (fun op -> member "keeper" op |> to_string) targets);
      let op = List.hd targets in
      check (list string) "tool labels only" ["approval_id"; "keeper"; "provider_id"; "remote_name"]
        (keys op |> List.sort String.compare);
      check string "outer provider only" "atlassian" (member "provider_id" op |> to_string);
      check string "remote operation" "addCommentToJiraIssue" (member "remote_name" op |> to_string)
    in
    check_identity target own;
    check_identity stranger (read operators admin);
    let admins = [stranger; admin_keeper] in
    check_rows ~originals:[admin_keeper] [admin_keeper] (read personal admin);
    check_rows ~originals:admins admins (read (operators ^ "?force=1") admin);
    (* GraphQL lists only the Keepers the caller's Private_read right admits:
       an admin never sees another person's unshared Person Keeper, and only
       receives originalInputJson for Keepers it may also decide. *)
    let graphql headers =
      let open Yojson.Safe.Util in
      let query =
        "{ dashboardGate { approvalQueue { ... on DashboardGateApprovalQueueReady { items { \
         keeperName inputJson originalInputJson } } } } }" in
      let items =
        read ("/graphql?query=" ^ Uri.pct_encode ~component:`Query_value query) headers
        |> member "data" |> member "dashboardGate" |> member "approvalQueue" |> member "items" |> to_list
      in
      let visible =
        items
        |> List.map (fun row -> member "keeperName" row |> to_string)
        |> List.sort String.compare
      in
      let originals =
        items
        |> List.filter_map (fun row ->
          check bool "GraphQL: the input is masked" false
            (String_util.contains_substring (member "inputJson" row |> to_string) "Hunter2");
          Option.map (fun original ->
              check bool "GraphQL: the original" true (String_util.contains_substring original "Hunter2");
              member "keeperName" row |> to_string)
            (member "originalInputJson" row |> to_string_option))
        |> List.sort String.compare
      in
      (visible, originals)
    in
    let sorted_admins = List.sort String.compare admins in
    check (pair (list string) (list string)) "GraphQL: admin sees and decides only its own and operator Keepers"
      (sorted_admins, sorted_admins) (graphql admin);
    check (pair (list string) (list string)) "GraphQL: worker sees only its own Keeper without originals"
      ([target], []) (graphql worker);
    (* Another admin sees and decides its own and operator Keepers, never the
       first admin's unshared Person Keeper. *)
    (match Masc_test_rbac_fixture.grant_worker_admin fx with
     | Ok (_ : Authz_zone.committed) -> ()
     | Error error -> fail (Authz_zone.error_detail error));
    let sorted_other_admin = List.sort String.compare [target; stranger] in
    check (pair (list string) (list string)) "GraphQL: the other admin's visible rows and originals"
      (sorted_other_admin, sorted_other_admin) (graphql worker))

(* A turn that took every row of the Keeper's queue ends as it does in the
   server: a row leaves the queue, and the Keeper's ledger says so. *)
let rec end_turn config ~keeper_name =
  let module Queue = Keeper_registry_event_queue in
  let base_path = config.Workspace.base_path in
  match Keeper_event_queue_persistence.pending_selections_result ~base_path ~keeper_name
        |> ok Fun.id with
  | [] -> ()
  | selection :: _ ->
      match Queue.terminalize_pending_turn_completed_result ~base_path keeper_name
              ~applied_at:(Time_compat.now ()) ~selection |> ok Fun.id with
      | Queue.Turn_source_acked (Queue.Acked _) -> end_turn config ~keeper_name
      | Queue.Turn_source_acked (Queue.Already_acked _ | Queue.Ack_committed_followup_failed _)
      | Queue.Turn_selection_withdrawn -> fail "the turn did not end with its row"

(* The daily pass two days after all that happened so far: the webhooks
   arrived, and the Keeper's turns ended, two days ago. *)
let two_days_later config ~keeper_name =
  let seconds = 2 * 86_400 in
  inbox_sql config (Printf.sprintf
    "UPDATE observations SET at=at-%d; UPDATE redeliveries SET at=at-%d" seconds seconds);
  let ledger = Keeper_reaction_ledger.store_dir ~base_path:config.Workspace.base_path ~keeper_name in
  let day_file at =
    let day = Unix.gmtime at in
    List.fold_left Filename.concat ledger
      [Printf.sprintf "%04d-%02d" (day.Unix.tm_year + 1900) (day.Unix.tm_mon + 1);
       Printf.sprintf "%02d.jsonl" day.Unix.tm_mday] in
  let now = Unix.time () in
  let today = day_file now and earlier = day_file (now -. float_of_int seconds) in
  if Sys.file_exists today then begin
    Fs_compat.mkdir_p (Filename.dirname earlier);
    Sys.rename today earlier
  end;
  Server_retention.prune_webhook_inbox config

let check_cloud ~config ~send ~url ~key ~admin ~await ~queued ~keeper_name =
  let open Yojson.Safe.Util in
  let body = {|{"tickets":0,"active":false}|} in
  let post ?(token=key) ?(source="/show") ?(kind="door.opened") ?(delivery="first") body =
    let headers = ["Authorization","Bearer " ^ token; "Ce-Specversion","1.0"; "Ce-Type",kind;
      "Ce-Source",source; "Ce-Id","01"; "Ce-Time","2026-04-01T09:00:00%2B09:00";
      "Content-Type","application/json";"X-Request-Id",delivery] in
    send ~meth:"POST" ~path:url ~headers ~body in
  let id reply = Yojson.Safe.from_string reply |> member "event_id" |> to_string in
  check int "credentials before data" 401 (fst (post ~token:"wrong" "invalid"));
  check int "malformed authenticated JSON" 400 (fst (post "invalid"));
  let status,first = post body in
  check int "binary mode admitted" 202 status;
  let event_id = id first in
  let status,second = post ~delivery:"retry" body in
  check int "same event accepted" 202 status;
  check string "different request ID still names the same event" event_id (id second);
  check string "retained once" "already_retained" (Yojson.Safe.from_string second |> member "state" |> to_string);
  check int "changed header conflicts" 409 (fst (post ~kind:"door.closed" body));
  check int "changed data conflicts" 409 (fst (post "{}"));
  let url = "/api/v1/lane-webhook-receipts/" ^ event_id in
  let get path = send ~meth:"GET" ~path ~headers:admin ~body:"" in
  let status,original = get (url ^ "/body") in
  check int "authorized raw body" 200 status;
  check string "headers do not change retained bytes" body original;
  let status,evidence = get url in
  check int "authorized projection" 200 status;
  let evidence = Yojson.Safe.from_string evidence in
  check int "history names actual attempts" 2 (evidence |> member "attempts" |> to_list |> List.length);
  check int "accepted attempts only" 2 (evidence |> member "delivery" |> member "count" |> to_int);
  let event = member "payload" evidence in
  check string "source" "/show" (event |> member "source" |> to_string);
  check bool "JSON data" true (Yojson.Safe.equal (member "data" event) (Yojson.Safe.from_string body));
  await (fun () -> queued () <> []);
  check (list string) "one trigger despite repeated delivery" [event_id] (List.map (fun (id,_,_) -> id) (queued ()));
  let recent () =
    let _,activity = get "/api/v1/external-activity" in
    Yojson.Safe.from_string activity |> member "entries" |> to_list
    |> List.filter (fun e -> member "receipt_id" e = `String event_id) in
  let deliveries () = List.map (member "delivery") (recent ()) in
  (* One row for the event, with the latest of its two attempts. *)
  await (fun () -> List.map (fun d -> member "count" d |> to_int) (deliveries ()) = [2]);
  let info = List.hd (deliveries ()) in
  check string "routing label" "door.opened" (info |> member "cloud_event" |> member "type" |> to_string);
  check bool "no payload fields in the activity summary" false
    (try ignore (Str.search_forward (Str.regexp_string "tickets") (Yojson.Safe.to_string info) 0); true
     with Not_found -> false);
  let status,next = post ~source:"/other" body in
  check int "same ID in another source" 202 status;
  check bool "different event" true (id next <> event_id);
  await (fun () -> Store.drain ~config ~accept:(fun _ -> Error "handoff still pending") = Ok ());
  check (list string) "two sources delivered exactly once" (List.sort String.compare [event_id;id next])
    (List.map (fun (id,_,_) -> id) (queued ()) |> List.sort String.compare);
  inbox_sql config ("UPDATE observations SET cloud_event=replace(cloud_event,'door.opened','forged') WHERE event='"^event_id^"'");
  (match Store.owned_body ~config ~event_id ~access:Lane_addon_sources.Operator_configuration with
   | Error unread ->
       check string "context belongs to the retained revision"
         "stored webhook receipt does not match its original bytes and origin"
         (Store.body_unread_to_string unread)
   | Ok _ -> fail "changed context was accepted");
  end_turn config ~keeper_name;
  two_days_later config ~keeper_name;
  check int "the daily pass removed the webhook" 404 (fst (get url));
  check bool "its row still says which event came and how often" true (deliveries () = [info])

(* The sender gives no delivery ID, and the connection declares the two fields
   that tell its events apart. *)
let check_event_key ~config ~installation ~send ~url ~key ~admin ~await ~queued ~keeper_name ~set_condition =
  let open Yojson.Safe.Util in
  let get path =
    let status, body = send ~meth:"GET" ~path ~headers:admin ~body:"" in
    check int ("read " ^ path) 200 status;
    Yojson.Safe.from_string body in
  let post body =
    let signature = "sha256=" ^ Digestif.SHA256.(to_hex (hmac_string ~key body)) in
    let status, reply = send ~meth:"POST" ~path:url ~headers:["X-Signature-256", signature] ~body in
    check int "the delivery is accepted" 202 status;
    let reply = Yojson.Safe.from_string reply in
    member "event_id" reply |> to_string, member "state" reply |> to_string in
  let connection = get ("/api/v1/lane-addons/webhooks?installation_id=" ^ installation)
    |> member "declarations" |> index 0 |> member "bindings" |> index 0 in
  check (list string) "the settings screen reads the declared fields" ["/orderId"; "/status"]
    (member "event_key" connection |> to_list |> List.map to_string);
  let notice ~sent status = Printf.sprintf {|{"orderId":42,"status":%S,"sentAt":%d}|} status sent in
  set_condition {|deliver_when={"/status"="paid","/orderId"={gte=50000}}
|};
  let archived, _ = post {|{"orderId":49999,"status":"paid"}|} in
  let held = get ("/api/v1/lane-webhook-receipts/" ^ archived) in
  check int "the earlier order is retained" 49999
    (member "payload" held |> member "orderId" |> to_int);
  let eligible, _ = post {|{"orderId":50000,"status":"paid"}|} in
  check (pair string string) "the order at the threshold is offered just once"
    (eligible, "already_retained") (post {|{"orderId":50000,"status":"paid"}|});
  set_condition "deliver_when={\"/status\"=\"refunded\"}\n";
  let kept, _ = post (notice ~sent:0 "paid") in
  check (pair string string) "a repeated notice is kept once under the same condition"
    (kept, "already_retained") (post (notice ~sent:0 "paid"));
  set_condition "";
  let paid, state = post (notice ~sent:1 "paid") in
  check bool "a kept notice has a separate receipt from the offer" true (kept <> paid);
  check string "the first notice is retained" "retained" state;
  check (pair string string) "the same notice sent at another time is the event already received"
    (paid, "already_retained") (post (notice ~sent:2 "paid"));
  let refunded, state = post (notice ~sent:3 "refunded") in
  check string "another status of the order is its own event" "retained" state;
  let incomplete = {|{"orderId":42}|} in
  let unnamed, _ = post incomplete in
  let unnamed_again, state = post incomplete in
  check string "a notice without one of the fields is new each time" "retained" state;
  let receipt = get ("/api/v1/lane-webhook-receipts/" ^ paid) in
  check int "the receipt counts both arrivals" 2 (member "attempts" receipt |> to_list |> List.length);
  check int "and keeps the first body" 1 (member "payload" receipt |> member "sentAt" |> to_int);
  await (fun () -> List.length (queued ()) >= 5);
  check (list string) "the Keeper gets one row for each event"
    (List.sort String.compare [eligible; paid; refunded; unnamed; unnamed_again])
    (List.map (fun (event, _, _) -> event) (queued ()) |> List.sort String.compare);
  (* The daily pass leaves the paid notice while it waits for the Keeper, and
     removes it after the turn that read it. The list keeps its row. The same
     notice is then a new arrival, and a row of its own counts its repeats. The
     Keeper is told again, but not on the day its turn took the notice. *)
  let counts () =
    get "/api/v1/external-activity" |> member "entries" |> to_list
    |> List.filter (fun row -> member "receipt_id" row = `String paid)
    |> List.map (fun row -> member "delivery" row |> member "count" |> to_int) in
  let told () = List.map (fun (event, _, _) -> event) (queued ()) in
  let all_handed_over () =
    Store.drain ~config ~accept:(fun _ -> Error "handoff still pending") = Ok () in
  await (fun () -> counts () = [2]);
  await all_handed_over;
  two_days_later config ~keeper_name;
  ignore (get ("/api/v1/lane-webhook-receipts/" ^ paid));
  end_turn config ~keeper_name;
  Server_retention.prune_webhook_inbox config;
  check (pair string string) "a removed notice is received again" (paid, "retained")
    (post (notice ~sent:4 "paid"));
  await all_handed_over;
  check (list string) "the Keeper read it today and is not told again" [] (told ());
  two_days_later config ~keeper_name;
  check (pair string string) "removed again, it is received again" (paid, "retained")
    (post (notice ~sent:5 "paid"));
  check (pair string string) "and once more as a repeat" (paid, "already_retained")
    (post (notice ~sent:6 "paid"));
  await (fun () -> counts () = [2; 1; 2]);
  await (fun () -> told () = [paid])

let record_slack_message ~base_path ~keeper_name =
  let module Attention = Keeper_external_attention in
  let secret = "fixture.private!" in
  Keeper_secret_projection.set_env_entry ~base_path ~keeper_name ~scope:Keeper_secret
    ~name:"SERVICE_KEY" ~value:secret |> ok (fun _ -> "could not seed the Keeper secret");
  let prefix = String.concat "" (List.init 200 (fun _ -> "가")) in
  let text key = prefix ^ "\n\t" ^ key ^ " tail" in
  let item : Attention.item =
    { event_id = "chat-design"; dedupe_key = "chat-design"; keeper_name;
      conversation = { conversation_id = "slack:channel:C1"; surface = Slack {
        team_id = Some "T1"; channel_id = "C1"; channel_name = Some "design"; thread_ts = None } };
      external_message = None; source_label = "slack";
      actor = { actor_id = Some "U1"; display_name = None;
                authority = Keeper_chat_store.External; account = None };
      urgency = Mention; content_preview = text secret; content_ref = None;
      received_at = 1.; metadata = []; attachments = None } in
  (* Recording the original also links its activity receipt to this event. *)
  match Attention.record_original ~base_path item with
  | Ok (`Recorded _) -> text "[REDACTED]"
  | Ok (`Duplicate _) | Error _ -> fail "could not record the Slack message"

let check_mention_visibility ~base_path ~operator ~person ~workspace ~admin ~worker ~receipt_id =
  let module Channels = Keeper_slack_channel_names in
  let open Yojson.Safe.Util in
  let get path headers =
    let status, body = workspace path headers in
    check int "activity visible" 200 status;
    Yojson.Safe.from_string body
  in
  let reports = member "slack_mention_checks" in
  let first = get "" admin in
  let directory keeper_name = Channels.open_app ~keeper_name ~team_id:"TWORK" in
  let app = directory operator and private_app = directory person in
  Fun.protect ~finally:(fun () -> Channels.close app; Channels.close private_app) @@ fun () ->
  let event_id = "opaque-key" in
  Channels.note_failure app ~base_path:"another-workspace" ~event_id ~at:2. Deadline;
  Channels.note_failure private_app ~base_path ~event_id ~at:3. Lookup_refused;
  check bool "wrong workspace and private Keeper are not reported" true
    (reports (get "" admin) = `Null && reports (get "/mine" worker) = `Null);
  Channels.note_failure app ~base_path ~event_id ~at:4. Lookup_unavailable;
  let page = get "?webhooks=hidden" admin in
  let visible = match to_list (reports page) with
    | [row] -> row
    | _ -> fail "expected only the readable operator app" in
  check string "operator Keeper" operator (member "keeper" visible |> to_string);
  check string "classified failure" "lookup_unavailable" (member "reason" visible |> to_string);
  check bool "channel, event key, text and identity stay private" true
    (List.sort String.compare (keys visible) = ["failed_at"; "keeper"; "reason"; "received_at"]);
  check bool "the observation adds no receipt or cursor" true (Yojson.Safe.equal first (get "" admin
    |> to_assoc |> List.remove_assoc "slack_mention_checks" |> fun fields -> `Assoc fields));
  List.iter (fun path ->
    check bool "no report outside the first workspace page" true (reports (get path admin) = `Null))
    ["/mine"; "/latest"; "?before=" ^ receipt_id; "?from_id=" ^ receipt_id];
  Channels.note_receipt app ~base_path:"another-workspace" ~event_id;
  let row () = get "" admin |> reports |> index 0 in
  check bool "another workspace cannot report recovery" true (member "received_at" (row ()) = `Null);
  Channels.note_receipt app ~base_path ~event_id;
  check bool "the receipt is visible on refresh" true (member "received_at" (row ()) |> to_float > 0.);
  Channels.close app;
  check bool "closing the app removes the report" true (reports (get "" admin) = `Null)

let row_of ?webhooks ~base_path ~reader ~held_by event =
  let stimulus = match List.find_opt (fun (stimulus : Keeper_event_queue.stimulus) ->
      match stimulus.payload with
      | Keeper_event_queue.Patchbay_event routed -> String.equal routed.pe_event_id event
      | _ -> false) (Keeper_registry_event_queue.snapshot_result ~base_path held_by |> ok Fun.id
         |> Keeper_event_queue.to_list) with
    | Some stimulus -> stimulus
    | None -> fail "the delivery is not in the Keeper's queue" in
  let meta = Masc_test_deps.meta_of_json_fixture
      (`Assoc ["name",`String reader; "trace_id",`String ("trace-" ^ reader)]) |> ok Fun.id in
  match Keeper_world_observation.pending_board_event_of_stimulus ?webhooks ~base_path ~meta stimulus with
  | Ok (Some { event_kind = Work_event { sentence; received; _ }; _ }) -> sentence, received
  | Ok (Some _ | None) | Error _ -> fail "the delivery did not become a work row"

let github_reply ?remaining ?reset ?retry_after (status, body) =
  Some {Github_http.status = status; body; rate_limit_remaining=remaining;
        rate_limit_reset=reset; retry_after_s=retry_after}

let check_public_read_windows ~pull ~first ~another ~before ~after =
  let open Yojson.Safe.Util in
  let window ?during response ~until ~initial =
    let now = ref 100. in
    let next = ref (fun () -> fail "unexpected GitHub call") in
    let get = Github_http.public_get ~now:(fun () -> !now)
        ~start:(fun () ~url:_ -> !next ()) in
    let intake () = Lane_webhook_turn_input.batch ~get () in
    let fetch batch event = pull batch event |> member "current" in
    (* This intake predates the other response. It must check again at send. *)
    let pending = intake () in
    next := (fun () ->
      Option.iter (fun earlier ->
          next := (fun () -> earlier);
          check int "another in-flight request has already observed the longer wait" 429
            (fetch (intake ()) another |> member "http_status" |> to_int)) during;
      response);
    let triggering = intake () in
    let current = fetch triggering first in
    check string "the triggering response is still usable" initial (member "status" current |> to_string);
    next := (fun () -> fail "no transport before GitHub permits it");
    now := until -. 0.25;
    List.iter (fun (batch, event) ->
        let facts = pull batch event in
        check string "signed state is preserved" "open" (facts |> member "received" |> member "state" |> to_string);
        check bool "no stale observation or invented HTTP status" true
          (member "current" facts = `Assoc ["status", `String "rate_limited"]))
      [triggering, another; pending, another; intake (), first];
    now := until;
    next := (fun () -> github_reply (200, after));
    check string "a new intake at the deadline reads the changed PR" "closed"
      (fetch (intake ()) first |> member "state" |> to_string) in
  window (github_reply ~remaining:0 ~reset:145. (200, before)) ~until:145. ~initial:"observed";
  window (github_reply ~remaining:14 ~reset:900. ~retry_after:9 (403, "")) ~until:109. ~initial:"unavailable";
  window (github_reply ~remaining:0 ~reset:178. ~retry_after:5 (429, "")) ~until:178. ~initial:"unavailable";
  window (github_reply ~remaining:0 ~reset:105. ~retry_after:16 (403, "")) ~until:116. ~initial:"unavailable";
  window (github_reply (429, "")) ~until:(100. +. Masc_time_constants.minute) ~initial:"unavailable";
  window ~during:(github_reply ~retry_after:75 (429, "")) (github_reply ~retry_after:2 (403, ""))
    ~until:175. ~initial:"unavailable"

let check_github_reviews ~base_path ~target ~stranger ~change_context ~replace_key
    ~send ~url ~key ~admin ~await ~queued ~set_active =
  let open Yojson.Safe.Util in
  let post ?(github_event="pull_request") delivery_id body =
    let headers = wire ~github_event Config.Github_v1 ~key ~delivery_id ~body ~timestamp:0 in
    let status, bytes = send ~meth:"POST" ~path:url ~headers ~body in
    check int "retain signed GitHub delivery" 202 status;
    let receipt = Yojson.Safe.from_string bytes in
    member "event_id" receipt |> to_string, member "state" receipt |> to_string in
  let original = String.make 40 'a' and advanced = String.make 40 'b' in
  let repo name is_private =
    `Assoc ["full_name", `String name; "id", `Int 711; "private", `Bool is_private] in
  let project = "team/project" in
  let pr ?(number=8) ?(id=813) ?(source=project) ?(is_private=false) ?(state="open")
      ?(head=original) ?(draft=`Bool false) () =
    `Assoc ["number", `Int number; "id", `Int id; "draft", draft; "state", `String state;
            "title", `String "UNTRUSTED"; "body", `String "UNTRUSTED";
            "base", `Assoc ["repo", repo project is_private];
            "head", `Assoc ["repo", repo source is_private; "sha", `String head]] in
  let payload ?(number=8) ?(repo=project) ?state ?draft ?(is_private=false) action =
    let head = if action = "synchronize" then advanced else original in
    let repository = `Assoc ["full_name", `String project; "id", `Int 711; "private", `Bool is_private] in
    Yojson.Safe.to_string (`Assoc [
      "action", `String action; "number", `Int number; "repository", repository;
      "pull_request", pr ~number ~is_private ~source:repo ~head ?state ?draft ()]) in
  let kept = [
    "edited", payload "edited";
    "draft", payload ~draft:(`Bool true) "review_requested";
    "string", payload ~draft:(`String "false") "opened";
    "missing", {|{"action":"opened","repository":{"full_name":"team/project"},"pull_request":{"state":"open","head":{"repo":{"full_name":"team/project"}}}}|};
    "closed", payload ~state:"closed" "synchronize";
    "fork", payload ~repo:"fork/project" "ready_for_review"] in
  ignore (post ~github_event:"ping" "ping" {|{"zen":"ping"}|});
  List.iter (fun (id, body) ->
    let event, _ = post id body in
    let status, bytes = send ~meth:"GET" ~path:("/api/v1/lane-webhook-receipts/" ^ event ^ "/body")
        ~headers:admin ~body:"" in
    check int "operator can read a filtered delivery" 200 status;
    check string "kept signed body" body bytes) kept;
  let eligible = ["opened"; "reopened"; "ready_for_review"; "synchronize"; "review_requested"] in
  let expected = List.map (fun action ->
    let body = payload action in
    let event, _ = post action body in
    check (pair string string) "GitHub redelivery keeps the same receipt"
      (event, "already_retained") (post action body);
    event) eligible in
  await (fun () -> List.length (queued ()) >= List.length expected);
  check (list string) "only matching signed events reach the Keeper, once each"
    (List.sort String.compare expected)
    (List.map (fun (event, _, _) -> event) (queued ()) |> List.sort String.compare);
  let first = List.hd expected in
  let read batch reader event =
    snd (row_of ~webhooks:batch ~base_path ~reader ~held_by:target event) in
  let context batch event =
    match read batch target event with
    | Some { content = Facts json; writers } ->
        check string "the context belongs to this delivery" event (member "event_id" json |> to_string);
        check bool "the intake names the receipt time" true (Float.is_finite (member "received_at" json |> to_float));
        check bool "projected facts retain outside provenance" true
          (List.mem Outside_text_laws.Unknown_writer writers);
        member "context" json
    | _ -> fail "no structured delivery for the selected Keeper" in
  let pull batch event = context batch event |> member "github_pull_request" in
  let reply = github_reply in
  let sample_batch ~get () =
    let get = Github_http.public_get ~now:(fun () -> 100.) ~start:(fun () -> get) in
    Lane_webhook_turn_input.batch ~get () in
  let observed = ref None in
  let calls = ref [] in
  let get ~url =
    calls := url :: !calls;
    reply (200, Yojson.Safe.to_string (pr ~head:advanced ~state:"closed" ())) in
  let batch = sample_batch ~get () in
  check bool "a copied queue row gives no access" true (Option.is_none (read batch stranger first));
  check (list string) "no lookup before authorization" [] !calls;
  List.iter2 (fun event action ->
    let facts = pull batch event in
    check string "keep the action of each distinct delivery" action (member "action" facts |> to_string);
    check string "preserve the requested commit"
      (if action = "synchronize" then advanced else original)
      (member "received" facts |> member "head" |> to_string);
    let current = member "current" facts in
    let timestamp = member "observed_at" current |> to_float in
    (match !observed with
     | None -> observed := Some timestamp
     | Some first -> check (float 0.) "all answers name one observation" first timestamp);
    check string "a now closed PR is still reported" "closed" (member "state" current |> to_string);
    check string "later head, distinct from the delivery" advanced (member "head" current |> to_string);
    check bool "compare each request with that same observation" (action = "synchronize")
      (member "same_head" current |> to_bool);
    check bool "never pass the complete PR" true
      (not (String_util.contains_substring (Yojson.Safe.to_string facts) "UNTRUSTED")))
    expected eligible;
  check (list string) "one fixed-origin public lookup for the batch"
    ["https://api.github.com/repos/team/project/pulls/8"] !calls;
  let current response =
    let batch = sample_batch ~get:(fun ~url:_ -> response) () in
    member "current" (pull batch first) in
  check string "a new intake re-reads, even after a prior success" "unavailable"
    (current (reply (429, "UNTRUSTED")) |> member "status" |> to_string);
  check string "malformed responses do not produce current facts" "invalid_response"
    (current (reply (200, "{")) |> member "status" |> to_string);
  check string "missing PR data cannot substitute for an open PR" "invalid_response"
    (current (reply (200, "{}")) |> member "status" |> to_string);
  let at_head head = current (reply (200, Yojson.Safe.to_string (pr ~head ()))) in
  check string "a short commit cannot confirm the requested head" "invalid_response"
    (at_head (String.sub original 0 12) |> member "status" |> to_string);
  let long_head = String.make 64 'c' in
  check string "a full SHA-256 name survives the read" long_head
    (at_head long_head |> member "head" |> to_string);
  let invalid field =
    let json = Yojson.Safe.to_string (pr ()) in
    let bytes = "{" ^ field ^ "," ^ String.sub json 1 (String.length json - 1) in
    current (reply (200, bytes)) |> member "status" |> to_string in
  check string "a repeated response field invalidates the answer" "invalid_response"
    (invalid {|"number":8|});
  check string "an invalid UTF-8 response cannot confirm the head" "invalid_response"
    (invalid "\"reference\":\"\255\"");
  check string "a network failure cannot stand for open" "unavailable"
    (current None |> member "status" |> to_string);
  check string "do not trust an answer with a different immutable identity" "identity_mismatch"
    (current (reply (200, Yojson.Safe.to_string (pr ~id:991 ()))) |> member "status" |> to_string);
  check string "a draft on the current head is visible" "observed"
    (current (reply (200, Yojson.Safe.to_string (pr ~draft:(`Bool true) ()))) |> member "status" |> to_string);
  check bool "GitHub can turn a PR into a draft" true
    (current (reply (200, Yojson.Safe.to_string (pr ~draft:(`Bool true) ()))) |> member "draft" |> to_bool);
  let forbidden = sample_batch ~get:(fun ~url:_ -> fail "no outside lookup") () in
  let observe ?github_event id body =
    let event, _ = post ?github_event id body in
    await (fun () -> List.exists (fun (eid,_,_) -> String.equal event eid) (queued ()));
    event in
  List.iter (fun event ->
      List.iter (fun intake ->
        check string "event identity gates both a fresh read and a cached answer" "invalid_source"
          (pull intake event |> member "status" |> to_string)) [forbidden; batch])
    [observe ~github_event:"ping" "wrong-header" (payload "opened");
     observe ~github_event:"pull_request_review" "review-header" (payload "opened");
     observe ~github_event:"PULL_REQUEST" "case-sensitive-header" (payload "opened");
     observe "not-public" (payload ~is_private:true "opened")];
  let another = observe "other-number" (payload ~number:9 "opened") in
  (* This receipt has the same PR as the cached observation but has not
     been read in that batch. Rotation changes no path or declaration. *)
  let pending = observe "pending-update" (payload "synchronize") in
  replace_key "other-isolated-webhook-signing-key";
  check bool "a reused PR observation cannot carry the old key's authority" true
    (Option.is_none (read batch target pending));
  let during_rotation = sample_batch ~get () in
  check bool "an intake opened with a different key cannot use the receipt" true
    (Option.is_none (read during_rotation target first));
  replace_key key;
  check string "a later row rechecks the restored key after an earlier denial" advanced
    (pull during_rotation pending |> member "received" |> member "head" |> to_string);
  check_public_read_windows ~pull ~first ~another
    ~before:(Yojson.Safe.to_string (pr ())) ~after:(Yojson.Safe.to_string (pr ~state:"closed" ()));
  let limit status response =
    let limited = sample_batch ~get:(fun ~url ->
        check string "no call for another PR after a rate limit"
          "https://api.github.com/repos/team/project/pulls/8" url;
        response) () in
    check int "HTTP failure belongs to the attempted lookup" status
      (pull limited first |> member "current" |> member "http_status" |> to_int);
    check string "other PR retains its facts without a fabricated HTTP result" "rate_limited"
      (pull limited another |> member "current" |> member "status" |> to_string) in
  limit 429 (reply (429, "UNTRUSTED"));
  limit 403 (reply ~remaining:0 (403, "UNTRUSTED"));
  limit 403 (reply ~remaining:19 ~retry_after:60 (403, "UNTRUSTED"));
  let plain = sample_batch ~get:(fun ~url:_ -> reply (403, "rate limited")) () in
  ignore (pull plain first);
  check int "a plain 403 does not suppress the next PR even if its prose says so" 403
    (pull plain another |> member "current" |> member "http_status" |> to_int);
  let revoked = sample_batch ~get:(fun ~url:_ ->
      set_active false;
      reply (200, Yojson.Safe.to_string (pr ()))) () in
  check bool "the recipient must still have access when the response arrives" true
    (Option.is_none (read revoked target first));
  set_active true;
  check bool "the re-enabled recipient can read the retained receipt" true
    (Option.is_some (read revoked target first));
  let changed = sample_batch ~get:(fun ~url:_ ->
      change_context {|turn_context=["/number","/action","/pull_request/draft","/pull_request/title","/missing"]|};
      reply (200, Yojson.Safe.to_string (pr ()))) () in
  check bool "a binding replaced during the lookup cannot expose the old facts" true
    (Option.is_none (read changed target first));
  check bool "a second delivery cannot use the policy cached before the edit" true
    (Option.is_none (read batch target pending));
  check bool "a changed binding refuses the old receipt before any new lookup" true
    (Option.is_none (read forbidden target another));
  let event = observe "local" (payload "reopened") in
  let fields = member "fields" (context forbidden event) in
  check int "number remains an integer" 8 (member "/number" fields |> to_int);
  check string "one of the declared values" "reopened" (member "/action" fields |> to_string);
  check bool "false remains boolean" false (member "/pull_request/draft" fields |> to_bool);
  check string "no free text from outside" "withheld"
    (member "/pull_request/title" fields |> member "status" |> to_string);
  check string "absence is distinct" "missing" (member "/missing" fields |> member "status" |> to_string);
  change_context {|turn_context="github_public_pull_request_receipt"|};
  let assigned = observe "receipt-request" (payload "review_requested") in
  let pushed = observe "receipt-push" (payload "synchronize") in
  check bool "a receipt cannot be read from another Keeper's queue row" true
    (Option.is_none (read forbidden stranger assigned));
  check bool "a new choice does not reinterpret an earlier delivery" true
    (Option.is_none (read forbidden target event));
  let check_receipt intake event action head =
    let facts = pull intake event in
    check string "fixed repository" project (member "repository" facts |> to_string);
    check int "PR number from the signed request" 8 (member "number" facts |> to_int);
    check string "the delivery keeps its own action" action (member "action" facts |> to_string);
    let received = member "received" facts in
    check string "commit at delivery" head (member "head" received |> to_string);
    check bool "draft at delivery" false (member "draft" received |> to_bool);
    let current = member "current" facts in
    check string "the Keeper knows it still needs a current read" "not_requested"
      (member "status" current |> to_string);
    check bool "no head from a previous observation" true (member "head" current = `Null);
    check bool "PR prose stays behind the evidence tool" false
      (String_util.contains_substring (Yojson.Safe.to_string facts) "UNTRUSTED") in
  check_receipt forbidden assigned "review_requested" original;
  check_receipt forbidden pushed "synchronize" advanced;
  (* This batch has a current observation of the same PR from the public lookup. *)
  check_receipt batch assigned "review_requested" original;
  List.iter (fun delivery ->
      check string "an ineligible receipt cannot identify a public PR" "invalid_source"
        (pull forbidden delivery |> member "status" |> to_string))
    [observe ~github_event:"pull_request_review" "receipt-header" (payload "opened");
     observe "receipt-private" (payload ~is_private:true "opened")]

let check_installed ~protocol ~await ~one_live ~reconcile clock config directory base_path =
  let installation,port,protocol_id = match protocol with
    | Config.Masc_v1 -> "relay-fixture","received","masc_v1"
    | Standard_v1 -> "vendor-monitor","incident","standard_v1"
    | Github_v1 | Stripe_v1 | Slack_v1 | Linear_v1 | Vercel_v1 | Cloudevents_v1 | Cloudevents_hmac_v1 | Hmac_sha256_v1 | Bearer_v1 ->
        "vendor-monitor","incident",Config.protocol_to_string protocol
    | Discord_v1 -> fail "discord_v1 is outbound-only" in
  let binding = "incoming" and target = "hook-target" and stranger = "unrelated-reader" in
  let future_keeper = "registered-later" in
  ignore (Workspace.init config ~agent_name:None);
  Masc_test_rbac_fixture.with_fixture ~base_path ~operator_keepers:[stranger] (fun fx ->
  Masc_test_rbac_fixture.create_person_keeper fx ~owner:fx.worker_user_id
    ~keeper_id:"original-webhook-recipient" ~engine_name:target;
  let state = Mcp_server.For_testing.create_state ~base_path in
  let saved = Server_auth.For_testing.snapshot_server_state () in
  Fun.protect ~finally:(fun () -> Server_auth.For_testing.restore_server_state saved) (fun () ->
    Server_auth.For_testing.restore_server_state (Some state);
    Masc_test_deps.with_server_state_ready @@ fun () ->
    let manifest = Filename.concat base_path (installation ^ "-package.toml") in
    write manifest (Printf.sprintf {|id=%S
revision="1"
title="Observed input fixture"
contributions=["observe"]
image="fixture/image"
command=["fixture"]
[resources]
cpus=0.5
memory_bytes=67108864
pids=16
max_reply_bytes=4096
[world.outputs.%s]
all_lanes=true
[world.outputs.ordinary]
all_lanes=true
|} (installation ^ "-package") port);
    let optional = match protocol with
      | Config.Standard_v1 | Stripe_v1 | Slack_v1 -> "timestamp_tolerance_seconds=300\n"
      | Hmac_sha256_v1 -> "event_key=[\"/orderId\",\"/status\"]\n"
      | Github_v1 ->
          {|deliver_when = { "/repository/full_name" = "team/project", "/pull_request/head/repo/full_name" = "team/project", "/pull_request/state" = "open", "/pull_request/draft" = false, "/action" = ["opened", "reopened", "ready_for_review", "synchronize", "review_requested"] }
|}
      | Masc_v1 | Discord_v1 | Linear_v1 | Vercel_v1 | Cloudevents_v1 | Cloudevents_hmac_v1 | Bearer_v1 -> "" in
    let declaration condition = Printf.sprintf {|id=%S
run_id="webhook-world"
manifest_path=%S
operator_authority=true
[[webhooks]]
id=%S
direction="inbound"
protocol=%S
%sidentity={kind="installation"}
output_id=%S
secret_name="test-signature"
[binding]
sources=[]
|} installation manifest binding protocol_id (optional ^ condition) port in
    let declaration_path = Filename.concat directory (installation ^ ".toml") in
    let change_context setting = write declaration_path (declaration (setting ^ "\n")) in
    if protocol = Config.Github_v1 then change_context {|turn_context="github_public_pull_request"|}
    else write declaration_path (declaration "");
    let secret = List.fold_left Filename.concat (Workspace.masc_dir config)
      [Keeper_secret_projection.secrets_dirname;"lane-webhooks";installation;binding;"test-signature"] in
    let replace_key key =
      write secret (match protocol with
        | Config.Standard_v1 -> "whsec_" ^ Base64.encode_string key
        | Masc_v1 | Github_v1 | Stripe_v1 | Slack_v1 | Discord_v1 | Linear_v1 | Vercel_v1 | Cloudevents_v1 | Cloudevents_hmac_v1 | Hmac_sha256_v1 | Bearer_v1 -> key);
      Unix.chmod secret 0o600 in
    let key = "isolated-fixture-key-with-32-bytes" in replace_key key;
    (* One cable hands the connection's output to [target], a person's
       Keeper. A cable delivers only to a declared Keeper, and to a person's
       Keeper only from a patch with operator authority. A second cable names
       [future_keeper], which no one has declared or registered when the
       event is routed. *)
    Masc_test_deps.declare_fixture_keeper ~base_path ~sandbox_profile:None target;
    let config_root = Config_dir_resolver.config_root_path_for_base_path ~base_path in
    let cable id keeper = Printf.sprintf
      "[[cables]]\nid=%S\nfrom=%S\nto=%S\nwake=\"carry\"\nwhen=\"any\"\nexclude_actor=false\n"
      id ("addon:webhook-world/" ^ installation ^ ".out." ^ port) ("keeper:" ^ keeper ^ ".in.inbox") in
    write (Filename.concat (Filename.concat config_root "patches") "inbound.toml")
      ("[patch]\nname=\"inbound\"\ndescription=\"\"\nenabled=true\noperator_authority=true\n\n"
       ^ cable "accepted" target ^ cable "future" future_keeper);
    ignore (reconcile config directory);
    await clock (fun () -> Result.is_ok (Lane_webhook_binding.resolve_inbound ~config ~installation_id:installation ~binding_id:binding));
    ignore (one_live config);
    let router = H.Router.create ()
      |> Server_routes_http_routes_lane_webhooks.add_routes
      |> Server_routes_http_routes_keeper_gate.add_routes
      |> Server_route.add Server_route.Ready_read_signed_in ~path:"/graphql" ~methods:[`GET]
           Server_routes_http_pages.handle_graphql in
    with_transport ~protocol ~clock ~router (fun send ->
    let url = "/api/v1/lane-webhooks/" ^ installation ^ "/" ^ binding in
    let payload = {|{ "actor":"spoofed-operator","target":"unrelated-reader","authority":"admin","value": 11 }|} in
    let id = "stable-provider-id" in
    let body = body_for protocol id payload in
    let now = int_of_float (Time_compat.now ()) in
    let account event =
      let body = match Authz_principal_event.to_body event with
        | Ok body -> body
        | Error _ -> fail "the principal record did not encode" in
      match Authz_zone.commit fx.zone
              { Authz_zone.author = Authz_records.Author.Authenticated (Authz_types.Principal.Human fx.admin_user_id);
                kind = Authz_record.Kind.Principal; body } with
      | Ok (_ : Authz_zone.committed) -> ()
      | Error error -> fail (Authz_zone.error_detail error) in
    let set_active enabled =
      account (if enabled then Authz_principal_event.Enabled { user_id = fx.worker_user_id }
               else Authz_principal_event.Disabled { user_id = fx.worker_user_id }) in
    if protocol = Config.Github_v1 then
      check_github_reviews ~set_active ~base_path ~target ~stranger ~change_context ~replace_key
        ~send ~url ~key ~admin:(Masc_test_rbac_fixture.admin_headers fx)
        ~await:(await clock) ~queued:(fun () -> Masc_test_deps.queued_patchbay_events ~base_path ~keeper_name:target)
    else if protocol = Config.Cloudevents_v1 then
      check_cloud ~config ~send ~url ~key ~admin:(Masc_test_rbac_fixture.admin_headers fx)
        ~await:(await clock) ~queued:(fun () -> Masc_test_deps.queued_patchbay_events ~base_path ~keeper_name:target)
        ~keeper_name:target
    else if protocol = Config.Slack_v1 then
      check_slack ~config ~send ~url ~key ~now ~admin:(Masc_test_rbac_fixture.admin_headers fx)
        ~await:(await clock) ~queued:(fun () -> Masc_test_deps.queued_patchbay_events ~base_path ~keeper_name:target)
    else if protocol = Config.Hmac_sha256_v1 then
      let set_condition condition =
        write declaration_path (declaration condition);
        ignore (reconcile config directory) in
      check_event_key ~config ~installation ~send ~url ~key ~keeper_name:target ~set_condition ~admin:(Masc_test_rbac_fixture.admin_headers fx)
        ~await:(await clock) ~queued:(fun () -> Masc_test_deps.queued_patchbay_events ~base_path ~keeper_name:target)
    else
    let post ?(key=key) ?(timestamp=now) ?(delivery=id) body =
      send ~meth:"POST" ~path:url ~headers:(wire protocol ~key ~delivery_id:delivery ~body ~timestamp) ~body in
    let disabled = "/api/v1/lane-webhooks/" ^ installation ^ "/never-installed" in
    check int "an undeclared connection is closed even with a neighboring valid signature" 404
      (fst (send ~meth:"POST" ~path:disabled ~headers:(wire protocol ~key ~delivery_id:id ~body ~timestamp:now) ~body));
    check int "untrusted body cannot select authority" 401 (fst (post ~key:"wrong" body));
    check bool "a rejected signature creates no receipt" false (Sys.file_exists (Store.database_path config));
    let response_field name bytes = Yojson.Safe.Util.(Yojson.Safe.from_string bytes |> member name |> to_string) in
    let status,ack = post body in
    check int "acknowledge original receipt" 202 status;
    check string "first reception" "retained" (response_field "state" ack);
    await clock (fun () ->
      match External_activity.webhook_receipts ~base_path ~installation_id:installation
              ~run_id:"webhook-world" ~readers:[Installation] with
      | Ok [row] -> row.direction = "INBOUND" && row.status = "received" && row.http_status = None
      | Ok _ | Error _ -> false);
    let event_id = response_field "event_id" ack in
    let admin = Masc_test_rbac_fixture.admin_headers fx in
    let status,history = send ~meth:"GET" ~path:("/api/v1/lane-webhook-receipts/" ^ event_id ^ "/body")
      ~headers:admin ~body:"" in
    check int "receipt's installation operator reads through the actual HTTP route" 200 status;
    check string "HTTP wire returns identical signed bytes" body history;
    (* Routing runs after the response. The cable's Keeper gets one row, and
       the row names the ID its body is read by. *)
    let queued keeper = Masc_test_deps.queued_patchbay_events ~base_path ~keeper_name:keeper in
    await clock (fun () -> queued target <> []);
    let names_event sentence =
      match Str.search_forward (Str.regexp_string event_id) sentence 0 with
      | (_ : int) -> true
      | exception Not_found -> false in
    (match queued target with
     | [queued_id,_,sentence] ->
         check string "the cable's Keeper holds the signed delivery" event_id queued_id;
         check bool "its row names the ID the body is read by" true (names_event sentence)
     | rows -> fail (Printf.sprintf "expected one row for the cable's Keeper, got %d" (List.length rows)));
    (* The cable to [future_keeper] found no Keeper of that name, and its
       passage line says so. *)
    let outcomes ~cable event =
      match Patchbay_passage_store.cable_lines ~masc_root:(Workspace.masc_dir config)
              ~now:(Time_compat.now ()) ~patch_id:"inbound" ~cable_id:cable ~limit:8 with
      | Ok lines ->
          List.filter_map (fun (line : Patchbay_passage.t) ->
              if String.equal line.Patchbay_passage.envelope.Patchbay_signal.event_id event
              then Some line.Patchbay_passage.outcome else None)
            lines.Patchbay_passage_store.newest
      | Error detail -> fail detail in
    let future_outcomes () = outcomes ~cable:"future" event_id in
    await clock (fun () -> future_outcomes () <> []);
    check bool "the cable to a name no Keeper has delivers nothing" true
      (future_outcomes () = [Patchbay_passage.Not_delivered Patchbay_passage.Keeper_absent]);
    (* A Keeper is registered under that name once the delivery is
       acknowledged: the store offers no row to route again. *)
    await clock (fun () ->
      Store.drain ~config ~accept:(fun (_ : Store.row) -> Error "routed again") = Ok ());
    Masc_test_rbac_fixture.create_person_keeper fx ~owner:fx.admin_user_id
      ~keeper_id:"registered-after-webhook" ~engine_name:future_keeper;
    Masc_test_deps.declare_fixture_keeper ~base_path ~sandbox_profile:None future_keeper;
    (* The host admits the cable's Keeper alone as this delivery's recipient,
       and pins the event in the private envelope it hands the worker. *)
    let solicited = `Assoc ["x-io.github.jeong-sik/masc.webhook-recipient", `Bool true] in
    let grant principal input_schema =
      Store.recipient_admission ~config ~principal ~input_schema
        ~arguments:(`Assoc ["webhook_event_id", `String event_id]) in
    check bool "an unrelated export gets no extra fields" true (grant (Keeper target) (`Assoc []) = Ok None);
    check bool "an installation owner is not a Keeper delivery" true
      (Result.is_error (grant Operator solicited));
    check bool "a different Keeper does not inherit the cable" true
      (Result.is_error (grant (Keeper stranger) solicited));
    check bool "a Keeper a cable names but the delivery did not reach does not inherit it" true
      (Result.is_error (grant (Keeper future_keeper) solicited));
    let principal = Lane_addon_call_context.Keeper target in
    let admission = match grant principal solicited with
      | Ok admission -> admission
      | Error _ -> fail "the original concrete recipient was refused" in
    let envelope = Lane_addon_call_context.to_json_with_admission ~admission
        ~files:Lane_addon_call_context.no_files ~tool:"review" ~principal ~arguments:(`Assoc []) in
    let decoded = Lane_addon_call_context.of_json envelope |> ok Fun.id in
    check (option string) "the private envelope pins the delivered event" (Some event_id)
      decoded.webhook_event_id;
    (* The grant names the Keeper's identity, not only its name. The account
       log forbids rebinding an engine name, so the delivery is reopened in
       a separate account zone where the same name is another person's
       Keeper. That zone is its own installation: its own home, base path
       and config folder. *)
    let original_subject = Lane_webhook_binding.keeper_subject target |> ok Lane_webhook_binding.error_to_string in
    let replacement_base = Filename.temp_dir "webhook-reopened-account-" "" |> Unix.realpath in
    Fun.protect ~finally:(fun () -> Fs_compat.remove_tree replacement_base) (fun () ->
      Masc_test_deps.with_private_home ~root:replacement_base @@ fun () ->
      Masc_test_deps.with_workspace replacement_base @@ fun () ->
      let replacement_config = Workspace.default_config replacement_base in
      ignore (Workspace.init replacement_config ~agent_name:None);
      let database = Store.database_path replacement_config in
      Fs_compat.mkdir_p (Filename.dirname database);
      (* VACUUM INTO writes a copy of the committed database. *)
      let quoted = String.concat "''" (String.split_on_char '\'' database) in
      inbox_sql config ("VACUUM INTO '" ^ quoted ^ "'");
      Unix.chmod database 0o600;
      Masc_test_rbac_fixture.with_fixture ~base_path:replacement_base (fun replacement ->
        Masc_test_rbac_fixture.create_person_keeper replacement ~owner:replacement.admin_user_id
          ~keeper_id:"other-webhook-recipient" ~engine_name:target;
        let other = Lane_webhook_binding.keeper_subject target |> ok Lane_webhook_binding.error_to_string in
        check bool "the re-opened name has another immutable recipient" true (other <> original_subject);
        check bool "the copied delivery is there to read" true
          (Option.is_some (Store.owned_body ~config:replacement_config
                             ~access:Lane_addon_sources.Operator_configuration ~event_id
                           |> ok Store.body_unread_to_string));
        check bool "another person's Keeper of the same name cannot read the signed body" true
          (Option.is_none (Store.owned_body ~config:replacement_config ~access:(Keeper target) ~event_id
                           |> ok Store.body_unread_to_string))));
    let read_lane keeper =
      let tool_name = Tool_schemas_misc.misc_tool_name Misc_lane_evidence in
      let desc,args =
        match Keeper_tool_descriptor_resolution.validated_descriptor_and_input_for_tool_call
          ~tool_name ~input:(`Assoc ["webhook_event_id",`String event_id]) with
        | Some (Ok prepared) -> prepared
        | Some (Error _) -> fail "the Keeper evidence schema refused its webhook input"
        | None -> fail "the Lane evidence tool is not offered to the Keeper" in
      let ctx : Tool_misc.context = {config;agent_name="spoofed-session-name";help_schemas=[]} in
      let lane_access = Lane_addon_sources.Keeper keeper and name = desc.internal_name in
      let keeper_caller = Keeper_access.caller_of_keeper_turn keeper in
      match Tool_misc.dispatch ~keeper_caller ~lane_access ctx ~name ~args with
      | Some result -> result, snd (Tool_misc.read_lane ~keeper_caller ~lane_access ctx
          Tool_misc.Lane_evidence ~name ~args)
      | None -> fail "the Lane evidence tool has no runtime handler" in
    let read_tool keeper = fst (read_lane keeper) in
    let named writers =
      List.map (fun writer -> Yojson.Safe.to_string (Outside_text_writer.identity_to_json writer)) writers in
    let unknown = {|{"kind":"unknown"}|} in
    let arrived_at = [ unknown; Yojson.Safe.to_string (`Assoc ["kind",`String "addon_output";
      "installation",`String installation; "output",`String port]) ] in
    check (list string) "a read of the body names the output it arrived at beside an unknown writer"
      arrived_at (named (snd (read_lane target)));
    check (list string) "a refused read names an unknown writer alone" [ unknown ]
      (named (snd (read_lane stranger)));
    (match read_tool target, read_tool stranger with
     | Tool_result.Completed result, Tool_result.Failed _ ->
         check bool "the cable's Keeper reads the original payload with that ID" true
           (Yojson.Safe.Util.member "payload" result.data = Yojson.Safe.from_string payload)
     | _ -> fail "only the Keeper the cable delivered to reads the signed body");
    (* The turn the row opens already holds what that read answers, and only
       for a Keeper the read would answer. *)
    let row_of = row_of ~base_path in
    (match protocol, read_tool target, row_of ~reader:target ~held_by:target event_id with
     | Config.Masc_v1, Tool_result.Completed result, (_, Some { content = Body text; writers }) ->
         check bool "the row carries what the tool answers" true
           (Yojson.Safe.from_string text = result.data);
         check (list string) "and names the writers that answer names" arrived_at
           (named writers)
     | Config.Masc_v1, _, _ -> fail "the row of the cable's Keeper lacks the webhook"
     | _, _, (_, received) ->
         check bool "an outside service's body stays behind the tool" true (Option.is_none received));
    check bool "a Keeper the cable did not reach sees no body" true
      (Option.is_none (snd (row_of ~reader:stranger ~held_by:target event_id)));
    let rotated = "rotated-fixture-key-with-at-least-32-bytes" in replace_key rotated;
    let second,ack = post ~key:rotated ~timestamp:(now+1) body in
    check int "a currently authenticated retry after key rotation retains original work" 202 second;
    check string "same original ID" event_id (response_field "event_id" ack);
    check string "retry state" "already_retained" (response_field "state" ack);
    if protocol = Config.Standard_v1 then (
      let headers = wire protocol ~key:rotated ~delivery_id:id ~body ~timestamp:(now+2)
        |> List.map (fun (field,value) -> ("svix-" ^ String.sub field (String.length "webhook-")
                (String.length field - String.length "webhook-"),value)) in
      let status,branded = send ~meth:"POST" ~path:url ~headers ~body in
      check int "Svix retry accepted by the same binding" 202 status;
      check string "Svix headers retain signed receipt" event_id (response_field "event_id" branded);
      check string "Svix retry creates no second event" "already_retained" (response_field "state" branded));
    let activity headers =
      send ~meth:"GET" ~path:"/api/v1/external-activity" ~headers ~body:"" in
    let status,activity_json = activity admin in
    check int "admin reads inbound activity" 200 status;
    let rows = Yojson.Safe.Util.(Yojson.Safe.from_string activity_json |> member "entries" |> to_list
      |> List.filter (fun row -> member "kind" row = `String "webhook_in")) in
    check int "key rotation and retry show one occurrence" 1 (List.length rows);
    let filtered suffix headers =
      send ~meth:"GET" ~path:("/api/v1/external-activity?" ^ suffix) ~headers ~body:"" in
    List.iter (fun mode ->
      let status, body = filtered ("webhooks=" ^ mode) admin in
      check int "admin chooses visibility" 200 status;
      let records = Yojson.Safe.Util.(Yojson.Safe.from_string body |> member "entries" |> to_list) in
      check bool "successful inbound event is omitted" false
        (List.exists (fun row -> Yojson.Safe.Util.member "kind" row = `String "webhook_in") records))
      ["hidden"; "problems"];
    check int "visibility does not grant access" 403
      (fst (filtered "webhooks=hidden" (Masc_test_rbac_fixture.worker_headers fx)));
    List.iter (fun query ->
      check int "bad visibility query" 400 (fst (filtered query admin)))
      ["webhooks=unknown"; "webhooks=hidden&webhooks=all"; "from=soon"; "until=9"; "from=9&until=9"; "from=1&from=2"];
    let receipt = List.hd rows in
    let received = Yojson.Safe.Util.(member "ts" receipt |> to_float) in
    let period from until = Printf.sprintf "from=%.6f&until=%.6f" from until in
    let status, body = filtered (period (received -. 1.) (received +. 1.)) admin in
    check int "admin reads one stretch" 200 status;
    check bool "the stretch holds the arrival" true
      Yojson.Safe.Util.(Yojson.Safe.from_string body |> member "entries" |> to_list |> List.mem receipt);
    let count query headers =
      send ~meth:"GET" ~path:("/api/v1/external-activity/counts?" ^ query) ~headers ~body:"" in
    let arrivals query =
      let status, body = count query admin in
      check int "admin counts a stretch" 200 status;
      Yojson.Safe.Util.(Yojson.Safe.from_string body |> member "counts" |> to_list
        |> List.filter (fun row -> member "kind" row = `String "webhook_in")
        |> List.fold_left (fun sum row -> sum + (member "count" row |> to_int)) 0) in
    check int "the arrival is counted" 1 (arrivals (period (received -. 1.) (received +. 1.)));
    check int "and not in a later stretch" 0 (arrivals (period (received +. 1.) (received +. 2.)));
    List.iter (fun query -> check int "counting needs a whole and short period" 400 (fst (count query admin)))
      ["webhooks=all"; "from=0"; period 0. (External_activity.longest_count +. 1.)];
    check int "counting does not grant access" 403
      (fst (count "from=0" (Masc_test_rbac_fixture.worker_headers fx)));
    let anchor = "from_id=" ^ Yojson.Safe.Util.(member "id" receipt |> to_string) in
    let status, linked = filtered anchor admin in
    check int "an activity id opens its delivery history" 200 status;
    check bool "the same summarized receipt leads the linked page" true
      Yojson.Safe.Util.(Yojson.Safe.from_string linked |> member "entries" |> to_list |> List.hd = receipt);
    List.iter (fun query -> check int "bad receipt selection" 400 (fst (filtered query admin)))
      ["from_id="; anchor ^ "&" ^ anchor; anchor ^ "&webhooks=all"; "webhooks=hidden&" ^ anchor];
    check string "declared port" binding Yojson.Safe.Util.(member "label" receipt |> to_string);
    check bool "neither payload nor signature nor authority" true
      (List.for_all (fun field -> Yojson.Safe.Util.member field receipt = `Null)
         ["payload";"body";"signature";"principal";"headers";"url"]);
    let status,_ = activity (Masc_test_rbac_fixture.worker_headers fx) in
    check int "member cannot read operator traffic" 403 status;
    (* A personal timeline cannot inherit installation or operator rows,
       even through a cursor or the administrator's own personal view. *)
    let workspace path headers =
      send ~meth:"GET" ~path:("/api/v1/external-activity" ^ path) ~headers ~body:"" in
    let mine path headers = workspace ("/mine" ^ path) headers in
    let worker = Masc_test_rbac_fixture.worker_headers fx in
    if protocol = Config.Masc_v1 then
      check_mention_visibility ~base_path ~operator:stranger ~person:target ~workspace ~admin ~worker
        ~receipt_id:Yojson.Safe.Util.(member "id" receipt |> to_string);
    let activity_owner name = match External_activity.keeper name with
      | None -> fail "fixture Keeper has no activity owner"
      | Some owner -> owner in
    let masked_text = record_slack_message ~base_path ~keeper_name:target in
    External_activity.observe ~base_path ~owner:(activity_owner stranger) ~key:("chat-" ^ stranger)
      ~at:(float_of_int now) (Chat { channel=Slack {team_id=None}; room=Some "design"; interaction=Message });
    let mine_names headers =
      let status, body = mine "" headers in
      check int "a member session can open its own timeline" 200 status;
      Yojson.Safe.Util.(Yojson.Safe.from_string body |> member "entries" |> to_list
        |> List.map (fun row -> member "keeper" row |> to_string)) in
    check (list string) "worker receives only its Keeper" [target] (mine_names worker);
    check (list string) "admin personal view excludes worker, operator and installation" [] (mine_names admin);
    check int "an installation cursor cannot enter a personal page" 400
      (fst (mine ("?before=" ^ Yojson.Safe.Util.(member "id" receipt |> to_string)) worker));
    check int "a linked installation is unavailable to a member" 400 (fst (mine ("?" ^ anchor) worker));
    check int "a linked installation cannot bypass workspace access" 403 (fst (filtered anchor worker));
    check int "a linked receipt cannot select tool decisions" 400 (fst (mine ("/decisions?" ^ anchor) worker));
    let preview = Yojson.Safe.Util.(snd (mine "" worker) |> Yojson.Safe.from_string
      |> member "entries" |> index 0) in
    check bool "the timeline cuts the Slack message" true
      Yojson.Safe.Util.(preview |> member "message" |> member "truncated" |> to_bool);
    let mine_id = Yojson.Safe.Util.(member "id" preview |> to_string) in
    let sent = Yojson.Safe.Util.(member "ts" preview |> to_float) in
    External_activity.observe ~base_path ~owner:(activity_owner stranger) ~key:("same-time-" ^ stranger)
      ~at:sent (Chat { channel=Slack {team_id=None}; room=Some "design"; interaction=Message });
    let mine_counts headers =
      let status, body = mine ("/counts?" ^ period (Float.max 0. (sent -. 1.)) (sent +. 1.)) headers in
      check int "a member session can count its own timeline" 200 status;
      Yojson.Safe.Util.(Yojson.Safe.from_string body |> member "counts" |> to_list
        |> List.map (fun row -> member "keeper" row |> to_string, member "count" row |> to_int)) in
    check (list (pair string int)) "a worker counts only its Keeper" [target, 1] (mine_counts worker);
    check (list (pair string int)) "an admin's own count leaves out everyone else's" [] (mine_counts admin);
    check int "a member can open an owned receipt" 200 (fst (mine ("?from_id=" ^ mine_id) worker));
    check int "an administrator cannot open it as a personal receipt" 400 (fst (mine ("?from_id=" ^ mine_id) admin));
    let pat = Masc_test_rbac_fixture.pat_headers fx.worker_pat in
    let detail = "?message_for=" ^ mine_id in
    let status, body = mine detail worker in
    check int "owned transcript" 200 status;
    let page = Yojson.Safe.from_string body in
    let rows = Yojson.Safe.Util.(member "entries" page |> to_list) in
    check (list string) "only the selected message" [mine_id]
      Yojson.Safe.Util.(List.map (fun row -> member "id" row |> to_string) rows);
    let message = Yojson.Safe.Util.member "message" (List.hd rows) in
    check bool "the full Slack text keeps the masked tail" true
      (Yojson.Safe.Util.member "text" message = `String masked_text);
    check bool "the selected message is complete" false
      Yojson.Safe.Util.(member "truncated" message |> to_bool);
    check bool "the transcript has no next page" true
      (List.assoc_opt "next" (Yojson.Safe.Util.to_assoc page) = Some `Null);
    check int "no shared timeline for a worker" 403 (fst (workspace detail worker));
    check int "no implicit admin ownership" 400 (fst (mine detail admin));
    check int "no personal token for transcript" 403 (fst (mine detail pat));
    List.iter (fun query -> check int "invalid transcript selection" 400 (fst (mine query worker)))
      [ "?message_for="; detail ^ "&before=" ^ mine_id; detail ^ "&webhooks=hidden"
      ; detail ^ "&from_id=" ^ mine_id; detail ^ "&message_for=" ^ mine_id; "/latest" ^ detail ];
    check int "webhook bodies stay on their own route" 400
      (fst (workspace ("?message_for=" ^ Yojson.Safe.Util.(member "id" receipt |> to_string)) admin));
    if protocol = Config.Masc_v1 then
      check_answer_scope ~base_path ~workspace ~mine ~worker ~admin ~pat ~target ~stranger;
    let latest ?(path="/latest") get headers =
      let status, body = get path headers in
      check int "latest visible traffic" 200 status;
      Yojson.Safe.Util.(Yojson.Safe.from_string body |> member "entries" |> to_list) in
    if protocol = Config.Masc_v1 then (
      let encode = Uri.pct_encode ~component:`Query_value in
      let expected = "/latest?expected_base_path=" ^ encode (Unix.realpath base_path) in
      let bound = expected ^ "&expected_masc_root=" ^ encode (Unix.realpath (Workspace.masc_dir config)) in
      List.iter (fun (get, headers) ->
        check bool "matching workspace preserves scope" true (latest ~path:bound get headers = latest get headers);
        check int "stale latest workspace" 409 (fst (get (bound ^ "-other") headers));
        List.iter (fun path -> check int "invalid bound query" 400 (fst (get path headers)))
          [expected; bound ^ "&expected_base_path=/"; bound ^ "&before=cursor"; bound ^ "&webhooks=all"])
        [workspace, admin; mine, worker]);
    let private_latest = latest mine worker in
    check (list string) "only owned receipts appear in a personal summary" [target]
      (List.map (fun row -> Yojson.Safe.Util.(member "keeper" row |> to_string)) private_latest);
    check int "private summary does not include installation" 0 (List.length (latest mine admin));
    let shared = latest workspace admin in
    check bool "installation receipt is visible" true
      (List.exists (fun row -> Yojson.Safe.Util.member "id" row = Yojson.Safe.Util.member "id" receipt) shared);
    check bool "workspace summary does not attach a member's private chat" true
      (List.for_all (fun row -> Yojson.Safe.Util.member "keeper" row <> `String target) shared);
    check int "worker cannot ask for operator outcomes" 403 (fst (workspace "/latest" worker));
    check int "PAT cannot read a personal summary" 403 (fst (mine "/latest" pat));
    List.iter (fun path -> check int "latest has no timeline range" 400 (fst (workspace path admin)))
      ["/latest?webhooks=hidden";"/latest?before=cursor"; "/latest?" ^ anchor];
    let settled name =
      External_activity.observe_settlement ~base_path ~owner:(activity_owner name)
        ~approval_id:"timeline-wait" ~tool:"github_get_pr_info" ~asked_at:110. ~at:120.
        Keeper_chat_events.Answered_approve in
    settled target;
    settled stranger;
    let decisions get headers expected =
      let status, body = get "/decisions" headers in
      check int "decision history" 200 status;
      let open Yojson.Safe.Util in
      let page = Yojson.Safe.from_string body in
      check string "decision schema" "masc.tool_decisions.v1" (member "schema" page |> to_string);
      let entries = member "entries" page |> to_list in
      check (list string) "only authorized decisions" expected
        (List.map (fun row -> member "keeper" row |> to_string) entries);
      List.iter (fun row ->
        check (list string) "decision metadata only"
          ["approval_id"; "asked_at"; "id"; "keeper"; "outcome"; "tool"; "ts"]
          (List.sort String.compare (keys row));
        check string "decision outcome" "approve" (member "outcome" row |> to_string)) entries;
      entries in
    ignore (decisions mine worker [target]);
    ignore (decisions mine admin []);
    let operator_rows = decisions workspace admin [stranger] in
    let operator_cursor = Yojson.Safe.Util.(member "id" (List.hd operator_rows) |> to_string) in
    check int "operator decision cursor refused in personal history" 400
      (fst (mine ("/decisions?before=" ^ operator_cursor) worker));
    check int "decision history rejects traffic filters" 400 (fst (mine "/decisions?webhooks=hidden" worker));
    check int "member cannot read workspace decisions" 403 (fst (workspace "/decisions" worker));
    check int "a PAT cannot read personal decisions" 403 (fst (mine "/decisions" pat));
    let calls keeper = "/calls?keeper=" ^ keeper ^ "&limit=50" in
    check int "owner cannot read operator calls" 403 (fst (mine (calls stranger) worker));
    check int "administrator does not own another person's Keeper" 403 (fst (mine (calls target) admin));
    check int "repeated scope refused" 400 (fst (mine (calls target ^ "&keeper=" ^ stranger) worker));
    Fun.protect ~finally:Keeper_tool_call_log.reset_for_testing (fun () ->
      Keeper_tool_call_log.init ~base_path ();
      Keeper_tool_call_log.log_call ~keeper_name:target ~tool_name:"github_get_pr_info"
        ~input:(`Assoc ["title", `String "private input"]) ~output_text:"private output"
        ~wire_outcome:Tool_result.Ok ~duration_ms:8. ~task_id:"task-personal" ();
      Keeper_tool_call_log.flush_now ();
      let status, body = mine (calls target) worker in
      check int "owner reads call summaries" 200 status;
      let rows = Yojson.Safe.Util.(Yojson.Safe.from_string body |> member "entries" |> to_list) in
      (match rows with
      | [`Assoc fields] ->
          check (list string) "only summary fields cross the account boundary"
            ["duration_ms"; "outcome"; "task_id"; "tool"; "ts"] (List.sort String.compare (List.map fst fields));
          check bool "owner can follow the task" true (List.assoc "task_id" fields = `String "task-personal");
          check bool "outcome of the call" true (List.assoc "outcome" fields = `String "succeeded")
      | _ -> fail "expected one personal tool summary");
      (* A period reads that period's calls and says whether it held more. *)
      Keeper_tool_call_log.log_call ~keeper_name:target ~tool_name:"github_get_pr_info"
        ~input:(`Assoc []) ~output_text:"second" ~wire_outcome:Tool_result.Ok ~duration_ms:4. ();
      Keeper_tool_call_log.flush_now ();
      let until = Printf.sprintf "%.0f" (Unix.gettimeofday () +. 60.) in
      let period ?(limit = "50") from until =
        let status, body =
          mine ("/calls?keeper=" ^ target ^ "&limit=" ^ limit ^ "&from=" ^ from ^ "&until=" ^ until) worker in
        check int "owner reads a period" 200 status;
        let json = Yojson.Safe.from_string body in
        Yojson.Safe.Util.(member "entries" json |> to_list |> List.length,
                          member "window" json |> member "truncated" |> to_bool) in
      check (pair int bool) "the period holding both calls" (2, false) (period "0" until);
      check (pair int bool) "the limit keeps the newest and says the cut" (1, true) (period ~limit:"1" "0" until);
      check (pair int bool) "a period before the calls" (0, false) (period "0" "1");
      check int "a period does not open another Keeper" 403
        (fst (mine ("/calls?keeper=" ^ stranger ^ "&limit=50&from=0&until=" ^ until) worker));
      List.iter (fun query ->
        let status, body = mine (calls target ^ query) worker in
        check int ("period refused: " ^ query) 400 status;
        check string ("refusal code: " ^ query) "invalid_activity_window"
          Yojson.Safe.Util.(Yojson.Safe.from_string body |> member "code" |> to_string))
        [ "&from=1"; "&until=1"; "&from=5&until=1" ];
      check int "a repeated bound is refused" 400 (fst (mine (calls target ^ "&from=1&from=2&until=3") worker)));
    if protocol = Config.Masc_v1 then check_gate_scope ~base_path ~fx ~send ~target ~stranger;
    check int "a different signed body with the same delivery ID conflicts" 409
      (fst (post ~key:rotated (body_for protocol id "{}")));
    (* Work signed after the registration reaches the Keeper the cable names.
       Its queue holds that work alone: routing it would first route an
       earlier row still in the store. *)
    let another = "independent-delivery" in
    let status,ack = post ~key:rotated ~delivery:another (body_for protocol another payload) in
    check int "independent signed work is accepted" 202 status;
    let fresh_id = response_field "event_id" ack in
    await clock (fun () -> queued future_keeper <> []);
    check (list string) "a Keeper registered after a delivery receives only later work" [fresh_id]
      (List.map (fun (queued_id,_,_) -> queued_id) (queued future_keeper));
    (* [target]'s owner is disabled. The cable still hands [target] the next
       delivery: its grant names who [target] was when chosen, and its row is
       queued. So the delivery behind it goes on to [future_keeper], whose
       owner is active. [target] reads the body once its owner is enabled. *)
    set_active false;
    let deliver name =
      let status,ack = post ~key:rotated ~delivery:name (body_for protocol name payload) in
      check int "signed work is accepted while a recipient's owner is disabled" 202 status;
      response_field "event_id" ack in
    let holds keeper event = List.exists (fun (queued_id,_,_) -> String.equal queued_id event) (queued keeper) in
    let held = deliver "while-the-owner-is-disabled" in
    await clock (fun () -> outcomes ~cable:"accepted" held <> []);
    (match outcomes ~cable:"accepted" held with
     | [Patchbay_passage.Delivered _] -> ()
     | (_ : Patchbay_passage.outcome list) -> fail "the disabled owner's Keeper was not handed the delivery once");
    check bool "the disabled owner's Keeper holds the row" true (holds target held);
    let behind = deliver "behind-the-held-delivery" in
    await clock (fun () -> holds future_keeper behind);
    let read_body keeper event =
      Store.owned_body ~config ~access:(Lane_addon_sources.Keeper keeper) ~event_id:event
      |> ok Store.body_unread_to_string in
    check bool "the Keeper does not read the body while its owner is disabled" true
      (Option.is_none (read_body target held));
    set_active true;
    check bool "the Keeper reads the body once its owner is enabled" true
      (Option.is_some (read_body target held));
    let long = Printf.sprintf {|{"text":%S}|} (String.make Keeper_world_observation.webhook_received_max_bytes 'a') in
    let status,ack = post ~key:rotated ~delivery:"a-long-one" (body_for protocol "a-long-one" long) in
    check int "a long delivery is accepted" 202 status;
    let long_event = response_field "event_id" ack in
    await clock (fun () -> holds target long_event);
    let sentence,received = row_of ~reader:target ~held_by:target long_event in
    check bool "a long webhook stays behind its ID" true (Option.is_none received);
    check bool "and the row names that ID" true
      (match Str.search_forward (Str.regexp_string long_event) sentence 0 with
       | (_ : int) -> true
       | exception Not_found -> false))))
