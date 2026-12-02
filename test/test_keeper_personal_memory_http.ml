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

(* One GET through the router. *)
let get ~router ?(headers = []) path =
  let extra_headers =
    List.map (fun (k, v) -> Printf.sprintf "%s: %s\r\n" k v) headers
    |> String.concat ""
  in
  exchange
    ~handler:(fun reqd ->
      Http.Router.dispatch router (Httpun.Reqd.request reqd) (Http_reqd.of_httpun reqd))
    (Printf.sprintf "GET %s HTTP/1.1\r\nHost: 127.0.0.1:8935\r\n%sContent-Length: 0\r\n\r\n"
       path extra_headers)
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

(* One ordinary and one personal fact, written by the Keeper's Memory writer. *)
let seed (config : Workspace.config) =
  let writers =
    match Keeper_memory_writers.find ~base_path:config.base_path with
    | Some writers -> writers
    | None -> fail "the workspace has no Memory writers"
  in
  let remember claim basis =
    match
      Librarian_writers.write writers keeper_name ~by:Librarian_effects.Keeper ~trace:"turn-1"
        (Remember { claim; category = Types.Preference; basis })
    with
    | Written (_ : Librarian_log.commit) -> ()
    | Already_held | Already_done | Already_absent | Refused _ | Not_a_snapshot _
    | Unavailable _ -> fail ("the fixture was not written: " ^ claim)
  in
  remember ordinary_claim (Types.Observed Types.Transcript);
  remember personal_claim (Types.Observed (Types.Personal (observation ())))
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

let () =
  run "Keeper personal memory read"
    [ ( "route"
      , [ test_case "re-added fact after folding" `Quick test_folded_retraction_on_facts_route
        ; test_case "only an admin token reads" `Quick test_only_an_admin_token_reads
        ; test_case "an unprotected workspace reads nothing" `Quick
            test_an_unprotected_workspace_reads_nothing
        ; test_case "another workspace is refused" `Quick
            test_another_workspace_is_refused
        ; test_case "a row carries account, destination and evidence" `Quick
            test_the_row_carries_account_destination_and_evidence
        ; test_case "the ordinary read does not carry it" `Quick
            test_the_ordinary_read_does_not_carry_it
        ; test_case "the terminal client reads and retracts" `Quick
            test_the_terminal_client_reads_and_retracts
        ; test_case "the terminal client reads a write no writer got" `Quick
            test_the_terminal_client_reads_a_write_no_writer_got
        ] )
    ]
;;
