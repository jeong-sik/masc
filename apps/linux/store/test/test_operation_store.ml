open Masc_desktop_chat
module Store = Masc_desktop_store.Operation_store

let record ?(accepted = false) request_id : Chat_operation.record =
  { keeper = "imp"; request_id; body = {|{"request_id":"x","name":"imp","message":"hi"}|}; accepted }

let ok = function
  | Ok value -> value
  | Error message -> Alcotest.failf "refused: %s" message

let loaded store = ok (Store.load store)
let ids (loaded : Store.loaded) = List.map (fun (record : Chat_operation.record) -> record.request_id) loaded.records

let save_load_remove () =
  Scratch_folder.with_folder @@ fun _ base folder ->
  let store = Store.make folder in
  Alcotest.(check (list string)) "no folder, no records" [] (ids (loaded store));
  ok (Store.save store (record "op-1"));
  ok (Store.save store (record "../op-2"));
  let first = loaded store in
  Alcotest.(check (list string)) "both" [ "op-1"; "../op-2" ] (List.sort compare (ids first) |> List.rev);
  Alcotest.(check bool) "the same record back" true (List.mem (record "op-1") first.records);
  ok (Store.save store (record ~accepted:true "op-1"));
  Alcotest.(check bool) "replaced whole" true (List.mem (record ~accepted:true "op-1") (loaded store).records);
  ok (Store.remove store ~request_id:"op-1");
  ok (Store.remove store ~request_id:"op-1");
  Alcotest.(check (list string)) "removed, twice is fine" [ "../op-2" ] (ids (loaded store));
  let app = Filename.concat base "app" in
  Alcotest.(check int) "folder 0700" 0o700 (Scratch_folder.mode app);
  Alcotest.(check int) "record 0600" 0o600
    (Scratch_folder.mode (Filename.concat app (Store.file_name ~request_id:"../op-2")))

let unreadable_files () =
  Scratch_folder.with_folder @@ fun _ base folder ->
  let store = Store.make folder in
  ok (Store.save store (record "op-1"));
  let app = Filename.concat base "app" in
  let write name contents = Out_channel.with_open_bin (Filename.concat app name) (fun out -> output_string out contents) in
  (* A record moved under another operation's name. *)
  let moved = Store.file_name ~request_id:"op-9" in
  write moved (In_channel.with_open_bin (Filename.concat app (Store.file_name ~request_id:"op-1")) In_channel.input_all);
  let broken = Store.file_name ~request_id:"op-8" in
  write broken "{";
  write "notes.txt" "not a record";
  write (Store.file_name ~request_id:"op-7" ^ ".tmp") "{";
  let loaded = loaded store in
  Alcotest.(check (list string)) "the good one" [ "op-1" ] (ids loaded);
  let why (unreadable : Store.unreadable) =
    match unreadable.problem with
    | Under_another_name request_id -> (unreadable.name, "holds " ^ request_id)
    | Not_a_record _ -> (unreadable.name, "not a record")
    | Not_read _ -> (unreadable.name, "not read")
  in
  Alcotest.(check (list (pair string string))) "the bad ones, left in place, with why"
    (List.sort compare [ (moved, "holds op-1"); (broken, "not a record") ])
    (List.sort compare (List.map why loaded.unreadable))

(* One file that does not read leaves the other records to load. *)
let a_file_that_does_not_read () =
  Scratch_folder.with_folder @@ fun _ base folder ->
  let store = Store.make folder in
  ok (Store.save store (record "op-1"));
  let blocked = Store.file_name ~request_id:"op-2" in
  Unix.mkdir (Filename.concat (Filename.concat base "app") blocked) 0o700;
  let loaded = loaded store in
  Alcotest.(check (list string)) "the others load" [ "op-1" ] (ids loaded);
  match loaded.unreadable with
  | [ { name; problem = Not_read _ } ] -> Alcotest.(check string) "named" blocked name
  | [ { problem = Not_a_record _ | Under_another_name _; name = _ } ] | [] | _ :: _ :: _ ->
    Alcotest.fail "the folder under a record's name is not listed as not read"

let leftover_temporary () =
  Scratch_folder.with_folder @@ fun _ base folder ->
  let store = Store.make folder in
  ok (Store.save store (record "op-1"));
  let app = Filename.concat base "app" in
  let temporary = Filename.concat app (Store.file_name ~request_id:"op-2" ^ ".tmp") in
  Out_channel.with_open_gen [ Open_wronly; Open_creat; Open_binary ] 0o644 temporary (fun out ->
      output_string out "crash");
  ok (Store.save store (record "op-2"));
  Alcotest.(check int) "the new record is 0600 all the same" 0o600
    (Scratch_folder.mode (Filename.concat app (Store.file_name ~request_id:"op-2")));
  (* Each save writes a temporary of its own name, so one a crash left
     behind is never reused; loading reads record names only. *)
  let loaded = loaded store in
  Alcotest.(check (list string)) "loading skips the temporary" [ "op-1"; "op-2" ]
    (List.sort String.compare (ids loaded));
  Alcotest.(check int) "and lists it nowhere" 0 (List.length loaded.unreadable)

let () =
  Alcotest.run "operation_store"
    [
      ( "store",
        [
          Alcotest.test_case "save, load, remove" `Quick save_load_remove;
          Alcotest.test_case "unreadable files" `Quick unreadable_files;
          Alcotest.test_case "a file that does not read" `Quick a_file_that_does_not_read;
          Alcotest.test_case "leftover temporary" `Quick leftover_temporary;
        ] );
    ]
