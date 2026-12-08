(** The provenance index of a transcript kept in a SQLite file beside it
    answers every lookup as the same rows folded into tables in memory do,
    whether the rows go in by one fold or by several, and after the file is
    closed and opened again. A file this build cannot use is made again
    empty. *)

open Alcotest
module Index = Masc.Keeper_chat_store_provenance_index
module Sidecar = Masc.Keeper_chat_store_index_sidecar
module D = Keeper_chat_delivery_identity

let unwrap = function
  | Ok value -> value
  | Error detail -> fail detail
;;

let with_dir f =
  let dir = Filename.temp_dir "masc_chat_index_sidecar_" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree dir) (fun () -> f dir)
;;

let request name = unwrap (D.Request_id.of_string name)
let operation name = D.Operation (request name)
let turn_ref n = Ids.Turn_ref.make ~trace_id:"trace-index-sidecar" ~absolute_turn:n
let turn n = D.Autonomous_turn (turn_ref n)

let binding approval fill =
  unwrap (D.approval_input_binding ~approval_id:approval ~input_fingerprint:(String.make 64 fill))
;;

let provenance delivery_key transcript_slot = { D.delivery_key; transcript_slot }
let execution name = Ids.Execution_id.of_string name
let tool_call ~execution_id ~ordinal = D.Tool_call { execution_id = execution execution_id; ordinal }

(* One row as the chat store writes it. *)
let line ?provenance ?execution_id ?turn ~id ~role content =
  let fields =
    [ "id", `String id; "role", `String role; "content", `String content; "ts", `Float 1.0 ]
    @ (match provenance with
       | None -> []
       | Some provenance -> D.delivery_provenance_fields provenance)
    @ (match execution_id with
       | None -> []
       | Some execution_id -> [ "execution_id", `String execution_id ])
    @
    match turn with
    | None -> []
    | Some n -> [ "turn_ref", Ids.Turn_ref.to_yojson (turn_ref n) ]
  in
  Yojson.Safe.to_string (`Assoc fields)
;;

let operations = [ "a"; "b"; "c" ]

(* Rows a transcript can hold, sound ones and ones that poison their key. A
   row drawn twice is a duplicate provenance and a duplicate user row id. *)
let pool =
  List.concat_map
    (fun name ->
       let key = operation name in
       [ line ~provenance:(provenance key Accepted_user) ~id:("u-" ^ name) ~role:"user"
           ("question " ^ name)
       ; line ~provenance:(provenance key Terminal_result) ~id:("r-" ^ name) ~role:"assistant"
           ("reply " ^ name)
       ; line ~provenance:(provenance key Terminal_result) ~id:("f-" ^ name)
           ~role:"request_failure" ("failed " ^ name)
       ; line ~provenance:(provenance key Settled_failure) ~id:("s-" ^ name)
           ~role:"request_failure" ("settled " ^ name)
       ; line
           ~provenance:(provenance key (tool_call ~execution_id:("exec-" ^ name) ~ordinal:0))
           ~execution_id:("exec-" ^ name) ~id:("t0-" ^ name) ~role:"tool" "{}"
       ; line
           ~provenance:(provenance key (tool_call ~execution_id:"exec-shared" ~ordinal:1))
           ~execution_id:"exec-shared" ~id:("t1-" ^ name) ~role:"tool" "{}"
       ; line ~provenance:(provenance key (Tool_delivery { ordinal = 2 })) ~id:("d2-" ^ name)
           ~role:"tool" "{}"
         (* A user row in the terminal slot poisons its key. *)
       ; line ~provenance:(provenance key Terminal_result) ~id:("p-" ^ name) ~role:"user"
           ("poison " ^ name)
       ])
    operations
  @ List.concat_map
      (fun n ->
         let key = turn n in
         [ line
             ~provenance:(provenance key (Autonomous_input_binding [ binding "approval-x" 'a' ]))
             ~turn:n ~id:(Printf.sprintf "bx-%d" n) ~role:"system" ""
         ; line
             ~provenance:(provenance key (Autonomous_input_binding [ binding "approval-y" 'b' ]))
             ~turn:n ~id:(Printf.sprintf "by-%d" n) ~role:"system" ""
         ; line
             ~provenance:
               (provenance key (tool_call ~execution_id:(Printf.sprintf "auto-%d" n) ~ordinal:0))
             ~execution_id:(Printf.sprintf "auto-%d" n) ~turn:n ~id:(Printf.sprintf "at-%d" n)
             ~role:"tool" "{}"
         ])
      [ 1; 2 ]
  @ [ line ~id:"ambient" ~role:"user" "an ambient message"
    ; line ~id:"ambient" ~role:"user" "the same id on another ambient message"
    ; line ~id:"u-a" ~role:"user" "a second row with the id of question a"
    ; line ~id:"no-provenance" ~role:"assistant" "an assistant row"
    ]
;;

(* Every provenance the pool holds, and some it never holds. *)
let asked_provenances =
  List.concat_map
    (fun name ->
       let key = operation name in
       [ provenance key Accepted_user
       ; provenance key Terminal_result
       ; provenance key Settled_failure
       ; provenance key (tool_call ~execution_id:("exec-" ^ name) ~ordinal:0)
       ; provenance key (tool_call ~execution_id:"exec-shared" ~ordinal:1)
       ; provenance key (tool_call ~execution_id:"exec-other" ~ordinal:0)
       ; provenance key (Tool_delivery { ordinal = 2 })
       ; provenance key (Tool_delivery { ordinal = 3 })
       ])
    (operations @ [ "never" ])
  @ List.concat_map
      (fun n ->
         let key = turn n in
         [ provenance key (Autonomous_input_binding [ binding "approval-x" 'a' ])
         ; provenance key (tool_call ~execution_id:(Printf.sprintf "auto-%d" n) ~ordinal:0)
         ; provenance key (tool_call ~execution_id:"auto-other" ~ordinal:1)
         ])
      [ 1; 2; 3 ]
;;

let asked_row_ids =
  List.concat_map (fun name -> [ "u-" ^ name; "p-" ^ name; "r-" ^ name ]) operations
  @ [ "ambient"; "no-provenance"; "missing" ]
;;

let asked_input_bindings =
  List.concat_map
    (fun key ->
       [ key, [ binding "approval-x" 'a' ]; key, [ binding "approval-y" 'b' ] ])
    [ turn 1; turn 2; turn 3; operation "a" ]
;;

(* Every lookup of [index], each answer named so a difference says where. *)
let answers index =
  let result pp_ok = function
    | Ok value -> "Ok " ^ pp_ok value
    | Error detail -> "Error " ^ detail
  in
  let option pp_some = function
    | None -> "None"
    | Some value -> "Some " ^ pp_some value
  in
  let key_text key = Yojson.Safe.to_string (D.delivery_key_to_yojson key) in
  let user_row { Index.delivery; content_sha256 } =
    (match delivery with
     | Index.Accepted_for key -> "accepted for " ^ key_text key
     | Index.No_accepted_delivery -> "no delivery")
    ^ " "
    ^ content_sha256
  in
  let provenance_text provenance =
    Yojson.Safe.to_string (`Assoc (D.delivery_provenance_fields provenance))
  in
  List.map
    (fun provenance ->
       ( "provenance " ^ provenance_text provenance
       , result (option Fun.id) (Index.find_indexed_provenance index ~provenance) ))
    asked_provenances
  @ List.map
      (fun name ->
         ( "settled failure of " ^ name
         , result
             (option Fun.id)
             (Index.find_indexed_settled_failure index ~delivery_key:(operation name)) ))
      (operations @ [ "never" ])
  @ List.map
      (fun row_id ->
         "user row " ^ row_id, result (option user_row) (Index.find_indexed_user_row index ~row_id))
      asked_row_ids
  @ List.map
      (fun (delivery_key, inputs) ->
         ( "input binding of " ^ key_text delivery_key
         , result
             (fun () -> "()")
             (Index.validate_indexed_autonomous_inputs index ~delivery_key inputs) ))
      asked_input_bindings
;;

let scanned text = (unwrap (Index.scan_transcript_rows ~first_line:1 text)).Index.scanned

let transcript_end n : Sidecar.transcript_end =
  { device = 7; inode = 11; end_offset = n; row_count = n; prefix_sha256 = String.make 64 'e' }
;;

(* [rows] cut into folds of random sizes. *)
let rec cut random = function
  | [] -> []
  | rows ->
    let size = 1 + Random.State.int random (List.length rows) in
    List.filteri (fun i _ -> i < size) rows :: cut random (List.filteri (fun i _ -> i >= size) rows)
;;

let check_same label ~in_memory ~sidecar =
  List.iter2
    (fun (asked, expected) (_, answered) -> check string (label ^ ": " ^ asked) expected answered)
    (answers in_memory)
    (answers sidecar)
;;

let test_a_sidecar_answers_as_memory_does () =
  let pool = Array.of_list pool in
  for seed = 1 to 60 do
    with_dir (fun dir ->
      let random = Random.State.make [| seed |] in
      let count = 1 + Random.State.int random 40 in
      let text =
        String.concat
          ""
          (List.init count (fun _ -> pool.(Random.State.int random (Array.length pool)) ^ "\n"))
      in
      let rows = scanned text in
      let in_memory = Index.empty_provenance_index () in
      unwrap (Index.add_scanned_provenances in_memory rows);
      let path = Filename.concat dir "transcript.sqlite3" in
      let { Sidecar.sidecar; remade } = unwrap (Sidecar.open_index path) in
      let label = Printf.sprintf "seed %d" seed in
      check (option string) (label ^ ": a new file is not made again") None remade;
      let folds = cut random rows in
      List.iteri
        (fun i fold -> unwrap (Sidecar.fold sidecar ~from_start:(i = 0) fold (transcript_end i)))
        folds;
      check_same label ~in_memory ~sidecar:(Sidecar.index sidecar);
      check bool (label ^ ": every stored value read") false (Sidecar.read_failed sidecar);
      Sidecar.close sidecar;
      let { Sidecar.sidecar = reopened; remade } = unwrap (Sidecar.open_index path) in
      check (option string) (label ^ ": the file is kept") None remade;
      check_same (label ^ ", opened again") ~in_memory ~sidecar:(Sidecar.index reopened);
      (match unwrap (Sidecar.read_end reopened) with
       | Some { Sidecar.end_offset; _ } ->
         check int (label ^ ": the end of the last fold") (List.length folds - 1) end_offset
       | None -> fail (label ^ ": the end is missing"));
      Sidecar.close reopened)
  done
;;

let test_a_fold_from_start_forgets_the_rows_before () =
  with_dir (fun dir ->
    let path = Filename.concat dir "transcript.sqlite3" in
    let { Sidecar.sidecar; remade = (_ : string option) } = unwrap (Sidecar.open_index path) in
    let first = scanned (String.concat "\n" pool ^ "\n") in
    unwrap (Sidecar.fold sidecar ~from_start:true first (transcript_end 1));
    let second = scanned (List.nth pool 0 ^ "\n") in
    unwrap (Sidecar.fold sidecar ~from_start:true second (transcript_end 2));
    let in_memory = Index.empty_provenance_index () in
    unwrap (Index.add_scanned_provenances in_memory second);
    check_same "after a fold from the start" ~in_memory ~sidecar:(Sidecar.index sidecar);
    unwrap (Sidecar.forget sidecar);
    check_same
      "after forget"
      ~in_memory:(Index.empty_provenance_index ())
      ~sidecar:(Sidecar.index sidecar);
    check bool "no end after forget" true (Option.is_none (unwrap (Sidecar.read_end sidecar)));
    Sidecar.close sidecar)
;;

let write path bytes =
  Out_channel.with_open_bin path (fun channel -> Out_channel.output_string channel bytes)
;;

let test_a_file_this_build_cannot_use_is_made_again () =
  with_dir (fun dir ->
    let path = Filename.concat dir "transcript.sqlite3" in
    let remade label =
      let { Sidecar.sidecar; remade } = unwrap (Sidecar.open_index path) in
      check bool (label ^ ": no end") true (Option.is_none (unwrap (Sidecar.read_end sidecar)));
      Sidecar.close sidecar;
      match remade with
      | Some (_ : string) -> ()
      | None -> fail (label ^ ": the file was kept")
    in
    write path "not a database, only bytes that are long enough to hold a header";
    remade "bytes SQLite cannot open";
    (* A file of a later schema version. *)
    let db = Sqlite3.db_open path in
    (match Sqlite3.exec db (Printf.sprintf "PRAGMA user_version=%Ld" (Int64.succ Sidecar.schema_version)) with
     | rc when Sqlite3.Rc.is_success rc -> ()
     | rc -> fail (Sqlite3.Rc.to_string rc));
    ignore (Sqlite3.db_close db : bool);
    remade "another schema version")
;;

let () =
  run
    "keeper_chat_store_index_sidecar"
    [ ( "the same answers as memory"
      , [ test_case "a sidecar answers as memory does" `Quick test_a_sidecar_answers_as_memory_does
        ; test_case
            "a fold from the start forgets the rows before"
            `Quick
            test_a_fold_from_start_forgets_the_rows_before
        ] )
    ; ( "a file this build cannot use"
      , [ test_case
            "a file this build cannot use is made again"
            `Quick
            test_a_file_this_build_cannot_use_is_made_again
        ] )
    ]
;;
