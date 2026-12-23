open Alcotest

module Store = Channel_gate_binding_store
module U = Yojson.Safe.Util

let temp_dir_counter = ref 0

let with_temp_dir f =
  incr temp_dir_counter;
  let base =
    Filename.concat (Filename.get_temp_dir_name ())
      (Printf.sprintf "channel-gate-binding-store-%d-%06d" (Unix.getpid ())
         !temp_dir_counter)
  in
  Unix.mkdir base 0o755;
  Fun.protect
    ~finally:(fun () ->
      let rec rm_rf path =
        if Sys.file_exists path then
          if Sys.is_directory path then (
            Sys.readdir path
            |> Array.iter (fun name -> rm_rf (Filename.concat path name));
            Unix.rmdir path
          ) else Sys.remove path
      in
      rm_rf base)
    (fun () -> f base)

let store_for_dir dir ~guild_id_field =
  let binding_path = Filename.concat dir "bindings.json" in
  let audit_path = Filename.concat dir "binding_audit.jsonl" in
  Store.create
    ~connector_id:"fixture"
    ~binding_store_path:(fun () -> binding_path)
    ~binding_store_read_path:(fun () -> binding_path)
    ~binding_audit_path:(fun () -> audit_path)
    ~binding_audit_read_path:(fun () -> audit_path)
    ~guild_id_field

let sample_event ~action () =
  Store.
    {
      timestamp = "2026-07-01T00:00:00Z";
      action;
      channel_id = "channel-1";
      keeper_name = "luna";
      actor_id = "dashboard";
      actor_name = "dashboard";
      previous_keeper = "";
    }

let seed_bindings dir (bindings : Store.binding list) =
  `Assoc
    (List.map
       (fun (binding : Store.binding) ->
         binding.channel_id, `String binding.keeper_name)
       bindings)
  |> Yojson.Safe.to_file (Filename.concat dir "bindings.json")

let test_normalizes_bindings_json () =
  let bindings =
    Store.normalize_bindings_json
      (`Assoc
        [
          ("z-channel", `String "luna");
          ("a-channel", `String "arya");
        ])
    |> Result.get_ok
  in
  check int "all canonical bindings" 2 (List.length bindings);
  let first = List.hd bindings in
  check string "sorted by channel id" "a-channel" first.channel_id;
  check string "preserves keeper name" "arya" first.keeper_name

let test_rejects_malformed_binding_rows () =
  let expect_error label json =
    match Store.normalize_bindings_json json with
    | Ok _ -> fail label
    | Error _ -> ()
  in
  expect_error "blank channel id was discarded"
    (`Assoc [ "", `String "luna" ]);
  expect_error "non-string keeper was discarded"
    (`Assoc [ "channel-1", `Int 1 ]);
  expect_error "blank keeper was discarded"
    (`Assoc [ "channel-1", `String " " ]);
  expect_error "non-canonical channel id was normalized"
    (`Assoc [ " channel-1", `String "luna" ]);
  expect_error "duplicate channel id was accepted"
    (`Assoc
      [ "channel-1", `String "luna"
      ; "channel-1", `String "alpha"
      ])

let test_read_bindings_result_missing_store_is_empty () =
  with_temp_dir @@ fun dir ->
  let store = store_for_dir dir ~guild_id_field:Store.Omit in
  match Store.read_bindings_result store with
  | Ok bindings -> check int "missing store means no bindings" 0 (List.length bindings)
  | Error error -> fail (Store.binding_store_error_to_string error)

let test_read_bindings_result_reports_invalid_json () =
  with_temp_dir @@ fun dir ->
  let store = store_for_dir dir ~guild_id_field:Store.Omit in
  let binding_path = Filename.concat dir "bindings.json" in
  let oc = open_out_bin binding_path in
  Fun.protect
    ~finally:(fun () -> close_out_noerr oc)
    (fun () -> output_string oc "{not-json");
  match Store.read_bindings_result store with
  | Ok _ -> fail "expected invalid binding store to return Error"
  | Error error ->
    let err = Store.binding_store_error_to_string error in
    check bool "reports invalid JSON" true
      (String.length err > 0 && String.contains err ':')

let test_audit_failure_rolls_back_binding_mutation () =
  with_temp_dir @@ fun dir ->
  let binding_path = Filename.concat dir "bindings.json" in
  let store =
    Store.create
      ~connector_id:"fixture"
      ~binding_store_path:(fun () -> binding_path)
      ~binding_store_read_path:(fun () -> binding_path)
      ~binding_audit_path:(fun () -> dir)
      ~binding_audit_read_path:(fun () -> dir)
      ~guild_id_field:Store.Omit
  in
  let original =
    [ ({ channel_id = "channel-1"; keeper_name = "luna" } : Store.binding) ]
  in
  seed_bindings dir original;
  let result =
    Store.bind store ~channel_id:"channel-2" ~keeper_name:"alpha"
      ~actor_name:"dashboard"
  in
  (match result with
   | Ok () -> fail "audit directory unexpectedly accepted an append"
   | Error _ -> ());
  match Store.read_bindings_result store with
  | Error error -> fail (Store.binding_store_error_to_string error)
  | Ok bindings ->
    check (list string) "original binding restored after audit failure"
      [ "channel-1:luna" ]
      (List.map
         (fun (binding : Store.binding) ->
           binding.channel_id ^ ":" ^ binding.keeper_name)
         bindings)

let test_failed_mutation_cannot_erase_concurrent_success () =
  with_temp_dir @@ fun dir ->
  let binding_path = Filename.concat dir "bindings.json" in
  let audit_path = Filename.concat dir "binding_audit.jsonl" in
  let coordination_mu = Stdlib.Mutex.create () in
  let coordination = Stdlib.Condition.create () in
  let failing_audit_domain = ref None in
  let first_audit_waiting = ref false in
  let second_mutation_started = ref false in
  let release_first_audit = ref false in
  (* The path closures are called more than once per mutation (the cache
     invalidation in [append_audit_row_result] reads the path before the
     append does), so the fault is scoped to the mutation's domain rather
     than to the first call: every lookup made by the failing mutation
     answers [dir], and the concurrent mutation answers the real file. *)
  let binding_audit_path () =
    if
      match !failing_audit_domain with
      | Some domain -> domain == Domain.self ()
      | None -> false
    then (
      Stdlib.Mutex.lock coordination_mu;
      Fun.protect
        ~finally:(fun () -> Stdlib.Mutex.unlock coordination_mu)
        (fun () ->
          if not !first_audit_waiting then (
            first_audit_waiting := true;
            Stdlib.Condition.broadcast coordination;
            while not !release_first_audit do
              Stdlib.Condition.wait coordination coordination_mu
            done);
          dir))
    else audit_path
  in
  let store =
    Store.create
      ~connector_id:"fixture"
      ~binding_store_path:(fun () -> binding_path)
      ~binding_store_read_path:(fun () -> binding_path)
      ~binding_audit_path
      ~binding_audit_read_path:(fun () -> audit_path)
      ~guild_id_field:Store.Omit
  in
  seed_bindings dir
    [ ({ channel_id = "original"; keeper_name = "luna" } : Store.binding) ];
  let bind channel_id keeper_name =
    Store.bind store ~channel_id ~keeper_name ~actor_name:"dashboard"
  in
  let failed =
    Domain.spawn (fun () ->
      failing_audit_domain := Some (Domain.self ());
      bind "failed" "alpha")
  in
  Stdlib.Mutex.lock coordination_mu;
  while not !first_audit_waiting do
    Stdlib.Condition.wait coordination coordination_mu
  done;
  Stdlib.Mutex.unlock coordination_mu;
  let succeeded =
    Domain.spawn (fun () ->
      Stdlib.Mutex.lock coordination_mu;
      second_mutation_started := true;
      Stdlib.Condition.broadcast coordination;
      Stdlib.Mutex.unlock coordination_mu;
      bind "committed" "arya")
  in
  Stdlib.Mutex.lock coordination_mu;
  while not !second_mutation_started do
    Stdlib.Condition.wait coordination coordination_mu
  done;
  release_first_audit := true;
  Stdlib.Condition.broadcast coordination;
  Stdlib.Mutex.unlock coordination_mu;
  (* Join both domains before asserting on either result: raising on the
     first outcome alone would leak the concurrent mutation, whose late
     announce and writes then pollute the next test case. *)
  let failed_result = Domain.join failed in
  let succeeded_result = Domain.join succeeded in
  (match failed_result with
   | Ok () -> fail "first mutation unexpectedly committed"
   | Error _ -> ());
  (match succeeded_result with
   | Error error -> fail (Store.mutation_error_to_string error)
   | Ok () -> ());
  match Store.read_bindings_result store with
  | Error error -> fail (Store.binding_store_error_to_string error)
  | Ok bindings ->
    check (list string)
      "failed rollback preserves the later serialized commit"
      [ "committed:arya"; "original:luna" ]
      (bindings
       |> List.sort (fun (a : Store.binding) (b : Store.binding) ->
            String.compare a.channel_id b.channel_id)
       |> List.map (fun (binding : Store.binding) ->
            binding.channel_id ^ ":" ^ binding.keeper_name))

let test_bind_over_the_judged_row () =
  with_temp_dir @@ fun dir ->
  let store = store_for_dir dir ~guild_id_field:Store.Omit in
  let keeper = Option.map (fun (row : Store.binding) -> row.keeper_name) in
  let bind ~judged keeper_name =
    Store.bind
      ~still:(fun row -> Option.equal String.equal (keeper row) judged)
      store
      ~channel_id:"room"
      ~keeper_name
      ~actor_name:"import"
  in
  let bound () =
    match Store.read_bindings_result store with
    | Ok bindings -> keeper (Store.find_binding_by_channel_id bindings ~channel_id:"room")
    | Error error -> fail (Store.binding_store_error_to_string error)
  in
  let superseded what = function
    | Error Store.Mutation_superseded -> ()
    | Ok () -> failf "%s: the row was replaced" what
    | Error error -> fail (Store.mutation_error_to_string error)
  in
  let written what = function
    | Ok () -> ()
    | Error error -> failf "%s: %s" what (Store.mutation_error_to_string error)
  in
  superseded "no row" (bind ~judged:(Some "luna") "arya");
  check (option string) "nothing was bound" None (bound ());
  written "no row, as judged" (bind ~judged:None "luna");
  superseded "a row that came since" (bind ~judged:None "arya");
  check (option string) "it stays" (Some "luna") (bound ());
  written "the judged row" (bind ~judged:(Some "luna") "arya");
  check (option string) "it is replaced" (Some "arya") (bound ())

let test_audit_guild_id_policy () =
  with_temp_dir @@ fun dir ->
  let omit = store_for_dir dir ~guild_id_field:Store.Omit in
  let empty = store_for_dir dir ~guild_id_field:Store.Include_empty in
  let event = sample_event ~action:"bind" () in
  check bool "omits guild_id"
    true
    (Store.audit_event_json omit event |> U.member "guild_id" = `Null);
  check string "keeps the constant-empty guild_id key" ""
    (Store.audit_event_json empty event |> U.member "guild_id" |> U.to_string)

let test_append_and_read_recent_audit () =
  with_temp_dir @@ fun dir ->
  let store = store_for_dir dir ~guild_id_field:Store.Include_empty in
  let append action =
    match
      Store.mutate_bindings store ~decide:(fun bindings ->
        Ok (bindings, sample_event ~action (), ()))
    with
    | Ok () -> ()
    | Error error -> fail (Store.mutation_error_to_string error)
  in
  append "bind";
  append "rebind";
  append "unbind";
  let recent = Store.read_recent_audit store ~limit:2 in
  check int "limit applied" 2 (List.length recent);
  check string "newest first" "unbind"
    (List.hd recent |> U.member "action" |> U.to_string);
  check string "second newest" "rebind"
    (List.nth recent 1 |> U.member "action" |> U.to_string)

let test_recent_audit_raw_rows_and_limits () =
  with_temp_dir @@ fun dir ->
  let store = store_for_dir dir ~guild_id_field:Store.Omit in
  let path = Filename.concat dir "binding_audit.jsonl" in
  let exhaustive_projection bytes limit =
    String.split_on_char '\n' bytes
    |> List.filter_map (fun line ->
      let trimmed = String.trim line in
      if String.equal trimmed "" then None
      else try Some (Yojson.Safe.from_string trimmed) with Yojson.Json_error _ -> None)
    |> List.rev |> List.take (max 0 limit) in
  check int "missing audit remains empty" 0 (List.length (Store.read_recent_audit store ~limit:2));
  List.iter (fun bytes ->
    Fs_compat.save_file path bytes;
    List.iter (fun limit ->
      check bool "limited read equals exhaustive valid-row projection" true
        (Store.read_recent_audit store ~limit = exhaustive_projection bytes limit))
      [-1; 0; 1; 2; 20])
    [""; "\n \t\n";
     "1\n{bad\n{\"seq\":2}\nfalse";
     "{\"seq\":1}\n\n\"same\"\n\"same\"\n[\"tail\"]";
     "{\"seq\":1}\r\n0\r\nnull\r\n";
     "{\"seq\":1}\n{\"seq\":2}\n{unfinished"];
  Sys.remove path; Unix.mkdir path 0o700;
  check int "nonpositive limit does not open an unreadable path" 0
    (List.length (Store.read_recent_audit store ~limit:0));
  (match Store.read_recent_audit store ~limit:1 with
   | _ -> fail "directory read became an empty audit"
   | exception (Sys_error _ | Unix.Unix_error _) -> ())

(* Every committed change tells the installed observer which connector moved;
   a rejected one tells nothing (RFC-0480 §3.4). *)
let test_committed_mutations_announce_their_connector () =
  with_temp_dir @@ fun dir ->
  let heard = ref [] in
  Gate_connector_announce.install (fun ~connector_id -> heard := connector_id :: !heard);
  Fun.protect ~finally:(fun () -> Gate_connector_announce.install (fun ~connector_id:_ -> ()))
  @@ fun () ->
  let store = store_for_dir dir ~guild_id_field:Store.Include_empty in
  (match Store.bind store ~channel_id:"channel-1" ~keeper_name:"luna" ~actor_name:"dashboard" with
   | Ok _ -> ()
   | Error error -> fail (Store.mutation_error_to_string error));
  check (list string) "a committed bind announces" [ "fixture" ] !heard;
  (* Unbinding a channel that has no binding is refused inside the durable
     mutation, after the store was read. *)
  (match Store.unbind store ~channel_id:"missing" ~actor_name:"dashboard" () with
   | Ok () -> fail "a missing binding was removed"
   | Error _ -> ());
  check (list string) "a refused change announces nothing" [ "fixture" ] !heard;
  (match Store.unbind store ~channel_id:"channel-1" ~actor_name:"dashboard" () with
   | Ok () -> ()
   | Error error -> fail (Store.mutation_error_to_string error));
  check (list string) "a committed unbind announces" [ "fixture"; "fixture" ] !heard

let () =
  run "channel_gate_binding_store"
    [
      ( "bindings",
        [
          test_case "normalizes binding JSON" `Quick test_normalizes_bindings_json;
          test_case "rejects malformed binding rows" `Quick
            test_rejects_malformed_binding_rows;
          test_case "missing binding store is empty" `Quick
            test_read_bindings_result_missing_store_is_empty;
          test_case "invalid binding store is an error" `Quick
            test_read_bindings_result_reports_invalid_json;
          test_case "audit failure rolls back mutation" `Quick
            test_audit_failure_rolls_back_binding_mutation;
          test_case "failed rollback preserves concurrent success" `Quick
            test_failed_mutation_cannot_erase_concurrent_success;
          test_case "bind over the judged row" `Quick test_bind_over_the_judged_row;
          test_case "committed mutations announce their connector" `Quick
            test_committed_mutations_announce_their_connector;
        ] );
      ( "audit",
        [
          test_case "preserves guild_id policy" `Quick test_audit_guild_id_policy;
          test_case "reads recent audit newest first" `Quick
            test_append_and_read_recent_audit;
          test_case "raw rows and valid-row limits preserve exhaustive projection" `Quick
            test_recent_audit_raw_rows_and_limits;
        ] );
    ]
