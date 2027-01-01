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
  | Already_held | Already_done | Already_absent | Refused _ | Not_a_snapshot _ | Recovery_required _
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
  Adopted_workspace.with_adopted None @@ fun () ->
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

let test_checkpoint_purge_uses_the_operator_admin_route () =
  with_fixture @@ fun ~base_path:_ ~router ~fx ~admin:_ ~worker:_ ->
  let module F = Masc_test_rbac_fixture in
  let person = "personal-checkpoint" in
  F.create_person_keeper fx ~owner:fx.worker_user_id ~keeper_id:person ~engine_name:person;
  let admin = F.admin_headers ~unsafe:true fx in
  let worker = F.worker_headers ~unsafe:true fx in
  let status headers name fields =
    let body = Yojson.Safe.to_string (`Assoc fields) in
    fst (request ~router ~headers ~body "POST" ("/api/v1/keepers/" ^ name ^ "/checkpoints"))
  in
  let apply = "action", `String "apply_previewed_purge" in
  List.iter (fun fields ->
    check int "worker cannot purge an operator Keeper" 403 (status worker keeper_name fields);
    check int "a personal Keeper's owner cannot purge through the operator route" 403
      (status worker person fields);
    check int "operator cannot purge a personal Keeper" 403 (status admin person fields);
    check int "an admin PAT is not an operator session" 403
      (status (F.pat_headers fx.admin_pat) keeper_name fields))
    [ [ "action", `String "preview_purge" ]
    ; [ apply; "preview_id", `String (Agent_core_sha256.hex "reviewed selection") ]
    ];
  check int "the operator session reaches the request decoder" 400
    (status admin keeper_name [ apply ])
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

let test_forks_are_operator_only () =
  with_fixture @@ fun ~base_path ~router ~fx ~admin ~worker ->
  let path = "/api/v1/keepers/" ^ keeper_name ^ "/forks" in
  List.iter (fun (headers,suffix,expected) ->
    let status,raw = get ~router ~headers (path ^ suffix) in
    check int "operator gate, workspace and cursor" expected status;
    check bool "no report on refusal" false (contains ~needle:"\"outstanding\"" raw))
    [ [],"",401
    ; worker,"",403
    ; Masc_test_rbac_fixture.pat_headers fx.admin_pat,"",403
    ; admin,"?expected_base_path=%2Felsewhere&expected_masc_root=%2Felsewhere",409
    ; (Sse_wire.instance_header,"retired") :: admin,"",409
    ; admin,"?view=private",400
    ; admin,"?before=0",400
    ; admin,"?before=1&before=2",400 ];
  let status,raw = get ~router ~headers:admin (path ^ "?view=outstanding&before=9223372036854775807") in
  check int "administrator reads an empty journal" 200 status;
  check bool "no shared or retained response" true
    (contains ~needle:"cache-control: no-store" (String.lowercase_ascii raw));
  let body = json_body raw in
  check bool "no invented work" true
    (Yojson.Safe.Util.member "rows" body = `List [] &&
     Yojson.Safe.Util.member "journal" body = `String "absent");
  let module Store = Keeper_fork_store in
  let directory = Common.masc_dir_from_base_path ~base_path in
  let db = Store.open_store ~directory |> require_ok Store.describe in
  let input : Keeper_fork.input =
    { keeper=keeper_name; trace="fork-lifetime"; parent="turn"; task=None; basis=None;
      persona="keeper-private"; route="fixture"; subject="private-question";
      context="private-context"; source=Thought {turn="turn";call="one";resource=None;channel=None} } in
  ignore (Store.submit db ~now:1. input |> require_ok Store.describe);
  let status,raw = get ~router ~headers:admin path in
  check int "admin can inspect work" 200 status;
  check bool "reports the actual waiting row" true (contains ~needle:(Keeper_fork.id input) raw);
  check bool "omits inputs" false (contains ~needle:"private-question" raw)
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

(* The scope of [fx.admin_pat] is [all], which does not name
   [Manage_operator_keeper]. A person's Keeper answers it like a name nobody
   registered. *)
let test_a_read_refused_to_a_pat_names_the_missing_effect () =
  with_fixture @@ fun ~base_path:_ ~router ~fx ~admin:_ ~worker ->
  let person = "person-unread" in
  Masc_test_rbac_fixture.create_person_keeper fx ~owner:fx.worker_user_id
    ~keeper_id:"person-unread-id" ~engine_name:person;
  let refused label headers keeper denial =
    let status, raw = get ~router ~headers ("/api/v1/keepers/" ^ keeper ^ "/memory-facts") in
    check int (label ^ " is refused") 403 status;
    check string (label ^ " is told why") (Keeper_access.denial_to_string denial)
      Yojson.Safe.Util.(json_body raw |> member "error" |> to_string)
  in
  let admin_pat = Masc_test_rbac_fixture.pat_headers fx.admin_pat in
  refused "an Admin's PAT on an Operator Keeper" admin_pat keeper_name
    Keeper_access.Denied_pat_lacks_operator_keeper;
  refused "an Admin's PAT on a person's Keeper" admin_pat person Keeper_access.Denied_access;
  refused "an Admin's PAT on an unregistered name" admin_pat "nobody-keeper"
    Keeper_access.Denied_access;
  refused "a member's PAT on an Operator Keeper" worker keeper_name Keeper_access.Denied_access;
  let pat_naming effects =
    Authz_pat.issue fx.zone ~user_id:fx.admin_user_id
      ~draw:(fun () -> Random_id.hex ~bytes:16)
      ~scope:
        { Authz_types.Authorization_scope.all with
          Authz_types.Authorization_scope.allowed_effects =
            Authz_types.Effect_scope.only (Authz_types.Effect.Set.of_list effects)
        }
      ~expires_at_ms:None
    |> require_ok Authz_write.error_to_string
    |> Masc_test_rbac_fixture.pat_headers
  in
  let refused_change label effects denial =
    let status, raw =
      request ~router ~headers:(pat_naming effects) ~body:"{}" "POST"
        ("/api/v1/keepers/" ^ keeper_name ^ "/memory-scenes/chapel")
    in
    check int (label ^ " is refused") 403 status;
    check string (label ^ " is told why") (Keeper_access.denial_to_string denial)
      Yojson.Safe.Util.(json_body raw |> member "error" |> to_string)
  in
  refused_change "a change without manage_own_keeper"
    Authz_types.Effect.[ Read_state; Manage_operator_keeper ]
    Keeper_access.Denied_pat_lacks_own_keeper;
  refused_change "a change without either effect"
    Authz_types.Effect.[ Read_state; Use_tool ]
    Keeper_access.Denied_pat_lacks_operator_and_own_keeper
;;

let test_the_ordinary_read_does_not_carry_it () =
  with_fixture @@ fun ~base_path:_ ~router ~fx:_ ~admin ~worker:_ ->
  let status, raw = get ~router ~headers:admin facts_path in
  check int "admin reads ordinary facts" 200 status;
  check bool "the ordinary claim is there" true (contains ~needle:ordinary_claim raw);
  check bool "the personal claim is not" false (contains ~needle:personal_claim raw);
  check bool "the account id is not" false (contains ~needle:account_id raw)
;;

let test_searches_join_the_turn_that_returned_each_fact () =
  with_fixture @@ fun ~base_path ~router ~fx:_ ~admin ~worker ->
  let config = Workspace.default_config base_path in
  let decision_path = Keeper_types_support.keeper_decision_log_path config keeper_name in
  let id = Types.memory_id_of_claim ordinary_claim in
  let other = Types.memory_id_of_claim "another memory" in
  let query = "private query from a connector" in
  let row ?turn ?(owner = []) at ids =
    `Assoc ([ "event", `String "memory_search"; "source", `String "current"
            ; "ts_unix", `Int at; "matched_memory_ids", `List (List.map (fun id -> `String id) ids)
            ; "query", `String query ]
            @ Option.to_list (Option.map (fun ref -> "turn_ref", `String ref) turn) @ owner)
    |> Yojson.Safe.to_string
  in
  let write bytes = require_ok Fun.id (Fs_compat.save_file_atomic_strict decision_path bytes) in
  let read () =
    let status, raw = get ~router ~headers:admin facts_path in
    check int "facts with search history" 200 status;
    check bool "the private query stays in the log" false (contains ~needle:query raw);
    let open Yojson.Safe.Util in
    let json = json_body raw in
    let fact = json |> member "ordinary" |> member "facts" |> to_list
      |> List.find (fun row -> row |> member "memory_id" |> to_string = id) in
    let turns = fact |> member "events" |> member "search_turns" |> to_list
      |> List.map (fun row -> row |> member "turn_ref" |> to_string, row |> member "count" |> to_int) in
    json |> member "search_history", turns
  in
  let turn_a = "same-trace#1" and turn_b = "same-trace#2" in
  let valid = [row ~turn:turn_a 2 [id; id]; row ~turn:turn_b 3 [id]; row ~turn:turn_a 4 [id; other]] in
  let observed = [turn_a, 2; turn_b, 1] in
  let open Yojson.Safe.Util in
  write (String.concat "\n" valid ^ "\n");
  let coverage, turns = read () in
  check (list (pair string int)) "same trace can own distinct turns; each result counts once" observed turns;
  check string "whole active decision log" "available" (coverage |> member "status" |> to_string);
  write (String.concat "\n" (valid @ [row 5 [id]; row ~turn:"bad-ref" 6 [id];
    row ~turn:"other-trace#1" ~owner:["keeper_name", `String "other-keeper"] 7 [id];
    row ~turn:"unfinished#3" 9 [id]]));
  let coverage, turns = read () in
  check (list (pair string int)) "only recorded addresses returned" observed turns;
  check string "coverage on refused or unfinished rows" "partial" (coverage |> member "status" |> to_string);
  check int "missing address" 1 (coverage |> member "unlinked_searches" |> to_int);
  check int "invalid address or owner" 2 (coverage |> member "unreadable_rows" |> to_int);
  check int "private search evidence follows facts access" 403 (fst (get ~router ~headers:worker facts_path));
  write (String.make Masc.Keeper_memory_search_history.decision_tail_max_bytes 'x' ^ "\n"
         ^ row ~turn:turn_b 11 [id] ^ "\n");
  let coverage, turns = read () in
  check string "omitted prefix is visible" "partial" (coverage |> member "status" |> to_string);
  check (list (pair string int)) "complete matching row inside the tail" [turn_b, 1] turns;
  Unix.unlink decision_path;
  let missing, turns = read () in
  check string "absent log" "absent" (missing |> member "status" |> to_string);
  check (list (pair string int)) "absent log has no address" [] turns;
  Unix.mkdir decision_path 0o700;
  let unavailable, _ = read () in
  check string "unreadable log preserves current fact" "unavailable" (unavailable |> member "status" |> to_string)
;;

let checkpoint_retraction_fixture ~base_path ~keepers_dir =
  let turns_dir = Workspace.keepers_runtime_dir (Workspace.default_config base_path) in
  let at = Time_compat.now () in
  let store = require_ok (fun _ -> "open fixture store")
      (Librarian_store.boot ~memory_dir:keepers_dir ~turns_dir ~keeper_id:keeper_name ~at) in
  ignore (require_ok (fun _ -> "checkpoint fixture history") (Librarian_store.compact_log store ~at))
;;

let test_disconnected_retraction ~checkpoint () =
  with_fixture @@ fun ~base_path ~router ~fx:_ ~admin ~worker:_ ->
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let log_path = Librarian_log_store.path_for_keepers_dir ~keepers_dir ~keeper_id:keeper_name in
  let archive_path = Librarian_log_store.archive_path_of_log_path log_path in
  if checkpoint then checkpoint_retraction_fixture ~base_path ~keepers_dir;
  let read () = require_ok Private_jsonl_scan.error_to_string (Librarian_archive.history log_path) in
  let h = read () in
  let last = List.hd (List.rev h.changes) in
  let fact = h.changes
    |> List.concat_map (fun (c : Librarian_memory_change.t) -> c.added)
    |> List.find Types.is_ordinary in
  let later = { last with seq = last.seq + 1; revision = last.revision + 1; added = [];
                         removed = [fact, Librarian_effects.Retracted { by = Keeper; reason = "foreign" }] } in
  require_ok Fun.id (Librarian_archive.write_history ~archive_path { h with changes = h.changes @ [later] });
  let before = Fs_compat.load_file archive_path in
  let verify () =
    let history = read () in
    let status, raw = get ~router ~headers:admin facts_path in
    check int "facts remain available" 200 status;
    let open Yojson.Safe.Util in
    let body = json_body raw in
    let row = body |> member "ordinary" |> member "facts" |> to_list
      |> List.find (fun row -> row |> member "claim" |> to_string = ordinary_claim) in
    check int "cold-only retraction cannot be credited to the current journal" 0
      (row |> member "events" |> member "retracted_count" |> to_int);
    check bool "the missing proof is visible" true
      (Option.is_some (body |> member "events_read_error" |> to_string_option));
    let receipt = Keeper_memory_id_history.of_history ~memory_id:(Types.memory_id fact) history in
    check int "receipt omits the same foreign event" 0 receipt.retracted;
    check bool "receipt marks partial evidence" true receipt.lower_bound;
    let _, payload = Keeper_memory_id_history.receipt_field (Ok receipt) in
    check bool "wire lower bound" true (payload |> member "counts_lower_bound" |> to_bool);
    check bool "there is no verified fold" false receipt.folded;
    check bool "checkpoint refused" true (Result.is_error (Librarian_archive.write_history ~archive_path history));
    check string "evidence preserved" before (Fs_compat.load_file archive_path)
  in
  verify ();
  if checkpoint then (
    (* A damaged physical tail loses the ledger's identity proof. It
       cannot validate the extra sequence in the archive. *)
    Out_channel.with_open_gen [ Open_wronly; Open_append; Open_binary ] 0o600 log_path
      (fun oc -> output_string oc "bad\n");
    let _, journal = require_ok Private_jsonl_scan.error_to_string
        (Librarian_archive.read_for_ledger log_path ~current:[]) in
    check bool "ledger still rejects the physical tail" true (Option.is_none journal.live);
    verify ())
;;

let test_damaged_journal_without_archive () =
  with_fixture @@ fun ~base_path ~router ~fx:_ ~admin ~worker:_ ->
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let path = Librarian_log_store.path_for_keepers_dir ~keepers_dir ~keeper_id:keeper_name in
  check bool "no cold archive" false (Sys.file_exists (Librarian_log_store.archive_path_of_log_path path));
  let valid = Fs_compat.load_file path in
  let check_damage bytes =
    Fs_compat.save_file path bytes;
    let status, raw = get ~router ~headers:admin facts_path in
    check int "facts remain readable" 200 status;
    let open Yojson.Safe.Util in
    let body = json_body raw in
    let detail = body |> member "events_read_error" |> to_string in
    check bool "one damaged journal line" true
      (String.starts_with ~prefix:"1 unreadable or conflicting" detail);
    check int "retrieval errors stay separate" 0 (body |> member "events_unreadable_lines" |> to_int)
  in
  check_damage "bad\n";
  check_damage ("bad\n" ^ valid)
;;

let test_folded_retraction_on_facts_route () =
  with_fixture @@ fun ~base_path ~router ~fx:_ ~admin ~worker:_ ->
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let log_path = Librarian_log_store.path_for_keepers_dir ~keepers_dir ~keeper_id:keeper_name in
  let archive_path = Librarian_log_store.archive_path_of_log_path log_path in
  checkpoint_retraction_fixture ~base_path ~keepers_dir;
  let read () = require_ok Private_jsonl_scan.error_to_string (Librarian_archive.history log_path) in
  (* Keep the checkpoint after the synthetic archive. The checkpoint
     itself belongs to the active file, not the detail being extended. *)
  let cold () =
    let h = read () in
    { h with changes = List.rev (List.tl (List.rev h.changes)) }
  in
  let history = cold () in
  let last = List.hd (List.rev history.changes) in
  let fact = history.changes
    |> List.concat_map (fun (c : Librarian_memory_change.t) -> c.added)
    |> List.find Types.is_ordinary in
  let change i added removed =
    { last with seq = last.seq + i; revision = last.revision + i; added; removed }
  in
  let retract = Librarian_effects.Retracted { by = Keeper; reason = "correct fact" } in
  let write h =
    require_ok Fun.id (Librarian_archive.write_history ~archive_path h);
    let newest = List.hd (List.rev h.changes) in
    match require_ok (fun _ -> "read fixture checkpoint") (Librarian_log_store.read_tail log_path) with
    | Written { last = Committed cp; rows_end; row_sha; _ } ->
      let next = Librarian_log.Committed { cp with seq = newest.seq + 1 } in
      ignore (require_ok (fun _ -> "advance fixture checkpoint")
                (Librarian_log_store.rewrite_compacted ~previous:row_sha ~path:log_path ~at_end:rows_end next))
    | Nothing_written | Written { last = Started _; _ } -> fail "missing fixture checkpoint"
  in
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
    check bool (label ^ " exact receipt") false receipt.lower_bound;
    check (option string) (label ^ " exact HTTP") None (body |> member "events_read_error" |> to_string_option)
  in
  let width = Librarian_archive.max_detailed_rows in
  let filler first = List.init width (fun i -> change (first + i) [] []) in
  let readd first = [change first [] [fact, retract]; change (first + 1) [fact] []] in
  let append changes =
    let h = cold () in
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
  let folded = cold () in
  let expected_partial_error =
    Some "older history was folded without complete retraction counts"
  in
  let open Yojson.Safe.Util in
  let check_lower_bound ?(expected = expected_partial_error) label =
    let status, raw = get ~router ~headers:admin facts_path in
    check int (label ^ " status") 200 status;
    check (option string) (label ^ " error") expected
      (json_body raw |> member "events_read_error" |> to_string_option)
  in
  write { folded with changes = List.tl folded.changes };
  let incomplete = Keeper_memory_id_history.of_history ~memory_id:(Types.memory_id fact) (read ()) in
  check bool "the missing detail limits counts" true incomplete.lower_bound;
  check bool "the folded counters are still present" false incomplete.folded;
  check_lower_bound "missing detail after a verified fold"
    ~expected:(Some "Memory journal coverage is incomplete. Retraction counts are lower bounds.");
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
   | Tui_wire.Recovery_required _ | Tui_wire.Unconfirmed _ -> fail "the client did not read a retraction");
  (match read admin with
   | Ok (Tui_wire.Snapshot { facts = []; revision = _ }) -> ()
   | Ok _ | Error _ -> fail "the retracted fact is still listed");
  match post_retraction ~state ~actor request with
  | Tui_wire.Not_current -> ()
  | Tui_wire.Retracted _ | Tui_wire.Rejected _ | Tui_wire.Not_taken _
  | Tui_wire.Recovery_required _ | Tui_wire.Unconfirmed _ -> fail "sending it again does not read as not current"
;;

(* The same request can withdraw ordinary and personal facts. Each row
   reflects what its own write may report, including in a mixed batch. *)
let test_summary_is_scoped_to_the_ordinary_target () =
  with_fixture @@ fun ~base_path:_ ~router ~fx ~admin ~worker:_ ->
  let open Yojson.Safe.Util in
  let field name json = json |> member name |> to_string in
  let _, raw = get ~router ~headers:admin personal_path in
  let personal = json_body raw |> member "facts" |> index 0 |> field "memory_id" in
  let ordinary = Types.memory_id_of_claim ordinary_claim in
  let row id = `Assoc [ "memory_id", `String id; "reason", `String "wrong account" ] in
  let body =
    Yojson.Safe.to_string
      (`Assoc [ "plan_id", `String "mixed-targets"
              ; "retractions", `List [ row personal; row ordinary ] ])
  in
  let submit () =
    let status, raw =
      request ~router ~headers:(Masc_test_rbac_fixture.admin_headers ~unsafe:true fx)
        ~body "POST" (Tui_wire.retraction_path ~keeper:keeper_name)
    in
    check int "the operator can retract the two facts" 200 status;
    match json_body raw |> member "retractions" |> to_list with
    | [ person; general ] ->
      check string "the first receipt names the personal target" personal (field "memory_id" person);
      check string "the second names the ordinary target" ordinary (field "memory_id" general);
      person, general
    | _ -> fail "missing retraction receipts"
  in
  let person, general = submit () in
  List.iter (fun r -> check string "the fact left" "retracted" (field "outcome" r)) [ person; general ];
  let retained json = List.assoc_opt "working_state_retained" (to_assoc json) in
  check bool "personal withdrawal reveals no summary state" true (Option.is_none (retained person));
  check bool "no working state in this ordinary write" true (retained general = Some (`Bool false));
  let person, general = submit () in
  List.iter (fun r ->
    check string "already gone" "not_current" (field "outcome" r);
    check bool "no new observation without a write" true (Option.is_none (retained r)))
    [ person; general ]
;;

let replace_memory_table ~sw state () =
  ignore (Keeper_memory_writers.start ~sw ~config:(Mcp_server.workspace_config state)
    ~ask:(fun _ -> fail "unexpected read") ~ask_room:(fun _ -> fail "unexpected room request")
    ~start_turn_log:(fun _ -> Error "unexpected writer"))

let test_memory_scenes () =
  let module Scenes = Server_dashboard_http_keeper_memory_scenes in
  with_fixture @@ fun ~base_path ~router ~fx ~admin ~worker ->
  Eio.Switch.run @@ fun sw ->
  let previous_runtime = Runtime_config_commit.For_testing.snapshot () in
  let previous_startup = Runtime_startup_state.get () in
  Fun.protect ~finally:(fun () ->
    Runtime_config_commit.For_testing.restore previous_runtime;
    Runtime_startup_state.set previous_startup) @@ fun () ->
  let install_model ~image_output api_name =
    let config_path = Filename.concat base_path "scene-runtime.toml" in
    Fs_compat.save_file config_path (Printf.sprintf {|
[runtime]
default = "main"
[providers.fixture]
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1/v1"
[runtime.orders.main]
steps = [{ service = "fixture", model = %S }]
[runtime.services.fixture.models.%S]
max-context = 32000
tools-support = false
[runtime.services.fixture.models.%S.capabilities]
supports-image-input = true
supports-image-output = %b
|} api_name api_name api_name image_output);
    Runtime.init_default ~config_path |> require_ok Fun.id
  in
  let configure ~image_output =
    install_model ~image_output (if image_output then "gpt-image-2" else "fixture-vision-reader")
  in
  let state = Option.get (Server_auth.For_testing.snapshot_server_state ()) in
  let room keeper = "/api/v1/keepers/" ^ keeper ^ "/memory-scenes/chapel" in
  let path = room keeper_name in
  let pin path moment = Printf.sprintf "%s?moment=%d" path moment in
  let field json key = Yojson.Safe.Util.(json |> member key |> to_string) in
  let number json key = Yojson.Safe.Util.(json |> member key |> to_int) in
  let midnight = fst (Unix.mktime { (Unix.localtime 0.) with tm_year = 124; tm_mon = 0;
    tm_mday = 3; tm_hour = 0; tm_min = 0; tm_sec = 0 }) in
  let clock = ref (midnight -. 0.25) in
  let fresh ?(name = keeper_name) () =
    let path = room name in
    let target = Option.get (Scenes.route path) in
    let request = Httpun.Request.create ~headers:(Httpun.Headers.of_list admin) `GET path in
    let reauthorize () = Server_auth_gate_wrappers.decide_keeper_subpath
      ~scope:Server_auth_context.Private_read ~keeper:name request in
    let status, raw = exchange ~handler:(fun raw -> Scenes.handle_get ~now:(fun () -> !clock)
        ~reauthorize state (Http_reqd.of_httpun raw) target)
        ("GET " ^ path ^ " HTTP/1.1\r\nHost: 127.0.0.1:8935\r\n\r\n") in
    check int "fresh server-clock scene" 200 status;
    json_body raw
  in
  let unavailable expected (status, raw) =
    check int "no generating runtime" 503 status;
    check string "image generation is unavailable" expected (field (json_body raw) "error")
  in
  let body revision = Yojson.Safe.to_string (`Assoc ["revision", `String revision]) in
  let mutate = request ~router ~headers:(Masc_test_rbac_fixture.admin_headers ~unsafe:true fx) in
  configure ~image_output:false;
  unavailable "generator_unavailable" (get ~router ~headers:admin path);
  unavailable "generator_unavailable" (mutate ~body:(body (String.make 64 '0')) "POST" path);
  configure ~image_output:true;
  let initial = fresh () in
  let first_moment = number initial "moment" in
  let revision = field initial "revision" in
  let source_revision = field initial "source_revision" in
  check int "next date begins in 250ms" 250 (number initial "refresh_after_ms");
  clock := midnight;
  let tomorrow = fresh () in
  check int "new day gets a fresh quarter-hour" 900000 (number tomorrow "refresh_after_ms");
  clock := midnight +. 0.125;
  let another_visit = fresh () in
  check bool "two instants within one second get distinct frames" false
    (String.equal (field tomorrow "revision") (field another_visit "revision"));
  clock := midnight +. 47.;
  let later = fresh () in
  let later_moment = number later "moment" in
  List.iter (fun frame -> check string "same memories and model across time" source_revision (field frame "source_revision"))
    [tomorrow; another_visit; later];
  check bool "midnight changes the model frame" false (String.equal revision (field tomorrow "revision"));
  check bool "another visit within the same quarter changes the frame" false
    (String.equal (field tomorrow "revision") (field later "revision"));
  let image revision = pin (path ^ "/" ^ revision ^ "/image") first_moment in
  let metadata () =
    let status, raw = get ~router ~headers:admin (pin path first_moment) in
    check int "scene metadata" 200 status;
    check bool "metadata omits claims" false (contains ~needle:ordinary_claim raw);
    json_body raw
  in
  check string "pinned moment survives rollover" revision (field (metadata ()) "revision");
  check int "retained frame already due" 0 (number (metadata ()) "refresh_after_ms");
  List.iter (fun query -> check int "reject malformed, duplicate and future moments" 400
      (fst (get ~router ~headers:admin (path ^ query))))
    ["?moment=bad"; "?moment=-1"; "?moment=0x4"; "?moment=";
     "?moment=1&moment=2"; "?moment=999999999999999"];
  check string "reading does not draw" "missing" (field initial "state");
  check int "other user cannot read metadata" 403 (fst (get ~router ~headers:worker path));
  check int "malformed revision" 400 (fst (mutate ~body:{|{"revision":"bad"}|} "POST" path));
  let foreign = `Assoc ["revision", `String revision; "expected_workspace",
    `Assoc ["base_path", `String "/other"; "masc_root", `String "/other/.masc"]] in
  check int "other workspace cannot dispatch" 409 (fst (mutate ~body:(Yojson.Safe.to_string foreign) "POST" path));
  Masc_test_rbac_fixture.create_person_keeper fx ~owner:fx.worker_user_id
    ~keeper_id:"person-sanctuary-id" ~engine_name:"person-sanctuary";
  let personal = "/api/v1/keepers/person-sanctuary/memory-scenes/eclipse" in
  check int "admin cannot read someone else's room" 403 (fst (get ~router ~headers:admin personal));
  let status, empty = get ~router ~headers:(Masc_test_rbac_fixture.worker_headers fx) personal in
  check int "owner can see their empty room" 200 status;
  check string "no ordinary memories" "empty" (field (json_body empty) "state");
  let remember name claim =
    let config = Mcp_server.workspace_config state in
    Masc_test_deps.ensure_memory_writer ~sw ~config name;
    let writers = Option.get (Keeper_memory_writers.find ~base_path) in
    match Librarian_writers.write writers name ~by:Librarian_effects.Keeper ~trace:"scene"
        (Remember { claim; category = Types.Preference; basis = Types.Observed Types.Transcript }) with
    | Written _ -> ()
    | _ -> fail "expected a new ordinary memory"
  in
  remember "person-sanctuary" "the shell in my window";
  unavailable "personal_generator_unavailable" (get ~router ~headers:(Masc_test_rbac_fixture.worker_headers fx) personal);
  unavailable "personal_generator_unavailable"
    (request ~router ~headers:(Masc_test_rbac_fixture.worker_headers ~unsafe:true fx) ~body:(body revision) "POST" personal);
  let calls = ref 0 in
  let png = Base64.decode_exn
      "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=" in
  let captured_visits = ref [] in
  let other_keeper = "observatory-keeper" in
  let other_claim = "I polished the obsidian lens in the observatory." in
  Masc_test_rbac_fixture.register_operator_keeper fx other_keeper;
  remember other_keeper other_claim;
  let draw ?(name = keeper_name) ?(moment = first_moment) ?(ambiguous = false) ?before_send_failure revision during =
    let target = Option.get (Scenes.route (room name)) in
    let render ~authority:_ ~base_path:_ ~keeper ~reserve_dispatch ~read_claim () =
      match reserve_dispatch () with
      | Error reason -> Error (Keeper_generate_image.Dispatch_refused reason)
      | Ok () ->
        let claim = match before_send_failure with
          | Some reason -> during (); Error reason
          | None -> Result.map_error (fun e -> Keeper_generate_image.Memory_read_refused e) (read_claim ()) in
        match claim with
        | Error reason -> Error reason
        | Ok claim ->
          check string "render for the requested Keeper" name keeper;
          let brief = Yojson.Safe.from_string claim in
          let memories = Yojson.Safe.Util.(brief |> member "memories" |> to_list |> List.map to_string) in
          let own, other =
            if String.equal name other_keeper then other_claim, ordinary_claim else ordinary_claim, other_claim in
          check bool "the Keeper's own remembered detail is sent" true (List.mem own memories);
          check bool "the other Keeper's memory is excluded" false (List.mem other memories);
          check bool "personal conversation claim excluded" false (contains ~needle:personal_claim claim);
          captured_visits := field brief "local_time" :: !captured_visits;
          incr calls;
          during ();
          if ambiguous then Error Keeper_generate_image.Generation_failed else Ok ("image/png", png)
    in
    let headers = Masc_test_rbac_fixture.admin_headers ~unsafe:true fx in
    let path = pin (room name) moment in
    let request = Httpun.Request.create ~headers:(Httpun.Headers.of_list headers) `POST path in
    let reauthorize () = Server_auth_gate_wrappers.decide_keeper_subpath
      ~scope:Server_auth_context.Private_mutate ~keeper:name request in
    let payload = body revision in
    exchange ~handler:(fun raw -> Scenes.handle_post ~now:(fun () -> !clock) ~render ~reauthorize state (Http_reqd.of_httpun raw) target payload)
      ("POST " ^ path ^ " HTTP/1.1\r\nHost: 127.0.0.1:8935\r\nContent-Length: 0\r\n\r\n")
  in
  clock := midnight -. 0.25;
  List.iter (fun refusal ->
    unavailable "generator_temporarily_unavailable" (draw ~before_send_failure:refusal revision Fun.id);
    check string "a definite failure before sending releases the edition" "missing" (field (metadata ()) "state"))
    [Keeper_generate_image.Generator_unavailable; Provider_not_dispatched];
  unavailable "generator_unavailable"
    (draw ~before_send_failure:Keeper_generate_image.Generator_unavailable revision
       (fun () -> configure ~image_output:false));
  configure ~image_output:true;
  check int "no provider dispatch while temporarily unavailable" 0 !calls;
  let status, raw = draw revision (fun () ->
    clock := midnight +. 1.;
    check string "another view sees the active draw" "in_progress" (field (metadata ()) "state");
    check int "concurrent POST cannot dispatch" 409 (fst (draw revision Fun.id))) in
  check int "in-flight scene publishes across midnight" 200 status;
  let published = json_body raw in
  check int "late model response retains original instant" first_moment (number published "moment");
  check int "late model response signals rollover" 0 (number published "refresh_after_ms");
  clock := midnight +. 47.;
  check string "ready for either client" "ready" (field (metadata ()) "state");
  check int "a second display reuses the first edition" 200 (fst (draw revision Fun.id));
  check int "one dispatch" 1 !calls;
  check int "later moment with the same memories reaches the model" 200
    (fst (draw ~moment:later_moment (field later "revision") Fun.id));
  (match !captured_visits with
   | [after; before] ->
     check bool "model sees date and local clock before midnight" true
       (String.starts_with ~prefix:"2024-01-02T23:59:59.750" before);
     check bool "model sees next date and new local clock" true
       (String.starts_with ~prefix:"2024-01-03T00:00:47.000" after);
     check bool "the local UTC offset identifies the actual instants" true
       (Time_codec.parse_rfc3339 ~strict:true before = Ok (midnight -. 0.25)
        && Time_codec.parse_rfc3339 ~strict:true after = Ok (midnight +. 47.))
   | _ -> fail "expected exactly two separately dated model briefs");
  let status, raw = get ~router ~headers:admin (image revision) in
  check int "published image" 200 status;
  check bool "private raster bypasses shared caches" true (contains ~needle:"cache-control: no-store" (String.lowercase_ascii raw));
  check string "original model pixels" png (body_text raw);
  configure ~image_output:false;
  unavailable "generator_unavailable" (get ~router ~headers:admin (image revision));
  unavailable "generator_unavailable" (draw revision Fun.id);
  check int "removing image output cannot redispatch the renderer" 2 !calls;
  configure ~image_output:true;
  check int "other user cannot read the pixels" 403 (fst (get ~router ~headers:worker (image revision)));
  let image_path = image revision in
  let target = Option.get (Scenes.route (Uri.path (Uri.of_string image_path))) in
  let image_request = Httpun.Request.create ~headers:(Httpun.Headers.of_list admin) `GET image_path in
  let reauthorize () = Server_auth_gate_wrappers.decide_keeper_subpath
    ~scope:Server_auth_context.Private_read ~keeper:keeper_name image_request in
  let during_final_memory change =
    let checked_equipment = ref false in
    let located_edition = ref false in
    let read_equipment ~base_path ~keeper =
      checked_equipment := !located_edition;
      located_edition := true;
      Candle_equipment.read_persisted ~now:Time_compat.now ~base_path ~keeper in
    let read_memories ~keepers_dir ~keeper_id =
      let snapshot = Keeper_memory_os_current.read_for_keepers_dir ~keepers_dir ~keeper_id in
      if not !checked_equipment then snapshot else
        let committed, signal = Eio.Promise.create () in
        fst (Eio.Fiber.pair
          (fun () -> Eio.Promise.await committed; snapshot)
          (fun () -> change (); Eio.Promise.resolve signal ())) in
    exchange ~handler:(fun raw ->
      Scenes.handle_get ~read_equipment ~read_memories ~reauthorize state (Http_reqd.of_httpun raw) target)
      ("GET " ^ image_path ^ " HTTP/1.1\r\nHost: 127.0.0.1:8935\r\n\r\n")
  in
  let at = require_ok Fun.id (Candle_stamp.at ~now:Time_compat.now) in
  let crown = Option.get (Keeper_portrait_item.of_id "crown") in
  let record bodies =
    let rows = List.map (fun body -> { Candle_event.at; body }) bodies in
    Candle_ledger.update ~base_path (fun _ -> Ok (rows, ()))
    |> require_ok (Candle_ledger.update_error_to_string Fun.id) in
  let status, raw = during_final_memory (fun () ->
    record Candle_event.[Half_life_set Candle_decay.Off;
      Granted { keeper = keeper_name; amount_milli = 700; reason = "scene wardrobe" };
      Purchased { keeper = keeper_name; item = crown; amount_milli = 700; equipped = true }]) in
  check int "equipping a crown during the last memory read blocks the loaded raster" 409 status;
  check string "the old wardrobe is refused" "scene_changed" (field (json_body raw) "error");
  let equipped = Candle_equipment.read_persisted ~now:Time_compat.now ~base_path ~keeper:keeper_name
    |> require_ok Fun.id in
  check bool "the crown was committed" true
    (Keeper_portrait_item.in_slot equipped (Keeper_portrait_item.slot crown) = Some crown);
  record [Candle_event.Equipped { keeper = keeper_name; slot = Keeper_portrait_item.slot crown; choice = Default }];
  let status, raw = during_final_memory (fun () ->
    install_model ~image_output:true "fixture-second-painter") in
  check int "replacing the painter during the last memory read blocks the loaded raster" 409 status;
  check string "the old painter is refused" "scene_changed" (field (json_body raw) "error");
  configure ~image_output:true;
  let image_during change =
    let equipment_reads = ref 0 in
    let read_equipment ~base_path ~keeper =
      let equipment = Candle_equipment.read_persisted ~now:Time_compat.now ~base_path ~keeper in
      incr equipment_reads;
      (* The first read locates the edition. Pause the last check, after the
         private bytes have been loaded but before the response can use them. *)
      if !equipment_reads <> 2 then equipment else
        let changed, signal = Eio.Promise.create () in
        fst (Eio.Fiber.pair
          (fun () -> Eio.Promise.await changed; equipment)
          (fun () -> change (); Eio.Promise.resolve signal ()))
    in
    exchange ~handler:(fun raw ->
      Scenes.handle_get ~read_equipment ~reauthorize state (Http_reqd.of_httpun raw) target)
      ("GET " ^ image_path ^ " HTTP/1.1\r\nHost: 127.0.0.1:8935\r\n\r\n")
  in
  unavailable "generator_unavailable" (image_during (fun () -> configure ~image_output:false));
  configure ~image_output:true;
  let status, raw = image_during (fun () -> install_model ~image_output:true "fixture-second-painter") in
  check int "replacing the generator during the final equipment read blocks the loaded raster" 409 status;
  check string "the image belongs to the previous generator" "scene_changed" (field (json_body raw) "error");
  configure ~image_output:true;
  let status, raw = image_during (fun () ->
    let request : Tui_wire.retraction_request =
      { keeper = keeper_name; plan_id = "retract-during-scene-equipment"
      ; memory_id = Types.memory_id_of_claim ordinary_claim
      ; reason = Option.get (Tui_wire.reason_of_input "withdrawn during equipment read") } in
    match post_retraction ~state ~actor:(Masc_test_rbac_fixture.admin_actor fx) request with
    | Tui_wire.Retracted _ -> ()
    | _ -> fail "fixture memory was not withdrawn") in
  check int "withdrawal during the final equipment read blocks the loaded raster" 409 status;
  check string "the withdrawn image has no current source" "scene_changed" (field (json_body raw) "error");
  remember keeper_name ordinary_claim;
  remember keeper_name "a brass bell in the courtyard";
  let changed = metadata () in
  check string "new memory needs a new painting" "missing" (field changed "state");
  let second = field changed "revision" in
  check bool "different memory revision" false (String.equal revision second);
  check int "withdrawn edition inaccessible" 409 (fst (get ~router ~headers:admin (image revision)));
  check int "no dispatch for stale edition" 409 (fst (draw revision Fun.id));
  check int "memory changes before publication" 409
    (fst (draw second (fun () -> remember keeper_name "a copper star appears in the bell")));
  check int "no stale art served" 409 (fst (get ~router ~headers:admin (image second)));
  check int "two moments and changed memories dispatched" 3 !calls;
  let third = field (metadata ()) "revision" in
  check int "a lost provider result is uncertain" 409 (fst (draw ~ambiguous:true third Fun.id));
  check string "disconnected request stays uncertain" "outcome_unknown" (field (metadata ()) "state");
  check int "another client cannot repeat a paid dispatch" 409 (fst (draw third Fun.id));
  check int "uncertain call dispatched once" 4 !calls;
  let other_frame = fresh ~name:other_keeper () in
  check int "another Keeper paints only its own memories" 200
    (fst (draw ~name:other_keeper ~moment:(number other_frame "moment") (field other_frame "revision") Fun.id));
  clock := !clock +. 1.;
  let last = fresh () in
  let moment = number last "moment" and revision = field last "revision" in
  unavailable "generator_unavailable" (draw ~moment revision (fun () -> configure ~image_output:false));
  configure ~image_output:true;
  check string "a provider result returned after removal stays unpublished" "outcome_unknown"
    (get ~router ~headers:admin (pin path moment) |> snd |> json_body |> fun info -> field info "state");
  clock := !clock +. 1.;
  let new_frame = fresh () in
  let status, raw = draw ~moment:(number new_frame "moment") (field new_frame "revision")
      (replace_memory_table ~sw state) in
  check int "a new table at the same path prevents publication" 409 status;
  check string "new table needs a new observation" "scene_changed" (field (json_body raw) "error");
  check string "old pixels were never stored" "outcome_unknown"
    (get ~router ~headers:admin (pin path (number new_frame "moment")) |> snd |> json_body
     |> fun info -> field info "state")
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
      (Keeper_memory_postcard_store.image (scoped other) ~version_id:first = Error Missing_version));
  Eio.Switch.run @@ fun sw ->
  remember_memory (Mcp_server.workspace_config state) ~name:keeper_name ~claim:personal_claim
    ~basis:(Types.Observed (Types.Personal (observation ())));
  let version_id = "afb0b9e0-7c51-456e-a94e-41cdccfa94b9" in
  let refused (status, raw) =
    check int "a new table at the same path prevents sending" 500 status;
    check string "recheck lost its table" "memory_unavailable"
      Yojson.Safe.Util.(json_body raw |> member "error" |> to_string);
    check bool "failed before sending releases the reservation" true
      (generation_status store ~version_id = Ok (Available ()))
  in
  refused (render ~before_dispatch:(replace_memory_table ~sw state)
             ~expect_send:false version_id png_a Fun.id);
  let n = ref 0 in
  let refuse_when () =
    incr n;
    if !n = 4 then replace_memory_table ~sw state ();
    false
  in
  refused (render ~refuse_when ~expect_send:false version_id png_a Fun.id)
;;

let test_scene_raster_retention () =
  let module Store = Keeper_memory_postcard_store in
  with_fixture @@ fun ~base_path ~router:_ ~fx:_ ~admin:_ ~worker:_ ->
  let moment key =
    let revision = Agent_core_sha256.hex key in
    require_ok (fun _ -> "invalid scene scope") (Store.scene_scope ~base_path ~keeper:keeper_name ~revision)
  in
  let publish (store, version_id) bytes =
    match Store.reserve store ~version_id with
    | Ok (Store.Available dispatch) ->
      ignore (require_ok (fun _ -> "failed to publish frame")
        (Store.complete dispatch ~mime_type:"image/png" ~bytes))
    | Ok (Store.Completed _ | Store.Outcome_unknown) | Error _ -> fail "expected a fresh dispatch"
  in
  let old, old_id = moment "before dawn" and latest, latest_id = moment "sunrise" in
  publish (old, old_id) (String.make Attachment_store.default_ephemeral_max_bytes 'a');
  publish (latest, latest_id) "new-raster";
  check bool "an evicted scene cannot redispatch its spent moment" true
    (Store.reserve old ~version_id:old_id = Error Store.Scene_retired);
  check bool "an evicted image returns no raster" true
    (Store.image old ~version_id:old_id = Error Store.Scene_retired);
  check bool "the newly painted moment is still visible" true
    (Store.image latest ~version_id:latest_id = Ok ("image/png", "new-raster"))
;;

let test_postcard_store_rejects_non_v2_schema () =
  let module Store = Keeper_memory_postcard_store in
  with_fixture @@ fun ~base_path ~router:_ ~fx:_ ~admin:_ ~worker:_ ->
  let memory_id = Types.memory_id_of_claim personal_claim in
  let version_id = "2b1e39f7-4f86-45dc-95dc-5f0d64652f11" in
  let store =
    require_ok (fun _ -> "invalid memory scope")
      (Store.scope ~base_path ~keeper:keeper_name ~memory_id)
  in
  let masc_dir = Common.masc_dir_from_base_path ~base_path in
  let postcards_dir = Filename.concat masc_dir Store.dirname in
  let keeper_dir = Filename.concat postcards_dir keeper_name in
  (try Unix.mkdir postcards_dir 0o700 with Unix.Unix_error (Unix.EEXIST, _, _) -> ());
  (try Unix.mkdir keeper_dir 0o700 with Unix.Unix_error (Unix.EEXIST, _, _) -> ());
  let db_path = Filename.concat keeper_dir "editions.sqlite3" in
  let db = Sqlite3.db_open db_path in
  Fun.protect
    ~finally:(fun () -> ignore (Sqlite3.db_close db : bool))
    (fun () ->
       match
         Sqlite3.exec
           db
           "CREATE TABLE versions (memory TEXT NOT NULL, version TEXT NOT NULL, mime TEXT NOT NULL, image BLOB NOT NULL, UNIQUE (memory, version));\n\
            CREATE TABLE selection (memory TEXT PRIMARY KEY NOT NULL, version TEXT NOT NULL);\n\
            PRAGMA user_version = 1;"
       with
       | rc when Sqlite3.Rc.is_success rc -> ()
       | rc -> fail ("seed v1 db failed: " ^ Sqlite3.Rc.to_string rc));
  check bool "list rejects non-v2 schema" true (Store.list store = Error Store.Store_failure);
  check bool "generation_status rejects non-v2 schema" true
    (Store.generation_status store ~version_id = Error Store.Store_failure);
  check bool "reserve rejects non-v2 schema without migrating" true
    (Store.reserve store ~version_id = Error Store.Store_failure);
  check bool "select rejects non-v2 schema" true
    (Store.select store ~version_id = Error Store.Store_failure);
  check bool "image rejects non-v2 schema" true
    (Store.image store ~version_id = Error Store.Store_failure)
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
  | Tui_wire.Recovery_required _ | Tui_wire.Unconfirmed _ -> fail "an unregistered Keeper does not read as not taken"
;;

let ordinary_claims ~base_path =
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  match Keeper_memory_os_current.read_for_keepers_dir ~keepers_dir ~keeper_id:keeper_name with
  | Ok (Some (snapshot : Keeper_memory_os_current.t)) ->
    List.map (fun (fact : Types.fact) -> fact.claim) snapshot.facts
  | Ok None -> []
  | Error detail -> fail detail
;;

(* Newest first. *)
let memory_commits ~base_path : Librarian_log.commit list =
  let path =
    Librarian_log_store.path_for_keepers_dir ~keeper_id:keeper_name
      ~keepers_dir:(Config_dir_resolver.keepers_dir_for_base_path ~base_path)
  in
  require_ok Private_jsonl_scan.error_to_string
    (Librarian_log_store.fold path ~init:[]
       ~f:(fun newer (scanned : Librarian_log_store.scanned) ->
         match scanned.line with
         | Ok (Committed commit) -> commit :: newer
         | Ok (Started _) -> newer
         | Error (_ : Librarian_log_store.undecodable) -> fail "a commit line does not decode"))
;;

(* A person's correction through the mounted route, up to the commit line and
   the snapshot the Keeper's next turn reads. *)
let test_an_operator_corrects_a_memory () =
  with_fixture @@ fun ~base_path ~router ~fx ~admin ~worker:_ ->
  let open Yojson.Safe.Util in
  let post ?(keeper = keeper_name) headers body =
    request ~router ~headers ~body "POST" ("/api/v1/keepers/" ^ keeper ^ "/memory/corrections")
  in
  let operator = Masc_test_rbac_fixture.admin_headers ~unsafe:true fx in
  let correction memory_id claim =
    Yojson.Safe.to_string
      (`Assoc
         [ "plan_id", `String "correct-1"
         ; "memory_id", `String memory_id
         ; "claim", `String claim
         ])
  in
  let field name json = json |> member name |> to_string in
  let old_id = Types.memory_id_of_claim ordinary_claim in
  let corrected_claim = "the port is 8936\nit moved with the last release" in
  let corrected_id = Types.memory_id_of_claim corrected_claim in
  let body = correction old_id corrected_claim in
  let seeded = List.length (memory_commits ~base_path) in
  check int "a signed-in person who is not an Admin is refused" 403
    (fst (post (Masc_test_rbac_fixture.worker_headers ~unsafe:true fx) body));
  Masc_test_rbac_fixture.create_person_keeper fx ~owner:fx.worker_user_id
    ~keeper_id:"person-corrected-id" ~engine_name:"person-corrected";
  check int "an Admin is refused on a person's own Keeper" 403
    (fst (post ~keeper:"person-corrected" operator body));
  check int "a refused request commits nothing" seeded (List.length (memory_commits ~base_path));
  let status, raw = post operator body in
  check int "the operator corrects the memory" 200 status;
  let answer = json_body raw in
  check bool "no summary in this correction" false
    (answer |> member "working_state_retained" |> to_bool);
  check (list string) "the answer names the request, the new memory and the outcome"
    [ keeper_name; "correct-1"; old_id; corrected_id; "corrected" ]
    (List.map
       (fun name -> field name answer)
       [ "keeper"; "plan_id"; "memory_id"; "corrected_memory_id"; "outcome" ]);
  check (list string) "and what left Memory" [ old_id ]
    (answer |> member "removed_memory_ids" |> to_list |> List.map to_string);
  check (list string) "the new text stands in the old one's place" [ corrected_claim ]
    (ordinary_claims ~base_path);
  (match memory_commits ~base_path with
   | [] -> fail "nothing was committed"
   | last :: _ as committed ->
     check int "one commit" (seeded + 1) (List.length committed);
     (match last.cause with
      | Direct { by = Operator by; trace; write = Supersede { old; claim; category = _; basis = _ } } ->
        check (list string) "the log names the person, the request and both memories"
          [ Masc_test_rbac_fixture.admin_actor fx; "correct-1"; old_id; corrected_claim ]
          [ by; trace; old; claim ]
      | Direct { by = Keeper | Operator _; write = Remember _ | Supersede _ | Retract _; _ }
      | Adopt _ | Read _ | Make_room _ | Skip _ | Molt_and_synthesize _ | Checkpoint _ ->
        fail "the last commit line is not the operator's correction");
     check (list (pair string string)) "and keeps the old text beside what took its place"
       [ ordinary_claim, corrected_id ]
       (List.map
          (fun ((fact : Types.fact), (removal : Librarian_effects.removal)) ->
             ( fact.claim
             , match removal with
               | Superseded_by id -> id
               | Dropped _ | Merged_into _ | Revised_into _ | Retracted _ | Support_lost _
               | Molted _ -> fail "the old memory left for another reason" ))
          last.effects.removed));
  let status, raw = post operator body in
  check int "the same request again" 200 status;
  check string "finds the memory corrected" "already_corrected" (field "outcome" (json_body raw));
  check bool "the repeat commits no summary observation" false
    (List.mem_assoc "working_state_retained" (to_assoc (json_body raw)));
  let personal_id =
    let (_ : int), raw = get ~router ~headers:admin personal_path in
    json_body raw |> member "facts" |> index 0 |> field "memory_id"
  in
  List.iter
    (fun (label, expected_status, expected_code, body) ->
       let status, raw = post operator body in
       check int label expected_status status;
       check string (label ^ ": code") expected_code (field "code" (json_body raw)))
    [ ( "a memory that is gone"
      , 409
      , "memory_fact_not_current"
      , correction old_id "the port is 9000" )
    ; ( "the text the memory has"
      , 400
      , "invalid_request"
      , correction corrected_id corrected_claim )
    ; "a blank text", 400, "invalid_request", correction corrected_id "  "
    ; "a personal memory", 400, "invalid_request", correction personal_id "reply in English"
    ];
  check int "none of them commits" (seeded + 1) (List.length (memory_commits ~base_path));
  check (list string) "or changes Memory" [ corrected_claim ] (ordinary_claims ~base_path)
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
  let input = `Assoc [ "query", `String "ordinary port"; "source", `String "current" ] in
  let store_capture ?(input = input) ?(wire = wire) turn ~result ~name ~reply_request_node_id =
    let assistant =
      Message.make_message ~role:Assistant [ ToolUse { id = tool_use_id; name; input } ] in
    Snapshot.write_best_effort ~config ~keeper:keeper_name ~trace_id
      ~absolute_turn:turn ~runtime_profile:"local" ~wire ~reply_request_node_id
      ~automatic_memory_digest:None
      ~system_prompt:"fixture system prompt" ~messages:[ assistant; result ] ~tools:[]
  in
  let exact_reply = Some "native-request-node" in
  ignore (store_capture 1 ~result:tool_result ~name:memory_tool_name ~reply_request_node_id:exact_reply);
  ignore (store_capture 2 ~result:tool_result ~name:memory_tool_name ~reply_request_node_id:None);
  ignore (store_capture 3 ~result:tool_result ~name:"keeper_memory_write" ~reply_request_node_id:exact_reply);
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
  let replace key value obj =
    `Assoc ((key, value) :: List.remove_assoc key (Yojson.Safe.Util.to_assoc obj)) in
  (* [tool_result_msg] parses JSON back out of the content when no
     mirror is supplied. This case must reach the inline text reader. *)
  let plain json =
    Message.make_message ~role:Tool ~tool_call_id:tool_use_id
      [ ToolResult { tool_use_id; content = Yojson.Safe.to_string json
                   ; outcome = Tool_succeeded; json = None; content_blocks = None } ] in
  let wrong_owner = { tool_result with tool_call_id = Some "another-owner" } in
  let mixed = { tool_result with content = tool_result.content @ [ Text "different result" ] } in
  let claim_row = Yojson.Safe.Util.(payload |> member "matches" |> to_list |> List.hd) in
  let forged = replace "matches" (`List [replace "text" (`String "a different claim") claim_row]) payload in
  let mirror = Message.tool_result_msg ~tool_use_id ~content:payload_text ~json:forged () in
  let duplicate_payload = `Assoc (("query", `String "a second query") :: Yojson.Safe.Util.to_assoc payload) in
  let duplicate_message = plain duplicate_payload in
  let wire_with rows =
    { wire with http_codec = "anthropic-messages"; message_rows = Some (Llm_provider.Request_wire_observer.Grouped
        { input_message_count = 2; source_indices_by_wire_row = rows }) }
  in
  let capture ?input ?wire turn result =
    ignore (store_capture ?input ?wire turn ~result ~name:memory_tool_name ~reply_request_node_id:exact_reply)
  in
  capture 7 wrong_owner;
  capture 8 mixed;
  capture 9 mirror;
  capture 10 duplicate_message;
  capture 11 (plain forged);
  capture 12 ~input:(replace "query" (`String "other port") input) tool_result;
  capture 13 ~input:(replace "source" (`String "history") input) tool_result;
  capture 14 ~wire:(wire_with [[0]]) tool_result;
  capture 15 ~wire:(wire_with [[1]]) tool_result;
  capture 16 ~wire:(wire_with [[0]; [1]])
    ~input:(`Assoc ["query", `String "  ordinary port "]) (plain payload);
  let query value obj = replace "query" (`String value) obj in
  capture 17 ~input:(query "different query" input) (plain (query "different query" payload));
  capture 18 ~input:(query "" input) (plain (query "" payload));
  let historical obj = replace "source" (`String "history") obj in
  capture 19 ~input:(historical input) (plain (historical payload));
  let page_input =
    let cursor = Keeper_memory_search_request.current_page_cursor ~revision:"recorded-revision" ~offset:1 in
    replace "cursor" (`String cursor) input in
  let page revision offset =
    replace "revision" (`String revision) payload
    |> replace "selection_evidence" (`Assoc ["page_offset", `Int offset]) |> plain in
  capture 20 ~input:page_input (page "other-revision" 1);
  capture 21 ~input:page_input (page "recorded-revision" 2);
  capture 22 ~input:page_input (page "recorded-revision" 1);
  let path ?(index = "2") ?(version = fact_version) ?(receipt_id = retrieval_id) turn =
    let turn_ref = Ids.Turn_ref.make ~trace_id ~absolute_turn:turn in
    Uri.with_query'
      (Uri.of_string ("/api/v1/keepers/" ^ keeper_name ^ "/provider-input/memory-formation"))
      [ "turn_ref", Ids.Turn_ref.to_string turn_ref
      ; "index", index
      ; "retrieval_id", receipt_id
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
    ; 5, json_only, "a mirror alone is not a search result"
    ; 6, structured_result, "a structured tool result has no plain-search evidence"
    ; 7, wrong_owner, "envelope and result have different owners"
    ; 8, mixed, "a second block cannot ride on an inline result"
    ; 9, mirror, "the structured claim contradicts the visible claim"
    ; 10, duplicate_message, "the visible payload has two queries"
    ; 12, tool_result, "the assistant asked a different question"
    ; 13, tool_result, "the assistant chose another scope"
    ; 14, tool_result, "the serializer omitted the result"
    ; 15, tool_result, "the serializer omitted the owning call"
    ];
  ignore (expect "reply evidence preserves private part access" worker (part_path ~reply_evidence:true 1) 403 : string);
  ignore (expect "anonymous" [] (path 1) 401 : string);
  ignore (expect "ordinary worker" worker (path 1) 403 : string);
  ignore (expect "wrong workspace" admin
            (path 1 ^ "&expected_base_path=%2Felsewhere&expected_masc_root=%2Felsewhere") 409 : string);
  ignore (expect "duplicate input" admin (path 1 ^ "&index=2") 400 : string);
  ignore (expect "invalid part" admin (path ~index:"-1" 1) 400 : string);
  let missing = expect "captured result without receipt" admin (path 1) 404 |> json_body in
  let receipt : Events.event =
    { recorded_at = snapshot.updated_at
    ; memory_id
    ; trace_id = "earlier-memory-search"
    ; kind = Retrieved { query = "ordinary port" }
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
  List.iter (fun (turn, label) ->
    let refused = expect label admin (path turn) 404 |> json_body in
    check bool "diagnostic details stay private" true (Yojson.Safe.equal missing refused))
    [ 6, "structured blocks"; 7, "wrong owner"; 8, "extra block"; 9, "contradictory claim"
    ; 10, "duplicate field"; 11, "correct IDs on another claim"; 12, "wrong query"; 13, "wrong scope"
    ; 14, "omitted result"; 15, "omitted call"; 17, "receipt records another query"
    ; 18, "browse cannot borrow a query receipt"; 19, "history cannot attest a current claim"
    ; 20, "another revision"; 21, "another page" ];
  ignore (expect "default source, trimmed query and no mirror" admin (path 16) 200 : string);
  ignore (expect "same revision and page" admin (path 22) 200 : string);
  let meta = require_ok Fun.id (Masc_test_deps.meta_of_json_fixture
      (`Assoc ["name", `String keeper_name; "trace_id", `String "search-before-this-reply"])) in
  let actual_search turn args =
    let text = Keeper_tool_memory_runtime.keeper_memory_search_json ~config ~meta
        ~ctx_work:(Keeper_context_runtime.create ~eio:false ~system_prompt:"") ~args in
    let result = Yojson.Safe.from_string text in
    let receipt_id = Yojson.Safe.Util.(result |> member "retrieval_id" |> to_string) in
    capture turn ~input:args (Message.tool_result_msg ~tool_use_id ~content:text ~json:result ());
    ignore (expect "real search sidecar resolves on a later request" admin (path ~receipt_id turn) 200 : string)
  in
  actual_search 23 (`Assoc ["query", `String " "]);
  actual_search 24 (`Assoc ["query", `String " 8935 "; "source", `String " ALL "]);
  capture 25 (Message.tool_result_msg ~tool_use_id ~content:payload_text ~json:duplicate_payload ());
  ignore (expect "duplicate fields in the stored mirror make the artifact unreadable"
            admin (path 25) 503 : string);
  let exact = expect "exact reply evidence" admin (path 1) 200 in
  check bool "private response cannot be cached" true
    (contains ~needle:"cache-control: no-store" (String.lowercase_ascii exact));
  check bool "search text stays private" false (contains ~needle:"ordinary port" exact);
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
  let newer_reply = save_reply "newer-answer" "keeper_memory_write" in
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
  let rendered = Recall.render_demand_notice
      ~memory_search_route:Direct ~config ~keepers_dir ~keeper_id:keeper_name ~observed in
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
  let store ?(messages = messages) turn ~automatic_memory_digest ~reply_request_node_id ~system_prompt =
    ignore (Snapshot.write_best_effort ~config ~keeper:keeper_name ~trace_id ~absolute_turn:turn
      ~runtime_profile:"local" ~wire ~reply_request_node_id ~automatic_memory_digest
      ~system_prompt ~messages ~tools:[])
  in
  let reply = Some "native-automatic-reply-node" in
  let system_prompt = "fixture system prompt" in
  let digest = bind proof in
  let module Layers = Keeper_context_layers in
  let partition = Layers.assemble_prepared ~content_of:(function
    | Fleet_messages ->
      Some (Layers.prepare_rows ~head:"fleet\n" ~rows:[ "[a] fleet: actual notice\n" ] ~tail:"\n")
    | _ -> None) in
  let assembly = Keeper_context_assembly.assemble ~dynamic_context_partition:(Some partition)
      ~existing_extra_system_context:None
      ~blocks:[ Memory_os_recall, rendered.text; Dynamic_context, Layers.text partition ] in
  let outside_text = Option.get (snd (Keeper_context_assembly.split_outside_context assembly)) in
  let fresh = {user with origin = Outside_context; content = [Text outside_text]} in
  let fleet_messages, fleet_context = Keeper_fleet_context.project ~assembly [user; fresh] in
  check bool "a real fleet stamp was issued" true
    (Option.is_some fleet_context && (List.nth fleet_messages 1).metadata <> []);
  let stamped = Snapshot.bind_ordinary_digest ?fleet_context ~outside_text proof fleet_messages in
  check bool "the issuer's actual projection can be bound" true (Option.is_some stamped);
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
  (* A single trace appends in turn order. Its reader stops at the
     first older turn, even when looking for a later stamped input. *)
  store ~messages:fleet_messages 6 ~automatic_memory_digest:stamped ~reply_request_node_id:reply ~system_prompt;
  store ~messages:[user; fresh] 7 ~automatic_memory_digest:stamped ~reply_request_node_id:reply ~system_prompt;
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
  let stamped = expect "the issuer's fleet stamp preserves ordinary evidence" admin (path 6) 200 in
  check bool "a stamped context resolves the same ordinary facts" true
    (Yojson.Safe.equal (expected 6 2 facts) (json_body stamped));
  ignore (expect "another carrier cannot reuse the issuer's proof" admin (path 7) 404 : string);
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
  let config = Workspace.default_config base_path in
  let scope = "workspace" and claim = "publish the new service at noon" in
  let fact_id =
    World.fact_id_of_claim
      ~scope:(match World.scope_of_string scope with Ok s -> s | Error e -> fail e)
      ~claim in
  let fact =
    require_ok World_memory_db.error_to_string
      (World_memory_facts.put ~base_path ~now:100. ~actor:keeper_name ~fact_id ~claim ~scope
         ~category:Types.Fact ~facets:[]
         ~provenance:(World.Proposed_by { keeper_id = keeper_name; source_fact_ids = []; board_threads = [] })
         ~lifecycle:World.Working)
  in
  let input = `Assoc [ "id", `String fact_id ] in
  let execution = Keeper_workspace_memory_read.handle ~keeper_name ~base_path ~args:input in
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
  let store turn ?(bound = true) ?(wire = wire) calls result =
    let reply_request_node_id = if bound then Some "native-world-fact-reply-node" else None in
    ignore (Snapshot.write_best_effort ~config ~keeper:keeper_name ~trace_id ~absolute_turn:turn
      ~runtime_profile:"local" ~wire ~reply_request_node_id ~automatic_memory_digest:None
      ~system_prompt:"fixture system prompt"
      ~messages:[ Message.make_message ~role:Assistant calls; result ] ~tools:[])
  in
  let calls = [ tool_call input ] in
  store 1 calls result;
  store 2 ~bound:false calls result;
  store 3 [ tool_call ~name:"keeper_memory_search" input ] result;
  let mismatched_id =
    World.fact_id_of_claim
      ~scope:(match World.scope_of_string scope with Ok s -> s | Error e -> fail e)
      ~claim:"a different fact" in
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
  store 12 ~wire:{wire with http_codec = "anthropic-messages"; message_rows = Some
      (Llm_provider.Request_wire_observer.Grouped
        {input_message_count = 2; source_indices_by_wire_row = [[0]]})} calls result;
  (* A real mixed page, including a resource and a fact. The revision
     changes after this request. Its historical evidence must stay put. *)
  let entry : World_memory_index.input =
    {entry_id = "wiki:service"; kind = Wiki_page; title = "service guide"
    ; uri = "masc://wiki/service"; summary = "manual"; facets = []; sha256 = None} in
  ignore (require_ok World_memory_db.error_to_string
    (World_memory_index.put ~base_path ~now:100.5 ~actor:keeper_name entry));
  (* An accessible fact with a real history but no search term. The
     historical reference alone must never authorize that history. *)
  let opposing =
    require_ok World_memory_db.error_to_string
      (World_memory_facts.put ~base_path ~now:100.6 ~actor:keeper_name ~fact_id:mismatched_id
         ~claim:"a different fact" ~scope ~category:Types.Fact ~facets:[]
         ~provenance:fact.provenance ~lifecycle:World.Working)
  in
  ignore (require_ok World_memory_db.error_to_string
    (World_memory_facts.add_edge ~base_path ~now:100.7 ~actor:keeper_name
       ~from_fact_id:mismatched_id ~to_fact_id:fact_id ~kind:World.Contradicts ~reason:"other observation"));
  let search = `Assoc ["query", `String "service"] in
  let answer = Keeper_workspace_memory_read.handle ~keeper_name ~base_path ~args:search in
  let page = Yojson.Safe.from_string answer.raw_output in
  let page_result = make_result ~json:page answer.raw_output in
  let search_calls = [tool_call search] in
  store 13 search_calls page_result;
  store 14 [tool_call (`Assoc ["query", `String "other"])] page_result;
  store 15 [tool_call ~name:"keeper_memory_search" search] page_result;
  store 16 ~bound:false search_calls page_result;
  let memory = Yojson.Safe.Util.member "workspace_memory" page in
  let rows = Yojson.Safe.Util.(memory |> member "matches" |> to_list) in
  let is_fact row = Yojson.Safe.Util.member "entry_type" row = `String "world_fact" in
  let hit = List.find is_fact rows in
  check int "one resource and one visible fact" 2 (List.length rows);
  let modify key value obj =
    `Assoc ((key, value) :: List.remove_assoc key (Yojson.Safe.Util.to_assoc obj)) in
  let page_with rows =
    let edited = modify "workspace_memory" (modify "matches" (`List rows) memory) page in
    make_result (Yojson.Safe.to_string edited) in
  let change_fact next = page_with (List.map (fun row -> if is_fact row then next else row) rows) in
  store 17 search_calls (page_with [hit; hit]);
  store 18 search_calls (change_fact (`Assoc (List.remove_assoc "updated_seq" (Yojson.Safe.Util.to_assoc hit))));
  store 19 search_calls (change_fact (modify "target_id" (`String "wf-malformed") hit));
  store 20 search_calls (change_fact (modify "lifecycle" (`String "molted") hit));
  let partial_input = `Assoc ["query", `String "service notice pending"] in
  let partial = Keeper_workspace_memory_read.handle ~keeper_name ~base_path ~args:partial_input in
  let partial_body = Yojson.Safe.from_string partial.raw_output in
  let partial_page = Yojson.Safe.Util.member "workspace_memory" partial_body in
  let partial_rows = Yojson.Safe.Util.(partial_page |> member "matches" |> to_list) in
  let original = List.find is_fact partial_rows in
  let partial_calls = [tool_call partial_input] in
  store 21 partial_calls (make_result ~json:partial_body partial.raw_output);
  let with_terms values =
    let changed = modify "matched_terms" (`List (List.map (fun s -> `String s) values)) original in
    let rows = List.map (fun row -> if is_fact row then changed else row) partial_rows in
    let memory = modify "matches" (`List rows) partial_page in
    make_result (Yojson.Safe.to_string (modify "workspace_memory" memory partial_body))
  in
  store 22 partial_calls (with_terms [ "another" ]);
  store 23 partial_calls (with_terms [ "notice"; "service" ]);
  store 24 partial_calls (with_terms [ "service"; "service" ]);
  store 25 search_calls (change_fact (modify "matched_terms" (`List [`String "service"]) hit));
  let question = "When can the service go live?" in
  let asked text = [tool_call (`Assoc ["question", `String text])] in
  let answer ?(left = 1) ?(read = 2) matches =
    let picked = `Assoc
      [ "status", `String "available"; "question", `String question
      ; "read_count", `Int read; "left_since_count", `Int left
      ; "semantic_verification", `String "not_performed"; "matches", `List matches ] in
    let json = modify "workspace_memory" picked page in
    make_result ~json (Yojson.Safe.to_string json)
  in
  let returned =
    `Assoc [ "entry_type", `String "world_fact"; "target_id", `String fact_id
           ; "body", `String claim; "lifecycle", `String "working"
           ; "revision", `Int fact.revision; "updated_seq", `Int fact.updated_seq ] in
  let question_calls = asked question in
  store 26 question_calls (answer [returned]);
  store 27 (asked "What changed?") (answer [returned]);
  store 28 question_calls (answer ~left:0 [returned; returned]);
  store 29 question_calls (answer ~left:2 [returned]);
  store 30 question_calls (answer [List.find (fun row -> not (is_fact row)) rows]);
  store 31 question_calls (answer ~left:(-1) [returned]);
  store 32 question_calls (answer []);
  store 33 question_calls (answer [modify "updated_seq" `Null returned]);
  store 34 question_calls page_result;
  store 35 search_calls (answer [returned]);
  store 36 question_calls (answer [modify "matched_terms" (`List []) returned]);
  let linked to_ids row =
    modify "conflicting_fact_ids" (`List (List.map (fun id -> `String id) to_ids)) row in
  let noted = linked [mismatched_id] returned
    |> modify "curator_sources" (`String "in_conflict")
    |> modify "source_states" (`List [`String "merged_or_revised"; `String "unresolved"]) in
  store 37 question_calls (answer [noted]);
  store 38 question_calls (answer [linked [fact_id] returned]);
  store 39 search_calls (change_fact (linked [mismatched_id; mismatched_id] hit));
  let peer = linked [] returned |> modify "target_id" (`String mismatched_id)
    |> modify "updated_seq" (`Int opposing.updated_seq) |> modify "body" (`String opposing.claim) in
  store 40 question_calls (answer ~left:0 [noted; peer]);
  store 41 question_calls (answer [modify "curator_sources" (`String "unknown-group") noted]);
  store 42 search_calls (change_fact (modify "source_states" (`List [`String "unknown-state"]) hit));
  let corrected = "publish the new service at six" in
  let next =
    require_ok World_memory_db.error_to_string
      (World_memory_facts.put ~base_path ~now:101. ~actor:"correction-recorder" ~fact_id
         ~claim:corrected ~scope ~category:Types.Fact ~facets:[]
         ~provenance:(World.Proposed_by { keeper_id = keeper_name; source_fact_ids = []; board_threads = [] })
         ~lifecycle:World.Working)
  in
  let latest =
    require_ok World_memory_db.error_to_string
      (World_memory_facts.transition ~base_path ~now:102. ~actor:keeper_name ~fact_id
         ~to_lifecycle:World.Molted ~reason:"retired after the reply")
  in
  check bool "the world fact advanced since the capture" true
    (latest.revision > fact.revision && latest.updated_seq > fact.updated_seq);
  let turn_ref turn = Ids.Turn_ref.make ~trace_id ~absolute_turn:turn in
  let path ?(index = "2") ?(origin = "world_fact") turn =
    Uri.with_query'
      (Uri.of_string ("/api/v1/keepers/" ^ keeper_name ^ "/provider-input/memory-formation"))
      [ "origin", origin; "turn_ref", Ids.Turn_ref.to_string (turn_ref turn); "index", index ]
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
    ; 10, "failed tool result"; 11, "different result envelope call ID"; 12, "omitted World result" ];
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
  let searched turn = path ~origin:"world_search" turn in
  ignore (expect "worker cannot open another Keeper's result page" worker (searched 13) 403 : string);
  ignore (expect "an explicit page is not a by-ID read" admin (path 13) 404 : string);
  List.iter (fun (turn, label) -> ignore (expect label admin (searched turn) 404 : string))
    [ 1, "a by-ID lookup cannot stand in for a page"; 14, "a different search"
    ; 15, "another tool"; 16, "unbound result"; 17, "duplicate fact"; 18, "no recorded sequence"
    ; 19, "malformed identity"; 20, "inactive record"; 22, "word outside the query"
    ; 23, "reordered words"; 24, "a repeated word"; 25, "partial evidence on a complete hit"
    ; 39, "same opposing fact twice"; 42, "unrecognized source state" ];
  let past = expect "a partial result after correction and retirement" admin (searched 21) 200 |> json_body in
  let old_hit = Yojson.Safe.Util.(past |> member "facts" |> index 0) in
  check string "the capture still opens the original body" claim
    Yojson.Safe.Util.(old_hit |> member "claim" |> to_string);
  check (list string) "the page still names its recorded term" [ "service" ]
    Yojson.Safe.Util.(old_hit |> member "matched_terms" |> to_list |> List.map to_string);
  let captured = expect "a verified mixed page" admin (searched 13) 200 |> json_body in
  let module Json = Yojson.Safe.Util in
  let recorded_fact =
    Json.member "fact" (exact 13) |> linked [mismatched_id]
    |> modify "source_states" (`List [`String "unresolved"])
    |> modify "curator_sources" (`String "unresolved") in
  check bool "the search retains the link and source checks without the peer's body" true
    (Yojson.Safe.equal captured
       (`Assoc [ "schema", `String "masc.reply-world-search.v1"
               ; "turn_ref", Ids.Turn_ref.to_yojson (turn_ref 13)
               ; "index", `Int 2; "query", `String "service"; "all_terms_count", `Int 2
               ; "facts", `List [modify "position" (`Int (Option.get (List.find_index is_fact rows)))
                                   recorded_fact]
               ; "all_terms_positions", `List [`Int 0; `Int 1] ]));
  let page_history id = searched 13 ^ "&view=history&fact_id=" ^ id in
  ignore (expect "a conflict link cannot open its own history" admin (page_history mismatched_id) 404 : string);
  let sequence = expect "search proves its exact history after retirement" admin
      (page_history fact_id) 200 |> json_body in
  check int "the historical search retained its sequence" fact.updated_seq
    (Json.member "updated_seq" sequence |> Json.to_int);
  check string "the ledger verifies that captured version" "complete" (Json.member "status" sequence |> Json.to_string);
  let response turn = path ~origin:"world_question" turn in
  let picked_history turn id = response turn ^ "&view=history&fact_id=" ^ id in
  ignore (expect "private question" worker (response 26) 403 : string);
  ignore (expect "a question is not a word search" admin (searched 26) 404 : string);
  ignore (expect "a search is not a question" admin (response 13) 404 : string);
  ignore (expect "cannot supply a question in the request" admin (response 26 ^ "&question=x") 400 : string);
  List.iter (fun (turn, label) -> ignore (expect label admin (response turn) 404 : string))
    [ 27, "different question"; 28, "same fact twice"; 29, "more picks than read"
    ; 30, "a resource"; 31, "negative count"; 33, "unknown sequence"
    ; 34, "search result for a question"; 35, "question result for a search"
    ; 36, "literal search evidence in a question"; 38, "a self-link"
    ; 40, "one-sided conflict on a returned pair"; 41, "unknown source classification" ];
  let with_notes = expect "the question's own observations" admin (response 37) 200 |> json_body in
  let retained = Json.(with_notes |> member "facts" |> index 0) in
  List.iter (fun key ->
    check bool "question observations do not take the search or current state" true
      (Json.member key retained = Json.member key noted))
    ["curator_sources"; "source_states"; "conflicting_fact_ids"];
  ignore (expect "a model selection cannot lend peer history rights" admin
    (picked_history 37 mismatched_id) 404 : string);
  let verified = expect "question after retirement" admin (response 26) 200 |> json_body in
  check bool "the answer binds its question, counts and returned edition" true
    (Yojson.Safe.equal verified
       (`Assoc [ "schema", `String "masc.reply-world-question.v1"
               ; "turn_ref", Ids.Turn_ref.to_yojson (turn_ref 26)
               ; "index", `Int 2; "question", `String question
               ; "read_count", `Int 2; "left_since_count", `Int 1
               ; "facts", `List [Json.member "fact" (exact 26)] ]));
  let ledger = expect "retired fact remains tied to its reply" admin (picked_history 26 fact_id) 200 |> json_body in
  check int "the original version remains available" fact.updated_seq
    (Json.member "updated_seq" ledger |> Json.to_int);
  ignore (expect "no access through a different fact" admin (picked_history 26 mismatched_id) 404 : string);
  let empty = expect "all picks left" admin (response 32) 200 |> json_body in
  check bool "an empty answer with picks that left" true
    (Json.member "facts" empty = `List [] && Json.member "left_since_count" empty = `Int 1);
  ignore (expect "counts cannot authorize any history" admin (picked_history 32 fact_id) 404 : string);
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
  let config = Workspace.default_config base_path in
  let trace_id = "automatic-world-recall-fixture" in
  let claim = "Retained rotor tolerance is 8397 microseconds" in
  let fact : Snapshot.captured_world_fact =
    { fact_id = World_memory_types.fact_id_of_claim ~scope:(World_memory_types.Shared "workspace") ~claim
    ; claim; revision = 2; updated_seq = 3
    ; selection_use = Some Snapshot.For_current_decision } in
  let wire : Llm_provider.Request_wire_observer.observation =
    { phase = Pre_dispatch_serialization; capture_id = Some "world-recall-capture"
    ; provider = "openai-compatible"; model = "fixture"; http_codec = "chat"
    ; stream = true; body_bytes = 128; body_sha256 = String.make 64 'c'
    ; message_rows = None } in
  let write turn (fact : Snapshot.captured_world_fact) reply_request_node_id =
    let system_text = "Host state with the captured selection. " ^ fact.claim in
    let message = Agent_core.Agent_turn.make_system_context_message system_text in
    let caller = Agent_core.Types.text_message User "Read the rotor tolerance" in
    let messages = [ caller; message ] in
    (* Store the actual payloads under a distinct trace, then replay the
       historical v4 metadata for the requested turn. *)
    let payload_trace =
      if Option.is_some reply_request_node_id then "archived-world-payload" else trace_id in
    ignore (Snapshot.write_best_effort ~config ~keeper:keeper_name ~trace_id:payload_trace
      ~absolute_turn:turn ~runtime_profile:"local" ~wire ~reply_request_node_id
      ~automatic_memory_digest:None ~system_prompt:"fixture system" ~messages ~tools:[]);
    if Option.is_some reply_request_node_id then (
      let turn_ref = Ids.Turn_ref.make ~trace_id:payload_trace ~absolute_turn:turn in
      let payload = require_ok Snapshot.read_error_to_string
          (Snapshot.read_manifest ~config ~keeper:keeper_name ~turn_ref) in
      let archived : Snapshot.t =
        { payload.mf_snapshot with trace_id; turn_ref = Ids.Turn_ref.make ~trace_id ~absolute_turn:turn
        ; reply_capture_id = None
        ; automatic_world_recall = Some {world_message_index = 1; world_facts = [fact]} }
      in
      Dated_jsonl.append
        (Keeper_types_support.keeper_provider_input_store config keeper_name)
        (Snapshot.to_json archived))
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
  let other_id = World_memory_types.fact_id_of_claim ~scope:(World_memory_types.Shared "workspace") ~claim:"other" in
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
    ; journal_after = Digest.digest_of_bytes "after"; effect_index = 0; board_threads = None
    ; sources = [{ memory_id; fact_version; turn_refs = [pinned_ref]; formation = Some formation }] }
  in
  let promotion : Librarian_lifecycle.world_promotion =
    { source_fact_ids = [memory_id]; claim; category = Types.Fact; facets = []; scope
    ; replaces = []; receipt = Some receipt }
  in
  let person = "person-world-source" in
  Masc_test_rbac_fixture.create_person_keeper fx ~owner:fx.worker_user_id
    ~keeper_id:"person-world-source-id" ~engine_name:person;
  let promote keeper_id now =
    let { World_memory_promotion.upserted_facts = facts; _ } =
      require_ok World_memory_db.error_to_string
        (World_memory_promotion.apply ~base_path ~now ~keeper_id
           ~shared_claim:(fun ~keeper_id:_ ~source_fact_ids:_ -> None) [ promotion ])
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
  check string "archived World recall has complete history" "complete"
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
    (Yojson.Safe.equal (`List []) (member "events" mismatched));
  (* Two Keepers' facts were classified into one shared claim, and the later
     promotion put its own words in the place of the first ones. *)
  let promote_shared keeper_id claim now =
    let { World_memory_promotion.upserted_facts = facts; _ } =
      require_ok World_memory_db.error_to_string
        (World_memory_promotion.apply ~base_path ~now ~keeper_id
           ~shared_claim:(fun ~keeper_id:_ ~source_fact_ids:_ ->
             Some { World_memory_types.claim_id = "claim-shaft"; corroborated = false })
           [ { promotion with claim; receipt = None } ])
    in
    match facts with
    | [ world ] -> world
    | [] | _ :: _ :: _ -> fail "expected one version from the shared promotion"
  in
  let captured_words = "The shaft was measured at dawn" in
  let captured = promote_shared contributor captured_words 105. in
  let persons_words = "The shaft was measured at dusk" in
  let (_ : World_memory_types.world_fact) = promote_shared person persons_words 106. in
  write 11
    { fact with fact_id = captured.fact_id; claim = captured_words; revision = captured.revision
    ; updated_seq = captured.updated_seq }
    (Some "native-world-recall-shared-reply");
  let read_shared () =
    let status, raw = get ~router ~headers:admin (history 11 captured.fact_id) in
    check int "the timeline of a shared claim" 200 status;
    let timeline = json_body raw in
    ( timeline |> member "status" |> to_string
    , contains ~needle:persons_words (Yojson.Safe.to_string timeline) )
  in
  check (pair string bool) "the words of a Keeper the reader may not read are left out"
    ("partial", false) (read_shared ());
  require_ok Authz_keeper.error_detail
    (Authz_keeper.set_readers fx.zone ~user_id:fx.worker_user_id
       ~keeper_id:
         (require_ok Authz_id.error_to_string
            (Authz_types.Keeper_id.of_string "person-world-source-id"))
       Authz_keeper_event.Shared_pool);
  check (pair string bool) "and are told once its owner shares that Keeper"
    ("complete", true) (read_shared ())
;;

let test_exact_reply_request_evidence () =
  with_fixture @@ fun ~base_path ~router ~fx ~admin ~worker ->
  let open Yojson.Safe.Util in
  let module Chat = Keeper_chat_store in
  let config = Workspace.default_config base_path in
  let trace_id = "exact-chat-reply" in
  let turn = Ids.Turn_ref.make ~trace_id ~absolute_turn:7 in
  let module Wire = Llm_provider.Request_wire_observer in
  let grouped source_indices_by_wire_row =
    Wire.Grouped { input_message_count = 2; source_indices_by_wire_row }
  in
  let capture ?message_rows ~absolute_turn node =
    let messages =
      [ Agent_core.Types.text_message User "Repeated original prompt"
      ; Agent_core.Types.text_message User "Repeated original prompt" ]
    in
    let http_codec =
      match message_rows with
      | Some (Wire.Chat _) -> "glm-chat"
      | Some (Wire.Grouped _) | None -> "anthropic-messages"
    in
    let wire : Wire.observation =
      { phase = Pre_dispatch_serialization; capture_id = None
      ; provider = "fixture-provider"; model = "fixture-model"; http_codec
      ; stream = false; body_bytes = 100; body_sha256 = String.make 64 'a'; message_rows } in
    match Keeper_provider_input_snapshot.write_best_effort ~config ~keeper:keeper_name
            ~trace_id ~absolute_turn ~runtime_profile:"local" ~wire
            ~reply_request_node_id:(Some node) ~automatic_memory_digest:None
            ~system_prompt:("system for " ^ node) ~messages ~tools:[] with
    | Some id -> id
    | None -> fail "bound capture fixture was not saved"
  in
  let older = capture ~message_rows:(grouped [[1]]) ~absolute_turn:7 "older-request" in
  let latest = capture ~message_rows:(grouped [[0;1]]) ~absolute_turn:7 "later-request" in
  let chat =
    capture ~message_rows:(Wire.Chat { history_length = 2; system_prefix = true; source_by_row = [0;1] })
      ~absolute_turn:7 "chat-request"
  in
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
  let third = append ~reply_capture:(Keeper_reply_capture.Captured chat) "chat-answer" in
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
       member "wire_message_rows" (read ~headers first "captured") = `Null
       && member "wire_message_rows" (read ~headers third "captured") = `Null)
       [ admin; origin_only ]);
  List.iter (fun (id, rows) ->
    let manifest = read ~headers:row_headers id "captured" in
    check bool "selected reply owns its distinct serialized rows" true
      (member "wire_message_rows" manifest = rows);
    check string "new opt-in includes message origins" "conversation"
      (manifest |> member "parts" |> index 1 |> member "origin" |> to_string))
    [ first, `List [ `List [ `Int 1 ] ]
    ; second, `List [ `List [ `Int 0; `Int 1 ] ]
    ; third, `Assoc [ "chat", `Assoc
        [ "history_length", `Int 2; "system_prefix", `Bool true; "source_by_row", `List [ `Int 0; `Int 1 ] ] ] ];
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
  let replacement_cases =
    Keeper_memory_replacement_cases.cases ~keeper:keeper_name ~original:ordinary_claim
      ~run:(fun exercise ->
        with_fixture @@ fun ~base_path ~router ~fx:_ ~admin ~worker ->
        let fetch ~other path = get ~router ~headers:(if other then worker else admin) path in
        exercise (Workspace.default_config base_path) fetch json_body)
  in
  run "Keeper personal memory read"
    [ "ordinary replacement", replacement_cases
    ; ( "route"
      , [ test_case "scene cache retains charged moment receipts" `Quick test_scene_raster_retention
        ; test_case "postcard store rejects non-v2 schema" `Quick test_postcard_store_rejects_non_v2_schema
        ; test_case "re-added fact after folding" `Quick test_folded_retraction_on_facts_route
        ; test_case "foreign retraction after start" `Quick (test_disconnected_retraction ~checkpoint:false)
        ; test_case "foreign retraction after checkpoint" `Quick (test_disconnected_retraction ~checkpoint:true)
        ; test_case "a damaged journal without a cold archive" `Quick test_damaged_journal_without_archive
        ; test_case "exact searched turns and private query" `Quick test_searches_join_the_turn_that_returned_each_fact
        ; test_case "fork timeline requires the operator session" `Quick test_forks_are_operator_only
        ; test_case "checkpoint cleanup requires an operator Keeper and admin session" `Quick
            test_checkpoint_purge_uses_the_operator_admin_route
        ; test_case "only an admin token reads" `Quick test_only_an_admin_token_reads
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
        ; test_case "private memory scene revisions and publication" `Quick test_memory_scenes
        ; test_case "memory postcard versions, privacy and retraction" `Quick test_memory_postcards
        ; test_case "a read refused to a PAT names the missing effect" `Quick
            test_a_read_refused_to_a_pat_names_the_missing_effect
        ; test_case "the ordinary read does not carry it" `Quick
            test_the_ordinary_read_does_not_carry_it
        ; test_case "the terminal client reads and retracts" `Quick
            test_the_terminal_client_reads_and_retracts
        ; test_case "only a committed ordinary edit reports the working summary" `Quick
            test_summary_is_scoped_to_the_ordinary_target
        ; test_case "the terminal client reads a write no writer got" `Quick
            test_the_terminal_client_reads_a_write_no_writer_got
        ; test_case "an operator corrects a memory" `Quick test_an_operator_corrects_a_memory
        ] )
    ]
;;
