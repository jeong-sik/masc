open Alcotest
open Masc
module Store = Lane_webhook_ingress_store
module H = Http_server_eio
module Config = Lane_webhook_config

let ok show = function Ok value -> value | Error error -> fail (show error)
let write path bytes =
  Fs_compat.mkdir_p (Filename.dirname path);
  Out_channel.with_open_bin path (fun ch -> output_string ch bytes)

(* Parse the real HTTP/1 wire and dispatch through the same self-authenticated
   route used by the production H1/H2 router; no listening socket is opened. *)
let request ~router ~meth ~path ~headers ~body =
  let authority = Server_request_authority.of_host_port ~host:"localhost" ~port:8935
    |> ok (fun `Malformed -> "invalid test authority") in
  Server_request_authority.with_current authority (fun () ->
    let response = Buffer.create 512 in
    let connection = Httpun.Server_connection.create (fun reqd ->
      H.Router.dispatch router (Httpun.Reqd.request reqd) (Http_reqd.of_httpun reqd)) in
    let fields = headers |> List.map (fun (key,value) -> key ^ ": " ^ value ^ "\r\n") |> String.concat "" in
    let wire = Printf.sprintf "%s %s HTTP/1.1\r\nHost: localhost:8935\r\nConnection: close\r\n%sContent-Type: application/json\r\nContent-Length: %d\r\n\r\n%s"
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
  | Standard_v1 | Github_v1 | Stripe_v1 | Slack_v1 | Discord_v1 | Linear_v1 | Hmac_sha256_v1 | Bearer_v1 ->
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
          let fields = headers |> List.map (fun (key,value) -> key ^ ": " ^ value ^ "\r\n") |> String.concat "" in
          Eio.Flow.copy_string (Printf.sprintf
            "%s %s HTTP/1.1\r\nHost: %s:%d\r\nConnection: close\r\n%sContent-Type: application/json\r\nContent-Length: %d\r\n\r\n%s"
            meth path host port fields (String.length body) body) flow;
          let reader = Eio.Buf_read.of_flow ~max_size:H.Request.max_body_bytes flow in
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

let wire protocol ~key ~delivery_id ~body ~timestamp =
  match protocol with
  | Config.Masc_v1 -> ["X-MASC-Signature","sha256=" ^ Digestif.SHA256.(to_hex (hmac_string ~key body))]
  | Standard_v1 ->
      let time = string_of_int timestamp in
      let signed = String.concat "." [delivery_id;time;body] in
      let signature = Digestif.SHA256.(to_raw_string (hmac_string ~key signed)) |> Base64.encode_string in
      ["webhook-id",delivery_id;"webhook-timestamp",time;"webhook-signature","v1," ^ signature]
  | Github_v1 ->
      ["X-GitHub-Delivery",delivery_id;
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
  | Hmac_sha256_v1 ->
      ["X-Delivery-Id",delivery_id;
       "X-Signature-256","sha256=" ^ Digestif.SHA256.(to_hex (hmac_string ~key body))]
  | Bearer_v1 ->
      ["Idempotency-Key",delivery_id;"Authorization","Bearer " ^ key]
  | Discord_v1 -> fail "discord_v1 is outbound-only"

let body_for protocol id payload =
  match protocol with
  | Config.Masc_v1 -> Printf.sprintf "{ \"delivery_id\" : %S, \"payload\" : %s }" id payload
  | Standard_v1 | Github_v1 | Stripe_v1 | Slack_v1 | Discord_v1 | Linear_v1 | Hmac_sha256_v1 | Bearer_v1 -> payload

let with_inbox_db config f =
  let module Db = Masc_sqlite3.Sqlite3 in
  let db = Db.db_open ~mode:`NO_CREATE (Store.database_path config) in
  Fun.protect ~finally:(fun () -> ignore (Db.db_close db : bool)) (fun () -> f db)

let inbox_sql config sql =
  let module Db = Masc_sqlite3.Sqlite3 in
  with_inbox_db config (fun db ->
    let rc = Db.exec db sql in
    if not (Db.Rc.is_success rc) then fail (Db.errmsg db))

let check_installed ~protocol ~await ~one_live ~reconcile clock config directory base_path =
  let installation,port,protocol_id = match protocol with
    | Config.Masc_v1 -> "relay-fixture","received","masc_v1"
    | Standard_v1 -> "vendor-monitor","incident","standard_v1"
    | Github_v1 | Stripe_v1 | Slack_v1 | Linear_v1 | Hmac_sha256_v1 | Bearer_v1 ->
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
    let timing = match protocol with
      | Config.Standard_v1 | Stripe_v1 | Slack_v1 -> "timestamp_tolerance_seconds=300\n"
      | Masc_v1 | Github_v1 | Discord_v1 | Linear_v1 | Hmac_sha256_v1 | Bearer_v1 -> "" in
    let declaration = Printf.sprintf {|id=%S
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
|} installation manifest binding protocol_id timing port in
    write (Filename.concat directory (installation ^ ".toml")) declaration;
    let secret = List.fold_left Filename.concat (Workspace.masc_dir config)
      [Keeper_secret_projection.secrets_dirname;"lane-webhooks";installation;binding;"test-signature"] in
    let replace_key key =
      write secret (match protocol with
        | Config.Standard_v1 -> "whsec_" ^ Base64.encode_string key
        | Masc_v1 | Github_v1 | Stripe_v1 | Slack_v1 | Discord_v1 | Linear_v1 | Hmac_sha256_v1 | Bearer_v1 -> key);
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
    let router = Server_routes_http_routes_lane_webhooks.add_routes (H.Router.create ()) in
    with_transport ~protocol ~clock ~router (fun send ->
    let url = "/api/v1/lane-webhooks/" ^ installation ^ "/" ^ binding in
    let payload = {|{ "actor":"spoofed-operator","target":"unrelated-reader","authority":"admin","value": 11 }|} in
    let id = "stable-provider-id" in
    let body = body_for protocol id payload in
    let now = int_of_float (Time_compat.now ()) in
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
        ~tool:"review" ~principal ~arguments:(`Assoc []) in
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
      let replacement_root = Filename.concat replacement_base ".masc/config" in
      Masc_test_deps.with_process_env "MASC_BASE_PATH" (Some replacement_base) @@ fun () ->
      Masc_test_deps.with_process_env "MASC_CONFIG_DIR" (Some replacement_root) @@ fun () ->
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
                             ~access:Lane_addon_sources.Operator_configuration ~event_id |> ok Fun.id));
        check bool "another person's Keeper of the same name cannot read the signed body" true
          (Option.is_none (Store.owned_body ~config:replacement_config ~access:(Keeper target) ~event_id
                           |> ok Fun.id))));
    let read_tool keeper =
      let tool_name = Tool_schemas_misc.misc_tool_name Misc_lane_evidence in
      let desc,args =
        match Keeper_tool_descriptor_resolution.validated_descriptor_and_input_for_tool_call
          ~tool_name ~input:(`Assoc ["webhook_event_id",`String event_id]) with
        | Some (Ok prepared) -> prepared
        | Some (Error _) -> fail "the Keeper evidence schema refused its webhook input"
        | None -> fail "the Lane evidence tool is not offered to the Keeper" in
      let ctx : Tool_misc.context = {config;agent_name="spoofed-session-name";help_schemas=[]} in
      match Tool_misc.dispatch ~lane_access:(Lane_addon_sources.Keeper keeper) ctx ~name:desc.internal_name ~args with
      | Some result -> result
      | None -> fail "the Lane evidence tool has no runtime handler" in
    (match read_tool target, read_tool stranger with
     | Tool_result.Completed result, Tool_result.Failed _ ->
         check bool "the cable's Keeper reads the original payload with that ID" true
           (Yojson.Safe.Util.member "payload" result.data = Yojson.Safe.from_string payload)
     | _ -> fail "only the Keeper the cable delivered to reads the signed body");
    let rotated = "rotated-fixture-key-with-at-least-32-bytes" in replace_key rotated;
    let second,ack = post ~key:rotated ~timestamp:(now+1) body in
    check int "a currently authenticated retry after key rotation retains original work" 202 second;
    check string "same original ID" event_id (response_field "event_id" ack);
    check string "retry state" "already_retained" (response_field "state" ack);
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
      ["webhooks=unknown"; "webhooks=hidden&webhooks=all"];
    let receipt = List.hd rows in
    check string "declared port" binding Yojson.Safe.Util.(member "label" receipt |> to_string);
    check bool "neither payload nor signature nor authority" true
      (List.for_all (fun field -> Yojson.Safe.Util.member field receipt = `Null)
         ["payload";"body";"signature";"principal";"headers";"url"]);
    let status,_ = activity (Masc_test_rbac_fixture.worker_headers fx) in
    check int "member cannot read operator traffic" 403 status;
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
    let account event =
      let body = match Authz_principal_event.to_body event with
        | Ok body -> body
        | Error _ -> fail "the principal record did not encode" in
      match Authz_zone.commit fx.zone
              { Authz_zone.author = Authz_records.Author.Authenticated (Authz_types.Principal.Human fx.admin_user_id);
                kind = Authz_record.Kind.Principal; body } with
      | Ok (_ : Authz_zone.committed) -> ()
      | Error error -> fail (Authz_zone.error_detail error) in
    account (Authz_principal_event.Disabled { user_id = fx.worker_user_id });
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
      Store.owned_body ~config ~access:(Lane_addon_sources.Keeper keeper) ~event_id:event |> ok Fun.id in
    check bool "the Keeper does not read the body while its owner is disabled" true
      (Option.is_none (read_body target held));
    account (Authz_principal_event.Enabled { user_id = fx.worker_user_id });
    check bool "the Keeper reads the body once its owner is enabled" true
      (Option.is_some (read_body target held)))))
