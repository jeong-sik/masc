(** [Query.keeperMemoryDiff] as the TUI asks and reads it: the request it
    sends, answered by the server's GraphQL handler, and the answer through its
    decoder. The Keeper writes through its Memory writer, as its Memory tools
    do. *)

open Masc
module Wire = Masc_tui_protocol.Wire_memory_diff
module Wire_world = Masc_tui_protocol.Wire_world_memory
module Types = Keeper_memory_os_types

let keeper = "alpha"

let with_writer f =
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = Filename.temp_dir "tui-memory-diff-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path)
  @@ fun () ->
  let config = Workspace.default_config base_path in
  ignore (Workspace.init config ~agent_name:None);
  Eio.Switch.run
  @@ fun sw ->
  Masc_test_deps.ensure_memory_writer ~sw ~config keeper;
  f ~config
;;

let write ~(config : Workspace.config) change =
  let writers = Option.get (Keeper_memory_writers.find ~base_path:config.base_path) in
  match
    Librarian_writers.write writers keeper ~by:Librarian_effects.Keeper ~trace:"turn" change
  with
  | Written (_ : Librarian_log.commit) -> ()
  | Recovery_required _ | Already_held | Already_done | Already_absent | Refused _
  | Not_a_snapshot _ | Unavailable _ ->
    Alcotest.fail "the write did not change the Keeper's memory"
;;

let remember claim : Librarian_direct.write =
  Remember { claim; category = Types.Constraint; basis = Types.Observed Types.Transcript }
;;

let read_diff ~config name =
  let request =
    Uri.of_string
      (Wire.memory_diff_path ~keeper:(Some name) ~window:None ~from_rev:(Some 1) ~to_rev:(Some 9))
  in
  let parameter name =
    match Uri.get_query_param request name with
    | Some value -> value
    | None -> Alcotest.failf "the request has no %s" name
  in
  let response =
    Masc_test_graphql.handle_query ~config ~caller:(Masc_test_deps.operator_caller ())
      ~reads_keeper:(Fun.const true)
      ~variables_json:(Yojson.Safe.from_string (parameter "variables"))
      ~query:(parameter "query") ()
  in
  match Wire.decode_keeper_memory_diff (Yojson.Safe.from_string response.body) with
  | Ok (Memory_diff_ready { body; _ }) -> body
  | Error reason | Ok (Memory_diff_unavailable { detail = reason }) ->
    Alcotest.failf "the Keeper's memory diff was not read: %s" reason
;;

let world_answered () = Alcotest.fail "a Keeper's memory answered as World Memory"

(* What a Keeper remembers, corrects and withdraws arrives as one change each,
   in the order it came. *)
let test_each_write_is_one_change () =
  with_writer
  @@ fun ~config ->
  let old_port = "The port is 8935" and new_port = "The port is 8936" in
  write ~config (remember old_port);
  write ~config
    (Supersede
       { old = Types.memory_id_of_claim old_port
       ; claim = new_port
       ; category = Types.Constraint
       ; basis = Types.Observed Types.Transcript
       });
  write ~config
    (Retract { id = Types.memory_id_of_claim new_port; reason = "the server is gone" });
  match read_diff ~config keeper with
  | World_diff _ -> world_answered ()
  | Keeper_diff { total_facts_now; partial_history; changes; _ } ->
    Alcotest.(check int) "nothing is held now" 0 total_facts_now;
    Alcotest.(check bool) "the whole history was read" true (Option.is_none partial_history);
    (match changes with
     | [ Fact_added { fact = { text = learned; category = "constraint"; _ } }
       ; Fact_updated
           { relation = Revision; before = { text = before; _ }; after = { text = after; _ }; _ }
       ; Fact_retracted
           { text = withdrawn
           ; removed_by = Some Removed_by_explicit_retract
           ; drop_reason = Some "the server is gone"
           ; missing_premise_ids = None
           ; _
           }
       ] ->
       Alcotest.(check (list string)) "each change says its claim"
         [ old_port; old_port; new_port; new_port ]
         [ learned; before; after; withdrawn ]
     | _ -> Alcotest.fail "expected one added, one revised and one retracted fact")
;;

(* The row of the second change no longer reads. *)
let damage_second_change ~(config : Workspace.config) =
  let { Keeper_memory_writers.keepers_dir; _ } =
    Keeper_memory_writers.binding ~base_path:config.base_path
  in
  let path = Librarian_log_store.path_for_keepers_dir ~keepers_dir ~keeper_id:keeper in
  let damaged row =
    match Librarian_log_store.decode row with
    | Ok (Committed { seq = 2; _ }) -> "{not JSON}"
    | Ok (Committed _ | Started _) | Error _ -> row
  in
  let rows = List.map damaged (In_channel.with_open_bin path In_channel.input_lines) in
  Out_channel.with_open_bin path (fun log ->
    List.iter (fun row -> Out_channel.output_string log (row ^ "\n")) rows)
;;

(* The changes that still read arrive, and the diff names the one that does
   not. *)
let test_a_history_with_a_damaged_row () =
  with_writer
  @@ fun ~config ->
  let claims = [ "The port is 8935"; "The host is local"; "The owner is Mina" ] in
  List.iter (fun claim -> write ~config (remember claim)) claims;
  damage_second_change ~config;
  match read_diff ~config keeper with
  | World_diff _ -> world_answered ()
  | Keeper_diff { partial_history; changes; _ } ->
    Alcotest.(check bool) "one row does not read, and its number is missing" true
      (partial_history
       = Some
           { Wire.folded_through_seq = None
           ; limit_causes = []
           ; archive_inconsistent = false
           ; conflicting_sequences = 0
           ; missing_sequences = [ { first = 2; last = 2 } ]
           ; unreadable_lines = 1
           ; unplaced_changes = 0
           ; unresolved_successors = 0
           ; snapshot_ahead = false
           ; snapshot_behind = false
           });
    Alcotest.(check (list string)) "the others are there"
      [ List.nth claims 0; List.nth claims 2 ]
      (List.map
         (function
           | Wire.Fact_added { fact } -> fact.text
           | Fact_updated _ | Fact_retracted _ -> "not an added fact")
         changes)
;;

(* The diff of a running Keeper carries its writer's row. A Keeper that is not
   registered has no writer. *)
let test_the_keepers_writer () =
  with_writer
  @@ fun ~config ->
  (match read_diff ~config keeper with
   | Keeper_diff { writer_status = Keeper_writer_active writer; _ } ->
     Alcotest.(check string) "the writer is the Keeper's" keeper writer.keeper;
     Alcotest.(check bool) "it has not started yet" true
       (writer.state = Wire_world.Writer_booting)
   | Keeper_diff { writer_status = Keeper_writer_none | Keeper_writer_none_in_process; _ } ->
     Alcotest.fail "a registered Keeper has a writer"
   | World_diff _ -> world_answered ());
  match read_diff ~config "a-stranger" with
  | Keeper_diff { writer_status = Keeper_writer_none; _ } -> ()
  | Keeper_diff { writer_status = Keeper_writer_active _ | Keeper_writer_none_in_process; _ } ->
    Alcotest.fail "a Keeper that is not registered has no writer"
  | World_diff _ -> world_answered ()
;;

let () =
  Alcotest.run "TUI GraphQL keeper memory diff"
    [ ( "live schema"
      , [ Alcotest.test_case "each write is one change" `Quick test_each_write_is_one_change
        ; Alcotest.test_case "a history with a damaged row" `Quick
            test_a_history_with_a_damaged_row
        ; Alcotest.test_case "the Keeper's writer" `Quick test_the_keepers_writer
        ] )
    ]
;;
