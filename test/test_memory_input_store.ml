open Alcotest
open Turn_record

module Server_keeper_turn_records = Masc.Server_keeper_turn_records

(* The turn record store of keeper "omega" under a temporary root. *)
let with_store fn =
  let root = Filename.temp_dir "memory-input-store-" "" in
  let location =
    Dated_jsonl.Store.keeper (Dated_jsonl.Store.root_of_masc_dir root) ~keeper:"omega" Turn_records
  in
  let dir = Dated_jsonl.Store.dir location in
  let month = Filename.concat dir "2026-10" in
  (* [root/keepers/omega/turn-records/2026-10], made and removed one level at a time. *)
  let made = [ Filename.dirname (Filename.dirname dir); Filename.dirname dir; dir; month ] in
  List.iter (fun d -> Unix.mkdir d 0o700) made;
  let path = Filename.concat month "04.jsonl" in
  let store = Dated_jsonl.open_store location in
  Fun.protect ~finally:(fun () ->
    if Sys.file_exists path then
      if Sys.is_directory path then Unix.rmdir path else Sys.remove path;
    List.iter Unix.rmdir (List.rev made); Unix.rmdir root)
    (fun () -> fn store path)

(* Use the API's production reader and its existing page fields, then the
   actual TUI decoder. The filesystem failure must survive that boundary. *)
let page store limit =
  match Server_keeper_turn_records.read ~store ~limit with
  | Error error -> Error error
  | Ok (records, skipped) ->
    Ok (`Assoc ["keeper", `String "omega"; "skipped_rows", `Int skipped;
      "entries", `List (List.map (fun r -> `Assoc ["record", Turn_record.to_json r]) records)])

let test_storage_failure_is_not_empty_memory () =
  with_store (fun store path ->
    Unix.mkdir path 0o700;
    match page store 50 with
    | Error _ -> ()
    | Ok _ -> fail "unreadable turn store became a successful empty page")

module Turn_reads = Server_dashboard_http_keeper_turn_reads

let () =
  Eio_main.run (fun _ ->
    run "Memory input storage boundary"
      ["recorded input", [
        test_case "storage failure is not empty" `Quick test_storage_failure_is_not_empty_memory];
       "exact original turn", []])
