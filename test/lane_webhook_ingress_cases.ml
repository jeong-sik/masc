open Alcotest
open Masc
module Store = Lane_webhook_ingress_store
module Runtime = Patchbay_runtime
module H = Http_server_eio
module Config = Lane_webhook_config

let ok show = function Ok value -> value | Error error -> fail (show error)
let disk result = ok Fun.id result
let engine = ok Runtime.emit_error_to_string
let read path = In_channel.with_open_bin path In_channel.input_all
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

let cut_after_engine ~base_path =
  Eio_main.run (fun env ->
    Masc_test_deps.with_server_eio_ready @@ fun () ->
    Masc_test_deps.init_eio_clock env;
    Fs_compat.set_fs (Eio.Stdenv.fs env);
    Eio.Switch.run (fun sw ->
    Eio_context.with_test_env ~sw ~net:(Eio.Stdenv.net env) ~clock:(Eio.Stdenv.clock env)
      ~mono_clock:(Eio.Stdenv.mono_clock env) (fun () ->
    let config = Workspace.default_config base_path in
    let accept row =
      Runtime.receive_webhook_source ~config row |> engine;
      (* The child is gone after the real engine commit, before the source
         SQLite transaction can acknowledge this receipt. *)
      Unix._exit 43 in
    ignore (Store.drain ~config ~accept |> disk);
    fail "the original webhook had no pending custody to cut")))

let cut_on_schedule ~base_path ~store_path =
  Eio_main.run (fun env ->
    Masc_test_deps.with_server_eio_ready @@ fun () ->
    Masc_test_deps.init_eio_clock env;
    Fs_compat.set_fs (Eio.Stdenv.fs env);
    Eio.Switch.run (fun sw ->
    Eio_context.with_test_env ~sw ~net:(Eio.Stdenv.net env) ~clock:(Eio.Stdenv.clock env)
      ~mono_clock:(Eio.Stdenv.mono_clock env) (fun () ->
    let now_ms () = Masc_test_rbac_fixture.default_now_ms in
    let zone = Authz_zone.open_at_start ~changes:None ~now_ms
      ~log_path:(Authz_log.path_of_base_path ~base_path) ~store_path |> ok Authz_zone.open_error_to_string in
    let runtime = Runtime_account_access.Multi_account {zone;base_path;now=(fun () -> float_of_int (now_ms ()) /. 1000.)} in
    Runtime_account_access.For_testing.with_published runtime (fun () ->
      (* The store calls this after its attempted mutation and before returning
         to the Patchbay receiver. The parent checks the actual persisted schedule. *)
      Schedule_store.install_change_observer (fun ~base_path:_ -> Unix._exit 44);
      Runtime.retry_pending_deliveries ~config:(Workspace.default_config base_path) |> engine;
      fail "the original selected receiver never reached schedule publication"))))

let with_inbox_db config f =
  let module Db = Masc_sqlite3.Sqlite3 in
  let db = Db.db_open ~mode:`NO_CREATE (Store.database_path config) in
  Fun.protect ~finally:(fun () -> ignore (Db.db_close db : bool)) (fun () -> f db)

let grant_sql config sql =
  let module Db = Masc_sqlite3.Sqlite3 in
  with_inbox_db config (fun db ->
    let rc = Db.exec db sql in
    if not (Db.Rc.is_success rc) then fail (Db.errmsg db))

let admit_beside_grant ~clock ~await ~config ~grant post =
  let module Db = Masc_sqlite3.Sqlite3 in
  Eio.Switch.run (fun sw ->
    with_inbox_db config (fun reader ->
      let exec sql =
        if not (Db.Rc.is_success (Db.exec reader sql)) then fail (Db.errmsg reader) in
      exec "BEGIN";
      exec "SELECT event FROM observations LIMIT 1";
      let response = Eio.Fiber.fork_promise ~sw post in
      (* The signed POST has written to SQLite's rollback journal. This
         reader still owns its snapshot, so the writer cannot commit yet. *)
      let journal = Store.database_path config ^ "-journal" in
      await clock (fun () -> Sys.file_exists journal || Eio.Promise.is_resolved response);
      let pending = not (Eio.Promise.is_resolved response) in
      let entered, mark_entered = Eio.Promise.create () in
      let granted = Eio.Fiber.fork_promise ~sw (fun () ->
        Eio.Promise.resolve mark_entered ();
        grant ()) in
      Eio.Promise.await entered;
      exec "COMMIT";
      check bool "signed admission waited for the existing read transaction" true pending;
      Eio.Promise.await_exn granted |> disk;
      Eio.Promise.await_exn response))

let check_source_ack config event_id accepted =
  let module Db = Masc_sqlite3.Sqlite3 in
  let rows = with_inbox_db config (fun db ->
    let rows = ref [] in
    let rc = Db.exec db ~cb:(fun row _ -> rows := Array.to_list row :: !rows)
        "SELECT event,accepted FROM observations ORDER BY sequence" in
    if not (Db.Rc.is_success rc) then fail (Db.errmsg db);
    List.rev !rows) in
  check (list (list (option string))) "the original source has its exact durable ACK state"
    [[Some event_id;Some (if accepted then "1" else "0")]] rows

(* An ordinary Observe can replace a malformed state file by atomic rename.
   A directory at that pathname refuses every writer. Move and restore the
   original under the same durable lock used by real engine commits. *)
let with_unreadable_engine path f =
  let locked action =
    match File_lock_eio.with_durable_lock_observed
        ~lock_path:(File_lock_eio.lock_file_path path) action with
    | Lock_not_acquired error -> fail (File_lock_eio.durable_lock_error_to_string error)
    | Body_completed {value;release_error=None} -> value
    | Body_completed {release_error=Some error;_} -> fail (File_lock_eio.durable_lock_error_to_string error) in
  let backup = path ^ ".fixture-original" in
  let had_state = locked (fun () ->
    let exists = Sys.file_exists path in
    if exists then Unix.rename path backup;
    Unix.mkdir path 0o700;
    exists) in
  let obstructed = ref true in
  let restore () = if !obstructed then locked (fun () ->
    Unix.rmdir path;
    if had_state then Unix.rename backup path;
    obstructed := false) in
  Fun.protect ~finally:restore (fun () -> f restore)

let check_installed ~protocol ~await ~one_live ~reconcile clock config directory base_path =
  let installation,port,protocol_id = match protocol with
    | Config.Masc_v1 -> "relay-fixture","received","masc_v1"
    | Standard_v1 -> "vendor-monitor","incident","standard_v1"
    | Github_v1 | Stripe_v1 | Slack_v1 | Linear_v1 | Hmac_sha256_v1 | Bearer_v1 ->
        "vendor-monitor","incident",Config.protocol_to_string protocol
    | Discord_v1 -> fail "discord_v1 is outbound-only" in
  let binding = "incoming" and target = "hook-target" and ordinary = "native-output" in
  let future_keeper = "registered-later" in
  ignore (Workspace.init config ~agent_name:None);
  Masc_test_rbac_fixture.with_fixture ~base_path ~operator_keepers:[ordinary;"unrelated-reader";"late-reader";"active-target"] (fun fx ->
  Masc_test_rbac_fixture.create_person_keeper fx ~owner:fx.worker_user_id
    ~keeper_id:"original-webhook-recipient" ~engine_name:target;
  let state = Mcp_server.For_testing.create_state ~base_path in
  let saved = Server_auth.For_testing.snapshot_server_state () in
  Fun.protect ~finally:(fun () -> Server_auth.For_testing.restore_server_state saved) (fun () ->
    Server_auth.For_testing.restore_server_state (Some state);
    Masc_test_deps.with_server_state_ready @@ fun () ->
    let config_root = Config_dir_resolver.config_root_path_for_base_path ~base_path in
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
    let patch = Filename.concat (Filename.concat config_root "patches") "inbound.toml" in
    let cable ?(wake="carry") id output keeper = Printf.sprintf
      "[[cables]]\nid=%S\nfrom=%S\nto=%S\nwake=%S\nwhen=\"any\"\nexclude_actor=false\n"
      id ("addon:webhook-world/" ^ installation ^ ".out." ^ output) ("keeper:" ^ keeper ^ ".in.inbox") wake in
    let routes late = write patch ("[patch]\nname=\"inbound\"\ndescription=\"\"\nenabled=true\noperator_authority=false\n" ^
      cable "accepted" port target ^ cable "ordinary" "ordinary" ordinary ^ cable "future" port future_keeper ^
      (match protocol with
       | Config.Masc_v1 -> ""
       | Standard_v1 | Github_v1 | Stripe_v1 | Slack_v1 | Discord_v1 | Linear_v1 | Hmac_sha256_v1 | Bearer_v1 ->
           cable ~wake:"now" "active" port "active-target") ^
      (if late then cable "late" port "late-reader" else "")) in
    routes false;
    Runtime.register_active_config config; Runtime.install ();
    ignore (reconcile config directory);
    await clock (fun () -> Result.is_ok (Lane_webhook_binding.resolve_inbound ~config ~installation_id:installation ~binding_id:binding));
    let current = one_live config in
    let instance = Yojson.Safe.Util.(current |> member "instance_id" |> to_string) in
    await clock (fun () ->
      match Lane_addon_runtime.offer_named_observation ~config ~instance_id:instance ~request_id:"observe-normal-ports" |> disk with
      | Terminal {phase=Observed _;_} -> true
      | Terminal _ -> fail "ordinary worker observation did not commit"
      | Waiting_for_worker | Running -> false);
    let carry keeper = Runtime.carry_file_path ~config_root ~keeper_name:keeper |> disk in
    let count keeper =
      if not (Sys.file_exists (carry keeper)) then 0 else
      Yojson.Safe.Util.(Yojson.Safe.from_file (carry keeper) |> member "items" |> to_list) |> List.length in
    await clock (fun () -> count ordinary>0);
    check int "worker startup and normal Observe do not publish host-owned input" 0 (count target);
    let router = Server_routes_http_routes_lane_webhooks.add_routes (H.Router.create ()) in
    with_transport ~protocol ~clock ~router (fun send ->
    let url = "/api/v1/lane-webhooks/" ^ installation ^ "/" ^ binding in
    let payload = {|{ "actor":"spoofed-operator","target":"unrelated-reader","authority":"admin","value": 11 }|} in
    let id = "stable-provider-id" in
    let body = body_for protocol id payload in
    let now = int_of_float (Time_compat.now ()) in
    let post ?(key=key) ?(delivery=id) ?(timestamp=now) body =
      send ~meth:"POST" ~path:url ~headers:(wire protocol ~key ~delivery_id:delivery ~body ~timestamp) ~body in
    let disabled = "/api/v1/lane-webhooks/" ^ installation ^ "/never-installed" in
    check int "an undeclared connection is closed even with a neighboring valid signature" 404
      (fst (send ~meth:"POST" ~path:disabled ~headers:(wire protocol ~key ~delivery_id:id ~body ~timestamp:now) ~body));
    check int "untrusted body cannot select authority" 401 (fst (post ~key:"wrong" body));
    check bool "a rejected signature creates no receipt" false (Sys.file_exists (Store.database_path config));
    let engine_file = Runtime.state_file_path ~config_root in
    let exe = Unix.realpath Sys.executable_name in
    let recover () = Runtime.retry_pending_deliveries ~config |> engine in
    let response_field name bytes = Yojson.Safe.Util.(Yojson.Safe.from_string bytes |> member name |> to_string) in
    let event_id = with_unreadable_engine engine_file (fun restore_engine ->
      let status,ack = post body in
      check int "acknowledge original receipt even while routing is unavailable" 202 status;
      check string "first reception" "retained" (response_field "state" ack);
      let event_id = response_field "event_id" ack in
      check int "no target delivery before custody transfer" 0 (count target);
      check_source_ack config event_id false;
      grant_sql config "CREATE TRIGGER refuse_test_grant BEFORE INSERT ON keeper_receivers BEGIN SELECT RAISE(ABORT,'test grant refused'); END";
      (* No parent drainer can acknowledge this row before the child reaches
         the actual engine-commit/source-ACK cut. Other rows are unaffected. *)
      let quoted_event = String.concat "''" (String.split_on_char '\'' event_id) in
      grant_sql config ("CREATE TRIGGER refuse_test_source_ack BEFORE UPDATE OF accepted ON observations WHEN OLD.event='"
        ^ quoted_event ^ "' AND NEW.accepted=1 BEGIN SELECT RAISE(ABORT,'test source ACK refused'); END");
      Runtime_account_access.For_testing.with_published (Runtime_account_access.Host_tool {base_path}) (fun () ->
        restore_engine ();
        let child = Unix.create_process exe [|exe;"--cut-webhook-after-engine";base_path|] Unix.stdin Unix.stdout Unix.stderr in
        (match snd (Masc_test_deps.waitpid_nointr child) with Unix.WEXITED 43 -> () | _ -> fail "webhook ended outside the engine/ack boundary");
        check_source_ack config event_id false;
        grant_sql config "DROP TRIGGER refuse_test_source_ack";
        recover ();
        check_source_ack config event_id true;
        let state = Yojson.Safe.from_file engine_file |> Patchbay_engine.state_of_yojson |> disk in
        let pending = Patchbay_engine.first_source state |> Option.get in
        check string "missing trusted local accounts keeps the signed input for later selection" event_id pending.envelope.event_id);
      event_id) in
    let active_receipts () =
      let schedules = (Schedule_store.read_state_result config |> ok Schedule_store.read_error_to_string).schedules in
      schedules |> List.filter_map (fun schedule ->
        if Schedule_payload_projection.wake_keeper_name schedule <> Some "active-target" then None else
        Schedule_payload_projection.patchbay_wake_receipt schedule |> disk)
      |> List.filter (fun (receipt:Patchbay_engine.wake_receipt) -> receipt.event.event_id=event_id) in
    let solicited = `Assoc ["x-io.github.jeong-sik/masc.webhook-recipient", `Bool true] in
    let grant principal input_schema =
      Store.recipient_admission ~config ~principal ~input_schema
        ~arguments:(`Assoc ["webhook_event_id", `String event_id]) in
    (* Refuse exactly the recipient grant, leaving the verified source, engine,
       and both receiver stores healthy. No unrelated reader is authorized. *)
    recover ();
    check int "a failed grant publishes no carry" 0 (count target);
    check int "a failed grant publishes no active wake" 0 (List.length (active_receipts ()));
    check bool "the recipient cannot read before the failed grant is repaired" true
      (Store.owned_body ~config ~access:(Keeper target) ~event_id |> disk = None);
    check bool "no host admission before the cable grant" true
      (Result.is_error (grant (Keeper target) solicited));
    routes true;
    Masc_test_rbac_fixture.create_person_keeper fx ~owner:fx.worker_user_id
      ~keeper_id:"registered-after-webhook" ~engine_name:future_keeper;
    grant_sql config "DROP TRIGGER refuse_test_grant";
    let original_subject = Lane_webhook_binding.keeper_subject target |> ok Lane_webhook_binding.error_to_string in
    (* The account log itself forbids rebinding an engine name. Reopen the
       real persisted delivery with a different isolated account zone which
       uses the same spelling for a distinct Person Keeper. *)
    let replacement_base = Filename.temp_dir "webhook-reopened-account-" "" |> Unix.realpath in
    Fun.protect ~finally:(fun () -> Fs_compat.remove_tree replacement_base) (fun () ->
      Masc_test_deps.with_private_home ~root:replacement_base @@ fun () ->
      let replacement_root = Filename.concat replacement_base ".masc/config" in
      Masc_test_deps.with_process_env "MASC_BASE_PATH" (Some replacement_base) @@ fun () ->
      Masc_test_deps.with_process_env "MASC_CONFIG_DIR" (Some replacement_root) @@ fun () ->
      let replacement_config = Workspace.default_config replacement_base in
      (* Recovery reads all participating producers, including the workspace
         Task backlog. Create the replacement workspace before restoring its
         old receiver records, just as for the original account above. *)
      ignore (Workspace.init replacement_config ~agent_name:None);
      let database = Store.database_path replacement_config in
      Fs_compat.mkdir_p (Filename.dirname database);
      (* SQLite's own snapshot includes committed WAL contents. Restore the
         existing private evidence and exact pending recipients, not an account
         log or authority invented for the original workspace. *)
      let quoted = String.concat "''" (String.split_on_char '\'' database) in
      grant_sql config ("VACUUM INTO '" ^ quoted ^ "'");
      Unix.chmod database 0o600;
      write (Runtime.state_file_path ~config_root:replacement_root) (read engine_file);
      Masc_test_rbac_fixture.with_fixture ~base_path:replacement_base (fun replacement ->
        Masc_test_rbac_fixture.create_person_keeper replacement ~owner:replacement.admin_user_id
          ~keeper_id:"other-webhook-recipient" ~engine_name:target;
        let other = Lane_webhook_binding.keeper_subject target |> ok Lane_webhook_binding.error_to_string in
        check bool "the re-opened name has another immutable recipient" true (other <> original_subject);
        Runtime.retry_pending_deliveries ~config:replacement_config |> engine;
        let replacement_carry = Runtime.carry_file_path ~config_root:replacement_root ~keeper_name:target |> disk in
        check bool "the replacement account cannot take the restored selected carry" false (Sys.file_exists replacement_carry);
        check bool "a failed grant never lets the new account read the restored signed body" true
          (Store.owned_body ~config:replacement_config ~access:(Keeper target) ~event_id |> disk = None)));
    check int "testing a restored account did not publish the original carry" 0 (count target);
    (match protocol with
     | Config.Masc_v1 -> ()
     | Standard_v1 | Github_v1 | Stripe_v1 | Slack_v1 | Discord_v1 | Linear_v1 | Hmac_sha256_v1 | Bearer_v1 ->
         let args = [|exe;"--cut-webhook-on-schedule";base_path;fx.store_path|] in
         let child = Unix.create_process exe args Unix.stdin Unix.stdout Unix.stderr in
         (match snd (Masc_test_deps.waitpid_nointr child) with Unix.WEXITED 44 -> () | _ -> fail "original wake did not reach the schedule store");
         check int "schedule was committed at the child cut" 1 (List.length (active_receipts ()));
         let current = Store.owned_body ~config ~access:(Keeper "active-target") ~event_id |> disk |> Option.get in
         check string "signed body is already readable at the instant the active wake becomes visible" body (snd current));
    recover (); recover ();
    let row,raw = Store.owned_body ~config ~access:(Keeper target) ~event_id |> disk |> Option.get in
    check bool "an unrelated export gets no extra fields" true (grant (Keeper target) (`Assoc []) = Ok None);
    check bool "an installation owner is not a Keeper delivery" true
      (Result.is_error (grant Operator solicited));
    check bool "a different Keeper does not inherit the cable" true
      (Result.is_error (grant (Keeper future_keeper) solicited));
    let principal = Lane_addon_call_context.Keeper target in
    let admission = match grant principal solicited with
      | Ok admission -> admission
      | Error _ -> fail "the original concrete recipient was refused" in
    let envelope = Lane_addon_call_context.to_json_with_admission ~admission
        ~tool:"review" ~principal ~arguments:(`Assoc []) in
    let decoded = Lane_addon_call_context.of_json envelope |> disk in
    check (option string) "the private envelope pins the delivered event" (Some event_id)
      decoded.webhook_event_id;
    let event = Store.envelope row |> disk in
    (match protocol,active_receipts () with
     | Config.Masc_v1,[] -> ()
     | (Standard_v1 | Github_v1 | Stripe_v1 | Slack_v1 | Discord_v1 | Linear_v1 | Hmac_sha256_v1 | Bearer_v1),[receipt] ->
         check string "the TCP delivery creates the deployed wake-now scheduler payload" "active" receipt.primary.ref_cable_id;
         check string "the primary belongs to the installed patch" "inbound" receipt.primary.ref_patch_id;
         (* [active_via] contains only secondary active cables. The primary
            is admitted separately by the real scheduled-wake consumer. *)
         check int "one cable creates no secondary delivery" 0 (List.length receipt.also_via);
         check int "the primary is not a fabricated secondary active route" 0 (List.length receipt.active_via);
         check bool "the scheduled input retains the exact verified producer and output" true
           (receipt.event.event_id=event.event_id && receipt.event.source=event.source
            && receipt.event.subject_key=event.subject_key && receipt.event.fact=event.fact
            && receipt.event.refs=event.refs && receipt.event.actor=event.actor);
         let admitted = Patchbay_engine.admitted_causes ~keeper_name:"active-target" ~active:true receipt in
         let expected : Patchbay_signal.causal_root =
           {root_event_id=event_id;revision_digest=Patchbay_signal.envelope_revision_digest event;
            visits=[{patch_id="inbound";cable_id="active";recipient=Keeper_visit "active-target"}]} in
         check bool "scheduled admission visits only its actual primary and recipient" true (admitted=[expected])
     | _ -> fail "the configured active Keeper did not receive exactly the original scheduled event");
    check int "one actual Keeper receipt after two recoveries" 1 (count target);
    check int "a Keeper registered after selection cannot get past work" 0 (count future_keeper);
    check int "untrusted target never receives input" 0 (count "unrelated-reader");
    let entry = Yojson.Safe.Util.(Yojson.Safe.from_file (carry target) |> member "items" |> to_list) |> List.hd in
    check string "carry retains the original signed event" event_id (Yojson.Safe.Util.(entry |> member "event_id" |> to_string));
    let carried_roots = Yojson.Safe.Util.member "causes" entry |> Patchbay_engine.causal_roots_of_yojson |> disk in
    check bool "carry preserves the source without claiming an active visit" true
      (carried_roots=Patchbay_engine.roots_of_event event);
    check string "the actual recipient reads exact original bytes" body raw;
    check bool "a different Keeper cannot read the body" true
      (Store.owned_body ~config ~access:(Keeper "unrelated-reader") ~event_id |> disk = None);
    let read_tool keeper =
      let tool_name = Tool_schemas_misc.misc_tool_name Misc_lane_evidence in
      let desc,args =
        match Keeper_tool_descriptor_resolution.validated_descriptor_and_input_for_tool_call
          ~tool_name ~input:(`Assoc ["webhook_event_id",`String event_id]) with
        | Some (Ok prepared) -> prepared
        | Some (Error _) -> fail "the canonical Keeper evidence schema refused its webhook input"
        | None -> fail "the canonical Lane evidence tool is not offered to the Keeper" in
      let ctx : Tool_misc.context = {config;agent_name="spoofed-session-name";help_schemas=[]} in
      match Tool_misc.dispatch ~lane_access:(Lane_addon_sources.Keeper keeper) ctx ~name:desc.internal_name ~args with
      | Some result -> result
      | None -> fail "the canonical Lane evidence tool has no runtime handler" in
    (match read_tool target, read_tool "unrelated-reader" with
     | Tool_result.Completed result, Tool_result.Failed _ ->
         check bool "the real Keeper tool returns the original application payload" true
           (Yojson.Safe.Util.member "payload" result.data = Yojson.Safe.from_string payload)
     | _ -> fail "scoped Keeper runtime evidence dispatch did not follow the actual recipient");
    check (option string) "client payload does not supply a MASC actor" None event.actor;
    (match event.refs with
     | [reference] ->
         let empty = Workspace.default_config (Filename.concat base_path "unrelated-empty-workspace") in
         check bool "a direct webhook cannot publish if its original source store is lost" true
           (Result.is_error (Store.grant_keeper ~config:empty ~keeper:target ~expected_principal:(Some original_subject) event));
         check bool "Fusion keeps a missing original output eligible for recovery" true
           (Result.is_error (Store.read_event_ref ~decode:Lane_webhook_wire.payload
             ~config:empty ~event reference));
         let other = {event with event_id="different-native-observation";
           refs=[{reference with revision_digest="an independent revision"}];
           causes=[{Patchbay_signal.root_event_id=event_id;revision_digest=Patchbay_signal.envelope_revision_digest event;visits=[]}]} in
         check bool "a prior cause cannot grant an unrelated output or block independent delivery"
           true (Store.grant_keeper ~config:empty ~keeper:target ~expected_principal:None other=Ok ());
         check bool "a different native output has no dependency on the webhook store" true
           (Store.read_event_ref ~decode:Lane_webhook_wire.payload
              ~config:empty ~event:other (List.hd other.refs) = Ok None);
         let data = Store.read_ref ~decode:Lane_webhook_wire.payload ~config reference |> disk |> Option.get in
         check string "real host dereference of the actual producer" installation (Yojson.Safe.Util.(data |> member "installation_id" |> to_string));
         check bool "the verified payload survives the process exit" true
           (Yojson.Safe.Util.member "payload" data = Yojson.Safe.from_string payload)
     | _ -> fail "one native Add-on reference required");
    let admin = Masc_test_rbac_fixture.admin_headers fx in
    let status,history = send ~meth:"GET" ~path:("/api/v1/lane-webhook-receipts/" ^ event_id ^ "/body")
      ~headers:admin ~body:"" in
    check int "receipt's installation operator reads through the actual HTTP route" 200 status;
    check string "HTTP wire returns identical signed bytes" body history;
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
    recover ();
    check int "a cable installed later cannot receive the old delivery" 0 (count "late-reader");
    check int "replay through TCP does not add another schedule for the original event"
      (match protocol with
       | Config.Masc_v1 -> 0
       | Standard_v1 | Github_v1 | Stripe_v1 | Slack_v1 | Discord_v1 | Linear_v1 | Hmac_sha256_v1 | Bearer_v1 -> 1)
      (List.length (active_receipts ()));
    check int "a different signed body with the same delivery ID conflicts" 409
      (fst (post ~key:rotated (body_for protocol id "{}")));
    let another = "independent-delivery" in
    let status,ack =
      admit_beside_grant ~clock ~await ~config
        ~grant:(fun () -> Store.grant_keeper ~config ~keeper:target
          ~expected_principal:(Some original_subject) event)
        (fun () -> post ~key:rotated ~delivery:another (body_for protocol another payload)) in
    check int "independent signed work is accepted" 202 status;
    let fresh_id = response_field "event_id" ack in
    check bool "independent work has its own source receipt" true (fresh_id <> event_id);
    let contains_fresh keeper =
      let carry_path = carry keeper in
      Sys.file_exists carry_path &&
      List.exists (fun item -> Yojson.Safe.Util.(item |> member "event_id" |> to_string) = fresh_id)
        Yojson.Safe.Util.(Yojson.Safe.from_file carry_path |> member "items" |> to_list) in
    recover ();
    await clock (fun () -> contains_fresh future_keeper && contains_fresh "late-reader");
    check int "a newly registered Keeper can receive independent signed work" 1 (count future_keeper);
    check int "newly configured cable receives a fresh delivery" 1 (count "late-reader"))))
