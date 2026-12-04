(* The operator's private read of a Keeper's personal Memory through the
   mounted route: who may read it, what a row carries, and that the ordinary
   fact read does not carry it. *)

open Alcotest
open Masc
module Http = Http_server_eio
module Types = Keeper_memory_os_types
module Tui_wire = Masc_tui_protocol.Wire_personal_memory
module Cleanup = Server_dashboard_http_keeper_memory_cleanup

let () = Mirage_crypto_rng_unix.use_default ()

let keeper_name = "personal-keeper"
let ordinary_claim = "the port is 8935"
let personal_claim = "reply to this account in Korean"
let account_id = "900000000000000001"
let channel_id = "900000000000000002"
let guild_id = "900000000000000003"
let message_id = "900000000000000004"
let personal_path = "/api/v1/keepers/" ^ keeper_name ^ "/memory/personal"
let facts_path = "/api/v1/keepers/" ^ keeper_name ^ "/memory-facts"

let require_ok error = function
  | Ok value -> value
  | Error value -> fail (error value)
;;

let contains ~needle haystack =
  let wanted = String.length needle and length = String.length haystack in
  let rec at index =
    index + wanted <= length
    && (String.equal (String.sub haystack index wanted) needle || at (index + 1))
  in
  at 0
;;

let loopback_request_authority () =
  match Server_request_authority.of_host_port ~host:"127.0.0.1" ~port:8935 with
  | Ok authority -> authority
  | Error `Malformed -> fail "failed to construct loopback request authority"
;;

(* One bodiless request through an HTTP/1 server connection: status and the
   whole answer. *)
let exchange ~handler raw_request =
  Server_request_authority.with_current (loopback_request_authority ()) (fun () ->
    let output = Buffer.create 1024 in
    let connection = Httpun.Server_connection.create handler in
    let input =
      Bigstringaf.of_string ~off:0 ~len:(String.length raw_request) raw_request
    in
    ignore
      (Httpun.Server_connection.read_eof connection input ~off:0
         ~len:(Bigstringaf.length input)
        : int);
    let rec drain () =
      match Httpun.Server_connection.next_write_operation connection with
      | `Write iovecs ->
        let written =
          List.fold_left
            (fun total (iov : Bigstringaf.t Httpun.IOVec.t) ->
               Buffer.add_string output
                 (Bigstringaf.substring iov.buffer ~off:iov.off ~len:iov.len);
               total + iov.len)
            0 iovecs
        in
        Httpun.Server_connection.report_write_result connection (`Ok written);
        drain ()
      | `Yield | `Close _ -> ()
    in
    drain ();
    let raw = Buffer.contents output in
    let status = int_of_string (List.nth (String.split_on_char ' ' raw) 1) in
    status, raw)
;;

let request ~router ?(headers = []) ?(body = "") meth path =
  let extra_headers =
    List.map (fun (k, v) -> Printf.sprintf "%s: %s\r\n" k v) headers
    |> String.concat ""
  in
  exchange
    ~handler:(fun reqd ->
      Http.Router.dispatch router (Httpun.Reqd.request reqd) (Http_reqd.of_httpun reqd))
    (Printf.sprintf "%s %s HTTP/1.1\r\nHost: 127.0.0.1:8935\r\n%sContent-Length: %d\r\n\r\n%s"
       meth path extra_headers (String.length body) body)
;;

let get ~router ?headers path =
  request ~router ?headers "GET" path
;;

let body_text raw =
  let rec offset index =
    if index + 4 > String.length raw
    then fail ("no HTTP body: " ^ raw)
    else if String.equal (String.sub raw index 4) "\r\n\r\n"
    then index + 4
    else offset (index + 1)
  in
  let start = offset 0 in
  String.sub raw start (String.length raw - start)
;;

let json_body raw = Yojson.Safe.from_string (body_text raw)

let scope_json =
  `Assoc
    [ ( "account"
      , `Assoc
          [ "kind", `String "discord_user"
          ; "version", `Int 1
          ; "user_id", `String account_id
          ] )
    ; ( "destination"
      , `Assoc
          [ "kind", `String "discord"
          ; "guild_id", `String guild_id
          ; "channel_id", `String channel_id
          ] )
    ]
;;

let observation () =
  let scope = require_ok Fun.id (Connector_memory_scope.of_json scope_json) in
  match Types.personal_observation ~scope ~message_ids:[ message_id ] with
  | Some observation -> observation
  | None -> fail "invalid personal observation fixture"
;;

let write_fixture_memory (config : Workspace.config) ~name write =
  let writers =
    match Keeper_memory_writers.find ~base_path:config.base_path with
    | Some writers -> writers
    | None -> fail "the workspace has no Memory writers"
  in
  match Librarian_writers.write writers name ~by:Librarian_effects.Keeper ~trace:"turn-1" write with
  | Written (_ : Librarian_log.commit) -> ()
  | Already_held | Already_done | Already_absent | Refused _ | Not_a_snapshot _
  | Unavailable _ -> fail ("the fixture memory write failed for " ^ name)
;;

let remember_memory config ~name ~claim ~basis =
  write_fixture_memory config ~name (Remember { claim; category = Types.Preference; basis })
;;

let supersede_fixture_memory config ~name ~old ~claim =
  write_fixture_memory config ~name
    (Supersede { old; claim; category = Types.Preference; basis = Types.Observed Types.Transcript })
;;

let compact_past_snapshot (config : Workspace.config) ~name ~snapshot_sha256 ~snapshot_revision =
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.base_path in
  let turns_dir = Workspace.keepers_runtime_dir config in
  let now = Time_compat.now () in
  let store = require_ok (fun _ -> "read fixture memory store")
      (Librarian_store.boot ~memory_dir:keepers_dir ~turns_dir ~keeper_id:name ~at:now) in
  let _, compacted_lines = require_ok (fun _ -> "compact fixture memory store")
      (Librarian_store.compact_log store ~at:now) in
  check bool "compaction rewrote multiple journal rows" true (compacted_lines > 1);
  let log_path = Librarian_log_store.path_for_keepers_dir ~keepers_dir ~keeper_id:name in
  match require_ok (fun _ -> "read compacted active journal") (Librarian_log_store.read_tail log_path) with
  | Nothing_written -> fail "compaction must write a checkpoint"
  | Written { last_at; last; _ } ->
    check int "the checkpoint is the only active journal row" 0 last_at;
    match last with
    | Started _ -> fail "compaction must write a committed checkpoint"
    | Committed checkpoint ->
      check bool "the active journal holds a checkpoint" true
        (match checkpoint.cause with
         | Checkpoint _ -> true
         | Direct _ | Adopt _ | Read _ | Make_room _ | Skip _ | Molt_and_synthesize _ -> false);
      check bool "the checkpoint replaced the captured generation with a newer one" true
        (checkpoint.revision > snapshot_revision && checkpoint.after <> snapshot_sha256)
;;

(* One ordinary and one personal fact, written by the Keeper's Memory writer. *)
let seed ?(name = keeper_name) config =
  remember_memory config ~name ~claim:ordinary_claim ~basis:(Types.Observed Types.Transcript);
  remember_memory config ~name ~claim:personal_claim
    ~basis:(Types.Observed (Types.Personal (observation ())))
;;

let with_fixture f =
  Masc_test_deps.with_process_env Env_config_core.base_path_env_key None @@ fun () ->
  Masc_test_deps.with_process_env Env_config_core.config_dir_env_key None @@ fun () ->
  let base_path = Filename.temp_dir "personal-memory-http" "" in
  let previous = Server_auth.For_testing.snapshot_server_state () in
  Config_dir_resolver.reset ();
  Fun.protect
    ~finally:(fun () ->
      Server_auth.For_testing.restore_server_state previous;
      Config_dir_resolver.reset ();
      Fs_compat.clear_fs ();
      Fs_compat.remove_tree base_path)
    (fun () ->
       Eio_main.run @@ fun env ->
       Fs_compat.set_fs (Eio.Stdenv.fs env);
       Masc_test_rbac_fixture.with_fixture ~base_path ~operator_keepers:[ keeper_name ] @@ fun fx ->
       Eio.Switch.run @@ fun sw ->
       let state = Mcp_server.For_testing.create_state ~base_path in
       let config = Mcp_server.workspace_config state in
       ignore (Workspace.init config ~agent_name:None : string);
       Server_auth.For_testing.restore_server_state (Some state);
       let admin = Masc_test_rbac_fixture.admin_headers fx in
       let worker = Masc_test_rbac_fixture.pat_headers fx.worker_pat in
       Masc_test_deps.ensure_memory_writer ~sw ~config keeper_name;
       seed config;
       let router =
         Server_routes_http_routes_dashboard.add_routes ~sw ~clock:(Eio.Stdenv.clock env)
           (Http.Router.create ())
       in
       f ~base_path:config.base_path ~router ~fx ~admin ~worker)
;;

let test_only_an_admin_token_reads () =
  with_fixture @@ fun ~base_path:_ ~router ~fx ~admin:_ ~worker ->
  List.iter
    (fun (label, headers, expected) ->
       let status, raw = get ~router ~headers personal_path in
       check int label expected status;
       check bool (label ^ " carries no claim") false
         (contains ~needle:personal_claim raw))
    [ "no credential", [], 401
    ; "unknown bearer", [ "authorization", "Bearer invalid" ], 401
    ; "worker PAT", worker, 403
    ; "admin PAT", Masc_test_rbac_fixture.pat_headers fx.admin_pat, 403
    ; "player credential", Masc_test_rbac_fixture.player_credential_headers fx.player_credential, 403
    ]
;;

(* Multi-account RBAC ignores legacy auth_config.json toggles so an unprotected
   legacy config never serves personal rows to anonymous or non-session callers. *)
let test_an_unprotected_workspace_reads_nothing () =
  with_fixture @@ fun ~base_path ~router ~fx ~admin:_ ~worker ->
  List.iter
    (fun (label, config) ->
       Auth.save_auth_config base_path config;
       List.iter
         (fun (who, headers, expected) ->
            let status, raw = get ~router ~headers personal_path in
            check int (label ^ ": " ^ who) expected status;
            check bool (label ^ ": " ^ who ^ " carries no claim") false
              (contains ~needle:personal_claim raw))
         [ "anonymous", [], 401
         ; "worker PAT", worker, 403
         ; "admin PAT", Masc_test_rbac_fixture.pat_headers fx.admin_pat, 403
         ])
    [ "auth disabled", { Masc_domain.default_auth_config with enabled = false }
    ; ( "token not required"
      , { Masc_domain.default_auth_config with enabled = true; require_token = false } )
    ]
;;

let test_another_workspace_is_refused () =
  with_fixture @@ fun ~base_path:_ ~router ~fx:_ ~admin ~worker:_ ->
  let status, raw =
    get ~router ~headers:admin
      (personal_path ^ "?expected_base_path=%2Felsewhere&expected_masc_root=%2Felsewhere")
  in
  check int "bound to another workspace" 409 status;
  check bool "carries no claim" false (contains ~needle:personal_claim raw)
;;

let occurrences ~needle haystack =
  let wanted = String.length needle and length = String.length haystack in
  let rec count index found =
    if index + wanted > length
    then found
    else if String.equal (String.sub haystack index wanted) needle
    then count (index + wanted) (found + 1)
    else count (index + 1) found
  in
  count 0 0
;;

let test_the_row_carries_account_destination_and_evidence () =
  with_fixture @@ fun ~base_path ~router ~fx:_ ~admin ~worker:_ ->
  Keeper_connector_names.remember
    ~base_dir:base_path
    ~connector:Channel_gate_discord_state.channel
    ~scope:Keeper_connector_names.Person
    ~id:account_id
    ~name:"person one"
    ();
  let status, raw = get ~router ~headers:admin personal_path in
  check int "admin reads" 200 status;
  let headers = String.lowercase_ascii raw in
  check int "one cache policy" 1 (occurrences ~needle:"cache-control:" headers);
  check bool "the answer is not cached" true
    (contains ~needle:"cache-control: no-store" headers);
  check bool "no validator" false (contains ~needle:"etag:" headers);
  let open Yojson.Safe.Util in
  let body = json_body raw in
  check string "keeper" keeper_name (body |> member "keeper" |> to_string);
  check bool "present" true (body |> member "present" |> to_bool);
  match body |> member "facts" |> to_list with
  | [ fact ] ->
    check string "id" "sha256-personal:"
      (String.sub (fact |> member "memory_id" |> to_string) 0
         (String.length "sha256-personal:"));
    check string "account" account_id (fact |> member "account" |> member "user_id" |> to_string);
    check string "seen account name" "person one" (fact |> member "account_name" |> to_string);
    check (option string) "unseen server name" None
      (fact |> member "server_name" |> to_string_option);
    check (option string) "unseen channel name" None
      (fact |> member "channel_name" |> to_string_option);
    check string "connector kind" "discord_user"
      (fact |> member "account" |> member "kind" |> to_string);
    check string "guild" guild_id
      (fact |> member "conversation" |> member "guild_id" |> to_string);
    check string "channel" channel_id
      (fact |> member "conversation" |> member "channel_id" |> to_string);
    check string "claim" personal_claim (fact |> member "claim" |> to_string);
    check (list string) "evidence" [ message_id ]
      (fact |> member "evidence_message_ids" |> to_list |> List.map to_string)
  | [] | _ :: _ :: _ -> fail "one personal fact, and no ordinary one"
;;

let test_the_ordinary_read_does_not_carry_it () =
  with_fixture @@ fun ~base_path:_ ~router ~fx:_ ~admin ~worker:_ ->
  let status, raw = get ~router ~headers:admin facts_path in
  check int "admin reads ordinary facts" 200 status;
  check bool "the ordinary claim is there" true (contains ~needle:ordinary_claim raw);
  check bool "the personal claim is not" false (contains ~needle:personal_claim raw);
  check bool "the account id is not" false (contains ~needle:account_id raw)
;;

let test_folded_retraction_on_facts_route () =
  with_fixture @@ fun ~base_path ~router ~fx:_ ~admin ~worker:_ ->
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let log_path = Librarian_log_store.path_for_keepers_dir ~keepers_dir ~keeper_id:keeper_name in
  let archive_path = Librarian_log_store.archive_path_of_log_path log_path in
  let history = require_ok Private_jsonl_scan.error_to_string (Librarian_archive.history log_path) in
  let last = List.hd (List.rev history.changes) in
  let fact = history.changes
    |> List.concat_map (fun (c : Librarian_memory_change.t) -> c.added)
    |> List.find Types.is_ordinary in
  let change i added removed =
    { last with seq = last.seq + i; revision = last.revision + i; added; removed }
  in
  let retract = Librarian_effects.Retracted { by = Keeper; reason = "correct fact" } in
  let read () = require_ok Private_jsonl_scan.error_to_string (Librarian_archive.history log_path) in
  let write h = require_ok Fun.id (Librarian_archive.write_history ~archive_path h) in
  let check_receipt label expected =
    let status, raw = get ~router ~headers:admin facts_path in
    check int label 200 status;
    let open Yojson.Safe.Util in
    let body = json_body raw in
    let row = body |> member "ordinary" |> member "facts" |> to_list
      |> List.find (fun row -> row |> member "claim" |> to_string = ordinary_claim) in
    let receipt = Keeper_memory_id_history.of_history ~memory_id:(Types.memory_id fact) (read ()) in
    check int (label ^ " receipt") expected receipt.retracted;
    check int (label ^ " HTTP") receipt.retracted (row |> member "events" |> member "retracted_count" |> to_int);
    check bool (label ^ " exact") true (body |> member "events_read_error" = `Null)
  in
  let width = Librarian_archive.max_detailed_rows in
  let filler first = List.init width (fun i -> change (first + i) [] []) in
  let readd first = [change first [] [fact, retract]; change (first + 1) [fact] []] in
  let append changes =
    let h = read () in
    write { h with changes = h.changes @ changes }
  in
  append (readd 1);
  check_receipt "before fold" 1;
  append (filler 3);
  check_receipt "folded re-add" 1;
  append (readd (width + 3));
  check_receipt "second retraction" 2;
  append (filler (width + 5));
  check_receipt "second fold" 2;
  let folded = read () in
  let expected_partial_error =
    Some "older history was folded without complete retraction counts"
  in
  let open Yojson.Safe.Util in
  let check_lower_bound label =
    let status, raw = get ~router ~headers:admin facts_path in
    check int (label ^ " status") 200 status;
    check (option string) (label ^ " error") expected_partial_error
      (json_body raw |> member "events_read_error" |> to_string_option)
  in
  write { folded with id_counts = None };
  check_lower_bound "missing counters";
  (* Re-compacting a legacy fold without counters stores a lower-bound counter
     row; the facts route must still disclose incomplete retraction counts. *)
  append (filler ((2 * width) + 5));
  let recompacted = read () in
  check bool "re-compacting legacy fold stores counter row" true
    (Option.is_some recompacted.id_counts);
  (match recompacted.id_counts with
   | Some counts ->
     check bool "re-compacted legacy counters remain a lower bound" true
       counts.lower_bound
   | None -> fail "re-compacting legacy fold did not persist id_counts");
  check_lower_bound "re-compacted legacy fold";
  (* If an older writer advanced folded.through_seq without advancing the stored
     counter row, both the persisted state and a subsequent refold must still
     disclose incomplete retraction counts over HTTP. *)
  let boundary, tail_changes =
    match folded.folded, folded.changes with
    | Some boundary, _ :: tail_changes -> boundary, tail_changes
    | None, _ | _, [] -> fail "expected folded boundary and detailed changes"
  in
  let behind_fold =
    { folded with
      folded = Some { boundary with through_seq = boundary.through_seq + 1 }
    ; changes = tail_changes
    }
  in
  write behind_fold;
  check_lower_bound "counter row behind folded boundary";
  let more = List.init 5 (fun i -> change ((2 * width) + 5 + i) [] []) in
  write { behind_fold with changes = tail_changes @ more };
  check_lower_bound "refolded behind counter row"
;;

(* The retraction route's handler, given the body the terminal client builds.
   The handler takes the body as read, so the request line carries none. *)
let post_retraction ~state ~actor (request : Tui_wire.retraction_request) =
  let path = Tui_wire.retraction_path ~keeper:request.keeper in
  let target =
    match Cleanup.route path with
    | Some target -> target
    | None -> fail "the client's retraction path is not a route"
  in
  let status, raw =
    exchange
      ~handler:(fun reqd ->
        Cleanup.handle_post state ~actor (Httpun.Reqd.request reqd)
          (Http_reqd.of_httpun reqd) target
          (Yojson.Safe.to_string (Tui_wire.retraction_body request)))
      (Printf.sprintf "POST %s HTTP/1.1\r\nHost: 127.0.0.1:8935\r\nContent-Length: 0\r\n\r\n" path)
  in
  Tui_wire.retraction_of_response request ~status ~body:(body_text raw)
;;

(* The terminal client reads through one route and retracts through the other.
   Its codec is held to what they really answer. *)
let test_the_terminal_client_reads_and_retracts () =
  with_fixture @@ fun ~base_path:_ ~router ~fx ~admin ~worker ->
  let actor = Masc_test_rbac_fixture.admin_actor fx in
  let state =
    match Server_auth.For_testing.snapshot_server_state () with
    | Some state -> state
    | None -> fail "the fixture has no server state"
  in
  let read headers =
    let status, raw = get ~router ~headers (Tui_wire.path ~keeper:keeper_name) in
    Tui_wire.read_of_response ~keeper:keeper_name ~status ~body:(body_text raw)
  in
  let fact =
    match read admin with
    | Ok (Tui_wire.Snapshot { facts = [ fact ]; revision = _ }) -> fact
    | Ok _ | Error _ -> fail "the client did not read the one personal fact"
  in
  check string "account" account_id fact.account_id;
  check (option string) "guild" (Some guild_id) fact.guild_id;
  check string "channel" channel_id fact.channel_id;
  check string "claim" personal_claim fact.claim;
  check (list string) "evidence" [ message_id ] fact.evidence_message_ids;
  (match read worker with
   | Error (Tui_wire.Refused Tui_wire.Not_permitted) -> ()
   | Ok _ | Error _ -> fail "a worker is not told it is not permitted");
  let reason =
    match Tui_wire.reason_of_input "wrong account" with
    | Some reason -> reason
    | None -> fail "the reason was refused"
  in
  let request : Tui_wire.retraction_request =
    { keeper = keeper_name; plan_id = "tui-retract-fixture"; memory_id = fact.memory_id
    ; reason
    }
  in
  (match post_retraction ~state ~actor request with
   | Tui_wire.Retracted { removed_memory_ids; _ } ->
     check bool "the fact left Memory" true (List.mem fact.memory_id removed_memory_ids)
   | Tui_wire.Not_current | Tui_wire.Rejected _ | Tui_wire.Not_taken _
   | Tui_wire.Unconfirmed _ -> fail "the client did not read a retraction");
  (match read admin with
   | Ok (Tui_wire.Snapshot { facts = []; revision = _ }) -> ()
   | Ok _ | Error _ -> fail "the retracted fact is still listed");
  match post_retraction ~state ~actor request with
  | Tui_wire.Not_current -> ()
  | Tui_wire.Retracted _ | Tui_wire.Rejected _ | Tui_wire.Not_taken _
  | Tui_wire.Unconfirmed _ -> fail "sending it again does not read as not current"
;;

let test_memory_postcards () =
  let module Cards = Server_dashboard_http_keeper_memory_postcards in
  with_fixture @@ fun ~base_path ~router ~fx ~admin ~worker ->
  let state = Option.get (Server_auth.For_testing.snapshot_server_state ()) in
  let memory_id =
    let _, raw = get ~router ~headers:admin personal_path in
    let open Yojson.Safe.Util in
    json_body raw |> member "facts" |> index 0 |> member "memory_id" |> to_string
  in
  let postcard_path keeper id = "/api/v1/keepers/" ^ keeper ^ "/memory/" ^ Uri.pct_encode id ^ "/postcards" in
  let path = postcard_path keeper_name memory_id in
  let target = Option.get (Cards.route path) in
  let first = "65bc6f80-4d6f-47cb-814d-406096c65431" in
  let second = "0cd8e6a6-43c6-4e61-8ae8-92c4fbf8e3e6" in
  let third = "532cc8f3-a2d6-43e6-83d0-5523d84ede17" in
  let uncertain = "f87f4d56-faf9-4f1c-bf87-556a0736526e" in
  let retryable = "cb580453-06d1-4b56-986b-14d837670643" in
  let late_result = "d73c7c10-cf40-4053-824c-1dd97e320b2e" in
  let late_reply = "b26660a5-ab62-4bfa-b602-a48cc1812ef8" in
  let image id = path ^ "/" ^ id ^ "/image" in
  let body id = Yojson.Safe.to_string (`Assoc [ "version_id", `String id ]) in
  let png_a = Base64.decode_exn
      "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGP4z8AAAAMBAQDJ/pLvAAAAAElFTkSuQmCC" in
  let png_b = Base64.decode_exn
      "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=" in
  let mutate = request ~router ~headers:(Masc_test_rbac_fixture.admin_headers ~unsafe:true fx) in
  let render ?(target = target) ?(claim = personal_claim) ?refuse_on
      ?(refuse_when = fun () -> false)
      ?(before_dispatch = Fun.id) ?send_failure ?(expect_send = true) id bytes during =
    let drawn = ref false in
    let sent = ref false in
    let render ~authority ~base_path:base ~keeper ~reserve_dispatch ~read_claim () =
      (match authority with
       | Keeper_generate_image.Operator -> ()
       | Keeper_generate_image.Personal _ -> fail "operator Keeper rendered on a personal runtime");
      check string "workspace" base_path base;
      check string "keeper" keeper_name keeper;
      drawn := true;
      match reserve_dispatch () with
      | Error reason -> Error (Keeper_generate_image.Dispatch_refused reason)
      | Ok () ->
        before_dispatch ();
        match read_claim () with
        | Error reason -> Error (Keeper_generate_image.Memory_read_refused reason)
        | Ok resolved_claim ->
          sent := true;
          check string "selected memory" claim resolved_claim;
          during ();
          match send_failure with
          | None -> Ok ("image/png", bytes)
          | Some reason -> Error reason
    in
    let result = exchange
        ~handler:(fun reqd ->
          let reqd = Http_reqd.of_httpun reqd in
          let checks = ref 0 in
          let reauthorize () =
            incr checks;
            let headers =
              if refuse_on = Some !checks || refuse_when ()
              then Masc_test_rbac_fixture.worker_headers ~unsafe:true fx
              else Masc_test_rbac_fixture.admin_headers ~unsafe:true fx
            in
            let original = Httpun.Request.create ~headers:(Httpun.Headers.of_list headers) `POST path in
            Server_auth_gate_wrappers.decide_keeper_subpath ~scope:Server_auth_context.Private_mutate
              ~keeper:keeper_name original
          in
          Cards.handle_post ~render ~reauthorize state reqd target (body id))
        ("POST " ^ path ^ " HTTP/1.1\r\nHost: 127.0.0.1:8935\r\nContent-Length: 0\r\n\r\n") in
    let admitted = List.mem refuse_on [None; Some 3; Some 4; Some 6] in
    check bool "renderer called only after admission" admitted !drawn;
    check bool "provider called only with current memory" (admitted && expect_send) !sent;
    result
  in
  List.iter (fun refuse_on ->
    check int "revoked request is refused" 403
      (fst (render ~refuse_on ~expect_send:(refuse_on = 6) third png_b Fun.id));
    check int "revoked request has no saved image" 404
      (fst (get ~router ~headers:admin (image third)))) [1; 2; 3; 4; 6];
  let selected raw =
    Yojson.Safe.Util.(json_body raw |> member "selected_version_id" |> to_string_option)
  in
  let ordinary_path = postcard_path keeper_name (Types.memory_id_of_claim ordinary_claim) in
  let ordinary = Option.get (Cards.route ordinary_path) in
  check int "ordinary memory can be rendered" 200
    (fst (render ~target:ordinary ~claim:ordinary_claim first png_b Fun.id));
  check int "ordinary artwork stays private" 403
    (fst (get ~router ~headers:worker (ordinary_path ^ "/" ^ first ^ "/image")));
  let status, missing = get ~router ~headers:admin (image first) in
  check int "same version in a separate memory is not visible" 404 status;
  check bool "other memory image not leaked" false (String.equal (body_text missing) png_b);
  let status, gallery = render first png_a Fun.id in
  check int "generated" 200 status;
  check (option string) "explicit selection" None (selected gallery);
  let status, gallery = mutate ~body:(body first) "POST" (path ^ "/selected") in
  check int "selected" 200 status;
  check (option string) "kept" (Some first) (selected gallery);
  let _, gallery = render second png_b Fun.id in
  check (option string) "redraw kept first" (Some first) (selected gallery);
  let status, retry = mutate ~body:(body second) "POST" path in
  check int "retry a committed version with the real renderer unavailable" 200 status;
  check string "no extra edition" (body_text gallery) (body_text retry);
  let check_unknown ~message (status, raw) =
    check int message 409 status;
    check string "same version is marked uncertain" "generation_outcome_unknown"
      Yojson.Safe.Util.(json_body raw |> member "error" |> to_string)
  in
  check_unknown ~message:"the lost result cannot be retried"
    (render ~send_failure:Keeper_generate_image.Generation_failed uncertain png_b Fun.id);
  check_unknown ~message:"a later request does not start another draw"
    (mutate ~body:(body uncertain) "POST" path);
  check_unknown ~message:"a completed provider call denied at publication cannot be repeated"
    (mutate ~body:(body third) "POST" path);
  check int "a typed pre-dispatch failure releases the edition" 503
    (fst (render ~send_failure:Keeper_generate_image.Provider_not_dispatched retryable png_b Fun.id));
  check int "same edition can retry when no request was sent" 200
    (fst (render retryable png_b Fun.id));
  let module Store = Keeper_memory_postcard_store in
  let store =
    require_ok (fun _ -> "invalid memory scope") (Store.scope ~base_path ~keeper:keeper_name ~memory_id)
  in
  let committed () =
    match require_ok (fun _ -> "cannot read edition status") (Store.generation_status store ~version_id:late_reply) with
    | Store.Completed _ -> true
    | Store.Available () | Store.Outcome_unknown -> false
  in
  let status, refused = render ~refuse_when:committed late_reply png_b Fun.id in
  check int "access is checked after the edition is saved" 403 status;
  check bool "the refusal does not disclose the edition" false
    (contains ~needle:late_reply (body_text refused));
  let status, restored = get ~router ~headers:admin (image late_reply) in
  check int "a fresh authorized request can read the saved edition" 200 status;
  check string "the paid result remains intact" png_b (body_text restored);
  let status, raw = get ~router ~headers:admin (image first) in
  check int "reopened" 200 status;
  check string "exact saved bytes" png_a (body_text raw);
  check bool "private image not cached" true (contains ~needle:"cache-control: no-store" (String.lowercase_ascii raw));
  check bool "worker denied" true (fst (get ~router ~headers:worker (image first)) = 403);
  check int "cannot select unknown version" 404
    (fst (mutate ~body:(body uncertain) "POST" (path ^ "/selected")));
  let wrong_workspace = `Assoc [ "version_id", `String second; "expected_workspace",
    `Assoc [ "base_path", `String "/another"; "masc_root", `String "/another/.masc" ] ] in
  check int "wrong workspace cannot select" 409
    (fst (mutate ~body:(Yojson.Safe.to_string wrong_workspace) "POST" (path ^ "/selected")));
  Masc_test_rbac_fixture.create_person_keeper fx ~owner:fx.worker_user_id
    ~keeper_id:"person-postcard-id" ~engine_name:"person-postcard";
  let person_path = postcard_path "person-postcard" memory_id in
  check int "admin cannot see person Keeper gallery" 403 (fst (get ~router ~headers:admin person_path));
  check int "admin cannot generate for person Keeper" 403 (fst (mutate ~body:(body first) "POST" person_path));
  check int "person owner's missing memory" 404
    (fst (get ~router ~headers:(Masc_test_rbac_fixture.worker_headers fx) person_path));
  Eio.Switch.run (fun sw ->
    let name = "person-postcard" in
    let config = Mcp_server.workspace_config state in
    Masc_test_deps.ensure_memory_writer ~sw ~config name;
    seed ~name config;
    let owner_post = request ~router ~headers:(Masc_test_rbac_fixture.worker_headers ~unsafe:true fx) in
    let status, raw = owner_post ~body:(body first) "POST" person_path in
    check int "no owned runtime, no draw" 503 status;
    check string "no operator credential fallback" "personal_generator_unavailable"
      Yojson.Safe.Util.(json_body raw |> member "error" |> to_string);
    let module Store = Keeper_memory_postcard_store in
    let store = require_ok (fun _ -> "invalid person memory") (Store.scope ~base_path ~keeper:name ~memory_id) in
    let existing = require_ok (fun _ -> "cannot read gallery") (Store.list store) in
    check (list string) "unconfigured owner produced no edition" [] existing.versions;
    let reservation =
      match require_ok (fun _ -> "cannot reserve edition") (Store.reserve store ~version_id:first) with
      | Store.Available reservation -> reservation
      | Store.Completed _ | Store.Outcome_unknown -> fail "a fresh edition is required"
    in
    ignore (require_ok (fun _ -> "cannot seed a saved image")
      (Store.complete reservation ~mime_type:"image/png" ~bytes:png_a));
    check int "owner can replay existing edition without provider" 200 (fst (owner_post ~body:(body first) "POST" person_path));
    check int "owner can select existing edition without provider" 200
      (fst (owner_post ~body:(body first) "POST" (person_path ^ "/selected"))));
  let retract ~plan_id memory_id () =
    let reason = Option.get (Tui_wire.reason_of_input "removed while drawing") in
    let request : Tui_wire.retraction_request =
      { keeper = keeper_name; plan_id; memory_id; reason } in
    match post_retraction ~state ~actor:(Masc_test_rbac_fixture.admin_actor fx) request with
    | Tui_wire.Retracted _ -> ()
    | _ -> fail "fixture retraction was not applied"
  in
  let ordinary_id = Types.memory_id_of_claim ordinary_claim in
  check int "removed during preparation is refused before sending" 404
    (fst (render ~target:ordinary ~claim:ordinary_claim ~expect_send:false
            ~before_dispatch:(retract ~plan_id:"retract-before-dispatch" ordinary_id)
            third png_b Fun.id));
  check int "removed while generating" 404
    (fst (render late_result png_b (retract ~plan_id:"retract-during-render" memory_id)));
  check int "removed memory hides saved bytes" 404 (fst (get ~router ~headers:admin (image first)));
  let open Keeper_memory_postcard_store in
  let scoped base_path =
    require_ok (fun _ -> "invalid memory") (scope ~base_path ~keeper:keeper_name ~memory_id)
  in
  let store = scoped base_path in
  let stored = require_ok (fun _ -> "cannot read store") (Keeper_memory_postcard_store.list store) in
  check (Alcotest.list string) "late and uncertain rasters are absent" [first; second; retryable; late_reply] stored.versions;
  let other = Filename.temp_dir "postcard-workspace" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree other) (fun () ->
    check bool "same owner and memory in a different workspace have no postcard" true
      (Keeper_memory_postcard_store.image (scoped other) ~version_id:first = Error Missing_version))
;;

(* The client says nothing was written only for the codes it names. This holds
   one of them to what the route really answers. *)
let test_the_terminal_client_reads_a_write_no_writer_got () =
  with_fixture @@ fun ~base_path:_ ~router ~fx ~admin ~worker:_ ->
  let actor = Masc_test_rbac_fixture.admin_actor fx in
  let state =
    match Server_auth.For_testing.snapshot_server_state () with
    | Some state -> state
    | None -> fail "the fixture has no server state"
  in
  (* The route checks the id's shape, so the request names a real one. *)
  let memory_id =
    let status, raw = get ~router ~headers:admin (Tui_wire.path ~keeper:keeper_name) in
    match Tui_wire.read_of_response ~keeper:keeper_name ~status ~body:(body_text raw) with
    | Ok (Tui_wire.Snapshot { facts = [ fact ]; revision = _ }) -> fact.memory_id
    | Ok _ | Error _ -> fail "the client did not read the one personal fact"
  in
  let reason =
    match Tui_wire.reason_of_input "wrong account" with
    | Some reason -> reason
    | None -> fail "the reason was refused"
  in
  let request : Tui_wire.retraction_request =
    { keeper = "unregistered-keeper"; plan_id = "tui-retract-unregistered"
    ; memory_id; reason
    }
  in
  match post_retraction ~state ~actor request with
  | Tui_wire.Not_taken Tui_wire.Keeper_not_registered -> ()
  | Tui_wire.Not_taken Tui_wire.No_writer_in_process
  | Tui_wire.Retracted _ | Tui_wire.Not_current | Tui_wire.Rejected _
  | Tui_wire.Unconfirmed _ -> fail "an unregistered Keeper does not read as not taken"
;;

let test_reply_memory_formation () =
  with_fixture @@ fun ~base_path ~router ~fx:_ ~admin ~worker ->
  let module Events = Keeper_memory_os_events in
  let module Message = Agent_core.Types in
  let module Snapshot = Keeper_provider_input_snapshot in
  let config = Workspace.default_config base_path in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let snapshot, digest =
    match require_ok Fun.id
          (Keeper_memory_os_current.read_with_deferred_snapshot_digest
             ~keepers_dir ~keeper_id:keeper_name) with
    | Some (snapshot, digest) -> snapshot, digest ()
    | None -> fail "ordinary snapshot was not written"
  in
  let memory =
    match List.find_opt (fun (fact : Types.fact) -> String.equal fact.claim ordinary_claim)
            snapshot.facts with
    | Some fact -> fact
    | None -> fail "ordinary memory was not written"
  in
  let memory_id = Types.memory_id memory in
  let fact_version =
    match Keeper_tool_memory_runtime.ordinary_fact_version memory with
    | Some version -> version
    | None -> fail "ordinary memory has no version"
  in
  let retrieval_id = Random_id.uuid_v7 () in
  let trace_id = "reply-memory-fixture" in
  let tool_use_id = "memory-search-tool-call" in
  let memory_tool_name = "keeper_memory_search" in
  let wire : Llm_provider.Request_wire_observer.observation =
    { phase = Pre_dispatch_serialization
    ; capture_id = Some "reply-memory-capture"
    ; provider = "openai-compatible"
    ; model = "fixture"
    ; http_codec = "responses"
    ; stream = true
    ; body_bytes = 1024
    ; body_sha256 = String.make 64 'a'
    ; message_rows = None
    }
  in
  let payload =
    `Assoc
      [ "query", `String "ordinary port"
      ; "source", `String "current"
      ; "match_count", `Int 1
      ; "retrieval_id", `String retrieval_id
      ; "matches", `List
          [ `Assoc
              [ "store", `String "current_memory_snapshot"
              ; "memory_id", `String memory_id
              ; "fact_version", `String fact_version
              ; "text", `String ordinary_claim
              ] ]
      ]
  in
  let payload_text = Yojson.Safe.to_string payload in
  let tool_result =
    Message.tool_result_msg ~tool_use_id ~content:payload_text ~json:payload ()
  in
  let store_capture turn ~result ~name ~reply_request_node_id =
    let assistant =
      Message.make_message ~role:Assistant
        [ ToolUse
            { id = tool_use_id; name
            ; input = `Assoc [ "query", `String "ordinary port"; "source", `String "current" ]
            }
        ]
    in
    Snapshot.write_best_effort ~config ~keeper:keeper_name ~trace_id
      ~absolute_turn:turn ~runtime_profile:"local" ~wire ~reply_request_node_id
      ~automatic_memory_digest:None
      ~automatic_world_recall:None
      ~system_prompt:"fixture system prompt" ~messages:[ assistant; result ] ~tools:[]
  in
  let exact_reply = Some "native-request-node" in
  ignore (store_capture 1 ~result:tool_result ~name:memory_tool_name ~reply_request_node_id:exact_reply);
  ignore (store_capture 2 ~result:tool_result ~name:memory_tool_name ~reply_request_node_id:None);
  ignore (store_capture 3 ~result:tool_result ~name:"keeper_memory_select" ~reply_request_node_id:exact_reply);
  ignore (store_capture 4 ~result:(Message.user_msg payload_text) ~name:memory_tool_name
    ~reply_request_node_id:exact_reply);
  let json_only =
    Message.tool_result_msg ~tool_use_id ~content:"text on the wire" ~json:payload ()
  in
  ignore (store_capture 5 ~result:json_only ~name:memory_tool_name ~reply_request_node_id:exact_reply);
  let structured_result =
    match tool_result.content with
    | [ ToolResult result ] ->
      { tool_result with content = [ ToolResult { result with content_blocks = Some [ Text payload_text ] } ] }
    | _ -> fail "expected one tool result in the fixture"
  in
  ignore (store_capture 6 ~result:structured_result ~name:memory_tool_name ~reply_request_node_id:exact_reply);
  let path ?(index = "2") ?(version = fact_version) turn =
    let turn_ref = Ids.Turn_ref.make ~trace_id ~absolute_turn:turn in
    Uri.with_query'
      (Uri.of_string ("/api/v1/keepers/" ^ keeper_name ^ "/provider-input/memory-formation"))
      [ "turn_ref", Ids.Turn_ref.to_string turn_ref
      ; "index", index
      ; "retrieval_id", retrieval_id
      ; "memory_id", memory_id
      ; "fact_version", version
      ]
    |> Uri.to_string
  in
  let expect label headers path expected =
    let status, raw = get ~router ~headers path in
    check int label expected status;
    raw
  in
  let part_path ?(reply_evidence = false) turn =
    let turn_ref = Ids.Turn_ref.make ~trace_id ~absolute_turn:turn in
    let query = [ "turn_ref", Ids.Turn_ref.to_string turn_ref; "index", "2" ] in
    let query = if reply_evidence then ("reply_evidence", "1") :: query else query in
    Uri.with_query' (Uri.of_string ("/api/v1/keepers/" ^ keeper_name ^ "/provider-input/part")) query
    |> Uri.to_string
  in
  let read_part ?reply_evidence turn message =
    let fields =
      expect "captured raw result is readable" admin (part_path ?reply_evidence turn) 200
      |> json_body |> Yojson.Safe.Util.to_assoc
    in
    check bool "raw result text remains byte-for-byte intact" true
      (List.assoc_opt "text" fields = Some (`String (Snapshot.payload_bytes (Snapshot.message_payload message))));
    fields
  in
  let evidence_field = "memory_search_tool_use_id" in
  let bare_fields = read_part 1 tool_result in
  let evidence_fields = read_part ~reply_evidence:true 1 tool_result in
  check bool "the generic part has no reply evidence" false (List.mem_assoc evidence_field bare_fields);
  check (option string) "the evidence names the captured memory-search call"
    (Some tool_use_id)
    (List.assoc_opt evidence_field evidence_fields |> Option.map Yojson.Safe.Util.to_string);
  check bool "opt-in preserves all other part response fields" true
    (Yojson.Safe.equal (`Assoc bare_fields) (`Assoc (List.remove_assoc evidence_field evidence_fields)));
  List.iter (fun (turn, message, label) ->
    let fields = read_part ~reply_evidence:true turn message in
    check bool label false (List.mem_assoc evidence_field fields))
    [ 2, tool_result, "an unbound reply has no search-call evidence"
    ; 3, tool_result, "another tool emitting the same bytes has no search-call evidence"
    ; 6, structured_result, "a structured tool result has no plain-search evidence"
    ];
  ignore (expect "reply evidence preserves private part access" worker (part_path ~reply_evidence:true 1) 403 : string);
  ignore (expect "anonymous" [] (path 1) 401 : string);
  ignore (expect "ordinary worker" worker (path 1) 403 : string);
  ignore (expect "wrong workspace" admin
            (path 1 ^ "&expected_base_path=%2Felsewhere&expected_masc_root=%2Felsewhere") 409 : string);
  ignore (expect "duplicate input" admin (path 1 ^ "&index=2") 400 : string);
  ignore (expect "invalid part" admin (path ~index:"-1" 1) 400 : string);
  ignore (expect "captured result without receipt" admin (path 1) 404 : string);
  let receipt : Events.event =
    { recorded_at = snapshot.updated_at
    ; memory_id
    ; trace_id = "earlier-memory-search"
    ; kind = Retrieved { query = "private lookup terms" }
    ; observed_version = Some
        { retrieval_id; fact_version; snapshot_revision = snapshot.revision
        ; snapshot_updated_at = snapshot.updated_at; snapshot_sha256 = Some digest }
    }
  in
  let append () =
    require_ok Events.append_error_to_string (Events.append ~keepers_dir ~keeper_id:keeper_name receipt)
  in
  append ();
  ignore (expect "serialization without finalized reply" admin (path 2) 404 : string);
  ignore (expect "another tool echoed the receipt" admin (path 3) 404 : string);
  ignore (expect "user text echoed the receipt" admin (path 4) 404 : string);
  ignore (expect "structured mirror diverges from the wire content" admin (path 5) 404 : string);
  ignore (expect "assistant is not the captured tool result" admin (path ~index:"1" 1) 404 : string);
  ignore (expect "another version" admin (path ~version:("sha256:" ^ String.make 64 'b') 1) 404 : string);
  let exact = expect "exact reply evidence" admin (path 1) 200 in
  check bool "private response cannot be cached" true
    (contains ~needle:"cache-control: no-store" (String.lowercase_ascii exact));
  check bool "search text stays private" false (contains ~needle:"private lookup terms" exact);
  let expected =
    `Assoc
      [ "schema", `String "masc.reply-memory-formation.v1"
      ; "retrieval_id", `String retrieval_id
      ; "memory_id", `String memory_id
      ; "fact_version", `String fact_version
      ; "status", `String "complete"
      ; "events", `List
          [ `Assoc
              [ "kind", `String "recorded"
              ; "at_unix", `Float memory.first_seen
              ; "turn_refs", `List []
              ] ]
      ]
  in
  check bool "only the exact ordinary formation summary is returned" true
    (Yojson.Safe.equal expected (json_body exact));
  supersede_fixture_memory config ~name:keeper_name ~old:memory_id ~claim:"the port is 8996";
  compact_past_snapshot config ~name:keeper_name ~snapshot_sha256:digest
    ~snapshot_revision:snapshot.revision;
  let after = expect "the previous search is still evidenced after compaction" admin (path 1) 200 in
  check bool "the previous search keeps the same exact formation" true
    (Yojson.Safe.equal (json_body exact) (json_body after));
  ignore (expect "compaction does not grant result access" worker (path 1) 403 : string);
  ignore (expect "compaction does not admit a different part" admin (path ~index:"1" 1) 404 : string);
  let turn_ref = Ids.Turn_ref.make ~trace_id ~absolute_turn:1 in
  let bind_reply name capture_id =
    let open Keeper_chat_store in
    let operation = require_ok Fun.id (Keeper_chat_delivery_identity.Request_id.of_string name) in
    let result = append_assistant_message_once ~base_dir:base_path ~keeper_name
        ~delivery_key:(Keeper_chat_delivery_identity.Operation operation) ~content:name ~turn_ref
        ~reply_capture:{ Keeper_reply_capture.turn_ref; availability = Captured capture_id } ()
      |> require_ok Fun.id in
    match result with Appended { row_id } | Already_present { row_id } -> row_id
  in
  let save_reply name tool_name =
    match store_capture 1 ~result:tool_result ~name:tool_name ~reply_request_node_id:(Some name) with
    | Some capture_id -> bind_reply name capture_id
    | None -> fail "the reply capture fixture was not written" in
  let older_reply = save_reply "older-answer" memory_tool_name in
  let exact_path id = path 1 ^ "&reply_id=" ^ Uri.pct_encode id in
  ignore (expect "unknown reply never falls back to the otherwise valid turn" admin
            (exact_path "unknown-assistant") 404 : string);
  let newer_reply = save_reply "newer-answer" "keeper_memory_select" in
  ignore (expect "later capture has no verified search" admin (exact_path newer_reply) 404 : string);
  ignore (expect "misdirected turn cannot use the selected reply" admin
            (path 2 ^ "&reply_id=" ^ Uri.pct_encode older_reply) 404 : string);
  let anchored = expect "earlier same-turn reply keeps its own explicit formation" admin
      (exact_path older_reply) 200 |> json_body |> Yojson.Safe.Util.to_assoc in
  check bool "exact formation identifies only its selected reply" true
    (List.assoc_opt "reply_id" anchored = Some (`String older_reply));
  check bool "exact earlier formation matches the original verified version" true
    (Yojson.Safe.equal expected (`Assoc (List.remove_assoc "reply_id" anchored)));
  let exact_part id =
    Uri.with_query'
      (Uri.of_string ("/api/v1/keepers/" ^ keeper_name ^ "/reply-evidence/part"))
      [ "reply_id", id; "index", "2" ] |> Uri.to_string in
  let tool_pointer id =
    expect "exact raw part resolves the selected tool surface" admin (exact_part id) 200
    |> json_body |> Yojson.Safe.Util.member "content" |> Yojson.Safe.Util.to_assoc
    |> List.assoc_opt evidence_field |> Option.map Yojson.Safe.Util.to_string in
  check (option string) "earlier exact part verifies its memory-search ToolUse" (Some tool_use_id)
    (tool_pointer older_reply);
  check (option string) "later exact part denies a different ToolUse" None (tool_pointer newer_reply);
  append ();
  ignore (expect "ambiguous receipt" admin (exact_path older_reply) 503 : string)
;;

let test_automatic_reply_memory_formation () =
  with_fixture @@ fun ~base_path ~router ~fx:_ ~admin ~worker ->
  let module Message = Agent_core.Types in
  let module Recall = Keeper_memory_os_recall in
  let module Snapshot = Keeper_provider_input_snapshot in
  let config = Workspace.default_config base_path in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let remember claim =
    remember_memory config ~name:keeper_name ~claim ~basis:(Types.Observed Types.Transcript)
  in
  remember "the deployment opens at noon";
  let current () =
    match require_ok Fun.id
            (Keeper_memory_os_current.read_for_keepers_dir ~keepers_dir ~keeper_id:keeper_name) with
    | Some snapshot -> snapshot
    | None -> fail "ordinary memory snapshot is missing"
  in
  let snapshot = current () in
  let observed = Keeper_recall_artifact.observe_current ~config ~keeper_id:keeper_name ~kind:Memory_os in
  let rendered = Recall.render_demand_notice ~memory_select_route:Unavailable
      ~memory_search_available:true ~config ~keepers_dir ~keeper_id:keeper_name ~observed in
  let proof =
    match rendered.ordinary_digest with
    | Some proof -> proof
    | None -> fail "the automatic digest had no evidence"
  in
  let user = Message.user_msg rendered.text in
  let messages = [ user; { user with origin = Outside_context } ] in
  let bind proof =
    match Snapshot.bind_ordinary_digest ~outside_text:rendered.text proof messages with
    | Some digest -> Some digest
    | None -> fail "the automatic digest did not bind to its carrier"
  in
  let trace_id = "automatic-reply-formation-fixture" in
  let wire : Llm_provider.Request_wire_observer.observation =
    { phase = Pre_dispatch_serialization
    ; capture_id = Some "automatic-reply-formation-capture"
    ; provider = "openai-compatible"
    ; model = "fixture"
    ; http_codec = "responses"
    ; stream = true
    ; body_bytes = 1024
    ; body_sha256 = String.make 64 'a'
    ; message_rows = None
    }
  in
  let store turn ~automatic_memory_digest ~reply_request_node_id ~system_prompt =
    ignore (Snapshot.write_best_effort ~config ~keeper:keeper_name ~trace_id ~absolute_turn:turn
      ~runtime_profile:"local" ~wire ~reply_request_node_id ~automatic_memory_digest
      ~automatic_world_recall:None
      ~system_prompt ~messages ~tools:[])
  in
  let reply = Some "native-automatic-reply-node" in
  let system_prompt = "fixture system prompt" in
  let digest = bind proof in
  (* The original request was projected before compaction and its capture
     completes afterward, as when the provider is still running. *)
  supersede_fixture_memory config ~name:keeper_name ~old:(Types.memory_id_of_claim ordinary_claim)
    ~claim:"the port is 8997";
  let updated = current () in
  check bool "the old digest claim is no longer current" false
    (List.exists (fun (fact : Types.fact) -> String.equal fact.claim ordinary_claim) updated.facts);
  compact_past_snapshot config ~name:keeper_name ~snapshot_sha256:(proof.snapshot_digest ())
    ~snapshot_revision:snapshot.revision;
  store 1 ~automatic_memory_digest:digest ~reply_request_node_id:reply ~system_prompt;
  store 2 ~automatic_memory_digest:digest ~reply_request_node_id:None ~system_prompt;
  store 3 ~automatic_memory_digest:None ~reply_request_node_id:reply ~system_prompt;
  store 4 ~automatic_memory_digest:digest ~reply_request_node_id:reply ~system_prompt:"";
  let wrong_version = "sha256:" ^ String.make 64 'f' in
  let wrong_proof =
    match proof.facts with
    | first :: rest -> { proof with facts = { first with fact_version = wrong_version } :: rest }
    | [] -> fail "automatic digest has no facts"
  in
  store 5 ~automatic_memory_digest:(bind wrong_proof) ~reply_request_node_id:reply ~system_prompt;
  let turn_ref turn = Ids.Turn_ref.make ~trace_id ~absolute_turn:turn in
  let path ?(index = "2") turn =
    Uri.with_query'
      (Uri.of_string ("/api/v1/keepers/" ^ keeper_name ^ "/provider-input/memory-formation"))
      [ "origin", "automatic_digest"; "turn_ref", Ids.Turn_ref.to_string (turn_ref turn)
      ; "index", index ]
    |> Uri.to_string
  in
  let expect label headers path expected =
    let status, raw = get ~router ~headers path in
    check int label expected status;
    raw
  in
  ignore (expect "anonymous" [] (path 1) 401 : string);
  ignore (expect "ordinary worker" worker (path 1) 403 : string);
  List.iter
    (fun extra -> ignore (expect extra admin (path 1 ^ extra) 400 : string))
    [ "&origin=automatic_digest"; "&index=2"; "&retrieval_id=anything"; "&memory_id=anything"
    ; "&fact_version=anything"; "&snapshot_sha256=anything" ];
  ignore (expect "same user text is not the bound carrier" admin (path ~index:"1" 1) 404 : string);
  ignore (expect "serialized request did not generate the reply" admin (path 2) 404 : string);
  ignore (expect "older capture without automatic digest evidence" admin (path 3) 404 : string);
  let memories = List.sort (fun a b -> String.compare (Types.memory_id a) (Types.memory_id b)) snapshot.facts in
  check int "two ordinary facts were captured" 2 (List.length memories);
  let exact_fact (fact : Types.fact) =
    let version =
      match Keeper_tool_memory_runtime.ordinary_fact_version fact with
      | Some version -> version
      | None -> fail "ordinary memory has no version"
    in
    `Assoc
      [ "memory_id", `String (Types.memory_id fact); "fact_version", `String version
      ; "claim", `String fact.claim; "status", `String "complete"
      ; "events", `List [ `Assoc
          [ "kind", `String "recorded"; "at_unix", `Float fact.first_seen; "turn_refs", `List [] ] ]
      ]
  in
  let facts = List.map exact_fact memories in
  let expected turn index facts =
    `Assoc
      [ "schema", `String "masc.reply-automatic-memory-formation.v1"
      ; "turn_ref", Ids.Turn_ref.to_yojson (turn_ref turn)
      ; "part_index", `Int index; "snapshot_revision", `Int snapshot.revision
      ; "facts", `List facts ]
  in
  let raw = expect "exact automatic capture" admin (path 1) 200 in
  check bool "private response cannot be cached" true
    (contains ~needle:"cache-control: no-store" (String.lowercase_ascii raw));
  check bool "only captured ordinary facts and sanitized formation are returned" true
    (Yojson.Safe.equal (expected 1 2 facts) (json_body raw));
  let raw = expect "the bound part has no system prompt offset" admin (path ~index:"1" 4) 200 in
  check bool "the exposed part index matches the manifest" true
    (Yojson.Safe.equal (expected 4 1 facts) (json_body raw));
  let raw = expect "one fact version could not be proved" admin (path 5) 200 in
  match memories, facts with
  | first :: _, _ :: rest ->
    let unproved = `Assoc
        [ "memory_id", `String (Types.memory_id first); "fact_version", `String wrong_version
        ; "claim", `Null; "status", `String "unavailable"; "events", `List [] ]
    in
    check bool "the other fact still resolves and the unproved claim stays absent" true
      (Yojson.Safe.equal (expected 5 2 (unproved :: rest)) (json_body raw))
  | [], _ | _, [] -> fail "automatic digest has no expected first fact"
;;

let test_world_fact_reply_evidence () =
  with_fixture @@ fun ~base_path ~router ~fx:_ ~admin ~worker ->
  let module Message = Agent_core.Types in
  let module Snapshot = Keeper_provider_input_snapshot in
  let module World = World_memory_types in
  let module Store = World_memory_store in
  let config = Workspace.default_config base_path in
  let scope = "workspace" and claim = "publish the new service at noon" in
  let fact_id = World.fact_id_of_claim ~scope ~claim in
  let fact =
    require_ok Store.error_to_string
      (Store.upsert_fact ~base_path ~now:100. ~actor:keeper_name ~fact_id ~claim ~scope
         ~category:Types.Fact ~facets:[]
         ~provenance:(World.Proposed_by { keeper_id = keeper_name; source_fact_ids = [] })
         ~lifecycle:World.Working)
  in
  let input = `Assoc [ "id", `String fact_id ] in
  let execution = Keeper_workspace_memory_read.handle ~base_path ~args:input in
  let payload = Yojson.Safe.from_string execution.raw_output in
  let tool_use_id = "world-memory-tool-call" in
  let tool_name = "keeper_workspace_memory_read" in
  let tool_call ?(name = tool_name) input = Message.ToolUse { id = tool_use_id; name; input } in
  let make_result ?(outcome = Message.Tool_succeeded) ?(result_id = tool_use_id) ?json content =
    Message.make_message ~role:Tool ~tool_call_id:result_id
      [ ToolResult { tool_use_id; content; outcome; json; content_blocks = None } ]
  in
  let result = make_result ~json:payload execution.raw_output in
  let trace_id = "world-fact-reply-fixture" in
  let wire : Llm_provider.Request_wire_observer.observation =
    { phase = Pre_dispatch_serialization
    ; capture_id = Some "world-fact-reply-capture"
    ; provider = "openai-compatible"
    ; model = "fixture"
    ; http_codec = "responses"
    ; stream = true
    ; body_bytes = 1024
    ; body_sha256 = String.make 64 'a'
    ; message_rows = None
    }
  in
  let store turn ?(bound = true) calls result =
    let reply_request_node_id = if bound then Some "native-world-fact-reply-node" else None in
    ignore (Snapshot.write_best_effort ~config ~keeper:keeper_name ~trace_id ~absolute_turn:turn
      ~runtime_profile:"local" ~wire ~reply_request_node_id ~automatic_memory_digest:None
      ~automatic_world_recall:None
      ~system_prompt:"fixture system prompt"
      ~messages:[ Message.make_message ~role:Assistant calls; result ] ~tools:[])
  in
  let calls = [ tool_call input ] in
  store 1 calls result;
  store 2 ~bound:false calls result;
  store 3 [ tool_call ~name:"keeper_memory_search" input ] result;
  let mismatched_id = World.fact_id_of_claim ~scope ~claim:"a different fact" in
  store 4 [ tool_call (`Assoc [ "id", `String mismatched_id ]) ] result;
  let mirror =
    let open Yojson.Safe.Util in
    let replace name value fields =
      `Assoc (List.map (fun ((key, _) as field) ->
        if key = name then key, value else field) fields)
    in
    let memory = to_assoc (member "workspace_memory" payload) in
    let fact_next = World.world_fact_to_json { fact with revision = fact.revision + 1 } in
    replace "workspace_memory" (replace "fact" fact_next memory) (to_assoc payload)
  in
  store 5 calls (make_result ~json:mirror execution.raw_output);
  store 6 [ tool_call input; tool_call input ] result;
  let duplicate = `Assoc (("ok", `Bool true) :: Yojson.Safe.Util.to_assoc payload) in
  store 7 calls (make_result (Yojson.Safe.to_string duplicate));
  store 8 calls (make_result execution.raw_output);
  store 9 calls (make_result ~json:duplicate execution.raw_output);
  let failed = Message.Tool_failed { failure_kind = Message.Reported_tool_error; error_class = None } in
  store 10 calls (make_result ~outcome:failed ~json:payload execution.raw_output);
  store 11 calls (make_result ~result_id:"another-tool-call" ~json:payload execution.raw_output);
  let corrected = "publish the new service at six" in
  let next =
    require_ok Store.error_to_string
      (Store.upsert_fact ~base_path ~now:101. ~actor:"correction-recorder" ~fact_id
         ~claim:corrected ~scope ~category:Types.Fact ~facets:[]
         ~provenance:(World.Proposed_by { keeper_id = keeper_name; source_fact_ids = [] })
         ~lifecycle:World.Working)
  in
  let latest =
    require_ok Store.error_to_string
      (Store.transition_fact_lifecycle ~base_path ~now:102. ~actor:keeper_name ~fact_id
         ~to_lifecycle:World.Molted ~reason:"retired after the reply")
  in
  check bool "the world fact advanced since the capture" true
    (latest.revision > fact.revision && latest.updated_seq > fact.updated_seq);
  let turn_ref turn = Ids.Turn_ref.make ~trace_id ~absolute_turn:turn in
  let path ?(index = "2") turn =
    Uri.with_query'
      (Uri.of_string ("/api/v1/keepers/" ^ keeper_name ^ "/provider-input/memory-formation"))
      [ "origin", "world_fact"; "turn_ref", Ids.Turn_ref.to_string (turn_ref turn); "index", index ]
    |> Uri.to_string
  in
  let expect label headers path expected =
    let status, raw = get ~router ~headers path in
    check int label expected status;
    raw
  in
  ignore (expect "anonymous" [] (path 1) 401 : string);
  ignore (expect "ordinary worker" worker (path 1) 403 : string);
  List.iter
    (fun extra -> ignore (expect extra admin (path 1 ^ extra) 400 : string))
    [ "&origin=world_fact"; "&index=2"; "&fact_id=" ^ fact_id; "&revision=1"; "&retrieval_id=anything" ];
  ignore (expect "assistant rather than result" admin (path ~index:"1" 1) 404 : string);
  List.iter (fun (turn, label) -> ignore (expect label admin (path turn) 404 : string))
    [ 2, "request did not generate the reply"; 3, "different tool"; 4, "different by-ID argument"
    ; 5, "raw and mirrored revisions differ"; 6, "ambiguous call ID"; 7, "duplicate payload field"
    ; 10, "failed tool result"; 11, "different result envelope call ID" ];
  ignore (expect "duplicate mirror field" admin (path 9) 503 : string);
  let exact turn =
    `Assoc
      [ "schema", `String "masc.reply-world-fact.v1"
      ; "turn_ref", Ids.Turn_ref.to_yojson (turn_ref turn)
      ; "index", `Int 2
      ; "fact", `Assoc
          [ "fact_id", `String fact_id; "claim", `String claim
          ; "revision", `Int fact.revision; "updated_seq", `Int fact.updated_seq ]
      ]
  in
  List.iter (fun turn ->
    let raw = expect "exact captured world fact" admin (path turn) 200 in
    check bool "the historical world revision alone is returned" true
      (Yojson.Safe.equal (exact turn) (json_body raw))) [ 1; 8 ];
  let history turn id = path turn ^ "&view=history&fact_id=" ^ id in
  ignore (expect "history requires a captured fact ID" admin (path 1 ^ "&view=history") 400 : string);
  ignore (expect "history cannot override the captured revision" admin
    (history 1 fact_id ^ "&revision=2") 400 : string);
  ignore (expect "history requires an admin" worker (history 1 fact_id) 403 : string);
  ignore (expect "an unbound capture does not authorize history" admin (history 2 fact_id) 404 : string);
  ignore (expect "a different fact ID does not inherit the receipt" admin
    (history 1 mismatched_id) 404 : string);
  let event (fact : World.world_fact) ~action ~actor ~at_unix ~claim =
    `Assoc
      [ "seq", `Int fact.updated_seq; "revision", `Int fact.revision; "at_unix", `Float at_unix
      ; "lifecycle", `String (World.lifecycle_to_string fact.lifecycle)
      ; "action", `String action; "actor", `String actor; "keeper_id", `Null
      ; "source_available", `Bool false
      ; "claim", claim
      ]
  in
  let raw = expect "the exact captured version anchors the history" admin (history 1 fact_id) 200 in
  let expected =
    `Assoc
      [ "schema", `String "masc.reply-world-fact-history.v1"
      ; "turn_ref", Ids.Turn_ref.to_yojson (turn_ref 1); "index", `Int 2
      ; "fact_id", `String fact_id; "revision", `Int fact.revision
      ; "updated_seq", `Int fact.updated_seq; "status", `String "complete"
      ; "events", `List
          [ event fact ~action:"recorded" ~actor:keeper_name ~at_unix:100. ~claim:`Null
          ; event next ~action:"revised" ~actor:"correction-recorder" ~at_unix:101.
              ~claim:(`String corrected)
          ; event latest ~action:"retracted" ~actor:keeper_name ~at_unix:102.
              ~claim:(`String corrected)
          ]
      ]
  in
  check bool "first write, correction and retirement retain dates and the versioned wording"
    true (Yojson.Safe.equal expected (json_body raw))
;;

let test_automatic_world_recall () =
  with_fixture @@ fun ~base_path ~router ~fx ~admin ~worker ->
  Eio.Switch.run @@ fun sw ->
  let module Snapshot = Keeper_provider_input_snapshot in
  let module Store = World_memory_store in
  let config = Workspace.default_config base_path in
  let trace_id = "automatic-world-recall-fixture" in
  let claim = "Retained rotor tolerance is 8397 microseconds" in
  let fact : Keeper_workspace_memory_host_recall.delivered_fact =
    { fact_id = World_memory_types.fact_id_of_claim ~scope:"workspace" ~claim
    ; claim; revision = 2; updated_seq = 3
    ; selection_use = Some Keeper_workspace_memory_selection.For_current_decision } in
  let system_text = "Host state with the captured selection. " ^ claim in
  let message = Agent_core.Agent_turn.make_system_context_message system_text in
  let caller = Agent_core.Types.text_message User "Read the rotor tolerance" in
  let messages = [ caller; message ] in
  let wire : Llm_provider.Request_wire_observer.observation =
    { phase = Pre_dispatch_serialization; capture_id = Some "world-recall-capture"
    ; provider = "openai-compatible"; model = "fixture"; http_codec = "chat"
    ; stream = true; body_bytes = 128; body_sha256 = String.make 64 'c'
    ; message_rows = None } in
  let write turn fact reply_request_node_id =
    let recall = Snapshot.bind_world_recall ~system_text [ fact ] messages in
    ignore (Snapshot.write_best_effort ~config ~keeper:keeper_name ~trace_id ~absolute_turn:turn
      ~runtime_profile:"local" ~wire ~reply_request_node_id ~automatic_memory_digest:None
      ~automatic_world_recall:recall ~system_prompt:"fixture system" ~messages ~tools:[])
  in
  write 6 { fact with selection_use = None } (Some "native-world-recall-no-use");
  write 7 fact (Some "native-world-recall-reply");
  write 8 fact None;
  let turn_ref turn = Ids.Turn_ref.make ~trace_id ~absolute_turn:turn in
  let endpoint ?(index = "2") turn =
    Uri.with_query'
      (Uri.of_string ("/api/v1/keepers/" ^ keeper_name ^ "/provider-input/memory-formation"))
      [ "origin", "world_recall"; "turn_ref", Ids.Turn_ref.to_string (turn_ref turn); "index", index ]
    |> Uri.to_string
  in
  let check_status label headers url status =
    check int label status (fst (get ~router ~headers url)) in
  check_status "anonymous" [] (endpoint 7) 401;
  check_status "ordinary workspace member" worker (endpoint 7) 403;
  check_status "unbound input" admin (endpoint 8) 404;
  check_status "wrong part" admin (endpoint ~index:"1" 7) 404;
  check_status "caller cannot supply another revision" admin (endpoint 7 ^ "&revision=10") 400;
  let status, raw = get ~router ~headers:admin (endpoint 7) in
  check int "bound World recall" 200 status;
  let expected_capture turn use = `Assoc
    [ "schema", `String "masc.reply-automatic-world-recall.v1"
    ; "turn_ref", Ids.Turn_ref.to_yojson (turn_ref turn)
    ; "index", `Int 2
    ; "facts", `List [ `Assoc
        (["fact_id", `String fact.fact_id; "revision", `Int 2; "updated_seq", `Int 3; "claim", `String claim]
         @ Option.to_list (Option.map (fun use -> "selection_use", `String use) use)) ]
    ] in
  check bool "captured World recall exposes its selected use without a World database" true
    (Yojson.Safe.equal (expected_capture 7 (Some "current_decision")) (json_body raw));
  let status, raw = get ~router ~headers:admin (endpoint 6) in
  check int "bound World recall without recorded use" 200 status;
  check bool "the endpoint omits unavailable selection use" true
    (Yojson.Safe.equal (expected_capture 6 None) (json_body raw));
  let history turn id = endpoint turn ^ "&view=history&fact_id=" ^ id in
  let other_id = World_memory_types.fact_id_of_claim ~scope:"workspace" ~claim:"other" in
  check_status "history rejects another fact in this captured carrier" admin (history 7 other_id) 404;
  let status, raw = get ~router ~headers:admin (history 7 fact.fact_id) in
  check int "captured anchor remains stable with the ledger absent" 200 status;
  let expected = `Assoc
    [ "schema", `String "masc.reply-world-fact-history.v1"
    ; "turn_ref", Ids.Turn_ref.to_yojson (turn_ref 7); "index", `Int 2
    ; "fact_id", `String fact.fact_id; "revision", `Int 2; "updated_seq", `Int 3
    ; "status", `String "unavailable"; "events", `List []
    ] in
  check bool "a captured claim does not imply an available ledger history" true
    (Yojson.Safe.equal expected (json_body raw));
  let scope = "workspace" in
  let module Digest = Agent_core.Checkpoint_objects in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let contributor = "operator-world-source" in
  let source_claim = "rotor inspection confirmed the calibration" in
  Masc_test_rbac_fixture.register_operator_keeper fx contributor;
  Masc_test_deps.ensure_memory_writer ~sw ~config contributor;
  remember_memory config ~name:contributor ~claim:source_claim ~basis:(Types.Observed Types.Transcript);
  let snapshot, snapshot_sha256 =
    match require_ok Fun.id
      (Keeper_memory_os_current.read_with_snapshot_sha256 ~keepers_dir ~keeper_id:contributor) with
    | Some (snapshot, sha256) -> snapshot, require_ok Fun.id (Digest.digest_of_hex sha256)
    | None -> fail "ordinary memory snapshot is missing"
  in
  let ordinary = List.find (fun (fact : Types.fact) -> String.equal fact.claim source_claim) snapshot.facts in
  let memory_id = Types.memory_id ordinary in
  let fact_version = match Keeper_memory_os_fact_version.of_fact ordinary with
    | Some version -> version
    | None -> fail "ordinary source version is missing" in
  let pinned_ref = Ids.Turn_ref.make ~trace_id:"original-contributor-chat" ~absolute_turn:1 in
  let formation : Keeper_memory_formation_proof.t =
    { claim = source_claim; coverage = Complete
    ; events = [{ kind = Materialized; at = ordinary.first_seen; turn_refs = [pinned_ref] }]
    }
  in
  let question_id =
    match Librarian_question_id.of_halves ~front:(String.make 32 'c') ~back:(String.make 32 'd') with
    | Some id -> id
    | None -> fail "invalid question ID fixture" in
  let receipt : Librarian_lifecycle.world_promotion_receipt =
    { question_id; snapshot_sha256; snapshot_revision = snapshot.revision
    ; journal_seq = 3; journal_basis = Digest.digest_of_bytes "basis"
    ; journal_after = Digest.digest_of_bytes "after"; effect_index = 0
    ; sources = [{ memory_id; fact_version; turn_refs = [pinned_ref]; formation = Some formation }] }
  in
  let promotion : Librarian_lifecycle.world_promotion =
    { source_fact_ids = [memory_id]; claim; category = Types.Fact; facets = []; scope
    ; receipt = Some receipt }
  in
  let person = "person-world-source" in
  Masc_test_rbac_fixture.create_person_keeper fx ~owner:fx.worker_user_id
    ~keeper_id:"person-world-source-id" ~engine_name:person;
  let promote keeper_id now =
    let facts, _, _, _, _ =
      require_ok Store.error_to_string
        (Store.apply_promotion_batch ~base_path ~now ~keeper_id [ promotion ])
    in
    match facts with
    | [ world ] -> world
    | [] | _ :: _ :: _ -> fail "expected one version from the promotion"
  in
  let first = promote contributor 103. in
  let second = promote person 104. in
  let exact = { fact with revision = second.revision; updated_seq = second.updated_seq } in
  write 9 exact (Some "native-world-recall-exact-reply");
  write 10 { exact with updated_seq = first.updated_seq } (Some "native-world-recall-wrong-tuple");
  let read_history turn =
    let status, raw = get ~router ~headers:admin (history turn fact.fact_id) in
    check int "captured World timeline" 200 status;
    json_body raw
  in
  let open Yojson.Safe.Util in
  let timeline = read_history 9 in
  check string "a real automatic selection has complete history" "complete"
    (timeline |> member "status" |> to_string);
  check bool "World history keeps the local source claim private" false
    (contains ~needle:source_claim (Yojson.Safe.to_string timeline));
  let events = timeline |> member "events" |> to_list in
  check (list int) "the writes retain both exact versions"
    [ first.updated_seq; second.updated_seq ]
    (List.map (fun event -> event |> member "seq" |> to_int) events);
  check (list string) "each promotion names only the Keeper who made that write"
    [ contributor; person ]
    (List.map (fun event -> event |> member "keeper_id" |> to_string) events);
  check (list bool) "the answer's operator cannot open the other Keeper's private source"
    [true; false] (List.map (fun event -> event |> member "source_available" |> to_bool) events);
  let source turn id seq =
    Printf.sprintf "%s&view=source&fact_id=%s&event_seq=%d" (endpoint turn) id seq in
  check_status "source requires a positive event sequence" admin (source 9 fact.fact_id 0) 400;
  let owner = Masc_test_rbac_fixture.worker_headers fx in
  check_status "the other Keeper's owner can read that Keeper privately" owner
    ("/api/v1/keepers/" ^ person ^ "/memory-facts") 200;
  check_status "a caller with source-only permissions cannot read the answer" owner
    (source 9 fact.fact_id second.updated_seq) 403;
  check_status "a different captured fact cannot reveal the source" admin
    (source 9 other_id first.updated_seq) 404;
  check_status "a different captured version cannot reveal the source" admin
    (source 10 fact.fact_id first.updated_seq) 404;
  let denied_status, denied = get ~router ~headers:admin (source 9 fact.fact_id second.updated_seq) in
  let missing_status, missing = get ~router ~headers:admin (source 9 fact.fact_id (second.updated_seq + 1)) in
  check int "another Keeper's private source is unavailable" 404 denied_status;
  check int "an event outside this history is unavailable" 404 missing_status;
  check bool "permission failure does not reveal whether the promotion has a source" true
    (Yojson.Safe.equal (json_body missing) (json_body denied));
  let status, raw = get ~router ~headers:admin (source 9 fact.fact_id first.updated_seq) in
  check int "operator can open the retained source of this World version" 200 status;
  let payload = json_body raw in
  check string "promotion source schema" "masc.reply-world-promotion-source.v1"
    (payload |> member "schema" |> to_string);
  check string "the selected version identifies the originating Keeper" contributor
    (payload |> member "keeper_id" |> to_string);
  check int "the private source response carries the exact history event" first.updated_seq
    (payload |> member "event_seq" |> to_int);
  let resolved = match payload |> member "facts" |> to_list with
    | [resolved] -> resolved
    | [] | _ :: _ :: _ -> fail "expected one private source fact" in
  check string "the exact source memory version is retained" fact_version
    (resolved |> member "fact_version" |> to_string);
  check string "the source claim comes from the proved local version" source_claim
    (resolved |> member "claim" |> to_string);
  check (list string) "exact turn references pinned at promotion remain available"
    [Ids.Turn_ref.to_string pinned_ref]
    (resolved |> member "source_turn_refs" |> to_list |> List.map to_string);
  remember_memory config ~name:contributor ~claim:"a later inspection added a new constraint"
    ~basis:(Types.Observed Types.Transcript);
  compact_past_snapshot config ~name:contributor ~snapshot_sha256 ~snapshot_revision:snapshot.revision;
  let status, after = get ~router ~headers:admin (source 9 fact.fact_id first.updated_seq) in
  check int "promotion source remains available after real journal compaction" 200 status;
  check bool "source claim, coverage, events, and turn links survive together" true
    (Yojson.Safe.equal payload (json_body after));
  check_status "compaction does not reveal another Keeper's source" admin
    (source 9 fact.fact_id second.updated_seq) 404;
  let mismatched = read_history 10 in
  check string "the sequence of a different revision cannot supply the timeline" "unavailable"
    (mismatched |> member "status" |> to_string);
  check bool "the mismatched capture discloses no events" true
    (Yojson.Safe.equal (`List []) (member "events" mismatched))
;;

let test_exact_reply_request_evidence () =
  with_fixture @@ fun ~base_path ~router ~fx ~admin ~worker ->
  let open Yojson.Safe.Util in
  let module Chat = Keeper_chat_store in
  let config = Workspace.default_config base_path in
  let trace_id = "exact-chat-reply" in
  let turn = Ids.Turn_ref.make ~trace_id ~absolute_turn:7 in
  let capture ?wire_rows ~absolute_turn node =
    let messages =
      [ Agent_core.Types.text_message User "Repeated original prompt"
      ; Agent_core.Types.text_message User "Repeated original prompt" ]
    in
    let wire : Llm_provider.Request_wire_observer.observation =
      { phase = Pre_dispatch_serialization; capture_id = None
      ; provider = "fixture-provider"; model = "fixture-model"; http_codec = "anthropic"
      ; stream = false; body_bytes = 100; body_sha256 = String.make 64 'a'
      ; message_rows = Option.map
          (fun source_indices_by_wire_row ->
             { Llm_provider.Request_wire_observer.input_message_count = List.length messages
             ; source_indices_by_wire_row })
          wire_rows } in
    match Keeper_provider_input_snapshot.write_best_effort ~config ~keeper:keeper_name
            ~trace_id ~absolute_turn ~runtime_profile:"local" ~wire
            ~reply_request_node_id:(Some node) ~automatic_memory_digest:None
            ~automatic_world_recall:None ~system_prompt:("system for " ^ node) ~messages ~tools:[] with
    | Some id -> id
    | None -> fail "bound capture fixture was not saved"
  in
  let older = capture ~wire_rows:[ [ 1 ] ] ~absolute_turn:7 "older-request" in
  let latest = capture ~wire_rows:[ [ 0; 1 ] ] ~absolute_turn:7 "later-request" in
  let another_turn = capture ~absolute_turn:8 "different-turn-request" in
  let delivery_key name =
    Keeper_chat_delivery_identity.Operation
      (require_ok Fun.id (Keeper_chat_delivery_identity.Request_id.of_string name)) in
  let row_id = function
    | Chat.Appended { row_id } | Chat.Already_present { row_id } -> row_id in
  let append ?(keeper = keeper_name) ?reply_capture name =
    let reply_capture = Option.map
        (fun availability -> { Keeper_reply_capture.turn_ref = turn; availability }) reply_capture in
    Chat.append_assistant_message_once ~base_dir:base_path ~keeper_name:keeper
      ~delivery_key:(delivery_key name) ~content:name ~turn_ref:turn ?reply_capture ()
    |> require_ok Fun.id |> row_id
  in
  let first = append ~reply_capture:(Keeper_reply_capture.Captured older) "first-answer" in
  let second = append ~reply_capture:(Keeper_reply_capture.Captured latest) "second-answer" in
  let unobserved = append ~reply_capture:Keeper_reply_capture.Unobserved "unobserved-answer" in
  let failed = append ~reply_capture:Keeper_reply_capture.Storage_failed "failed-capture" in
  let wrong_turn = append ~reply_capture:(Keeper_reply_capture.Captured another_turn) "wrong-turn" in
  let missing = append ~reply_capture:(Keeper_reply_capture.Captured (Keeper_reply_capture.mint_id ())) "missing-capture" in
  let legacy = append "legacy-answer" in
  let user =
    Chat.append_user_message_once ~base_dir:base_path ~keeper_name
      ~delivery_key:(delivery_key "input") ~content:"user input" ()
    |> require_ok Fun.id |> row_id
  in
  let reply_path keeper = "/api/v1/keepers/" ^ keeper ^ "/reply-evidence" in
  let target_for keeper id =
    Uri.with_query' (Uri.of_string (reply_path keeper)) [ "reply_id", id ] |> Uri.to_string in
  let target = target_for keeper_name in
  let check_status label headers target status =
    check int label status (fst (get ~router ~headers target)) in
  check_status "request requires a credential" [] (target first) 401;
  check_status "registered Operator Keeper rejects a worker PAT" worker (target first) 403;
  let person = "person-reply" in
  Masc_test_rbac_fixture.create_person_keeper fx ~owner:fx.worker_user_id
    ~keeper_id:"person-reply-id" ~engine_name:person;
  let person_reply = append ~keeper:person "person-answer" in
  let person_headers = Masc_test_rbac_fixture.worker_headers fx in
  check_status "person can read their own reply" person_headers (target_for person person_reply) 200;
  check_status "admin cannot read another person's reply" admin (target_for person person_reply) 403;
  check_status "authorized person cannot resolve an ID from another Keeper" person_headers
    (target_for person first) 404;
  check_status "reply_id is required" admin (reply_path keeper_name) 400;
  check_status "reply_id cannot occur twice" admin (target first ^ "&reply_id=" ^ second) 400;
  check_status "caller cannot provide a turn coordinate" admin (target first ^ "&turn_ref=other%239") 400;
  check_status "workspace identity is validated" admin
    (target first ^ "&expected_base_path=%2Fother&expected_masc_root=%2Fother%2F.masc") 409;
  check_status "unknown row does not use most recent turn" admin (target "unseen") 404;
  check_status "user row never supplies a manifest" admin (target user) 404;
  let read ?(headers = admin) id expected_status =
    let status, raw = get ~router ~headers (target id) in
    check int "the requested reply exists" 200 status;
    let body = json_body raw in
    check string "versioned envelope" "masc.keeper-reply-evidence.v1" (body |> member "schema" |> to_string);
    check string "echo exact reply" id (body |> member "reply_id" |> to_string);
    check string "echo authorized Keeper" keeper_name (body |> member "keeper" |> to_string);
    check string "read turn from the reply" (Ids.Turn_ref.to_string turn) (body |> member "turn_ref" |> to_string);
    check string "observation availability" expected_status (body |> member "status" |> to_string);
    body |> member "manifest"
  in
  List.iter (fun (id, node_id) ->
    let manifest = read id "captured" in
    check string "nested provider-input surface and schema are unchanged"
      "masc.provider-input-manifest.v1" (manifest |> member "schema" |> to_string);
    check string "two replies on one turn resolve their own request node" node_id
      (manifest |> member "reply_request" |> member "node_id" |> to_string))
    [ first, "older-request"; second, "later-request" ];
  let accept mime = ("accept", mime) :: admin in
  let origin_only = accept "application/vnd.masc.reply-message-origin+json, application/json" in
  let row_headers = accept "application/vnd.masc.reply-wire-message-rows+json, application/json" in
  check bool "default and previous opt-in keep their existing shape" true
    (List.for_all (fun headers ->
       member "wire_message_rows" (read ~headers first "captured") = `Null)
       [ admin; origin_only ]);
  List.iter (fun (id, rows) ->
    let manifest = read ~headers:row_headers id "captured" in
    check bool "selected reply owns its distinct serialized rows" true
      (member "wire_message_rows" manifest = rows);
    check string "new opt-in includes message origins" "conversation"
      (manifest |> member "parts" |> index 1 |> member "origin" |> to_string))
    [ first, `List [ `List [ `Int 1 ] ]
    ; second, `List [ `List [ `Int 0; `Int 1 ] ] ];
  List.iter (fun (id, status) ->
    check bool "no unrelated manifest is substituted" true (Yojson.Safe.equal (read id status) `Null))
    [ unobserved, "unobserved"; failed, "storage_failed"; legacy, "legacy"
    ; wrong_turn, "capture_unavailable"; missing, "capture_unavailable" ];
  let target_part id index =
    Uri.with_query' (Uri.of_string (reply_path keeper_name ^ "/part"))
      [ "reply_id", id; "index", index ] |> Uri.to_string in
  check_status "part has the same private-read scope" worker (target_part first "0") 403;
  check_status "missing part never falls through to a different capture" admin (target_part first "3") 404;
  check_status "legacy row does not authorize generic part lookup" admin (target_part legacy "0") 404;
  check_status "part rejects a second index" admin (target_part first "0" ^ "&index=1") 400;
  List.iter (fun (id, node) ->
    let status, raw = get ~router ~headers:admin (target_part id "0") in
    check int "exact request part exists" 200 status;
    let body = json_body raw in
    check string "versioned exact part envelope" "masc.keeper-reply-evidence-part.v1"
      (body |> member "schema" |> to_string);
    check string "part echoes the selected reply" id (body |> member "reply_id" |> to_string);
    check string "part body came from the same provider capture" ("system for " ^ node)
      (body |> member "content" |> member "text" |> to_string))
    [ first, "older-request"; second, "later-request" ]
;;

let test_reply_evidence_follows_transcript_changes () =
  with_fixture @@ fun ~base_path ~router ~fx:_ ~admin ~worker ->
  let module Chat = Keeper_chat_store in
  let turn_ref = Ids.Turn_ref.make ~trace_id:"receipt-cache" ~absolute_turn:1 in
  let delivery value =
    Keeper_chat_delivery_identity.Operation
      (require_ok Fun.id (Keeper_chat_delivery_identity.Request_id.of_string value))
  in
  let row_id = function
    | Chat.Appended { row_id } | Already_present { row_id } -> row_id
  in
  let reply =
    Chat.append_assistant_message_once ~base_dir:base_path ~keeper_name
      ~delivery_key:(delivery "assistant") ~content:"answer" ~turn_ref
      ~reply_capture:{ Keeper_reply_capture.turn_ref; availability = Unobserved } ()
    |> require_ok Fun.id |> row_id
  in
  let user =
    Chat.append_user_message_once ~base_dir:base_path ~keeper_name
      ~delivery_key:(delivery "user") ~content:"question" ()
    |> require_ok Fun.id |> row_id
  in
  let target =
    Uri.with_query'
      (Uri.of_string ("/api/v1/keepers/" ^ keeper_name ^ "/reply-evidence"))
      [ "reply_id", reply ] |> Uri.to_string
  in
  let status label expected = check int label expected (fst (get ~router ~headers:admin target)) in
  let path = Chat.chat_path ~base_dir:base_path ~keeper_name in
  let original = Fs_compat.load_file path in
  let replace contents = require_ok Fun.id (Fs_compat.save_file_atomic path contents) in
  let append contents =
    Out_channel.with_open_gen [Open_wronly; Open_append; Open_binary] 0o600 path
      (fun channel -> Out_channel.output_string channel contents)
  in
  let user_fields =
    String.split_on_char '\n' original
    |> List.find_map (fun line ->
      if line = "" then None
      else match Yojson.Safe.from_string line with
        | `Assoc fields when List.assoc_opt "id" fields = Some (`String user) -> Some fields
        | _ -> None)
    |> Option.get
  in
  let duplicate = `Assoc (("id", `String reply) :: List.remove_assoc "id" user_fields) in
  status "the first exact read describes the stored reply" 200;
  status "the same reply can be reopened" 200;
  check int "a warmed receipt does not confer authorization" 403
    (fst (get ~router ~headers:worker target));
  append (Yojson.Safe.to_string duplicate ^ "\n");
  status "the same ID on a new user row makes the transcript ambiguous" 503;
  replace original;
  status "a replacement removes the ambiguity" 200;
  append "{\"id\":";
  status "an incomplete tail invalidates a verified reply" 503;
  replace original;
  status "a repaired file can be reopened" 200;
  append "{\"unexpected\":true}\n";
  status "an unrelated invalid complete row invalidates a verified reply" 503;
  replace original;
  status "the verified reply returns once the original data is restored" 200;
  Chat.purge_transcript path ~remove:Unix.unlink;
  status "purging a verified reply removes it" 404;
  check bool "evidence lookup does not recreate a purged transcript" false (Sys.file_exists path);
  replace original;
  status "a new transcript is read after recreation" 200
;;

let () =
  run "Keeper personal memory read"
    [ ( "route"
      , [ test_case "re-added fact after folding" `Quick test_folded_retraction_on_facts_route
        ; test_case "only an admin token reads" `Quick test_only_an_admin_token_reads
        ; test_case "an unprotected workspace reads nothing" `Quick
            test_an_unprotected_workspace_reads_nothing
        ; test_case "another workspace is refused" `Quick
            test_another_workspace_is_refused
        ; test_case "exact reply request evidence" `Quick test_exact_reply_request_evidence
        ; test_case "exact reply evidence follows transcript changes" `Quick
            test_reply_evidence_follows_transcript_changes
        ; test_case "exact reply memory formation" `Quick test_reply_memory_formation
        ; test_case "exact automatic reply memory formation" `Quick test_automatic_reply_memory_formation
        ; test_case "exact captured World fact" `Quick test_world_fact_reply_evidence
        ; test_case "exact automatic World recall" `Quick test_automatic_world_recall
        ; test_case "a row carries account, destination and evidence" `Quick
            test_the_row_carries_account_destination_and_evidence
        ; test_case "memory postcard versions, privacy and retraction" `Quick test_memory_postcards
        ; test_case "the ordinary read does not carry it" `Quick
            test_the_ordinary_read_does_not_carry_it
        ; test_case "the terminal client reads and retracts" `Quick
            test_the_terminal_client_reads_and_retracts
        ; test_case "the terminal client reads a write no writer got" `Quick
            test_the_terminal_client_reads_a_write_no_writer_got
        ] )
    ]
;;
