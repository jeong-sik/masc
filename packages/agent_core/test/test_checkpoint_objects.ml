(* A checkpoint as a head and content-addressed objects. *)
open Agent_core
module O = Checkpoint_objects

let checkpoint messages : Checkpoint.t =
  { provider_binding = None
  ; version = Checkpoint.checkpoint_version
  ; session_id = "objects-session"
  ; agent_name = "objects-agent"
  ; model = "objects-model"
  ; system_prompt = Some "be brief"
  ; messages
  ; usage = Types.empty_usage
  ; turn_count = List.length messages
  ; created_at = 1000.0
  ; tools = []
  ; tool_choice = None
  ; disable_parallel_tool_use = false
  ; temperature = None
  ; top_p = None
  ; top_k = None
  ; min_p = None
  ; enable_thinking = None
  ; preserve_thinking = None
  ; response_format = Types.Off
  ; reasoning_effort = None
  ; cache_system_prompt = false
  ; context = Context.create_sync ()
  ; pending_input = None
  ; working_context = None
  }
;;

let user text = Types.user_msg text
let assistant text = Types.assistant_msg text
let turn n = [ user (Printf.sprintf "ask %d" n); assistant (Printf.sprintf "answer %d" n) ]

(* An object store in a table, as the Keeper store's directory would hold. *)
let store () = Hashtbl.create 16

let write store (plan : O.plan) =
  List.iter (fun (digest, bytes) -> Hashtbl.replace store (digest : O.digest :> string) bytes) plan.objects
;;

let read store digest = Ok (Hashtbl.find_opt store (digest : O.digest :> string))

let plan_ok ?previous ?absent memo boundary cp =
  match O.plan_save memo ?previous ?absent boundary cp with
  | Ok plan -> plan
  | Error error -> Alcotest.fail (Error.to_string error)
;;

let load_error_kind : O.load_error -> _ = function
  | O.Head_invalid _ -> `Head_invalid
  | O.Checkpoint_invalid _ -> `Checkpoint_invalid
  | O.Object_missing _ -> `Object_missing
  | O.Object_unreadable _ -> `Object_unreadable
  | O.Object_digest_mismatch _ -> `Object_digest_mismatch
  | O.Bundle_invalid _ -> `Bundle_invalid
  | O.Turn_mismatch _ -> `Turn_mismatch
  | O.Message_invalid _ -> `Message_invalid
  | O.Segment_invalid _ -> `Segment_invalid
  | O.Header_object_invalid _ -> `Header_object_invalid
;;

let load_ok store (plan : O.plan) =
  let head =
    match O.head_of_string plan.head_bytes with
    | Ok head -> head
    | Error error -> Alcotest.fail (O.load_error_to_string error)
  in
  match O.load (O.create_memo ()) ~read_object:(read store) head with
  | Ok cp -> cp
  | Error error -> Alcotest.fail (O.load_error_to_string error)
;;

let same_messages label expected (actual : Checkpoint.t) =
  Alcotest.(check bool) label true
    (List.equal Types.Message_value.equal expected actual.messages)
;;

(* The objects a plan writes for its messages: not the header objects, which
   a first save writes and a save with the same header does not. *)
let object_count (plan : O.plan) =
  List.length
    (List.filter
       (fun ((digest : O.digest), _) ->
          not
            (String.equal (digest :> string) (plan.head.header_objects.system_prompt :> string)
             || String.equal (digest :> string) (plan.head.header_objects.tools :> string)))
       plan.objects)
;;

(* The head and objects a save plans give back the checkpoint, and the head
   bytes decode to the head the plan holds. *)
let test_a_saved_checkpoint_loads_back () =
  let messages = turn 1 @ turn 2 in
  let store = store () in
  let open_plan = plan_ok (O.create_memo ()) O.Turn_continues (checkpoint messages) in
  write store open_plan;
  Alcotest.(check int) "every open message is an object" 4 (object_count open_plan);
  same_messages "open messages load back" messages (load_ok store open_plan);
  let closed_plan = plan_ok (O.create_memo ()) O.Turn_closes (checkpoint messages) in
  write store closed_plan;
  Alcotest.(check int) "a closed turn is one bundle" 1 (object_count closed_plan);
  (* The blob sweep and an operator read a bundle as JSON lines. *)
  let bundle = List.assoc (List.hd closed_plan.head.history.turns).bundle closed_plan.objects in
  let lines = String.split_on_char '\n' bundle |> List.filter (fun line -> line <> "") in
  Alcotest.(check int) "a bundle is its header and one line per message" 5 (List.length lines);
  List.iter (fun line -> ignore (Yojson.Safe.from_string line : Yojson.Safe.t)) lines;
  same_messages "the bundle loads back" messages (load_ok store closed_plan);
  Alcotest.(check int) "the head counts the messages" 4 (O.message_count closed_plan.head.history)
;;

(* A save after more messages keeps the turns it already wrote and writes
   only what is new. *)
let test_a_save_writes_only_what_is_new () =
  let memo = O.create_memo () in
  let store = store () in
  let first = plan_ok memo O.Turn_closes (checkpoint (turn 1)) in
  write store first;
  let second = plan_ok memo ~previous:first.head O.Turn_closes (checkpoint (turn 1 @ turn 2)) in
  write store second;
  Alcotest.(check int) "only the new turn's bundle is written" 1 (object_count second);
  Alcotest.(check int) "the first turn is kept" 2 (List.length second.head.history.turns);
  Alcotest.(check bool) "the kept turn is the same turn" true
    (List.hd second.head.history.turns = List.hd first.head.history.turns);
  let growing = plan_ok memo ~previous:second.head O.Turn_continues (checkpoint (turn 1 @ turn 2 @ [ user "ask 3" ])) in
  write store growing;
  Alcotest.(check int) "one open message" 1 (object_count growing);
  let grown =
    plan_ok memo ~previous:growing.head O.Turn_continues
      (checkpoint (turn 1 @ turn 2 @ turn 3))
  in
  write store grown;
  Alcotest.(check int) "an open message already written is not written again" 1 (object_count grown);
  same_messages "the history loads back" (turn 1 @ turn 2 @ turn 3) (load_ok store grown)
;;

(* A change before the last turn drops the turns from the change on; their
   messages are open again and written as objects. *)
let test_a_changed_turn_is_written_again () =
  let memo = O.create_memo () in
  let store = store () in
  let first = plan_ok memo O.Turn_closes (checkpoint (turn 1)) in
  write store first;
  let second = plan_ok memo ~previous:first.head O.Turn_closes (checkpoint (turn 1 @ turn 2)) in
  write store second;
  let edited = [ user "ask 1"; assistant "edited answer" ] @ turn 2 in
  let replanned = plan_ok memo ~previous:second.head O.Turn_continues (checkpoint edited) in
  write store replanned;
  Alcotest.(check int) "no turn is kept" 0 (List.length replanned.head.history.turns);
  Alcotest.(check int) "every message is open" 4 (List.length replanned.head.history.open_messages);
  same_messages "the edited history loads back" edited (load_ok store replanned)
;;

(* The chain a turn names is the chain over every message up to its end. *)
let test_a_turn_names_the_chain_of_its_prefix () =
  let memo = O.create_memo () in
  let first = plan_ok memo O.Turn_closes (checkpoint (turn 1)) in
  let second = plan_ok memo ~previous:first.head O.Turn_closes (checkpoint (turn 1 @ turn 2)) in
  let open_plan = plan_ok (O.create_memo ()) O.Turn_continues (checkpoint (turn 1 @ turn 2)) in
  let from_scratch =
    List.fold_left O.chain_step O.chain_start open_plan.head.history.open_messages
  in
  let last = List.nth second.head.history.turns 1 in
  Alcotest.(check string) "the last turn's chain covers every message"
    (from_scratch :> string) (last.chain :> string)
;;

(* Saving what a load gave writes nothing and gives the same head bytes. *)
let test_a_loaded_checkpoint_saves_unchanged () =
  let store = store () in
  let memo = O.create_memo () in
  let first = plan_ok memo O.Turn_closes (checkpoint (turn 1)) in
  write store first;
  let continued = plan_ok memo ~previous:first.head O.Turn_continues (checkpoint (turn 1 @ [ user "ask 2" ])) in
  write store continued;
  let head = Result.get_ok (O.head_of_string continued.head_bytes) in
  let load_memo = O.create_memo () in
  let loaded = Result.get_ok (O.load load_memo ~read_object:(read store) head) in
  let again = plan_ok load_memo ~previous:head O.Turn_continues loaded in
  Alcotest.(check int) "nothing to write" 0 (object_count again);
  Alcotest.(check string) "the same head bytes" continued.head_bytes again.head_bytes
;;

let load_error store head_bytes =
  match O.head_of_string head_bytes with
  | Error error -> Some error
  | Ok head ->
    (match O.load (O.create_memo ()) ~read_object:(read store) head with
     | Ok _ -> None
     | Error error -> Some error)
;;

(* [head_bytes] with its top-level fields changed by [edit]. *)
let with_head_edited head_bytes edit =
  match Yojson.Safe.from_string head_bytes with
  | `Assoc fields -> Yojson.Safe.to_string (`Assoc (List.map edit fields))
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
    Alcotest.fail "a head must be an object"
;;

(* [head_bytes] with its one closed turn's fields changed by [edit]. A head of
   another shape fails the test rather than passing through unchanged. *)
let with_turn_edited head_bytes edit =
  let edit_history = function
    | `Assoc history ->
      `Assoc
        (List.map
           (fun (field, value) ->
              match field, value with
              | "turns", `List [ `Assoc turn ] -> field, `List [ `Assoc (List.map edit turn) ]
              | "turns", (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _ | `List _) ->
                Alcotest.fail "the head must name exactly one closed turn"
              | _, (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _ | `List _) ->
                field, value)
           history)
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
      Alcotest.fail "head.history must be an object"
  in
  with_head_edited head_bytes (fun (name, value) ->
    if String.equal name "history" then name, edit_history value else name, value)
;;

let set_field name replacement (field, value) =
  if String.equal field name then field, replacement else field, value
;;

let invalid_json_detail text =
  match Yojson.Safe.from_string text with
  | exception Yojson.Json_error message -> "not JSON: " ^ message
  | _ -> Alcotest.fail "expected an unreadable JSON value"
;;

let test_object_json_boundaries () =
  let plan = plan_ok (O.create_memo ()) O.Turn_closes (checkpoint (turn 1)) in
  let truncated = {|{"format":"mixed\n\uD83D\uDE00","history":{"open":[|} in
  let detail = invalid_json_detail truncated in
  let digest = O.digest_of_bytes truncated in
  (match O.head_of_string truncated with
   | Error (O.Head_invalid message) ->
     Alcotest.(check string) "head JSON diagnostic" detail message
   | Ok _ | Error _ -> Alcotest.fail "expected an unreadable head");
  (match O.segment_of_string ~digest truncated with
   | Error (O.Segment_invalid { segment; detail = message }) ->
     Alcotest.(check bool) "segment address" true (segment = digest);
     Alcotest.(check string) "segment JSON diagnostic" detail message
   | Ok _ | Error _ -> Alcotest.fail "expected an unreadable segment");
  (* The next line completes the JSON. Only the first line is the header. *)
  let bytes = truncated ^ "\n]}}\n" in
  let address = O.digest_of_bytes bytes in
  let read_object id = Ok (if id = address then Some bytes else None) in
  (match O.load_bundle ~read_object address with
   | Error (O.Bundle_invalid { bundle; detail = message }) ->
     Alcotest.(check bool) "bundle address" true (bundle = address);
     Alcotest.(check string) "bundle header JSON diagnostic" ("header is " ^ detail) message
   | Ok _ | Error _ -> Alcotest.fail "expected an unreadable bundle header");
  let pretty = Yojson.Safe.pretty_to_string (Yojson.Safe.from_string plan.head_bytes) in
  let restored = Result.get_ok (O.head_of_string pretty) in
  Alcotest.(check bool) "a formatted head names the same objects"
    true (O.head_objects restored = O.head_objects plan.head);
  Alcotest.(check bool) "a formatted head names the same chain"
    true (O.head_chain restored = O.head_chain plan.head)
;;

let test_exact_object_fields () =
  let plan = plan_ok (O.create_memo ()) O.Turn_closes (checkpoint (turn 1)) in
  let fields = Yojson.Safe.Util.to_assoc (Yojson.Safe.from_string plan.head_bytes) in
  let parse fields = O.head_of_string (Yojson.Safe.to_string (`Assoc fields)) in
  let reordered = Result.get_ok (parse (List.rev fields)) in
  Alcotest.(check bool) "field order does not affect object references"
    true (O.head_objects reordered = O.head_objects plan.head);
  let refused label fields =
    match parse fields with
    | Error (O.Head_invalid _) -> ()
    | Ok _ | Error _ -> Alcotest.fail label
  in
  refused "unexpected suffix" (fields @ [ "extra", `Null ]);
  let duplicate =
    List.map (fun key -> key, List.assoc key fields)
      [ "history"; "format"; "checkpoint"; "header_objects"; "history" ]
  in
  (match parse duplicate with
   | Error (O.Head_invalid detail) ->
     Alcotest.(check string) "report duplicate keys in input order"
       "head fields are [history,format,checkpoint,header_objects,history], \
        expected [format,checkpoint,header_objects,history]"
       detail
   | Ok _ | Error _ -> Alcotest.fail "duplicate suffix");
  refused "missing field" (List.remove_assoc "history" fields);
  refused "duplicate replacing a missing key"
    (List.map (fun (key, v) -> (if key = "history" then "header_objects" else key), v) fields);
  let valid = String.make 64 'a' in
  Alcotest.(check bool) "lowercase digest" true (Result.is_ok (O.digest_of_hex valid));
  List.iter
    (fun text ->
       Alcotest.(check bool) "malformed digest" true (Result.is_error (O.digest_of_hex text)))
    [ ""; String.make 63 'b'; valid ^ "a"; "G" ^ String.make 63 'a'; String.make 63 'a' ^ "A" ]
;;

(* Counts in the head must add up in an [int], even when no objects are
   read. Exactly [max_int] remains representable. *)
let test_an_overflowing_history_count_is_refused () =
  let plan = plan_ok (O.create_memo ()) O.Turn_closes (checkpoint (turn 1)) in
  let digest = `String (String.make 64 'a') in
  let history ~segment ~turns ~open_count =
    let segment =
      match segment with
      | None -> `Null
      | Some count -> `Assoc [ "segment", digest; "messages", `Int count; "chain", digest ]
    in
    let turn count = `Assoc [ "bundle", digest; "messages", `Int count; "chain", digest ] in
    `Assoc
      [ "segment", segment
      ; "turns", `List (List.map turn turns)
      ; "open", `List (List.init open_count (fun _ -> digest))
      ]
  in
  let parse history =
    with_head_edited plan.head_bytes (set_field "history" history) |> O.head_of_string
  in
  let refused label history =
    match parse history with
    | Error error when load_error_kind error = `Head_invalid -> ()
    | Ok _ | Error _ -> Alcotest.fail (label ^ ": expected Head_invalid")
  in
  refused "turn and open" (history ~segment:None ~turns:[ max_int ] ~open_count:1);
  refused "segment and turn" (history ~segment:(Some max_int) ~turns:[ 1 ] ~open_count:0);
  refused "two turns" (history ~segment:None ~turns:[ max_int; 1 ] ~open_count:0);
  refused "segment and open" (history ~segment:(Some max_int) ~turns:[] ~open_count:1);
  let accepted label history =
    match parse history with
    | Ok head -> Alcotest.(check int) label max_int (O.message_count head.history)
    | Error error -> Alcotest.fail (label ^ ": " ^ O.load_error_to_string error)
  in
  accepted "turn and open at max_int" (history ~segment:None ~turns:[ max_int - 1 ] ~open_count:1);
  accepted "segment and turn at max_int" (history ~segment:(Some (max_int - 1)) ~turns:[ 1 ] ~open_count:0)
;;

(* Even a malformed bundle can have a valid content digest. Its declared
   message length must be checked without overflowing the byte offset. *)
let test_an_overflowing_bundle_length_is_refused () =
  let plan = plan_ok (O.create_memo ()) O.Turn_closes (checkpoint (turn 1)) in
  let bundle =
    Printf.sprintf {|{"messages":[{"sha256":"%s","bytes":%d}]}|}
      (String.make 64 'a') max_int ^ "\n"
  in
  let digest = O.digest_of_bytes bundle in
  let objects = store () in
  write objects plan;
  Hashtbl.replace objects (digest :> string) bundle;
  let head_bytes =
    with_turn_edited plan.head_bytes (fun field ->
      set_field "messages" (`Int 1) (set_field "bundle" (`String (digest :> string)) field))
  in
  (match load_error objects head_bytes with
   | Some error when load_error_kind error = `Bundle_invalid -> ()
   | Some _ | None -> Alcotest.fail "an overflowing bundle length must be Bundle_invalid");
  let head = Result.get_ok (O.head_of_string head_bytes) in
  match O.find_last ~read_object:(read objects) head (fun _ -> None) with
  | Error error when load_error_kind error = `Bundle_invalid -> ()
  | Ok _ | Error _ -> Alcotest.fail "a preview must refuse an overflowing bundle length"
;;

let test_a_load_refuses_what_it_cannot_prove () =
  let plan = plan_ok (O.create_memo ()) O.Turn_closes (checkpoint (turn 1)) in
  let bundle = (List.hd plan.head.history.turns).bundle in
  let key = (bundle :> string) in
  let bytes = List.assoc bundle plan.objects in
  let full () =
    let objects = store () in
    write objects plan;
    objects
  in
  let without_bundle = full () in
  Hashtbl.remove without_bundle key;
  (match load_error without_bundle plan.head_bytes with
   | Some error when error = O.Object_missing bundle -> ()
   | Some _ | None -> Alcotest.fail "a missing bundle must be Object_missing");
  let corrupt = full () in
  Hashtbl.replace corrupt key (bytes ^ " ");
  (match load_error corrupt plan.head_bytes with
   | Some error when load_error_kind error = `Object_digest_mismatch -> ()
   | Some _ | None -> Alcotest.fail "changed bytes must be Object_digest_mismatch");
  (* The bundle is intact but the head names another message count for it. *)
  (match load_error (full ()) (with_turn_edited plan.head_bytes (set_field "messages" (`Int 3))) with
   | Some error when load_error_kind error = `Turn_mismatch -> ()
   | Some _ | None -> Alcotest.fail "a turn that names another count must be Turn_mismatch");
  (* The head names another chain for an intact bundle. *)
  (match
     load_error (full ())
       (with_turn_edited plan.head_bytes (set_field "chain" (`String (O.chain_start :> string))))
   with
   | Some error when load_error_kind error = `Turn_mismatch -> ()
   | Some _ | None -> Alcotest.fail "a turn that names another chain must be Turn_mismatch");
  (* A bundle stored under its own digest whose header names a digest its
     message bytes do not have. *)
  let newline = String.index bytes '\n' in
  let body = String.sub bytes (newline + 1) (String.length bytes - newline - 1) in
  let lying =
    Printf.sprintf {|{"messages":[{"sha256":"%s","bytes":%d}]}|} (String.make 64 'a') (String.length body - 1)
    ^ "\n" ^ body
  in
  let lying_digest = O.digest_of_bytes lying in
  let lying_store = full () in
  Hashtbl.replace lying_store (lying_digest :> string) lying;
  let lying_head =
    with_turn_edited plan.head_bytes (fun field ->
      set_field "messages" (`Int 1) (set_field "bundle" (`String (lying_digest :> string)) field))
  in
  (match load_error lying_store lying_head with
   | Some error when load_error_kind error = `Bundle_invalid -> ()
   | Some _ | None -> Alcotest.fail "a header that names another digest must be Bundle_invalid");
  (* The same messages and header, but a message does not end its line. *)
  let unseparated =
    match String.split_on_char '\n' bytes with
    | [ header; first; second; "" ] -> String.concat "" [ header; "\n"; first; " "; second; "\n" ]
    | _ -> Alcotest.fail "expected a header and two message lines"
  in
  let unseparated_digest = O.digest_of_bytes unseparated in
  let unseparated_store = full () in
  Hashtbl.replace unseparated_store (unseparated_digest :> string) unseparated;
  (match
     load_error unseparated_store
       (with_turn_edited plan.head_bytes (set_field "bundle" (`String (unseparated_digest :> string))))
   with
   | Some error when load_error_kind error = `Bundle_invalid -> ()
   | Some _ | None -> Alcotest.fail "a message that does not end its line must be Bundle_invalid");
  (* A header object whose bytes are not JSON, stored under their digest. *)
  let broken_tools = "not json" in
  let broken_digest = O.digest_of_bytes broken_tools in
  let broken_store = full () in
  Hashtbl.replace broken_store (broken_digest :> string) broken_tools;
  (match
     load_error broken_store
       (with_head_edited plan.head_bytes (fun (name, value) ->
          if String.equal name "header_objects"
          then (
            match value with
            | `Assoc objects -> name, `Assoc (List.map (set_field "tools" (`String (broken_digest :> string))) objects)
            | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
              Alcotest.fail "head.header_objects must be an object")
          else name, value))
   with
   | Some error when load_error_kind error = `Header_object_invalid -> ()
   | Some _ | None -> Alcotest.fail "a header object that is not JSON must be Header_object_invalid");
  match
    load_error (full ())
      (with_head_edited plan.head_bytes (set_field "format" (`String "another.format")))
  with
  | Some error when load_error_kind error = `Head_invalid -> ()
  | Some _ | None -> Alcotest.fail "a head of another format must be Head_invalid"
;;

(* A message is encoded once in the process: a plan made through another
   memo writes the bytes already encoded for those messages, the same
   strings. Loaded records are not taken as encoded: the first save through
   a memo the load did not fill encodes them, and the next one does not. A
   plan that continues the turn writes each message as an object of its own,
   so its objects show the bytes. *)
let test_a_value_is_encoded_once () =
  let message_bytes (plan : O.plan) =
    List.map
      (fun (digest : O.digest) -> List.assoc digest plan.objects)
      plan.head.history.open_messages
  in
  (* Repeated templates whose only distinguishing bytes are between
     stride samples. A collision evicts the previous physical record. *)
  let body = String.make 8192 'x' in
  let occurrence id : Types.message =
    { (user body) with metadata = [ "occurrence", `String id ] }
  in
  let messages =
    turn 1 @ turn 2
    @ [ user ("request-001 " ^ body); user ("request-002 " ^ body)
      ; assistant (body ^ " (step 1)"); assistant (body ^ " (step 2)")
      ; user (body ^ "xxx0xxx0"); user (body ^ "xxxpxxxp")
      ; occurrence "event-01"; occurrence "event-02"
      ]
  in
  let first = plan_ok (O.create_memo ()) O.Turn_continues (checkpoint messages) in
  let second = plan_ok (O.create_memo ()) O.Turn_continues (checkpoint messages) in
  Alcotest.(check bool) "another memo's plan writes the same strings" true
    (List.for_all2 ( == ) (message_bytes first) (message_bytes second));
  let store = store () in
  write store first;
  let loaded = load_ok store first in
  let again = plan_ok (O.create_memo ()) O.Turn_continues loaded in
  Alcotest.(check bool) "a loaded record is encoded before its bytes are kept" true
    (List.for_all2 ( != ) (message_bytes first) (message_bytes again));
  let third = plan_ok (O.create_memo ()) O.Turn_continues loaded in
  Alcotest.(check bool) "and encoded once" true
    (List.for_all2 ( == ) (message_bytes again) (message_bytes third))
;;

let test_digest_then_plan_upgrades_cache_and_shares_bytes () =
  let message_bytes (plan : O.plan) =
    List.map
      (fun (digest : O.digest) -> List.assoc digest plan.objects)
      plan.head.history.open_messages
  in
  let messages = [ user "digest-first-msg-1"; assistant "digest-first-msg-2" ] in
  let cp = checkpoint messages in
  let digested =
    match O.content_digest (O.create_memo ()) cp with
    | Ok digest -> digest
    | Error err -> Alcotest.fail (Agent_core.Error.to_string err)
  in
  let first = plan_ok (O.create_memo ()) O.Turn_continues cp in
  Alcotest.(check string) "digest matches planned content" (digested :> string) (first.content :> string);
  let second = plan_ok (O.create_memo ()) O.Turn_continues cp in
  Alcotest.(check bool) "upgraded encoded entry shares bytes" true
    (List.for_all2 ( == ) (message_bytes first) (message_bytes second))
;;

(* A store can hold a message as other bytes than this build's encoder
   writes: here the same JSON with a space after it, named by the digest of
   those bytes. A load reads it. What it read stays in the load's memo: the
   digest of the loaded records through another memo is the digest of an
   equal checkpoint that was never loaded. *)
let test_loaded_bytes_stay_in_the_load_memo () =
  let messages () = [ user "ask in other bytes"; assistant "answer in other bytes" ] in
  let plan = plan_ok (O.create_memo ()) O.Turn_continues (checkpoint (messages ())) in
  let written =
    match plan.head.history.open_messages with
    | first :: _ -> first
    | [] -> Alcotest.fail "the open turn has no message"
  in
  let store = store () in
  write store plan;
  let other_bytes = Hashtbl.find store (written :> string) ^ " " in
  let other = O.digest_of_bytes other_bytes in
  Hashtbl.replace store (other :> string) other_bytes;
  let rec renamed : Yojson.Safe.t -> Yojson.Safe.t = function
    | `String text when String.equal text (written :> string) -> `String (other :> string)
    | `Assoc fields -> `Assoc (List.map (fun (key, value) -> key, renamed value) fields)
    | `List items -> `List (List.map renamed items)
    | json -> json
  in
  let head_bytes = Yojson.Safe.to_string (renamed (Yojson.Safe.from_string plan.head_bytes)) in
  let loaded = load_ok store { plan with head_bytes } in
  same_messages "the other bytes load as the same messages" (messages ()) loaded;
  let digest cp =
    match O.content_digest (O.create_memo ()) cp with
    | Ok digest -> (digest :> string)
    | Error error -> Alcotest.fail (Error.to_string error)
  in
  Alcotest.(check string) "loaded or not, equal checkpoints have one digest"
    (digest (checkpoint (messages ())))
    (digest loaded)
;;

(* A value and every head written for it, whatever its turns, have one
   content digest; another header or another message gives another. *)
let test_one_content_digest_for_every_layout () =
  let value =
    { (checkpoint (turn 1 @ turn 2)) with temperature = Some 0.7; created_at = 1234.5678 }
  in
  let digest_of_value cp =
    match O.content_digest (O.create_memo ()) cp with
    | Ok digest -> (digest :> string)
    | Error error -> Alcotest.fail (Error.to_string error)
  in
  let digest_of_head (plan : O.plan) =
    match O.head_of_string plan.head_bytes with
    | Ok head -> (O.head_content_digest head :> string)
    | Error error -> Alcotest.fail (O.load_error_to_string error)
  in
  let expected = digest_of_value value in
  let memo = O.create_memo () in
  let first = plan_ok memo O.Turn_closes { value with messages = turn 1 } in
  let layouts =
    [ "all open", plan_ok (O.create_memo ()) O.Turn_continues value
    ; "one bundle", plan_ok (O.create_memo ()) O.Turn_closes value
    ; "a bundle then open", plan_ok memo ~previous:first.head O.Turn_continues value
    ]
  in
  List.iter
    (fun (label, (plan : O.plan)) ->
       Alcotest.(check string) (label ^ ": the plan names the value's digest") expected (plan.content :> string);
       Alcotest.(check string) (label ^ ": the head gives the same digest") expected (digest_of_head plan))
    layouts;
  Alcotest.(check bool) "another header gives another digest" false
    (String.equal expected (digest_of_value { value with turn_count = 9 }));
  Alcotest.(check bool) "another message gives another digest" false
    (String.equal expected (digest_of_value { value with messages = turn 1 @ turn 3 }))
;;

(* A document that is not a head names its version when that version is not
   this build's, and is invalid otherwise. *)
let test_a_document_that_is_not_a_head () =
  let flat version =
    Yojson.Safe.to_string (`Assoc [ "version", `Int version; "session_id", `String "s" ])
  in
  let earlier = Checkpoint.checkpoint_version - 1 in
  (match O.head_of_string (flat earlier) with
   | Error error
     when error = O.Checkpoint_invalid
       (Error.Serialization (VersionMismatch
          { expected = Checkpoint.checkpoint_version; got = earlier })) -> ()
   | Ok _ | Error _ -> Alcotest.fail "an earlier version must be reported as that version");
  match O.head_of_string (flat Checkpoint.checkpoint_version) with
  | Error error when load_error_kind error = `Head_invalid -> ()
  | Ok _ | Error _ -> Alcotest.fail "this build's version without a head must be Head_invalid"
;;

(* A checkpoint whose header fields are not the defaults and whose messages
   hold several kinds of content: the plan, its head and the value give one
   content digest, and the loaded value encodes to the same objects, so a
   save with a fresh memo after a load names the same digest. *)
let test_a_rich_checkpoint_keeps_its_digest_and_bytes () =
  let message role content : Types.message =
    { origin = Llm_provider.Types.Conversation; role; content; name = None
    ; tool_call_id = None; metadata = [] }
  in
  let messages =
    [ user "find the weather"
    ; message Assistant
        [ Types.Thinking { content = "use the tool"; signature = Some "sig-1" }
        ; Types.ToolUse { id = "call-1"; name = "get_weather"; input = `Assoc [ "city", `String "Seoul" ] }
        ]
    ; message Tool
        [ Types.ToolResult
            { tool_use_id = "call-1"; content = "rain"; outcome = Llm_provider.Types.Tool_succeeded
            ; json = None; content_blocks = None } ]
    ; message Assistant [ Types.Text "It rains in Seoul." ]
    ]
  in
  let context = Context.create_sync () in
  Context.set context "turn_note" (`String "kept");
  let rich =
    { (checkpoint messages) with
      tools =
        [ Types.tool_schema_of_params ~name:"get_weather" ~description:"Weather for a city"
            ~parameters:[ { Types.name = "city"; description = "City"; param_type = Types.String; required = true } ]
            () ]
    ; temperature = Some 0.3
    ; top_p = Some 0.9
    ; reasoning_effort = Some Llm_provider.Reasoning_effort.High
    ; cache_system_prompt = true
    ; context
    ; working_context = Some (`Assoc [ "goal", `String "weather" ])
    }
  in
  let store = store () in
  let plan = plan_ok (O.create_memo ()) O.Turn_closes rich in
  write store plan;
  let value_digest =
    match O.content_digest (O.create_memo ()) rich with
    | Ok digest -> (digest :> string)
    | Error error -> Alcotest.fail (Error.to_string error)
  in
  let head_digest =
    match O.head_of_string plan.head_bytes with
    | Ok head -> (O.head_content_digest head :> string)
    | Error error -> Alcotest.fail (O.load_error_to_string error)
  in
  Alcotest.(check string) "the plan names the value's digest" value_digest (plan.content :> string);
  Alcotest.(check string) "the head gives the same digest" value_digest head_digest;
  let loaded = load_ok store plan in
  let again = plan_ok (O.create_memo ()) O.Turn_closes loaded in
  Alcotest.(check string) "the loaded value names the same digest" value_digest (again.content :> string);
  Alcotest.(check (list (pair string string))) "and encodes to the same objects"
    (List.map (fun ((digest : O.digest), bytes) -> (digest :> string), bytes) plan.objects)
    (List.map (fun ((digest : O.digest), bytes) -> (digest :> string), bytes) again.objects);
  Alcotest.(check string) "and the same head" plan.head_bytes again.head_bytes
;;

(* A memo that saw the last plan or load takes the entries and chain values
   of the messages that begin as before; a fresh memo hashes every message
   and encodes those the process has not encoded. Over appends, edits, cuts, closed turns and a load, both give
   the same plan, byte for byte. *)
let test_a_memo_gives_the_plan_a_fresh_memo_gives () =
  let random = Random.State.make [| 476 |] in
  let changes = [| `Edit; `Cut; `Append; `Append; `Append; `Append |] in
  let store = store () in
  let memo = O.create_memo () in
  let fresh_plan ?previous boundary cp = plan_ok ?previous (O.create_memo ()) boundary cp in
  let same label (expected : O.plan) (actual : O.plan) =
    Alcotest.(check string) (label ^ ": head") expected.head_bytes actual.head_bytes;
    Alcotest.(check string) (label ^ ": content") (expected.content :> string) (actual.content :> string);
    Alcotest.(check (list (pair string string))) (label ^ ": objects")
      (List.map (fun ((digest : O.digest), bytes) -> (digest :> string), bytes) expected.objects)
      (List.map (fun ((digest : O.digest), bytes) -> (digest :> string), bytes) actual.objects)
  in
  let rec step index previous messages =
    if index < 300 then (
      let messages =
        match changes.(Random.State.int random (Array.length changes)), messages with
        | `Edit, _ :: _ ->
          (* An edit somewhere: that message and the ones after it differ. *)
          let at = Random.State.int random (List.length messages) in
          List.mapi (fun i m -> if i = at then user (Printf.sprintf "edited %d at %d" index i) else m) messages
        | `Cut, _ :: _ :: _ -> List.filteri (fun i _ -> i < List.length messages - 1) messages
        | (`Edit | `Cut | `Append), _ -> messages @ turn index
      in
      let boundary = if Random.State.bool random then O.Turn_closes else O.Turn_continues in
      let cp = checkpoint messages in
      let planned = plan_ok ?previous memo boundary cp in
      same (Printf.sprintf "step %d" index) (fresh_plan ?previous boundary cp) planned;
      (match O.content_digest memo cp with
       | Ok digest ->
         Alcotest.(check string) (Printf.sprintf "step %d: value digest" index)
           (planned.content :> string) (digest :> string)
       | Error error -> Alcotest.fail (Error.to_string error));
      write store planned;
      (* Every tenth step goes through a load, as a restart would. *)
      let messages =
        if index mod 10 = 9 then (
          match O.head_of_string planned.head_bytes with
          | Error error -> Alcotest.fail (O.load_error_to_string error)
          | Ok head ->
            (match O.load memo ~read_object:(read store) head with
             | Ok loaded -> loaded.messages
             | Error error -> Alcotest.fail (O.load_error_to_string error)))
        else messages
      in
      step (index + 1) (Some planned.head) messages)
  in
  step 0 None []
;;

(* [count] turns closed one save at a time, each save naming the head before
   it, with every plan's objects written to [store]. *)
let close_turns ~store ~memo count =
  let rec close index previous messages plans =
    if index > count
    then List.rev plans, messages
    else (
      let messages = messages @ turn index in
      let plan = plan_ok ?previous memo O.Turn_closes (checkpoint messages) in
      write store plan;
      close (index + 1) (Some plan.head) messages (plan :: plans))
  in
  close 1 None [] []
;;

(* A list shows a checkpoint from its head and the objects it takes: the
   newest message is one object, an old one is found walking back through the
   head's turns and every segment, and the header gives the creation time and
   the system prompt. *)
let test_a_list_reads_back_only_as_far_as_it_finds () =
  let store = store () in
  let memo = O.create_memo () in
  let plans, closed = close_turns ~store ~memo 200 in
  let last = List.nth plans (List.length plans - 1) in
  let open_plan =
    plan_ok ~previous:last.head memo O.Turn_continues
      (checkpoint (closed @ [ user "open ask"; assistant "open answer" ]))
  in
  write store open_plan;
  let head =
    match O.head_of_string open_plan.head_bytes with
    | Ok head -> head
    | Error error -> Alcotest.fail (O.load_error_to_string error)
  in
  let reads = ref 0 in
  let counted digest =
    incr reads;
    read store digest
  in
  let said text (message : Types.message) =
    if String.equal (Types.text_of_message message) text then Some text else None
  in
  let find text =
    reads := 0;
    match O.find_last ~read_object:counted head (said text) with
    | Ok found -> found
    | Error error -> Alcotest.fail (O.load_error_to_string error)
  in
  Alcotest.(check (option string)) "the newest message" (Some "open answer") (find "open answer");
  Alcotest.(check int) "is one object" 1 !reads;
  Alcotest.(check (option string)) "the oldest message" (Some "ask 1") (find "ask 1");
  Alcotest.(check int) "reads every open message, bundle and segment once"
    (2 + 200 + (200 / O.turns_per_segment))
    !reads;
  Alcotest.(check (option string)) "a message nobody said" None (find "never said");
  Alcotest.(check (float 0.)) "the header gives the creation time" 1000.0 head.header.created_at;
  match O.system_prompt ~read_object:(read store) head with
  | Ok prompt -> Alcotest.(check (option string)) "and the system prompt" (Some "be brief") prompt
  | Error error -> Alcotest.fail (O.load_error_to_string error)
;;

(* [find] is asked every message once, from the last to the first, through
   the open messages, the head's turns and both segments: what it has been
   asked so far is what follows the message it is asked now. *)
let test_find_last_asks_from_the_last_message_to_the_first () =
  let store = store () in
  let memo = O.create_memo () in
  let plans, closed = close_turns ~store ~memo ((2 * O.turns_per_segment) + 3) in
  let last = List.nth plans (List.length plans - 1) in
  let messages = closed @ [ user "open ask"; assistant "open answer" ] in
  let open_plan = plan_ok ~previous:last.head memo O.Turn_continues (checkpoint messages) in
  write store open_plan;
  let head =
    match O.head_of_string open_plan.head_bytes with
    | Ok head -> head
    | Error error -> Alcotest.fail (O.load_error_to_string error)
  in
  Alcotest.(check bool) "the head has segments, turns and open messages" true
    (Option.is_some head.history.segment
     && head.history.turns <> []
     && head.history.open_messages <> []);
  let asked = ref [] in
  let ask (message : Types.message) : unit option =
    asked := Types.text_of_message message :: !asked;
    None
  in
  (match O.find_last ~read_object:(read store) head ask with
   | Ok None -> ()
   | Ok (Some ()) -> Alcotest.fail "nothing answered, so nothing is found"
   | Error error -> Alcotest.fail (O.load_error_to_string error));
  (* Each asked message went to the front, so the first message asked last
     leaves them in the history's own order. *)
  Alcotest.(check (list string)) "every message once, the last one first"
    (List.map Types.text_of_message messages)
    !asked
;;

(* However many turns close, a head names fewer than a segment's worth of
   them; the rest are segments, each written once, and the history loads
   back whole. *)
let test_a_head_names_fewer_turns_than_a_segment () =
  let store = store () in
  let plans, messages = close_turns ~store ~memo:(O.create_memo ()) 200 in
  List.iter
    (fun (plan : O.plan) ->
       Alcotest.(check bool) "the head names fewer turns than a segment holds" true
         (List.length plan.head.history.turns < O.turns_per_segment))
    plans;
  let last = List.nth plans (List.length plans - 1) in
  (match last.head.history.segment with
   | Some segment ->
     Alcotest.(check int) "the segments hold the turns before the head's"
       (List.length (turn 1) * (200 / O.turns_per_segment * O.turns_per_segment))
       segment.segment_messages
   | None -> Alcotest.fail "200 closed turns make segments");
  let largest = List.fold_left (fun size (plan : O.plan) -> max size (String.length plan.head_bytes)) 0 plans in
  let at_capacity = String.length (List.nth plans (O.turns_per_segment - 2)).head_bytes in
  Alcotest.(check bool)
    (Printf.sprintf "no head is larger than one with %d turns and a segment (%d, %d)"
       (O.turns_per_segment - 1) largest at_capacity)
    true
    (largest <= at_capacity + 512);
  same_messages "the history loads back through its segments" messages (load_ok store last);
  (* The head names another message count for its last segment. *)
  let miscounted =
    with_head_edited last.head_bytes (fun (name, value) ->
      if String.equal name "history"
      then (
        match value with
        | `Assoc history ->
          ( name
          , `Assoc
              (List.map
                 (fun (field, field_value) ->
                    match field, field_value with
                    | "segment", `Assoc segment ->
                      ( field
                      , `Assoc
                          (List.map
                             (fun (key, key_value) ->
                                match key, key_value with
                                | "messages", `Int count -> key, `Int (count + 2)
                                | _, (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _ | `List _) ->
                                  key, key_value)
                             segment) )
                    | _, (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _ | `List _) ->
                      field, field_value)
                 history) )
        | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
          Alcotest.fail "head.history must be an object")
      else name, value)
  in
  match load_error store miscounted with
  | Some error when load_error_kind error = `Segment_invalid -> ()
  | Some _ | None -> Alcotest.fail "a segment the head miscounts must be Segment_invalid"
;;

(* A save writes a header object only when it differs from the previous
   head's. *)
let test_a_header_object_is_written_when_it_changes () =
  let memo = O.create_memo () in
  let first = plan_ok memo O.Turn_closes (checkpoint (turn 1)) in
  let header_digests (plan : O.plan) =
    [ (plan.head.header_objects.system_prompt :> string); (plan.head.header_objects.tools :> string) ]
  in
  let written (plan : O.plan) = List.map (fun ((digest : O.digest), _) -> (digest :> string)) plan.objects in
  Alcotest.(check bool) "a first save writes both" true
    (List.for_all (fun digest -> List.mem digest (written first)) (header_digests first));
  let same = plan_ok memo ~previous:first.head O.Turn_closes (checkpoint (turn 1 @ turn 2)) in
  Alcotest.(check bool) "an unchanged header writes neither" false
    (List.exists (fun digest -> List.mem digest (written same)) (header_digests same));
  let reprompted =
    plan_ok memo ~previous:same.head O.Turn_closes
      { (checkpoint (turn 1 @ turn 2)) with system_prompt = Some "be thorough" }
  in
  Alcotest.(check bool) "a new system prompt is written" true
    (List.mem (reprompted.head.header_objects.system_prompt :> string) (written reprompted));
  Alcotest.(check bool) "the same tools are not" false
    (List.mem (reprompted.head.header_objects.tools :> string) (written reprompted))
;;

(* A change inside a segment drops that segment and everything after it:
   their messages are written again. *)
let test_an_edit_inside_a_segment_writes_it_again () =
  let store = store () in
  let memo = O.create_memo () in
  let plans, messages = close_turns ~store ~memo (O.turns_per_segment + 6) in
  let last = List.nth plans (List.length plans - 1) in
  let edited = List.mapi (fun index message -> if index = 5 then assistant "edited" else message) messages in
  let replanned = plan_ok memo ~previous:last.head O.Turn_closes (checkpoint edited) in
  Alcotest.(check bool) "no segment is kept" true (Option.is_none replanned.head.history.segment);
  Alcotest.(check int) "every message is one closed turn" 1 (List.length replanned.head.history.turns);
  write store replanned;
  same_messages "the edited history loads back" edited (load_ok store replanned)
;;

(* A segment the store lost is not kept: the save writes its messages again,
   and the head it plans loads without it. *)
let test_an_absent_segment_is_not_kept () =
  let store = store () in
  let memo = O.create_memo () in
  let plans, messages = close_turns ~store ~memo (O.turns_per_segment + 2) in
  let last = List.nth plans (List.length plans - 1) in
  let segment =
    match last.head.history.segment with
    | Some segment -> segment.segment
    | None -> Alcotest.fail "a segment's worth of turns makes a segment"
  in
  Hashtbl.remove store (segment :> string);
  let grown = messages @ turn 99 in
  let replanned = plan_ok memo ~previous:last.head ~absent:[ segment ] O.Turn_closes (checkpoint grown) in
  Alcotest.(check bool) "the lost segment is not named" false
    (List.mem (segment :> string)
       (List.map (fun (digest : O.digest) -> (digest :> string)) (O.head_objects replanned.head)));
  write store replanned;
  same_messages "the history loads back" grown (load_ok store replanned)
;;

(* A later binary's head reads as its version even when its shape is not this
   build's: another top-level field, another format. *)
let test_a_later_head_reads_as_its_version () =
  let later = Checkpoint.checkpoint_version + 1 in
  let plan = plan_ok (O.create_memo ()) O.Turn_closes (checkpoint (turn 1)) in
  let later_head =
    match Yojson.Safe.from_string plan.head_bytes with
    | `Assoc fields ->
      let fields =
        List.map
          (fun (name, value) ->
             match name with
             | "format" -> name, `String "masc.checkpoint.head.later"
             | "checkpoint" ->
               (match value with
                | `Assoc checkpoint ->
                  ( name
                  , `Assoc
                      (List.map
                         (fun (field, value) ->
                            if String.equal field "version" then field, `Int later else field, value)
                         checkpoint) )
                | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
                  Alcotest.fail "head.checkpoint is an object")
             | _ -> name, value)
          fields
      in
      Yojson.Safe.to_string (`Assoc (fields @ [ "objects_root", `String "elsewhere" ]))
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
      Alcotest.fail "a head is an object"
  in
  match O.head_of_string later_head with
  | Error error
    when error = O.Checkpoint_invalid
      (Error.Serialization (VersionMismatch
         { expected = Checkpoint.checkpoint_version; got = later })) -> ()
  | Ok _ | Error _ -> Alcotest.fail "a later head must be reported as its version"
;;

(* Objects the previous head names but the store does not hold are written
   again from the messages in hand, so the next head names only what is
   there. *)
let test_an_absent_object_is_written_again () =
  let memo = O.create_memo () in
  let store = store () in
  let first = plan_ok memo O.Turn_closes (checkpoint (turn 1)) in
  write store first;
  let messages = turn 1 @ [ user "ask 2" ] in
  let second = plan_ok memo ~previous:first.head O.Turn_continues (checkpoint messages) in
  write store second;
  let bundle = (List.hd second.head.history.turns).bundle in
  let open_message = List.hd second.head.history.open_messages in
  Alcotest.(check (list string)) "the head names its header objects, its bundle and its open message"
    [ (second.head.header_objects.system_prompt :> string)
    ; (second.head.header_objects.tools :> string)
    ; (bundle :> string)
    ; (open_message :> string)
    ]
    (List.map (fun (digest : O.digest) -> (digest :> string)) (O.head_objects second.head));
  Hashtbl.remove store (bundle :> string);
  Hashtbl.remove store (open_message :> string);
  let unchanged =
    plan_ok memo ~previous:second.head O.Turn_continues (checkpoint messages)
  in
  Alcotest.(check int) "a save that trusts the head writes nothing" 0 (object_count unchanged);
  let third =
    plan_ok memo ~previous:second.head ~absent:[ bundle; open_message ] O.Turn_continues
      (checkpoint messages)
  in
  Alcotest.(check (list string)) "the absent bundle and message are written again"
    [ (bundle :> string); (open_message :> string) ]
    (List.map (fun ((digest : O.digest), _) -> (digest :> string)) third.objects);
  Alcotest.(check bool) "the turn is kept as it was" true
    (third.head.history.turns = second.head.history.turns);
  write store third;
  same_messages "the history loads back" messages (load_ok store third)
;;

let test_a_written_memo_releases_omitted_source_fields () =
  let memo = O.create_memo () in
  let source = ref None in
  let payload_witness = Weak.create 1 in
  let message_witness = Weak.create 1 in
  let[@inline never] prepare () =
    let payload = String.make (1024 * 1024) 'p' in
    let message =
      Types.make_message ~role:Types.Tool
        [ Types.ToolResult
            { tool_use_id = "omitted-json"
            ; content = "persisted result"
            ; outcome = Llm_provider.Types.Tool_succeeded
            ; json = Some (`String payload)
            ; content_blocks = None
            }
        ]
    in
    source := Some message;
    Weak.set payload_witness 0 (Some payload);
    Weak.set message_witness 0 (Some message);
    plan_ok memo O.Turn_closes (checkpoint [ message ])
  in
  let plan = prepare () in
  let collect () = for _ = 1 to 8 do Gc.full_major () done in
  collect ();
  Alcotest.(check bool) "the caller keeps its original message" true
    (Weak.check message_witness 0);
  Alcotest.(check bool) "the caller keeps its original JSON" true
    (Weak.check payload_witness 0);
  ignore (Sys.opaque_identity !source);
  source := None;
  collect ();
  Alcotest.(check bool) "the written memo releases its original message" false
    (Weak.check message_witness 0);
  Alcotest.(check bool) "the written memo releases JSON the writer omitted" false
    (Weak.check payload_witness 0);
  ignore (Sys.opaque_identity (memo, plan))
;;

let header_fixture () =
  let context = Context.create_sync () in
  Context.set context "execution_scope" (`String "original-operation");
  let pending_input : Agent_input_request.pending =
    { run_id = "original-run"
    ; request =
        { request_id = "original-request"; participant_name = None; question = "Continue?"
        ; schema = None; timeout_s = None; created_at = 42.0 }
    }
  in
  let cp messages =
    { (checkpoint messages) with context; pending_input = Some pending_input
    ; tools = [ Types.tool_schema_of_params ~name:"read" ~description:"Read"
                  ~parameters:[] () ] }
  in
  let memo = O.create_memo () in
  let first = plan_ok memo O.Turn_closes (cp (turn 1)) in
  let plan = plan_ok memo ~previous:first.head O.Turn_continues (cp (turn 1 @ [user "next"])) in
  let objects = store () in
  write objects first;
  write objects plan;
  objects, plan
;;

let replace_header_object objects (plan : O.plan) field bytes =
  let digest = O.digest_of_bytes bytes in
  Hashtbl.replace objects (digest :> string) bytes;
  with_head_edited plan.head_bytes (function
    | "header_objects", `Assoc fields ->
      "header_objects", `Assoc (List.map (set_field field (`String (digest :> string))) fields)
    | field -> field)
  |> O.head_of_string |> Result.get_ok
;;

let test_header_validation_does_not_read_history () =
  let objects, plan = header_fixture () in
  let header_objects = plan.O.head.header_objects in
  let expected = [header_objects.system_prompt; header_objects.tools] in
  let reads = ref [] in
  let read_object digest =
    reads := digest :: !reads;
    if List.mem digest expected then read objects digest
    else Alcotest.fail "header validation read a history object"
  in
  let head = O.head_of_string plan.head_bytes |> Result.get_ok in
  (match O.validate_header ~read_object head with
   | Ok () -> ()
   | Error error -> Alcotest.fail (O.load_error_to_string error));
  Alcotest.(check bool) "actual header objects are checked in order" true
    (List.rev !reads = expected);
  (* A valid header is not proof of a complete checkpoint. *)
  let bundle = (List.hd head.history.turns).bundle in
  Hashtbl.remove objects (bundle :> string);
  (match O.validate_header ~read_object:(read objects) head with
   | Ok () -> ()
   | Error error -> Alcotest.fail (O.load_error_to_string error));
  match O.load_read_only ~read_object:(read objects) head with
  | Error (O.Object_missing missing) when missing = bundle -> ()
  | Ok _ | Error _ -> Alcotest.fail "a valid header must not hide missing history"
;;

let test_header_validation_refuses_actual_object_damage () =
  let objects, plan = header_fixture () in
  let head = plan.O.head in
  let prompt = head.header_objects.system_prompt in
  let check_same_error read_object head =
    let expected = match O.validate_header ~read_object head with
      | Error error -> error
      | Ok () -> Alcotest.fail "damaged header passed validation" in
    List.iter (fun load ->
      match load ~read_object head with
      | Error error -> Alcotest.(check bool) "same complete-loader header error" true
          (error = expected)
      | Ok _ -> Alcotest.fail "damaged header loaded")
      [O.load_read_only; O.load (O.create_memo ())];
    expected
  in
  (match check_same_error (fun _digest -> Ok None) head with
   | O.Object_missing digest when digest = prompt -> ()
   | _ -> Alcotest.fail "missing first header object must be Object_missing");
  (match check_same_error (fun _digest -> Error "read refused") head with
   | O.Object_unreadable {digest;detail="read refused"} when digest = prompt -> ()
   | _ -> Alcotest.fail "unreadable first header object must keep its error");
  let exception Reader_raised in
  Alcotest.(check bool) "a callback exception propagates" true
    (try
       ignore (O.validate_header ~read_object:(fun _digest -> raise Reader_raised) head);
       false
     with Reader_raised -> true);
  let original = Hashtbl.find objects (prompt :> string) in
  Hashtbl.replace objects (prompt :> string) (original ^ " ");
  (match check_same_error (read objects) head with
   | O.Object_digest_mismatch {expected;_} when expected = prompt -> ()
   | _ -> Alcotest.fail "changed header bytes must fail their digest");
  Hashtbl.replace objects (prompt :> string) original;
  let bytes = {|[{"name":"mixed\n\uD83D\uDE00","schema":|} in
  let malformed = replace_header_object objects plan "tools" bytes in
  (match check_same_error (read objects) malformed with
   | O.Header_object_invalid { digest; detail } when digest = malformed.header_objects.tools ->
     Alcotest.(check string) "header object JSON diagnostic" (invalid_json_detail bytes) detail
   | _ -> Alcotest.fail "a correctly addressed malformed object must fail JSON decoding");
  List.iter (fun (field, bytes) ->
    let malformed = replace_header_object objects plan field bytes in
    match check_same_error (read objects) malformed with
    | O.Checkpoint_invalid _ -> ()
    | _ -> Alcotest.fail "real header object types must pass the checkpoint codec")
    ["system_prompt", "42"; "tools", "null"; "tools", {|[{"name":"incomplete"}]|}]
;;

let test_header_validation_keeps_complete_load_order () =
  let objects, plan = header_fixture () in
  let head = replace_header_object objects plan "tools" "null" in
  let bundle = (List.hd head.history.turns).bundle in
  Hashtbl.remove objects (bundle :> string);
  (match O.validate_header ~read_object:(read objects) head with
   | Error (O.Checkpoint_invalid _) -> ()
   | Ok () | Error _ -> Alcotest.fail "header-only validation must check actual tools");
  List.iter (fun load ->
    let reads = ref [] in
    let read_object digest = reads := digest :: !reads; read objects digest in
    (match load ~read_object head with
     | Error (O.Object_missing digest) when digest = bundle -> ()
     | Ok _ | Error _ ->
       Alcotest.fail "complete load must still observe missing history before the header type error");
    Alcotest.(check bool) "header object reads precede the failed history read" true
      (List.rev !reads = [head.header_objects.system_prompt; head.header_objects.tools; bundle]))
    [O.load_read_only; O.load (O.create_memo ())]
;;

let test_changed_header_bytes_are_parsed_before_validation () =
  let objects, plan = header_fixture () in
  let read_count = ref 0 in
  let read_object digest = incr read_count; read objects digest in
  let validate bytes = Result.bind (O.head_of_string bytes) (O.validate_header ~read_object) in
  let edited field value =
    with_head_edited plan.O.head_bytes (function
      | "checkpoint", `Assoc fields ->
        "checkpoint", `Assoc (List.map (set_field field value) fields)
      | field -> field)
  in
  let later = Checkpoint.checkpoint_version + 1 in
  (match validate (edited "version" (`Int later)) with
   | Error (O.Checkpoint_invalid (Error.Serialization (VersionMismatch {got;_})))
       when got = later -> ()
   | Ok () | Error _ -> Alcotest.fail "changed header version must remain a version error");
  List.iter (fun (field, value) ->
    match validate (edited field value) with
    | Error (O.Checkpoint_invalid _) -> ()
    | Ok () | Error _ -> Alcotest.fail "malformed context or pending ownership must fail")
    ["context", `List [];
     "context", `Assoc ["scope", `Null; "scope", `Null];
     "pending_input", `Assoc ["run_id", `String ""; "request", `Assoc []]];
  (match validate (edited "messages" (`List [Checkpoint.message_to_json (user "hidden")])) with
   | Error (O.Head_invalid _) -> ()
   | Ok () | Error _ -> Alcotest.fail "the header must not construct an inline history");
  Alcotest.(check int) "invalid head bytes never read objects" 0 !read_count
;;

(* ── Closing the open turn from its objects ─────────────── *)

let digests objects = List.map (fun ((digest : O.digest), bytes) -> (digest :> string), bytes) objects

(* A head whose open turn follows [closed] closed turns, with every object
   stored, and the messages it names. *)
let open_after_closed_turns ~store closed =
  let memo = O.create_memo () in
  let plans, messages = close_turns ~store ~memo closed in
  let previous =
    match List.rev plans with
    | [] -> None
    | (last : O.plan) :: (_ : O.plan list) -> Some last.head
  in
  let messages = messages @ turn (closed + 1) @ [ user "follow-up" ] in
  let open_plan = plan_ok ?previous memo O.Turn_continues (checkpoint messages) in
  write store open_plan;
  open_plan, messages
;;

let close_ok ~read_object head =
  match O.close_open_turn ~read_object head with
  | Ok (Some closing) -> closing
  | Ok None -> Alcotest.fail "the head has an open turn"
  | Error error -> Alcotest.fail (O.load_error_to_string error)
;;

(* Closing from the objects writes what a closing save of the whole
   checkpoint writes, head bytes included, with and without new segments. *)
let test_closing_the_open_turn_writes_what_a_closing_save_writes () =
  List.iter
    (fun closed ->
       let store = store () in
       let open_plan, messages = open_after_closed_turns ~store closed in
       let closing = close_ok ~read_object:(read store) open_plan.head in
       let saved =
         plan_ok (O.create_memo ()) ~previous:open_plan.head O.Turn_closes (checkpoint messages)
       in
       let label what = Printf.sprintf "after %d closed turns: %s" closed what in
       Alcotest.(check string) (label "the head bytes") saved.head_bytes closing.closing_head_bytes;
       Alcotest.(check (list (pair string string))) (label "the objects")
         (digests saved.objects) (digests closing.closing_objects);
       Alcotest.(check string) (label "the content digest stays")
         (O.head_content_digest open_plan.head :> string)
         (O.head_content_digest closing.closing_head :> string);
       Alcotest.(check int) (label "no message is open") 0
         (List.length closing.closing_head.history.open_messages);
       List.iter (fun (digest, bytes) -> Hashtbl.replace store (digest : O.digest :> string) bytes)
         closing.closing_objects;
       let head =
         match O.head_of_string closing.closing_head_bytes with
         | Ok head -> head
         | Error error -> Alcotest.fail (O.load_error_to_string error)
       in
       (match O.load (O.create_memo ()) ~read_object:(read store) head with
        | Ok cp -> same_messages (label "the closed head loads the messages") messages cp
        | Error error -> Alcotest.fail (O.load_error_to_string error)))
    (* No closed turn; some; one short of a segment, so closing makes the
       first; one short of a second, so closing makes one naming the first. *)
    [ 0; 3; O.turns_per_segment - 1; (2 * O.turns_per_segment) - 1 ]
;;

let test_closing_reads_only_the_open_messages () =
  let store = store () in
  let open_plan, (_ : Types.message list) = open_after_closed_turns ~store (O.turns_per_segment + 5) in
  let asked = ref [] in
  let read_object digest =
    asked := (digest : O.digest :> string) :: !asked;
    read store digest
  in
  let (_ : O.closing) = close_ok ~read_object open_plan.head in
  Alcotest.(check (list string)) "each open message once, in order, and nothing else"
    (List.map (fun (digest : O.digest) -> (digest :> string)) open_plan.head.history.open_messages)
    (List.rev !asked)
;;

let test_closing_refuses_an_open_message_it_cannot_prove () =
  let store = store () in
  let open_plan, (_ : Types.message list) = open_after_closed_turns ~store 2 in
  let first_open = List.hd open_plan.head.history.open_messages in
  let key = (first_open : O.digest :> string) in
  let stored = Hashtbl.find store key in
  let refused label expected =
    match O.close_open_turn ~read_object:(read store) open_plan.head with
    | Error error -> Alcotest.(check bool) label true (load_error_kind error = expected)
    | Ok (Some _ | None) -> Alcotest.fail label
  in
  Hashtbl.remove store key;
  refused "a missing open message" `Object_missing;
  Hashtbl.replace store key (stored ^ " ");
  refused "an open message whose bytes are not its digest's" `Object_digest_mismatch;
  let closed = plan_ok (O.create_memo ()) O.Turn_closes (checkpoint (turn 1)) in
  (match O.close_open_turn ~read_object:(fun _ -> Alcotest.fail "nothing to read") closed.head with
   | Ok None -> ()
   | Ok (Some _) | Error _ -> Alcotest.fail "a head with no open message has nothing to close")
;;

(* ── Saving onto the stored head ───────────────────────── *)

let head_of (plan : O.plan) =
  match O.head_of_string plan.head_bytes with
  | Ok head -> head
  | Error error -> Alcotest.fail (O.load_error_to_string error)
;;

(* A head with [closed] turns closed one save at a time and [open_messages]
   after them, every object written to [store]. *)
let stored_head ~store ~closed ~open_messages =
  let plans, messages = close_turns ~store ~memo:(O.create_memo ()) closed in
  let previous =
    match List.rev plans with
    | [] -> None
    | (last : O.plan) :: (_ : O.plan list) -> Some last.head
  in
  let plan =
    plan_ok ?previous (O.create_memo ()) O.Turn_continues (checkpoint (messages @ open_messages))
  in
  write store plan;
  head_of plan
;;

let load_proven_ok store head =
  match O.load_proven ~read_object:(read store) head with
  | Ok loaded -> loaded
  | Error error -> Alcotest.fail (O.load_error_to_string error)
;;

let boundary_name = function
  | O.Turn_continues -> "continues"
  | O.Turn_closes -> "closes"
  | O.Turn_closes_before { open_from } -> Printf.sprintf "closes before %d" open_from
;;

(* [plan_onto] plans what a save with a fresh memo plans over the same
   head: the same content, head bytes and objects, and a head that loads
   back the messages. Its objects are then in [store]. *)
let check_onto_is_a_save ~label ~store ~onto proof boundary (cp : Checkpoint.t) =
  let label what = Printf.sprintf "%s, turn %s: %s" label (boundary_name boundary) what in
  match O.plan_onto ~read_object:(read store) ~onto proof boundary cp with
  | Error error -> Alcotest.fail (label (O.onto_error_to_string error))
  | Ok (planned : O.plan) ->
    let saved = plan_ok ~previous:onto (O.create_memo ()) boundary cp in
    Alcotest.(check string) (label "the content digest") (saved.content :> string)
      (planned.content :> string);
    Alcotest.(check string) (label "the head bytes") saved.head_bytes planned.head_bytes;
    Alcotest.(check (list (pair string string))) (label "the objects") (digests saved.objects)
      (digests planned.objects);
    write store planned;
    same_messages (label "the head loads back the messages") cp.messages (load_ok store planned);
    Alcotest.(check bool) (label "the plan's proof keeps the given proof's encoding") true
      (O.proof_encoding planned.written = O.proof_encoding proof);
    (match O.confirm_proof planned.written cp with
     | Ok (full, Some (_ : O.proof)) ->
       Alcotest.(check string) (label "the plan's proof confirms its content") (planned.content :> string)
         (full :> string)
     | Ok ((_ : O.digest), None) -> Alcotest.fail (label "the plan's proof was not confirmed")
     | Error error -> Alcotest.fail (label (Error.to_string error)));
    planned
;;

let check_onto_refused ~label ~store ~onto proof boundary cp expected =
  match O.plan_onto ~read_object:(read store) ~onto proof boundary cp with
  | Error (O.Onto_refused refusal) -> Alcotest.(check bool) label true (expected refusal)
  | Error ((O.Onto_unencodable _ | O.Onto_unreadable _) as error) ->
    Alcotest.fail (label ^ ": " ^ O.onto_error_to_string error)
  | Ok (_ : O.plan) -> Alcotest.fail (label ^ ": planned")
;;

let rec first_n n = function
  | [] -> []
  | message :: rest -> if n = 0 then [] else message :: first_n (n - 1) rest
;;

let replace_at index replacement messages =
  List.mapi (fun at message -> if at = index then replacement else message) messages
;;

let rewrites_closed_turns ~diverges_at = function
  | O.Onto_rewrites_closed_turns refused -> refused.diverges_at = diverges_at
  | O.Onto_not_proven | O.Onto_not_at_base | O.Onto_objects_absent -> false
;;

(* Over heads with no closed turn, some, a segment's worth less one, a
   segment, and a segment and more, each with no, one or three open
   messages: appending, saving nothing new, cutting and changing the open
   turn and changing the last closed turn the head names itself plan what a
   save plans, and so does the next save onto the head written, from the
   plan's proof. A change below that turn is refused. *)
let test_onto_plans_what_a_save_plans () =
  List.iter
    (fun (closed, open_count) ->
       let store = store () in
       let open_messages = List.init open_count (fun index -> user (Printf.sprintf "open %d" index)) in
       let onto = stored_head ~store ~closed ~open_messages in
       let loaded, proof = load_proven_ok store onto in
       let messages = loaded.messages in
       let closed_end = 2 * closed in
       let label what = Printf.sprintf "%d closed, %d open: %s" closed open_count what in
       let changes =
         [ "append", Some (messages @ [ user "new ask"; assistant "new answer" ])
         ; "nothing new", Some messages
         ]
         @ (if open_count > 0
            then [ "cut the open turn", Some (first_n (closed_end + open_count - 1) messages @ [ assistant "redo" ]) ]
            else [])
         @ (if open_count > 1
            then [ "change an open message", Some (replace_at (closed_end + 1) (user "changed") messages) ]
            else [])
         @ (if closed > 0
            then
              [ ( "change the last closed turn"
                , if List.is_empty onto.history.turns
                  then None
                  else Some (replace_at (closed_end - 1) (assistant "changed answer") messages) )
              ]
            else [])
       in
       List.iter
         (fun (what, changed) ->
            match changed with
            | None ->
              (* The last closed turn is in a segment, so the head names no
                 turn of its own to write again. *)
              let changed = replace_at (closed_end - 1) (assistant "changed answer") messages in
              check_onto_refused ~label:(label what) ~store ~onto proof O.Turn_continues
                (checkpoint changed) (rewrites_closed_turns ~diverges_at:(closed_end - 1))
            | Some changed ->
              List.iter
                (fun boundary ->
                   let label = label what in
                   let planned =
                     check_onto_is_a_save ~label ~store ~onto proof boundary (checkpoint changed)
                   in
                   let more = changed @ [ user "after" ] in
                   ignore
                     (check_onto_is_a_save ~label:(label ^ ", then onto it") ~store
                        ~onto:planned.head planned.written O.Turn_closes (checkpoint more)
                      : O.plan))
                (* A turn that rolled over leaves its last message open; a
                   position the kept turns already closed closes nothing
                   new. *)
                [ O.Turn_continues
                ; O.Turn_closes
                ; O.Turn_closes_before { open_from = List.length changed - 1 }
                ; O.Turn_closes_before { open_from = 0 }
                ])
         changes;
       if closed > 1
       then
         check_onto_refused ~label:(label "change the first message") ~store ~onto proof
           O.Turn_continues
           (checkpoint (replace_at 0 (user "changed ask") messages))
           (rewrites_closed_turns ~diverges_at:0))
    (List.concat_map
       (fun closed -> List.map (fun open_count -> closed, open_count) [ 0; 1; 3 ])
       [ 0; 1; 3; O.turns_per_segment - 1; O.turns_per_segment; (2 * O.turns_per_segment) - 1 ])
;;

let closed_message_count (plan : O.plan) =
  O.message_count plan.head.history - List.length plan.head.history.open_messages
;;

let turn_sizes (plan : O.plan) =
  List.map (fun (closed : O.turn) -> closed.messages) plan.head.history.turns
;;

(* RFC turn-rolls-over-when-one-turn-overflows-the-window, D3: a turn that
   rolled over closes its messages up to its last round, and that round stays
   open. The turn that continues the work closes it with its own messages.
   The content is the same however the messages are split. *)
let test_a_turn_closes_before_its_last_round () =
  let store = store () in
  let memo = O.create_memo () in
  let first = plan_ok memo O.Turn_closes (checkpoint (turn 1)) in
  write store first;
  let last_round = [ assistant "call 2"; user "result 2" ] in
  let rolled = turn 1 @ [ user "ask 2"; assistant "call 1"; user "result 1" ] @ last_round in
  let open_from = List.length rolled - List.length last_round in
  let plan =
    plan_ok ~previous:first.head memo (O.Turn_closes_before { open_from }) (checkpoint rolled)
  in
  write store plan;
  Alcotest.(check int) "the messages before the last round are closed" open_from
    (closed_message_count plan);
  Alcotest.(check int) "the last round stays open" (List.length last_round)
    (List.length plan.head.history.open_messages);
  Alcotest.(check (list int)) "the first turn is kept and the rolled turn closes up to its round"
    [ 2; open_from - 2 ] (turn_sizes plan);
  same_messages "the head loads back every message" rolled (load_ok store plan);
  let whole = plan_ok (O.create_memo ()) O.Turn_closes (checkpoint rolled) in
  Alcotest.(check string) "the content is that of the same messages closed whole"
    (whole.content :> string) (plan.content :> string);
  let planned_over_first boundary =
    plan_ok ~previous:first.head (O.create_memo ()) boundary (checkpoint rolled)
  in
  Alcotest.(check string) "a position past the last message closes them all"
    (planned_over_first O.Turn_closes).head_bytes
    (planned_over_first (O.Turn_closes_before { open_from = List.length rolled + 1 })).head_bytes;
  Alcotest.(check string) "a position inside a kept turn leaves the messages after it open"
    (planned_over_first O.Turn_continues).head_bytes
    (planned_over_first (O.Turn_closes_before { open_from = 1 })).head_bytes;
  let continued = rolled @ [ assistant "done" ] in
  let next = plan_ok ~previous:plan.head memo O.Turn_closes (checkpoint continued) in
  write store next;
  Alcotest.(check int) "the next closing save leaves nothing open" 0
    (List.length next.head.history.open_messages);
  Alcotest.(check (list int)) "and closes the last round with its own messages"
    [ 2; open_from - 2; List.length last_round + 1 ] (turn_sizes next);
  same_messages "the continued head loads back every message" continued (load_ok store next)
;;

let test_onto_refuses_what_its_proof_does_not_name () =
  let store = store () in
  let onto = stored_head ~store ~closed:2 ~open_messages:[ user "open" ] in
  let loaded, proof = load_proven_ok store onto in
  let more = checkpoint (loaded.messages @ [ assistant "more" ]) in
  let other = plan_ok ~previous:onto (O.create_memo ()) O.Turn_continues more in
  write store other;
  check_onto_refused ~label:"a head another save wrote since" ~store ~onto:other.head proof
    O.Turn_continues more (function
    | O.Onto_not_proven -> true
    | O.Onto_not_at_base | O.Onto_objects_absent | O.Onto_rewrites_closed_turns _ -> false);
  (match
     O.plan_onto ~read_object:(read store) ~onto ~absent:[ List.hd onto.history.open_messages ]
       proof O.Turn_continues more
   with
   | Error (O.Onto_refused O.Onto_objects_absent) -> ()
   | Error _ | Ok _ -> Alcotest.fail "a head missing an object is refused");
  (* The same values in other records are not the proven messages. *)
  let copies = checkpoint (turn 1 @ turn 2 @ [ user "open"; assistant "more" ]) in
  check_onto_refused ~label:"equal messages that are not the loaded ones" ~store ~onto proof
    O.Turn_continues copies (rewrites_closed_turns ~diverges_at:0)
;;

(* A continuing turn reads nothing, a closing turn reads only the open
   messages it bundles, and a change in the last closed turn reads only that
   turn's bundle. *)
let test_onto_reads_only_the_open_turn_or_the_last_bundle () =
  let store = store () in
  let onto = stored_head ~store ~closed:3 ~open_messages:[ user "a"; user "b"; user "c" ] in
  let loaded, proof = load_proven_ok store onto in
  let asked = ref [] in
  let read_object digest =
    asked := (digest : O.digest :> string) :: !asked;
    read store digest
  in
  let reads boundary messages =
    asked := [];
    (match O.plan_onto ~read_object ~onto proof boundary (checkpoint messages) with
     | Ok (_ : O.plan) -> ()
     | Error error -> Alcotest.fail (O.onto_error_to_string error));
    List.rev !asked
  in
  let digest_strings = List.map (fun (digest : O.digest) -> (digest :> string)) in
  let appended = loaded.messages @ [ assistant "new" ] in
  Alcotest.(check (list string)) "a continuing turn reads nothing" []
    (reads O.Turn_continues appended);
  Alcotest.(check (list string)) "a closing turn reads its open messages, in order"
    (digest_strings onto.history.open_messages)
    (reads O.Turn_closes appended);
  let last_bundle = (List.nth onto.history.turns 2).bundle in
  Alcotest.(check (list string)) "a change in the last closed turn reads its bundle"
    (digest_strings [ last_bundle ])
    (reads O.Turn_continues (replace_at 5 (assistant "changed") loaded.messages))
;;

let digest_ok label (cp : Checkpoint.t) =
  match O.content_digest (O.create_memo ()) cp with
  | Ok digest -> (digest :> string)
  | Error error -> Alcotest.fail (label ^ ": " ^ Error.to_string error)
;;

let digest_onto_ok label proof (cp : Checkpoint.t) =
  match O.content_digest_onto proof cp with
  | Ok digest -> (digest :> string)
  | Error error -> Alcotest.fail (label ^ ": " ^ O.digest_onto_error_to_string error)
;;

let confirm_ok label proof (cp : Checkpoint.t) =
  match O.confirm_proof proof cp with
  | Ok (full, Some confirmed) -> (full :> string), confirmed
  | Ok ((_ : O.digest), None) -> Alcotest.fail (label ^ ": not confirmed")
  | Error error -> Alcotest.fail (label ^ ": " ^ Error.to_string error)
;;

(* Over the same heads as the saves onto them: a load's proof is over stored
   bytes, so a digest onto it waits for its confirmation, which these heads,
   written by this build, pass. Then a checkpoint that begins with every
   message a load or a plan proves has, from that proof, the content digest a
   fresh memo gives it. *)
let test_digest_onto_is_the_content_digest () =
  List.iter
    (fun (closed, open_count) ->
       let store = store () in
       let open_messages = List.init open_count (fun index -> user (Printf.sprintf "open %d" index)) in
       let onto = stored_head ~store ~closed ~open_messages in
       let loaded, stored = load_proven_ok store onto in
       let label what = Printf.sprintf "%d closed, %d open: %s" closed open_count what in
       (match O.content_digest_onto stored (checkpoint loaded.messages) with
        | Error O.Digest_proof_not_confirmed -> ()
        | Ok (_ : O.digest) | Error (O.Digest_prefix_not_proven | O.Digest_unencodable _) ->
          Alcotest.fail (label "an unconfirmed load proof digested"));
       let full, proof = confirm_ok (label "confirming") stored (checkpoint loaded.messages) in
       Alcotest.(check string) (label "the confirmation's digest") (digest_ok (label "fresh") (checkpoint loaded.messages)) full;
       List.iter
         (fun (what, messages) ->
            let cp = checkpoint messages in
            Alcotest.(check string) (label what) (digest_ok (label what) cp)
              (digest_onto_ok (label what) proof cp))
         [ "the loaded messages", loaded.messages
         ; "two more", loaded.messages @ [ user "new ask"; assistant "new answer" ]
         ];
       let saved = checkpoint (loaded.messages @ [ user "saved ask" ]) in
       let plan = plan_ok ~previous:onto (O.create_memo ()) O.Turn_closes saved in
       Alcotest.(check string) (label "the plan's own proof") (plan.content :> string)
         (digest_onto_ok (label "the plan's own proof") plan.written saved);
       let next = checkpoint (saved.messages @ [ assistant "saved answer" ]) in
       Alcotest.(check string) (label "after the plan") (digest_ok (label "after the plan") next)
         (digest_onto_ok (label "after the plan") plan.written next))
    [ 0, 0
    ; 0, 2
    ; 2, 0
    ; 2, 3
    ; O.turns_per_segment - 1, 1
    ; O.turns_per_segment, 0
    ; O.turns_per_segment + 2, 3
    ]
;;

(* A checkpoint shorter than the proof, or holding another value at a proven
   position, even one with the same text, has no digest from that proof. *)
let test_digest_onto_refuses_what_its_proof_does_not_hold () =
  let store = store () in
  let onto = stored_head ~store ~closed:2 ~open_messages:[ user "open" ] in
  let loaded, proof = load_proven_ok store onto in
  let refused label messages =
    match O.content_digest_onto proof (checkpoint messages) with
    | Error O.Digest_prefix_not_proven -> ()
    | Error O.Digest_proof_not_confirmed -> Alcotest.fail (label ^ ": refused as unconfirmed")
    | Error (O.Digest_unencodable error) -> Alcotest.fail (label ^ ": " ^ Error.to_string error)
    | Ok (_ : O.digest) -> Alcotest.fail (label ^ ": digested")
  in
  refused "one message short" (first_n (List.length loaded.messages - 1) loaded.messages);
  refused "another value with the same text at a proven position"
    (replace_at 1 (assistant "answer 0") loaded.messages)
;;

(* The proven messages are not encoded: a digest onto a loaded proof of a
   large history and one new message allocates a small part of the history,
   where a fresh memo encodes all of it. *)
let most_bytes_a_digest_onto_a_proof_may_allocate_per_document_byte = 0.25

let test_digest_onto_encodes_only_the_new_messages () =
  let store = store () in
  let history =
    List.init 200 (fun index ->
      if index mod 2 = 0
      then user (Printf.sprintf "%d %s" index (String.make 20_000 'q'))
      else assistant (Printf.sprintf "%d %s" index (String.make 20_000 'a')))
  in
  let plan = plan_ok (O.create_memo ()) O.Turn_closes (checkpoint history) in
  write store plan;
  let loaded, stored = load_proven_ok store (head_of plan) in
  let proof = O.with_encoding_of ~confirmed:plan.written stored in
  let next = checkpoint (loaded.messages @ [ user "one more" ]) in
  let document_bytes = float_of_int (String.length (Checkpoint.to_string next)) in
  let before = Gc.allocated_bytes () in
  let onto = digest_onto_ok "onto the proof" proof next in
  let allocated = Gc.allocated_bytes () -. before in
  Alcotest.(check string) "the same digest as a fresh memo" (digest_ok "fresh memo" next) onto;
  Alcotest.(check bool)
    (Printf.sprintf "allocated %.3f bytes per document byte" (allocated /. document_bytes))
    true
    (allocated /. document_bytes < most_bytes_a_digest_onto_a_proof_may_allocate_per_document_byte)
;;

let head_with_respaced_message () =
  let store = store () in
  let plan = plan_ok (O.create_memo ()) O.Turn_continues (checkpoint (turn 0 @ turn 1)) in
  write store plan;
  let first = List.hd plan.head.history.open_messages in
  let bytes = Hashtbl.find store (first :> string) in
  let respaced = Yojson.Safe.pretty_to_string (Yojson.Safe.from_string bytes) in
  Alcotest.(check bool) "the respaced bytes differ" false (String.equal bytes respaced);
  let respaced_digest = (O.digest_of_bytes respaced :> string) in
  Hashtbl.replace store respaced_digest respaced;
  let rename = function
    | `String digest when String.equal digest (first :> string) -> `String respaced_digest
    | other -> other
  in
  let head_bytes =
    match Yojson.Safe.from_string plan.head_bytes with
    | `Assoc fields ->
      Yojson.Safe.to_string
        (`Assoc
           (List.map
              (fun (key, value) ->
                 match key, value with
                 | "history", `Assoc history ->
                   ( key
                   , `Assoc
                       (List.map
                          (fun (name, field) ->
                             match name, field with
                             | "open", `List digests -> name, `List (List.map rename digests)
                             | _, _ -> name, field)
                          history) )
                 | _, _ -> key, value)
              fields))
    | _ -> Alcotest.fail "the head is not an object"
  in
  let head =
    match O.head_of_string head_bytes with
    | Ok head -> head
    | Error error -> Alcotest.fail (O.load_error_to_string error)
  in
  store, plan, head
;;

(* The stored bytes match their digest and decode, but give another chain
   than encoding the same messages with this build. *)
let test_a_proof_over_other_bytes_is_not_confirmed () =
  let store, plan, head = head_with_respaced_message () in
  let loaded, stored = load_proven_ok store head in
  same_messages "the respaced head loads the same messages" (turn 0 @ turn 1) loaded;
  let cp = checkpoint loaded.messages in
  Alcotest.(check bool) "the stored content digest is not a fresh encoding's" false
    (String.equal (O.head_content_digest head :> string) (digest_ok "fresh" cp));
  (match O.content_digest_onto stored cp with
   | Error O.Digest_proof_not_confirmed -> ()
   | Ok (_ : O.digest) | Error (O.Digest_prefix_not_proven | O.Digest_unencodable _) ->
     Alcotest.fail "a digest onto the unconfirmed proof");
  (match O.confirm_proof stored cp with
   | Ok (full, None) ->
     Alcotest.(check string) "the confirmation gives the fresh digest" (digest_ok "fresh" cp) (full :> string)
   | Ok ((_ : O.digest), Some (_ : O.proof)) -> Alcotest.fail "a proof over other bytes was confirmed"
   | Error error -> Alcotest.fail (Error.to_string error));
  Alcotest.(check bool) "another head's confirmed proof does not confirm it" true
    (O.proof_encoding (O.with_encoding_of ~confirmed:plan.written stored) = O.Stored_bytes)
;;

let test_a_save_reusing_loaded_bytes_needs_confirmation () =
  let store, _, head = head_with_respaced_message () in
  let memo = O.create_memo () in
  let loaded =
    match O.load memo ~read_object:(read store) head with
    | Ok checkpoint -> checkpoint
    | Error error -> Alcotest.fail (O.load_error_to_string error)
  in
  let next = checkpoint (loaded.messages @ [ assistant "appended" ]) in
  let saved = plan_ok memo ~previous:head O.Turn_continues next in
  let fresh = digest_ok "fresh encoding" next in
  Alcotest.(check string) "the plan names its written head" (O.head_content_digest saved.head :> string)
    (saved.content :> string);
  Alcotest.(check bool) "the saved chain still includes the respaced bytes" false
    (String.equal fresh (saved.content :> string));
  (match O.content_digest_onto saved.written next with
   | Error O.Digest_proof_not_confirmed -> ()
   | Error error -> Alcotest.fail (O.digest_onto_error_to_string error)
   | Ok (_ : O.digest) -> Alcotest.fail "a save reused the stored chain as a fresh encoding");
  (match O.confirm_proof saved.written next with
   | Ok (full, None) ->
     Alcotest.(check string) "confirmation returns the fresh digest" fresh (full :> string)
   | Ok ((_ : O.digest), Some (_ : O.proof)) -> Alcotest.fail "a save confirmed the stored chain"
   | Error error -> Alcotest.fail (Error.to_string error));
  let replacement = checkpoint [ user "replaced the loaded prefix" ] in
  let rewritten = plan_ok memo O.Turn_continues replacement in
  Alcotest.(check string) "the same memo can prove newly encoded messages"
    (digest_ok "replacement" replacement) (digest_onto_ok "newly encoded" rewritten.written replacement)
;;

let test_a_written_encoding_can_change_after_decode () =
  let metadata literal =
    { (user "metadata") with metadata = [ "number", `Intlit literal ] }
  in
  let tool_input literal =
    { (assistant "tool") with content =
        [ Types.ToolUse { id = "tool"; name = "number"; input = `Assoc [ "n", `Intlit literal ] } ] }
  in
  let check_written store label source (plan : O.plan) =
    write store plan;
    let loaded, stored = load_proven_ok store (head_of plan) in
    let written, confirmed = confirm_ok label plan.written source in
    let fresh = digest_ok label loaded in
    Alcotest.(check bool) (label ^ ": decoding changes the value digest") false (String.equal written fresh);
    let inherited = O.with_encoding_of ~confirmed stored in
    (match O.content_digest_onto inherited loaded with
     | Error O.Digest_proof_not_confirmed -> ()
     | Error error -> Alcotest.fail (O.digest_onto_error_to_string error)
     | Ok (_ : O.digest) -> Alcotest.fail (label ^ ": inherited the producer digest"));
    match O.confirm_proof inherited loaded with
    | Ok (content, None) -> Alcotest.(check string) (label ^ ": fresh digest") fresh (content :> string)
    | Ok ((_ : O.digest), Some (_ : O.proof)) -> Alcotest.fail (label ^ ": confirmed after decode")
    | Error error -> Alcotest.fail (Error.to_string error)
  in
  List.iter
    (fun (label, message) ->
       let store = store () in
       let source = checkpoint [ message ] in
       check_written store (label ^ " in a full save") source
         (plan_ok (O.create_memo ()) O.Turn_continues source);
       let prefix = plan_ok (O.create_memo ()) O.Turn_continues (checkpoint (turn 0)) in
       write store prefix;
       let loaded, stored = load_proven_ok store (head_of prefix) in
       let _, verified = confirm_ok label stored loaded in
       let appended = checkpoint (loaded.messages @ [ message ]) in
       List.iter
         (fun (stage, proof) ->
            match O.plan_onto ~read_object:(read store) ~onto:prefix.head proof O.Turn_continues appended with
            | Error error -> Alcotest.fail (O.onto_error_to_string error)
            | Ok plan -> check_written store (label ^ stage) appended plan)
         [ " appended to a confirmed prefix", verified; " confirmed after the append", stored ])
    [ "negative integer zero", metadata "-0"; "integer with whitespace", tool_input " 1" ]
;;

let test_a_confirmed_read_proves_a_reload () =
  let store = store () in
  let source = { (user "integer") with metadata = [ "n", `Intlit "1" ] } in
  let saved = plan_ok (O.create_memo ()) O.Turn_continues (checkpoint [ source ]) in
  write store saved;
  let head = head_of saved in
  let witness = Weak.create 1 in
  let[@inline never] confirm_read () =
    let loaded, proof = load_proven_ok store head in
    Weak.set witness 0 (Some (List.hd loaded.messages));
    snd (confirm_ok "first read" proof loaded)
  in
  let confirmed = confirm_read () in
  for _ = 1 to 8 do Gc.full_major () done;
  Alcotest.(check bool) "the first read's message was released" false (Weak.check witness 0);
  let loaded, proof = load_proven_ok store head in
  (match O.content_digest_onto confirmed loaded with
   | Error O.Digest_prefix_not_proven -> ()
   | Error error -> Alcotest.fail (O.digest_onto_error_to_string error)
   | Ok (_ : O.digest) -> Alcotest.fail "a dead message proved another read by identity");
  let reread = O.with_encoding_of ~confirmed proof in
  Alcotest.(check string) "the verified bytes still round-trip for the new read"
    (digest_ok "fresh" loaded) (digest_onto_ok "read again" reread loaded)
;;

let test_a_proof_keeps_no_message_alive () =
  let store = store () in
  let onto = stored_head ~store ~closed:1 ~open_messages:[ user (String.make 4096 'h') ] in
  let witness = Weak.create 1 in
  let[@inline never] prove () =
    let loaded, proof = load_proven_ok store onto in
    Weak.set witness 0 (Some (List.nth loaded.messages 2));
    proof
  in
  let proof = prove () in
  for _ = 1 to 8 do
    Gc.full_major ()
  done;
  Alcotest.(check bool) "the proof keeps none of its messages" false (Weak.check witness 0);
  Alcotest.(check int) "it still counts them" 3 (O.proof_message_count proof);
  ignore (Sys.opaque_identity proof)
;;

(* ── Reading the tail ── *)

(* Closed turns of two messages past two segments, then an open turn, with
   the plan after every closed turn. *)
let tail_closed_turns = (2 * O.turns_per_segment) + 5

let tail_fixture () =
  let store = store () in
  let memo = O.create_memo () in
  let plans, closed = close_turns ~store ~memo tail_closed_turns in
  let last = List.nth plans (List.length plans - 1) in
  let messages = closed @ [ user "open ask"; assistant "open answer" ] in
  let open_plan = plan_ok ~previous:last.head memo O.Turn_continues (checkpoint messages) in
  write store open_plan;
  store, Array.of_list plans, messages, open_plan
;;

(* The chain through the first [turns] closed turns, read from the head the
   save after the last of them wrote. *)
let chain_after (plans : O.plan array) turns =
  if turns = 0
  then (O.chain_start :> string)
  else (
    let history = plans.(turns - 1).head.history in
    match List.rev history.turns, history.segment with
    | (turn : O.turn) :: (_ : O.turn list), (Some _ | None) -> (turn.chain :> string)
    | [], Some segment -> (segment.segment_chain :> string)
    | [], None -> (O.chain_start :> string))
;;

let rec drop count = function
  | [] -> []
  | (_ : Types.message) :: rest as messages -> if count <= 0 then messages else drop (count - 1) rest
;;

let head_of_bytes bytes =
  match O.head_of_string bytes with
  | Ok head -> head
  | Error error -> Alcotest.fail (O.load_error_to_string error)
;;

let tail_proven_ok ~read_object ~from head =
  match O.load_tail ~read_object ~from head with
  | Ok tail -> tail
  | Error error -> Alcotest.fail (O.load_error_to_string error)
;;

let tail_ok ~read_object ~from head =
  let tail, proof = tail_proven_ok ~read_object ~from head in
  tail, O.proof_base proof
;;

let tail_error ~read_object ~from head =
  match O.load_tail ~read_object ~from head with
  | Ok (_ : Checkpoint.t * O.proof) -> Alcotest.fail "the tail loaded"
  | Error error -> load_error_kind error
;;

(* A tail is the end of the whole load: it starts at the latest turn boundary
   at or before the position asked, with the chain through the messages
   before it, wherever that boundary falls -- before the first message, in a
   segment's first or last turn, in the head's turns, at the open turn. *)
let test_a_tail_is_the_end_of_what_a_load_reads () =
  let store, plans, messages, plan = tail_fixture () in
  let head = head_of plan in
  let closed = 2 * tail_closed_turns in
  let segment = 2 * O.turns_per_segment in
  let expected_base from =
    if from <= 0 then 0 else if from >= closed then closed else from - (from mod 2)
  in
  List.iter
    (fun from ->
       let label = Printf.sprintf "from %d" from in
       let tail, (base : O.tail_base) = tail_ok ~read_object:(read store) ~from head in
       let expected = expected_base from in
       Alcotest.(check int) (label ^ ": the base is the latest turn boundary at or before it")
         expected base.base_messages;
       Alcotest.(check string) (label ^ ": the base chain runs through the messages before it")
         (chain_after plans (expected / 2))
         (base.base_chain :> string);
       same_messages (label ^ ": the messages are the load's from the base")
         (drop expected messages) tail;
       Alcotest.(check (option string)) (label ^ ": the header is the checkpoint's")
         (Some "be brief") tail.system_prompt)
    [ -3; 0; 1; 2; 3; segment - 1; segment; segment + 1; segment + 2; (2 * segment) - 1
    ; 2 * segment; (2 * segment) + 1; closed - 2; closed - 1; closed; closed + 1; 10_000 ]
;;

(* A tail reads the header objects, every segment for its turns' counts,
   the bundles it returns and the open messages: each object once. *)
let test_a_tail_reads_only_what_it_returns () =
  let store, _plans, _messages, plan = tail_fixture () in
  let head = head_of plan in
  let closed = 2 * tail_closed_turns in
  let head_turns = tail_closed_turns - (2 * O.turns_per_segment) in
  let reads = ref 0 in
  let counted digest =
    incr reads;
    read store digest
  in
  let reads_from from =
    reads := 0;
    let (_ : Checkpoint.t * O.tail_base) = tail_ok ~read_object:counted ~from head in
    !reads
  in
  let header_open_and_segments = 2 + 2 + 2 in
  Alcotest.(check int) "only the open turn" header_open_and_segments (reads_from closed);
  Alcotest.(check int) "the last closed turn" (header_open_and_segments + 1) (reads_from (closed - 2));
  Alcotest.(check int) "every turn the head names"
    (header_open_and_segments + head_turns)
    (reads_from (closed - (2 * head_turns)));
  Alcotest.(check int) "the last segment's last turn"
    (header_open_and_segments + 1 + head_turns)
    (reads_from (closed - (2 * head_turns) - 2));
  Alcotest.(check int) "the last segment's first turn"
    (header_open_and_segments + O.turns_per_segment + head_turns)
    (reads_from (2 * O.turns_per_segment))
;;

(* Closed turns of the given sizes, one save each, then [open_messages]: the
   plans, the messages, and the head. *)
let sized_fixture sizes ~open_messages =
  let store = store () in
  let memo = O.create_memo () in
  let say turn index =
    let text = Printf.sprintf "turn %d message %d" turn index in
    if index mod 2 = 0 then user text else assistant text
  in
  let rec close turn previous messages plans = function
    | [] -> List.rev plans, messages, previous
    | size :: sizes ->
      let messages = messages @ List.init size (say turn) in
      let plan = plan_ok ?previous memo O.Turn_closes (checkpoint messages) in
      write store plan;
      close (turn + 1) (Some plan.head) messages (plan :: plans) sizes
  in
  let plans, closed, last = close 1 None [] [] sizes in
  let head =
    match open_messages, last with
    | [], Some head -> head
    | [], None | (_ : Types.message) :: (_ : Types.message list), (Some _ | None) ->
      let plan =
        plan_ok ?previous:last memo O.Turn_continues (checkpoint (closed @ open_messages))
      in
      write store plan;
      head_of plan
  in
  store, Array.of_list plans, head
;;

(* For every position, the tail is the whole load's messages from the latest
   turn boundary at or before it, with the chain through the messages before
   that boundary, whatever the turn sizes and whether the head has segments,
   turns of its own, or open messages. *)
let test_a_tail_matches_the_whole_load_for_any_turn_sizes () =
  let cycle = [| 1; 3; 2; 4 |] in
  let sized count = List.init count (fun index -> cycle.(index mod Array.length cycle)) in
  let opened = [ user "open ask"; assistant "open answer" ] in
  List.iter
    (fun (name, sizes, open_messages) ->
       let store, plans, head = sized_fixture sizes ~open_messages in
       let whole =
         match O.load_read_only ~read_object:(read store) head with
         | Ok cp -> cp.messages
         | Error error -> Alcotest.fail (O.load_error_to_string error)
       in
       let boundaries = List.rev (List.fold_left (fun ends size -> (List.hd ends + size) :: ends) [ 0 ] sizes) in
       let closed = List.nth boundaries (List.length sizes) in
       for from = -1 to closed + 1 do
         let label = Printf.sprintf "%s, from %d" name from in
         let turns =
           List.fold_left
             (fun found (index, boundary) -> if boundary <= from then index else found)
             0
             (List.mapi (fun index boundary -> index, boundary) boundaries)
         in
         let expected = List.nth boundaries turns in
         let tail, (base : O.tail_base) = tail_ok ~read_object:(read store) ~from head in
         Alcotest.(check int) (label ^ ": base") expected base.base_messages;
         Alcotest.(check string) (label ^ ": base chain") (chain_after plans turns)
           (base.base_chain :> string);
         same_messages (label ^ ": messages") (drop expected whole) tail
       done)
    [ "two segments, turns and open messages", sized ((2 * O.turns_per_segment) + 7), opened
    ; "turns only", sized 7, []
    ; "one segment and nothing else", sized O.turns_per_segment, []
    ]
;;

(* [head_bytes] with the chain of its closed turn at [index] replaced. *)
let with_turn_chain head_bytes ~index chain =
  let edit_turn position turn =
    if position <> index
    then turn
    else (
      match turn with
      | `Assoc fields -> `Assoc (List.map (set_field "chain" (`String chain)) fields)
      | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
        Alcotest.fail "a turn must be an object")
  in
  let edit_history = function
    | `Assoc history ->
      `Assoc
        (List.map
           (fun (field, value) ->
              if not (String.equal field "turns")
              then field, value
              else (
                match value with
                | `List turns -> field, `List (List.mapi edit_turn turns)
                | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _ ->
                  Alcotest.fail "head.history.turns must be a list"))
           history)
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
      Alcotest.fail "head.history must be an object"
  in
  with_head_edited head_bytes (fun (name, value) ->
    if String.equal name "history" then name, edit_history value else name, value)
;;

(* The head of [head_bytes] counting [count] messages in its segments. *)
let with_segment_messages head_bytes count =
  head_of_bytes
    (with_head_edited head_bytes (fun (name, value) ->
       match name, value with
       | "history", `Assoc history ->
         ( name
         , `Assoc
             (List.map
                (fun (field, value) ->
                   match field, value with
                   | "segment", `Assoc segment ->
                     field, `Assoc (List.map (set_field "messages" (`Int count)) segment)
                   | _, (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _ | `List _) ->
                     field, value)
                history) )
       | _, (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _ | `List _) ->
         name, value))
;;

(* A bundle before the base may be absent. Every segment must be stored and
   hold the messages the head counts in the segments, wherever the boundary
   is; what the tail reads must be stored and continue the chain it starts
   from. *)
let test_a_tail_refuses_only_damage_it_reads () =
  let store, _plans, _messages, plan = tail_fixture () in
  let head = head_of plan in
  let closed = 2 * tail_closed_turns in
  let head_start = closed - (2 * List.length head.history.turns) in
  let oldest_head_turn = List.hd head.history.turns in
  Hashtbl.remove store (oldest_head_turn.bundle :> string);
  let (_ : Checkpoint.t * O.tail_base) =
    tail_ok ~read_object:(read store) ~from:(head_start + 2) head
  in
  Alcotest.(check bool) "a missing bundle the tail reaches" true
    (tail_error ~read_object:(read store) ~from:head_start head = `Object_missing);
  let store, _plans, _messages, plan = tail_fixture () in
  let head = head_of plan in
  let turns = List.length head.history.turns in
  let other_chain = ((List.nth head.history.turns 0).chain :> string) in
  let last_changed = head_of_bytes (with_turn_chain plan.head_bytes ~index:(turns - 1) other_chain) in
  Alcotest.(check bool) "a tail turn whose chain its messages do not give" true
    (tail_error ~read_object:(read store) ~from:(closed - 2) last_changed = `Turn_mismatch);
  let base_changed = head_of_bytes (with_turn_chain plan.head_bytes ~index:(turns - 2) other_chain) in
  Alcotest.(check bool) "a base chain the tail's messages do not continue" true
    (tail_error ~read_object:(read store) ~from:(closed - 2) base_changed = `Turn_mismatch);
  let segment_changed =
    head_of_bytes
      (with_head_edited plan.head_bytes (fun (name, value) ->
         match name, value with
         | "history", `Assoc history ->
           ( name
           , `Assoc
               (List.map
                  (fun (field, value) ->
                     match field, value with
                     | "segment", `Assoc segment ->
                       field, `Assoc (List.map (set_field "chain" (`String other_chain)) segment)
                     | _, (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _ | `List _) ->
                       field, value)
                  history) )
         | _, (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _ | `List _) ->
           name, value))
  in
  Alcotest.(check bool) "a segment chain its turns do not give, read through" true
    (tail_error ~read_object:(read store) ~from:(head_start - 2) segment_changed = `Segment_invalid);
  Alcotest.(check bool) "a segment chain the segments do not end at, from where they end" true
    (tail_error ~read_object:(read store) ~from:head_start segment_changed = `Segment_invalid);
  List.iter
    (fun (count, from) ->
       Alcotest.(check bool)
         (Printf.sprintf "segments the head counts as %d messages, read from %d" count from)
         true
         (tail_error ~read_object:(read store) ~from (with_segment_messages plan.head_bytes count)
          = `Segment_invalid))
    [ head_start - 6, -1
    ; head_start - 6, 0
    ; head_start + 6, 6
    ; O.turns_per_segment, -1
    ; O.turns_per_segment, 0
    ; head_start + 6, head_start + 2
    ; head_start + 6, closed - 2
    ; head_start - 6, closed
    ];
  let store, _plans, _messages, plan = tail_fixture () in
  let head = head_of plan in
  let last_bundle = (List.nth head.history.turns (turns - 1)).bundle in
  Hashtbl.replace store (last_bundle :> string) "[]";
  Alcotest.(check bool) "a bundle whose bytes are not its digest's" true
    (tail_error ~read_object:(read store) ~from:(closed - 2) head = `Object_digest_mismatch);
  let store, _plans, _messages, plan = tail_fixture () in
  let head = head_of plan in
  Hashtbl.remove store ((List.hd head.history.open_messages) :> string);
  Alcotest.(check bool) "a missing open message" true
    (tail_error ~read_object:(read store) ~from:closed head = `Object_missing);
  let store, _plans, _messages, plan = tail_fixture () in
  let head = head_of plan in
  let first_segment =
    match head.history.segment with
    | None -> Alcotest.fail "the fixture has segments"
    | Some last ->
      (match read store last.segment with
       | Ok (Some bytes) ->
         (match Yojson.Safe.from_string bytes with
          | `Assoc fields ->
            (match List.assoc_opt "previous" fields with
             | Some (`String previous) -> previous
             | Some (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _) | None ->
               Alcotest.fail "the last segment names the one before it")
          | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
            Alcotest.fail "a segment is an object")
       | Ok None | Error (_ : string) -> Alcotest.fail "the last segment is stored")
  in
  Hashtbl.remove store first_segment;
  let segment = 2 * O.turns_per_segment in
  List.iter
    (fun from ->
       Alcotest.(check bool) (Printf.sprintf "a missing segment before the base, from %d" from) true
         (tail_error ~read_object:(read store) ~from head = `Object_missing))
    [ segment; segment + 2; closed ]
;;

(* ── Saving onto a tail ── *)

let head_content_digest_of (plan : O.plan) = (plan.content :> string)

let shift_boundary ~by = function
  | (O.Turn_continues | O.Turn_closes) as boundary -> boundary
  | O.Turn_closes_before { open_from } -> O.Turn_closes_before { open_from = open_from + by }
;;

(* From a tail's proof, a save of the tail and more plans what a save of the
   whole history and the same more plans over the same head: the same
   content, head bytes and objects. The head it writes loads back the whole
   history and the new messages, and the plan's proof keeps the tail's base. *)
let test_a_save_onto_a_tail_plans_what_a_whole_save_plans () =
  let cycle = [| 1; 3; 2; 4 |] in
  let sizes = List.init ((2 * O.turns_per_segment) + 7) (fun index -> cycle.(index mod 4)) in
  let opened = [ user "open ask"; assistant "open answer" ] in
  let fresh = [ user "new ask"; assistant "new answer" ] in
  let boundaries = List.rev (List.fold_left (fun ends size -> (List.hd ends + size) :: ends) [ 0 ] sizes) in
  let closed = List.nth boundaries (List.length sizes) in
  let segment = List.nth boundaries O.turns_per_segment in
  List.iter
    (fun from ->
       List.iter
         (fun relative_boundary ->
            let store, _plans, head = sized_fixture sizes ~open_messages:opened in
            let tail, proof = tail_proven_ok ~read_object:(read store) ~from head in
            let base = (O.proof_base proof).base_messages in
            let label =
              Printf.sprintf "from %d (base %d), turn %s" from base (boundary_name relative_boundary)
            in
            let whole =
              match O.load_read_only ~read_object:(read store) head with
              | Ok cp -> cp
              | Error error -> Alcotest.fail (O.load_error_to_string error)
            in
            let saved =
              plan_ok ~previous:head (O.create_memo ()) (shift_boundary ~by:base relative_boundary)
                { whole with messages = whole.messages @ fresh }
            in
            let tail_and_fresh = { tail with messages = tail.messages @ fresh } in
            match O.plan_onto ~read_object:(read store) ~onto:head proof relative_boundary tail_and_fresh with
            | Error error -> Alcotest.fail (label ^ ": " ^ O.onto_error_to_string error)
            | Ok (planned : O.plan) ->
              Alcotest.(check string) (label ^ ": the content digest") (saved.content :> string)
                (planned.content :> string);
              Alcotest.(check string) (label ^ ": the head bytes") saved.head_bytes planned.head_bytes;
              Alcotest.(check (list (pair string string))) (label ^ ": the objects")
                (digests saved.objects) (digests planned.objects);
              write store planned;
              same_messages (label ^ ": the head loads back the whole history and the new messages")
                (whole.messages @ fresh) (load_ok store planned);
              Alcotest.(check int) (label ^ ": the plan's proof keeps the tail's base") base
                (O.proof_base planned.written).base_messages;
              Alcotest.(check int) (label ^ ": and counts every message the head holds")
                (List.length whole.messages + List.length fresh)
                (O.proof_message_count planned.written))
         [ O.Turn_continues; O.Turn_closes; O.Turn_closes_before { open_from = 1 } ])
    [ 0; segment + 3; closed - 5; closed; closed + 1 ]
;;

let rec take count = function
  | message :: messages when count > 0 -> message :: take (count - 1) messages
  | [] | (_ : Types.message) :: _ -> []
;;

(* A proof names the chain at every position of the head it proves, before
   and after its base, as the chain over that many of the messages: before
   the first message, at and inside turns of the segments and of the head,
   in the open turn and at its end. Only a bundle of a turn the position is
   inside is read, and a position outside the head is refused. *)
let test_a_proof_names_the_chain_at_every_position () =
  let store, _plans, messages, plan = tail_fixture () in
  let head = head_of plan in
  let total = List.length messages in
  let closed = 2 * tail_closed_turns in
  (* A fresh save of the first [position] messages names their chain. *)
  let expected position =
    let (_ : int), chain =
      O.head_chain (plan_ok (O.create_memo ()) O.Turn_continues (checkpoint (take position messages))).head
    in
    (chain :> string)
  in
  let chain_at ~read_object proof position =
    match O.chain_at ~read_object proof position with
    | Ok chain -> (chain :> string)
    | Error error -> Alcotest.fail (O.chain_at_error_to_string error)
  in
  let (_ : Checkpoint.t), whole = load_proven_ok store head in
  let (_ : Checkpoint.t), tail = tail_proven_ok ~read_object:(read store) ~from:(closed - 7) head in
  List.iter
    (fun (label, proof) ->
       for position = 0 to total do
         Alcotest.(check string) (Printf.sprintf "%s at %d" label position) (expected position)
           (chain_at ~read_object:(read store) proof position)
       done;
       List.iter
         (fun position ->
            match O.chain_at ~read_object:(read store) proof position with
            | Error (O.Position_outside _) -> ()
            | Error (O.Chain_unreadable error) -> Alcotest.fail (O.load_error_to_string error)
            | Ok (_ : O.chain) -> Alcotest.failf "%s: position %d outside the head has a chain" label position)
         [ -1; total + 1 ])
    [ "the whole history's proof", whole; "a tail's proof", tail ];
  Alcotest.(check (pair int string)) "the head's own count and chain" (total, expected total)
    (let count, chain = O.head_chain head in
     count, (chain :> string));
  let nothing_read digest = Alcotest.failf "read %s" (digest : O.digest :> string) in
  Alcotest.(check string) "the open turn needs no read" (expected (closed + 1))
    (chain_at ~read_object:nothing_read tail (closed + 1));
  let oldest_head_turn = List.hd head.history.turns in
  let head_start = closed - (2 * List.length head.history.turns) in
  Hashtbl.remove store (oldest_head_turn.bundle :> string);
  Alcotest.(check string) "a boundary needs no bundle" (expected head_start)
    (chain_at ~read_object:(read store) tail head_start);
  match O.chain_at ~read_object:(read store) tail (head_start + 1) with
  | Error (O.Chain_unreadable (O.Object_missing (_ : O.digest))) -> ()
  | Error error -> Alcotest.fail (O.chain_at_error_to_string error)
  | Ok (_ : O.chain) -> Alcotest.fail "a position inside a missing bundle has a chain"
;;

(* A tail's proof is over stored bytes, so a digest onto it waits for its
   confirmation. Confirmed, it gives the whole history's content digest,
   and a digest onto it of the tail and more is the whole history and more's. *)
let test_a_tail_proof_digests_the_whole_history () =
  let store, _plans, _messages, plan = tail_fixture () in
  let head = head_of plan in
  let whole = load_ok store plan in
  let fresh = [ user "new ask" ] in
  List.iter
    (fun from ->
       let label = Printf.sprintf "from %d" from in
       let tail, proof = tail_proven_ok ~read_object:(read store) ~from head in
       Alcotest.(check bool) (label ^ ": a digest onto a stored proof waits") true
         (match O.content_digest_onto proof tail with
          | Error O.Digest_proof_not_confirmed -> true
          | Ok (_ : O.digest) | Error (O.Digest_prefix_not_proven | O.Digest_unencodable _) -> false);
       let full, confirmed = confirm_ok label proof tail in
       Alcotest.(check string) (label ^ ": confirming gives the whole history's digest")
         (digest_ok label whole) full;
       Alcotest.(check string) (label ^ ": and the head's") (head_content_digest_of plan) full;
       Alcotest.(check string) (label ^ ": a digest onto it is the whole history and more's")
         (digest_ok label { whole with messages = whole.messages @ fresh })
         (digest_onto_ok label confirmed { tail with messages = tail.messages @ fresh }))
    [ 0; 3; (2 * O.turns_per_segment) + 1; 2 * tail_closed_turns; (2 * tail_closed_turns) + 9 ];
  (* A confirmed tail says nothing of the messages before its base: it does
     not confirm a load of the whole history. A confirmed whole history does
     confirm a tail of it. *)
  let tail, tail_proof = tail_proven_ok ~read_object:(read store) ~from:10 head in
  let (_ : string), tail_confirmed = confirm_ok "the tail" tail_proof tail in
  let loaded, whole_proof = load_proven_ok store head in
  Alcotest.(check bool) "a confirmed tail leaves a whole load's proof over stored bytes" true
    (O.proof_encoding (O.with_encoding_of ~confirmed:tail_confirmed whole_proof) = O.Stored_bytes);
  let (_ : string), whole_confirmed = confirm_ok "the whole history" whole_proof loaded in
  Alcotest.(check bool) "a confirmed whole history confirms a tail's proof" true
    (O.proof_encoding (O.with_encoding_of ~confirmed:whole_confirmed tail_proof)
     = O.Encoded_by_this_build)
;;

(* [plan_onto] from a tail's [proof] of [head] plans what a save of the
   messages before the base, [before], and [cp]'s plans over [head]; the
   head it writes loads them back. *)
let check_tail_save ~label ~store ~head ~before proof boundary (cp : Checkpoint.t) =
  let base = (O.proof_base proof).base_messages in
  let label what = Printf.sprintf "%s, turn %s: %s" label (boundary_name boundary) what in
  match O.plan_onto ~read_object:(read store) ~onto:head proof boundary cp with
  | Error error -> Alcotest.fail (label (O.onto_error_to_string error))
  | Ok (planned : O.plan) ->
    let whole = { cp with messages = before @ cp.messages } in
    let saved =
      plan_ok ~previous:head (O.create_memo ()) (shift_boundary ~by:base boundary) whole
    in
    Alcotest.(check string) (label "the content digest") (saved.content :> string)
      (planned.content :> string);
    Alcotest.(check string) (label "the head bytes") saved.head_bytes planned.head_bytes;
    Alcotest.(check (list (pair string string))) (label "the objects") (digests saved.objects)
      (digests planned.objects);
    write store planned;
    same_messages (label "the head loads back") whole.messages (load_ok store planned);
    planned
;;

(* Saves onto a tail that keep only part of what it proves -- an open
   message cut, the last closed turn changed -- that close the tail's open
   messages before the new ones, and that follow one another from each
   plan's proof, plan what whole saves plan; the last plan's proof confirms
   its content. *)
let test_saves_onto_a_tail_keep_part_close_some_and_follow_one_another () =
  let store, _plans, _messages, plan = tail_fixture () in
  let head = head_of plan in
  let whole = load_ok store plan in
  let closed = 2 * tail_closed_turns in
  let from = closed - 4 in
  let before = first_n from whole.messages in
  let tail, proof = tail_proven_ok ~read_object:(read store) ~from head in
  let length = List.length tail.messages in
  let cut = { tail with messages = first_n (length - 1) tail.messages @ [ user "instead" ] } in
  let (_ : O.plan) =
    check_tail_save ~label:"an open message cut" ~store ~head ~before proof O.Turn_continues cut
  in
  let store, _plans, _messages, plan = tail_fixture () in
  let head = head_of plan in
  let tail, proof = tail_proven_ok ~read_object:(read store) ~from head in
  let changed = { tail with messages = replace_at 3 (assistant "another answer") tail.messages } in
  let (_ : O.plan) =
    check_tail_save ~label:"the last closed turn changed" ~store ~head ~before proof O.Turn_closes
      changed
  in
  let store, _plans, _messages, plan = tail_fixture () in
  let head = head_of plan in
  let tail, proof = tail_proven_ok ~read_object:(read store) ~from head in
  let first = { tail with messages = tail.messages @ [ user "first ask"; assistant "first answer" ] } in
  let planned =
    check_tail_save ~label:"the open messages closed before the new" ~store ~head ~before proof
      (O.Turn_closes_before { open_from = length }) first
  in
  let second = { first with messages = first.messages @ [ user "second ask" ] } in
  let planned =
    check_tail_save ~label:"the next save, from the plan's proof" ~store ~head:planned.head ~before
      planned.written O.Turn_continues second
  in
  let full, (_ : O.proof) = confirm_ok "the last plan's proof" planned.written second in
  Alcotest.(check string) "it confirms the last plan's content" (planned.content :> string) full
;;

(* A tail's proof plans only a checkpoint that begins with its first
   message: not the whole history, not a tail from another base, and
   nothing from a tail that holds no message. *)
let test_a_tail_proof_refuses_what_does_not_begin_at_its_base () =
  let store, _plans, _messages, plan = tail_fixture () in
  let head = head_of plan in
  let whole = load_ok store plan in
  let closed = 2 * tail_closed_turns in
  let not_at_base = function
    | O.Onto_not_at_base -> true
    | O.Onto_not_proven | O.Onto_objects_absent | O.Onto_rewrites_closed_turns _ -> false
  in
  let fresh = [ user "new ask" ] in
  let (_ : Checkpoint.t), proof = tail_proven_ok ~read_object:(read store) ~from:(closed - 2) head in
  check_onto_refused ~label:"the whole history from a tail's proof" ~store ~onto:head proof
    O.Turn_closes { whole with messages = whole.messages @ fresh } not_at_base;
  let later, (_ : O.proof) = tail_proven_ok ~read_object:(read store) ~from:closed head in
  check_onto_refused ~label:"a tail from another base" ~store ~onto:head proof O.Turn_continues
    { later with messages = later.messages @ fresh } not_at_base;
  let store, (_ : O.plan array), closed_plan = sized_fixture [ 2; 2; 2 ] ~open_messages:[] in
  let empty, proof = tail_proven_ok ~read_object:(read store) ~from:6 closed_plan in
  Alcotest.(check int) "a tail past every message holds none" 0 (List.length empty.messages);
  check_onto_refused ~label:"anything from a tail that holds no message" ~store ~onto:closed_plan
    proof O.Turn_continues { empty with messages = fresh } not_at_base;
  Alcotest.(check bool) "and it digests nothing" true
    (match O.content_digest_onto proof { empty with messages = fresh } with
     | Error O.Digest_prefix_not_proven -> true
     | Ok (_ : O.digest) | Error (O.Digest_proof_not_confirmed | O.Digest_unencodable _) -> false)
;;

(* A tail's messages begin at its base, so a change inside its first closed
   turn when a later one closes is a change below the head's last closed
   turn, refused where it stands in the head. *)
let test_a_save_onto_a_tail_refuses_a_change_below_the_last_closed_turn () =
  let store, _plans, _messages, plan = tail_fixture () in
  let head = head_of plan in
  let from = (2 * tail_closed_turns) - 6 in
  let tail, proof = tail_proven_ok ~read_object:(read store) ~from head in
  let changed = { tail with messages = replace_at 1 (assistant "another answer") tail.messages } in
  check_onto_refused ~label:"a change in the tail's first turn" ~store ~onto:head proof O.Turn_continues
    changed (function
    | O.Onto_rewrites_closed_turns refused ->
      refused.diverges_at = from + 1 && refused.rewritable_from = (2 * tail_closed_turns) - 2
    | O.Onto_not_proven | O.Onto_not_at_base | O.Onto_objects_absent -> false)
;;

(* ── Saving a tail after its base ── *)

let after_base_ok ~label ~store ~onto ?absent ~base boundary cp =
  match O.plan_after_base ~read_object:(read store) ~onto ?absent ~base boundary cp with
  | Ok plan -> plan
  | Error error -> Alcotest.fail (label ^ ": " ^ O.after_base_error_to_string error)
;;

let after_base_error ~label ~store ~onto ?absent ~base boundary cp =
  match O.plan_after_base ~read_object:(read store) ~onto ?absent ~base boundary cp with
  | Ok (_ : O.plan) -> Alcotest.fail (label ^ ": planned")
  | Error (O.After_base_refused refusal) -> `Refused refusal
  | Error (O.After_base_unreadable error) -> `Unreadable (load_error_kind error)
  | Error (O.After_base_unencodable error) -> Alcotest.fail (label ^ ": " ^ Error.to_string error)
;;

(* [plan_after_base] of [cp] over [onto] from [base] plans what a save of
   [before], the messages before the base, and [cp]'s plans over [onto]: the
   same content, and the same head bytes when that save keeps [onto]'s
   segments. The head it writes loads them back, whole and as a tail from the
   base. *)
let check_after_base ?(same_bytes = true) ?absent ~label ~store ~onto ~before ~base boundary
    (cp : Checkpoint.t) =
  let label what = Printf.sprintf "%s, turn %s: %s" label (boundary_name boundary) what in
  let planned = after_base_ok ~label:(label "planned") ~store ~onto ?absent ~base boundary cp in
  let whole = { cp with messages = before @ cp.messages } in
  let saved =
    plan_ok ~previous:onto ?absent (O.create_memo ())
      (shift_boundary ~by:base.O.base_messages boundary)
      whole
  in
  Alcotest.(check string) (label "the content digest") (saved.content :> string)
    (planned.content :> string);
  if same_bytes
  then Alcotest.(check string) (label "the head bytes") saved.head_bytes planned.head_bytes;
  write store planned;
  same_messages (label "the head loads back") whole.messages (load_ok store planned);
  let tail, (tail_base : O.tail_base) =
    tail_ok ~read_object:(read store) ~from:base.base_messages (head_of planned)
  in
  Alcotest.(check int) (label "a tail from the base starts there") base.base_messages
    tail_base.base_messages;
  same_messages (label "and is the checkpoint's messages") cp.messages tail;
  planned
;;

(* From a tail's base alone, a save of the tail and more plans what a save of
   the whole history and the same more plans over the head, wherever the
   base falls: before the first message, in the first segment or the last,
   at a segment's end, in the head's turns, at the open turn, past it. Its
   proof keeps the base, and the next save is planned onto that proof. *)
let test_a_tail_saved_after_its_base_plans_what_a_whole_save_plans () =
  let cycle = [| 1; 3; 2; 4 |] in
  let sizes = List.init ((2 * O.turns_per_segment) + 7) (fun index -> cycle.(index mod 4)) in
  let opened = [ user "open ask"; assistant "open answer" ] in
  let fresh = [ user "new ask"; assistant "new answer" ] in
  let boundaries = List.rev (List.fold_left (fun ends size -> (List.hd ends + size) :: ends) [ 0 ] sizes) in
  let closed = List.nth boundaries (List.length sizes) in
  let segment = List.nth boundaries O.turns_per_segment in
  let segments = List.nth boundaries (2 * O.turns_per_segment) in
  List.iter
    (fun from ->
       List.iter
         (fun boundary ->
            let store, _plans, head = sized_fixture sizes ~open_messages:opened in
            let tail, base = tail_ok ~read_object:(read store) ~from head in
            let label = Printf.sprintf "from %d (base %d)" from base.base_messages in
            let whole =
              match O.load_read_only ~read_object:(read store) head with
              | Ok cp -> cp
              | Error error -> Alcotest.fail (O.load_error_to_string error)
            in
            let before = first_n base.base_messages whole.messages in
            let tail_and_fresh = { tail with messages = tail.messages @ fresh } in
            let planned =
              check_after_base ~label ~store ~onto:head ~before ~base boundary tail_and_fresh
            in
            Alcotest.(check int) (label ^ ": the plan's proof keeps the base") base.base_messages
              (O.proof_base planned.written).base_messages;
            Alcotest.(check int) (label ^ ": and counts every message the head holds")
              (List.length whole.messages + List.length fresh)
              (O.proof_message_count planned.written);
            let more = { tail_and_fresh with messages = tail_and_fresh.messages @ [ user "more" ] } in
            let (_ : O.plan) =
              check_tail_save ~label:(label ^ ", the next save onto its proof") ~store
                ~head:planned.head ~before planned.written O.Turn_continues more
            in
            ())
         [ O.Turn_continues; O.Turn_closes; O.Turn_closes_before { open_from = 1 } ])
    [ 0; 5; segment; segment + 3; segments; closed - 5; closed; closed + 1 ]
;;

(* A save after the base keeps the head's messages before it and nothing
   after it: over a head another save moved since the tail was read, and
   with the tail's own first closed turn changed, it writes what a whole save
   of those messages writes, where {!O.plan_onto} refuses. *)
let test_a_tail_saved_after_its_base_keeps_only_what_comes_before_it () =
  let store, _plans, _messages, plan = tail_fixture () in
  let head = head_of plan in
  let whole = load_ok store plan in
  let from = (2 * tail_closed_turns) - 6 in
  let tail, base = tail_ok ~read_object:(read store) ~from head in
  let before = first_n base.base_messages whole.messages in
  let moved =
    plan_ok ~previous:head (O.create_memo ()) O.Turn_closes
      { whole with messages = whole.messages @ [ assistant "another writer" ] }
  in
  write store moved;
  let (_ : O.plan) =
    check_after_base ~label:"over a head another save moved" ~store ~onto:moved.head ~before ~base
      O.Turn_closes { tail with messages = tail.messages @ [ user "new ask" ] }
  in
  let changed = { tail with messages = replace_at 1 (assistant "another answer") tail.messages } in
  let (_ : O.plan) =
    check_after_base ~label:"the tail's first closed turn changed" ~store ~onto:head ~before ~base
      O.Turn_continues changed
  in
  (* A base inside the last segment, with turns of that segment before it,
     and a tail that differs from its first message: the head keeps the
     segment before and those turns, and names the segment's chain. *)
  let store, _plans, _messages, plan = tail_fixture () in
  let head = head_of plan in
  let inside = (2 * O.turns_per_segment) + 10 in
  let tail, base = tail_ok ~read_object:(read store) ~from:inside head in
  let before = first_n base.base_messages whole.messages in
  List.iter
    (fun boundary ->
       let (_ : O.plan) =
         check_after_base ~same_bytes:false ~label:"a tail inside the last segment, changed at once"
           ~store ~onto:head ~before ~base boundary
           { tail with messages = replace_at 0 (user "another ask") tail.messages }
       in
       ())
    [ O.Turn_continues; O.Turn_closes ];
  (* Another save closed the open turn and sixty more since the tail was
     read, so the head's turns at the base went into a new segment. *)
  let store, _plans, _messages, plan = tail_fixture () in
  let head = head_of plan in
  let tail, base = tail_ok ~read_object:(read store) ~from:((2 * tail_closed_turns) - 6) head in
  let before = first_n base.base_messages whole.messages in
  let memo = O.create_memo () in
  let moved, (_ : Types.message list) =
    List.fold_left
      (fun ((previous : O.plan), messages) turn ->
         let messages =
           messages
           @ [ user (Printf.sprintf "other %d" turn); assistant (Printf.sprintf "reply %d" turn) ]
         in
         let next =
           plan_ok ~previous:previous.head memo O.Turn_closes { whole with messages }
         in
         write store next;
         next, messages)
      (plan, whole.messages) (List.init 60 Fun.id)
  in
  Alcotest.(check bool) "the other saves made a segment" true
    (match moved.head.history.segment, head.history.segment with
     | Some now, Some before -> now.segment_messages > before.segment_messages
     | (Some _ | None), (Some _ | None) -> false);
  let (_ : O.plan) =
    check_after_base ~same_bytes:false ~label:"over a head that packed a new segment since" ~store
      ~onto:moved.head ~before ~base O.Turn_closes
      { tail with messages = tail.messages @ [ user "new ask" ] }
  in
  ()
;;

(* What a save after the base keeps must be stored, but what it writes from
   the checkpoint may be absent: an open message the checkpoint repeats and
   the bundle of a turn after the base are written again. *)
let test_a_save_after_a_base_writes_again_what_is_absent_after_it () =
  let store, _plans, _messages, plan = tail_fixture () in
  let head = head_of plan in
  let whole = load_ok store plan in
  let tail, base = tail_ok ~read_object:(read store) ~from:((2 * tail_closed_turns) - 6) head in
  let before = first_n base.base_messages whole.messages in
  let last_bundle = (List.nth head.history.turns (List.length head.history.turns - 1)).bundle in
  let first_open = List.hd head.history.open_messages in
  let absent = [ last_bundle; first_open ] in
  List.iter (fun (digest : O.digest) -> Hashtbl.remove store (digest :> string)) absent;
  let planned =
    check_after_base ~absent ~label:"absent after the base" ~store ~onto:head ~before ~base
      O.Turn_continues { tail with messages = tail.messages @ [ user "new ask" ] }
  in
  List.iter
    (fun digest ->
       Alcotest.(check bool) "an absent object after the base is in the write list" true
         (List.mem_assoc digest planned.objects))
    absent
;;

(* The head must still end a closed turn at the base, with the base's chain,
   and the store must hold what the save keeps of it; a damaged first
   segment is an error, and an absent header object is written again. *)
let test_a_save_after_a_base_refuses_a_head_that_does_not_end_a_turn_there () =
  let store, _plans, _messages, plan = tail_fixture () in
  let head = head_of plan in
  let closed = 2 * tail_closed_turns in
  let tail, base = tail_ok ~read_object:(read store) ~from:(closed - 6) head in
  let cp = { tail with messages = tail.messages @ [ user "new ask" ] } in
  let fails ~label ?(onto = head) ?absent ~base expected =
    Alcotest.(check bool) label true
      (after_base_error ~label ~store ~onto ?absent ~base O.Turn_continues cp = expected)
  in
  fails ~label:"a base the messages before it do not chain to"
    ~base:{ base with base_chain = O.chain_start } (`Refused O.Base_not_in_head);
  fails ~label:"a base inside a closed turn" ~base:{ base with base_messages = base.base_messages + 1 }
    (`Refused O.Base_not_in_head);
  let (_ : Checkpoint.t), inside =
    tail_ok ~read_object:(read store) ~from:((2 * O.turns_per_segment) + 10) head
  in
  fails ~label:"a base inside a segment's closed turn, with the boundary's chain"
    ~base:{ inside with base_messages = inside.base_messages + 1 } (`Refused O.Base_not_in_head);
  fails ~label:"a segment's boundary with another boundary's chain"
    ~base:{ inside with base_chain = base.base_chain } (`Refused O.Base_not_in_head);
  fails ~label:"a negative base" ~base:{ base with base_messages = -1 } (`Refused O.Base_not_in_head);
  fails ~label:"a base past the closed messages" ~base:{ base with base_messages = closed + 1 }
    (`Refused O.Base_not_in_head);
  let last_segment =
    match head.history.segment with
    | Some segment -> segment.segment
    | None -> Alcotest.fail "the fixture has segments"
  in
  fails ~label:"an absent last segment" ~absent:[ last_segment ] ~base (`Refused O.Base_objects_absent);
  fails ~label:"an absent bundle of a turn kept before the base"
    ~absent:[ (List.hd head.history.turns).bundle ] ~base (`Refused O.Base_objects_absent);
  let planned =
    after_base_ok ~label:"an absent header object" ~store ~onto:head
      ~absent:[ head.header_objects.system_prompt ] ~base O.Turn_continues cp
  in
  Alcotest.(check bool) "an absent header object is written again" true
    (List.mem_assoc head.header_objects.system_prompt planned.objects);
  let shifted = with_segment_messages plan.head_bytes ((2 * 2 * O.turns_per_segment) + 6) in
  List.iter
    (fun base_messages ->
       fails ~label:(Printf.sprintf "a first segment the head starts at 6, base %d" base_messages)
         ~onto:shifted ~base:{ base with base_messages } (`Unreadable `Segment_invalid))
    [ 6; 4 ];
  Hashtbl.remove store (last_segment :> string);
  fails ~label:"a missing segment the base is in" ~base:{ base with base_messages = 8 }
    (`Unreadable `Object_missing)
;;

let () =
  Alcotest.run "checkpoint_objects"
    [ ( "save and load"
      , [ Alcotest.test_case "a saved checkpoint loads back" `Quick test_a_saved_checkpoint_loads_back
        ; Alcotest.test_case "a save writes only what is new" `Quick test_a_save_writes_only_what_is_new
        ; Alcotest.test_case "a changed turn is written again" `Quick test_a_changed_turn_is_written_again
        ; Alcotest.test_case "a turn names the chain of its prefix" `Quick
            test_a_turn_names_the_chain_of_its_prefix
        ; Alcotest.test_case "a loaded checkpoint saves unchanged" `Quick
            test_a_loaded_checkpoint_saves_unchanged
        ; Alcotest.test_case "a value is encoded once" `Quick test_a_value_is_encoded_once
        ; Alcotest.test_case "digest then plan upgrades cache" `Quick
            test_digest_then_plan_upgrades_cache_and_shares_bytes
        ; Alcotest.test_case "a written memo releases omitted source fields" `Quick
            test_a_written_memo_releases_omitted_source_fields
        ; Alcotest.test_case "loaded bytes stay in the load's memo" `Quick
            test_loaded_bytes_stay_in_the_load_memo
        ; Alcotest.test_case "one content digest for every layout" `Quick
            test_one_content_digest_for_every_layout
        ; Alcotest.test_case "an absent object is written again" `Quick
            test_an_absent_object_is_written_again
        ; Alcotest.test_case "a rich checkpoint keeps its digest and bytes" `Quick
            test_a_rich_checkpoint_keeps_its_digest_and_bytes
        ; Alcotest.test_case "a memo gives the plan a fresh memo gives" `Quick
            test_a_memo_gives_the_plan_a_fresh_memo_gives
        ; Alcotest.test_case "find_last asks from the last message to the first" `Quick
            test_find_last_asks_from_the_last_message_to_the_first
        ; Alcotest.test_case "a list reads back only as far as it finds" `Quick
            test_a_list_reads_back_only_as_far_as_it_finds
        ; Alcotest.test_case "a head names fewer turns than a segment" `Quick
            test_a_head_names_fewer_turns_than_a_segment
        ; Alcotest.test_case "a header object is written when it changes" `Quick
            test_a_header_object_is_written_when_it_changes
        ; Alcotest.test_case "an edit inside a segment writes it again" `Quick
            test_an_edit_inside_a_segment_writes_it_again
        ; Alcotest.test_case "an absent segment is not kept" `Quick test_an_absent_segment_is_not_kept
        ; Alcotest.test_case "header validation does not read history" `Quick
            test_header_validation_does_not_read_history
        ] )
    ; ( "reading the tail"
      , [ Alcotest.test_case "it is the end of what a load reads" `Quick
            test_a_tail_is_the_end_of_what_a_load_reads
        ; Alcotest.test_case "it reads only what it returns" `Quick
            test_a_tail_reads_only_what_it_returns
        ; Alcotest.test_case "it refuses only damage it reads" `Quick
            test_a_tail_refuses_only_damage_it_reads
        ; Alcotest.test_case "it matches the whole load for any turn sizes" `Quick
            test_a_tail_matches_the_whole_load_for_any_turn_sizes
        ; Alcotest.test_case "a proof names the chain at every position" `Quick
            test_a_proof_names_the_chain_at_every_position
        ] )
    ; ( "saving onto a tail"
      , [ Alcotest.test_case "it plans what a whole save plans" `Quick
            test_a_save_onto_a_tail_plans_what_a_whole_save_plans
        ; Alcotest.test_case "its proof digests the whole history" `Quick
            test_a_tail_proof_digests_the_whole_history
        ; Alcotest.test_case "it refuses a change below the last closed turn" `Quick
            test_a_save_onto_a_tail_refuses_a_change_below_the_last_closed_turn
        ; Alcotest.test_case "saves keep part, close some and follow one another" `Quick
            test_saves_onto_a_tail_keep_part_close_some_and_follow_one_another
        ; Alcotest.test_case "it refuses what does not begin at its base" `Quick
            test_a_tail_proof_refuses_what_does_not_begin_at_its_base
        ] )
    ; ( "saving a tail after its base"
      , [ Alcotest.test_case "it plans what a whole save plans" `Quick
            test_a_tail_saved_after_its_base_plans_what_a_whole_save_plans
        ; Alcotest.test_case "it keeps only what comes before the base" `Quick
            test_a_tail_saved_after_its_base_keeps_only_what_comes_before_it
        ; Alcotest.test_case "it refuses a head that does not end a turn there" `Quick
            test_a_save_after_a_base_refuses_a_head_that_does_not_end_a_turn_there
        ; Alcotest.test_case "it writes again what is absent after the base" `Quick
            test_a_save_after_a_base_writes_again_what_is_absent_after_it
        ] )
    ; ( "closing the open turn"
      , [ Alcotest.test_case "it writes what a closing save writes" `Quick
            test_closing_the_open_turn_writes_what_a_closing_save_writes
        ; Alcotest.test_case "it reads only the open messages" `Quick
            test_closing_reads_only_the_open_messages
        ; Alcotest.test_case "it refuses an open message it cannot prove" `Quick
            test_closing_refuses_an_open_message_it_cannot_prove
        ] )
    ; ( "saving onto the stored head"
      , [ Alcotest.test_case "it plans what a save plans" `Quick test_onto_plans_what_a_save_plans
        ; Alcotest.test_case "a turn closes before its last round" `Quick
            test_a_turn_closes_before_its_last_round
        ; Alcotest.test_case "it refuses what its proof does not name" `Quick
            test_onto_refuses_what_its_proof_does_not_name
        ; Alcotest.test_case "it reads only the open turn or the last bundle" `Quick
            test_onto_reads_only_the_open_turn_or_the_last_bundle
        ; Alcotest.test_case "a proof keeps no message alive" `Quick
            test_a_proof_keeps_no_message_alive
        ] )
    ; ( "digesting onto a proof"
      , [ Alcotest.test_case "it is the content digest" `Quick test_digest_onto_is_the_content_digest
        ; Alcotest.test_case "it refuses what its proof does not hold" `Quick
            test_digest_onto_refuses_what_its_proof_does_not_hold
        ; Alcotest.test_case "it encodes only the new messages" `Quick
            test_digest_onto_encodes_only_the_new_messages
        ; Alcotest.test_case "a proof over other bytes is not confirmed" `Quick
            test_a_proof_over_other_bytes_is_not_confirmed
        ; Alcotest.test_case "a save reusing loaded bytes needs confirmation" `Quick
            test_a_save_reusing_loaded_bytes_needs_confirmation
        ; Alcotest.test_case "a written encoding can change after decode" `Quick
            test_a_written_encoding_can_change_after_decode
        ; Alcotest.test_case "a confirmed read proves a reload" `Quick
            test_a_confirmed_read_proves_a_reload
        ] )
    ; ( "refusals"
      , [ Alcotest.test_case "a load refuses what it cannot prove" `Quick
            test_a_load_refuses_what_it_cannot_prove
        ; Alcotest.test_case "object JSON boundaries and diagnostics" `Quick
            test_object_json_boundaries
        ; Alcotest.test_case "object key order, multiplicity and digest spelling" `Quick
            test_exact_object_fields
        ; Alcotest.test_case "an overflowing history count is refused" `Quick
            test_an_overflowing_history_count_is_refused
        ; Alcotest.test_case "an overflowing bundle length is refused" `Quick
            test_an_overflowing_bundle_length_is_refused
        ; Alcotest.test_case "a document that is not a head" `Quick
            test_a_document_that_is_not_a_head
        ; Alcotest.test_case "a later head reads as its version" `Quick
            test_a_later_head_reads_as_its_version
        ; Alcotest.test_case "header validation refuses actual object damage" `Quick
            test_header_validation_refuses_actual_object_damage
        ; Alcotest.test_case "header validation keeps complete load order" `Quick
            test_header_validation_keeps_complete_load_order
        ; Alcotest.test_case "changed header bytes are parsed before validation" `Quick
            test_changed_header_bytes_are_parsed_before_validation
        ] )
    ]
;;
