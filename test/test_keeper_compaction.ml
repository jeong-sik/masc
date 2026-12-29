open Alcotest
open Masc

module A = Keeper_compaction_atom
module C = Keeper_compaction
module Store = Keeper_canonical_turn_store

let with_temp_dir f =
  let base =
    Filename.concat
      (Filename.get_temp_dir_name ())
      (Printf.sprintf "masc_test_compaction_%d_%d" (Unix.getpid ()) (Random.int 1_000_000))
  in
  Fs_compat.mkdir_p base;
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) (fun () -> f base)
;;

let with_pool f =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let pool = Domain_pool.create ~sw ~domain_count:2 (Eio.Stdenv.domain_mgr env) in
  Domain_pool_ref.set pool;
  Fun.protect ~finally:Domain_pool_ref.clear_for_tests f
;;

let with_keepers_dir f =
  with_temp_dir
  @@ fun base_path ->
  let keepers_dir = Server_tool_blob_scope.scope.config_keepers_dir ~base_path in
  Fs_compat.mkdir_p keepers_dir;
  f keepers_dir
;;

let msg_bytes (msg : Agent_core.Types.message) =
  List.fold_left
    (fun acc block ->
       acc
       +
       match block with
       | Agent_core.Types.Text s -> String.length s
       | Thinking { content; _ } -> String.length content
       | ReasoningDetails _ -> 32
       | RedactedThinking s -> String.length s
       | ToolUse { name; input; _ } ->
         String.length name + String.length (Yojson.Safe.to_string input)
       | ToolResult { content; _ } -> String.length content
       | ToolReference { tool_name; _ } -> String.length tool_name
       | Image _ | Document _ | Audio _ -> 128)
    0
    msg.content
;;

let contains ~needle haystack = String_util.contains_substring haystack needle

let message ?(metadata = []) ?(origin = Agent_core.Types.Conversation) role content
  : Agent_core.Types.message
  =
  { origin; role; content; name = None; tool_call_id = None; metadata }
;;

let stamped turn = [ Keeper_turn_ref_metadata.canonical_key, `String turn ]

(* Every input the host creates says who said it, as production stamps it. *)
let owner = Keeper_input_speaker.Person Keeper_input_speaker.Owner
let wake_speaker = Keeper_input_speaker.Host_prompt (Keeper_input_speaker.Autonomous_wake { answered_asks = [] })
let said_by speaker turn = stamped turn @ Keeper_input_speaker.metadata speaker

(* One Agent Core turn as the checkpoint history holds it: the user input
   carries the turn id; the replies and the tool round do not. *)
let agent_core_turn ~turn ~prompt ?tool ~answer () =
  let open Agent_core.Types in
  let rounds =
    match tool with
    | None -> []
    | Some name ->
      let id = Printf.sprintf "call-%s-%s" turn name in
      [ message Assistant [ ToolUse { id; name; input = `Assoc [] } ]
      ; { (message
             Tool
             [ ToolResult
                 { tool_use_id = id
                 ; content = "ok"
                 ; outcome = Tool_succeeded
                 ; json = None
                 ; content_blocks = None
                 }
             ])
          with
          tool_call_id = Some id
        }
      ]
  in
  (message ~metadata:(said_by owner turn) User [ Text prompt ] :: rounds)
  @ [ message Assistant [ Text answer ] ]
;;

(* An autonomous turn: the host wrote its input. *)
let wake_turn ~turn ~prompt ~answer =
  [ message ~metadata:(said_by wake_speaker turn) Agent_core.Types.User [ Agent_core.Types.Text prompt ]
  ; message Agent_core.Types.Assistant [ Agent_core.Types.Text answer ]
  ]
;;

let turn_name turn ordinal = A.In_turn { turn = Ids.Turn_id.of_string turn; ordinal }
let name_t = testable (fun fmt n -> Format.pp_print_string fmt (A.name_to_string n)) A.equal_name

let placement_t =
  testable
    (fun fmt -> function
       | A.Covers_none -> Format.pp_print_string fmt "Covers_none"
       | A.Covers_through index -> Format.fprintf fmt "Covers_through %d" index
       | A.Not_in_list -> Format.pp_print_string fmt "Not_in_list")
    ( = )
;;

let front_t =
  testable
    (fun fmt -> function
       | A.Front index -> Format.fprintf fmt "Front %d" index
       | A.Front_at_least index -> Format.fprintf fmt "Front_at_least %d" index)
    ( = )
;;
let names atoms = Array.to_list (Array.map (fun (atom : A.atom) -> atom.name) atoms)

let hard_limit =
  C.Explicit_hard_limit { capacity_bytes = 64_000; observed_bytes = 70_000 }
;;

(* Most tests compact a message history; a list rebuilt from the canonical
   turn store passes [~frame:A.Canonical_turns]. *)
let compact
      ?(trigger = hard_limit)
      ?(later = [])
      ?(frame = A.Message_history)
      ~keepers_dir
      ~keeper_id
      ~prefix
      messages
  =
  C.compact_evicted_messages
    ~keepers_dir
    ~keeper_id
    ~trigger
    ~frame
    ~messages
    ~eviction:{ A.prefix; later }
    ()
;;

let ok_compaction = function
  | Ok value -> value
  | Error err -> fail (C.store_error_to_string err)
;;

let committed result =
  match ok_compaction result with
  | Some anchor -> anchor
  | None -> fail "expected a committed epoch"
;;

let ok_store = function
  | Ok value -> value
  | Error err -> fail (Store.store_error_to_string err)
;;

let commit_row ?(kind = Store.Agent_core_http) ~keepers_dir ~keeper_id ~turn ~prompt ~answer at =
  Store.commit_turn
    ~keepers_dir
    ~keeper_id
    ~turn_id:(Ids.Turn_id.of_string turn)
    ~runtime_kind:kind
    ~runtime_id:"runtime:1"
    ~user_input:prompt
    ~input_speaker:(Some owner)
    ~tool_calls_json:(`List [])
    ~assistant_output:answer
    ~usage_json:(`Assoc [])
    ~created_at:at
    ()
  |> ok_store
;;

let row_ids rows = List.map (fun (row : Store.canonical_turn) -> Ids.Turn_id.to_string row.turn_id) rows

let exec_all path statements =
  let db = Sqlite3.db_open path in
  Fun.protect
    ~finally:(fun () -> ignore (Sqlite3.db_close db : bool))
    (fun () ->
       List.iter
         (fun sql ->
            match Sqlite3.exec db sql with
            | rc when Sqlite3.Rc.is_success rc -> ()
            | rc -> fail (Printf.sprintf "%s: %s" sql (Sqlite3.Rc.to_string rc)))
         statements)
;;

(* (epoch, name, messages_json) of every archived atom, in commit order. *)
let archived_atoms ~keepers_dir ~keeper_id =
  let db = Sqlite3.db_open ~mode:`READONLY (C.db_path ~keepers_dir ~keeper_id) in
  Fun.protect
    ~finally:(fun () -> ignore (Sqlite3.db_close db : bool))
    (fun () ->
       let stmt =
         Sqlite3.prepare
           db
           "SELECT epoch_id, atom_json, messages_json FROM archived_atoms \
            ORDER BY epoch_id, sequence_ord"
       in
       Fun.protect
         ~finally:(fun () -> ignore (Sqlite3.finalize stmt : Sqlite3.Rc.t))
         (fun () ->
            let rec loop acc =
              match Sqlite3.step stmt with
              | Sqlite3.Rc.ROW ->
                let name =
                  match A.name_of_json (Yojson.Safe.from_string (Sqlite3.column_text stmt 1)) with
                  | Ok name -> name
                  | Error detail -> fail detail
                in
                loop ((Sqlite3.column_int stmt 0, name, Sqlite3.column_text stmt 2) :: acc)
              | Sqlite3.Rc.DONE -> List.rev acc
              | rc -> fail (Sqlite3.Rc.to_string rc)
            in
            loop []))
;;

let encoded messages =
  Yojson.Safe.to_string (`List (List.map Agent_core.Checkpoint.message_to_json messages))
;;

let tool_names messages =
  List.concat_map
    (fun (m : Agent_core.Types.message) ->
       List.filter_map
         (function
           | Agent_core.Types.ToolUse { name; _ } -> Some name
           | Text _
           | Thinking _
           | RedactedThinking _
           | ToolResult _
           | ToolReference _
           | Image _
           | Document _
           | Audio _
           | ReasoningDetails _ -> None)
         m.content)
    messages
;;

let first_turn_of messages =
  List.find_map Keeper_turn_ref_metadata.turn_of_message messages
  |> Option.map Ids.Turn_id.to_string
;;

(* The consumer's cut when a message-history epoch is the only one. *)
let after_anchor (anchor : C.compaction_anchor) messages =
  C.messages_after_front
    ~latest:{ A.message_history = Some anchor.coverage; canonical_turns = None }
    messages
;;

(* --- Naming and coverage, pure --- *)

let named_history () =
  let open Agent_core.Types in
  [ message ~origin:System_context System [ Text "standing prompt" ]
  ; message User [ Text "legacy question" ]
  ; message Assistant [ Text "legacy answer" ]
  ; message
      ~origin:Outside_context
      ~metadata:Runtime_model_input_tail_window.compaction_anchor_metadata
      User
      [ Text "[compaction anchor]" ]
  ]
  @ agent_core_turn ~turn:"t#1" ~prompt:"first" ~tool:"read" ~answer:"read it" ()
  @ [ message User [ Text "mid-turn steer" ]; message Assistant [ Text "steered" ] ]
  @ agent_core_turn ~turn:"t#2" ~prompt:"second" ~answer:"done" ()
  @ [ message ~metadata:(stamped "t#1") User [ Text "back to the first" ]
    ; message Assistant [ Text "resumed" ]
    ]
;;

let test_atom_names_follow_turns () =
  check string "checkpoints already carry the canonical key" "canonical_turn_id"
    Keeper_turn_ref_metadata.canonical_key;
  check string "and the bridged key" "masc.bridged_turn_ref" Keeper_turn_ref_metadata.bridged_key;
  let atoms = A.atoms_of_messages (named_history ()) in
  check
    (list name_t)
    "leading atoms, then per-turn ordinals that continue when a turn comes back"
    [ A.Leading 0
    ; A.Leading 1
    ; turn_name "t#1" 0
    ; turn_name "t#1" 1
    ; turn_name "t#1" 2
    ; turn_name "t#1" 3
    ; turn_name "t#1" 4
    ; turn_name "t#2" 0
    ; turn_name "t#2" 1
    ; turn_name "t#1" 5
    ; turn_name "t#1" 6
    ]
    (names atoms);
  check int "the tool result joins the atom of the call" 6 atoms.(3).last_position;
  check int "the call atom holds the request and its result" 2 (List.length atoms.(3).messages);
  List.iter
    (fun name ->
       check
         bool
         (A.name_to_string name ^ " round-trips")
         true
         (match A.name_of_json (A.name_to_json name) with
          | Ok decoded -> A.equal_name decoded name
          | Error _ -> false))
    (names atoms);
  check
    bool
    "an unknown name kind is refused"
    true
    (Result.is_error (A.name_of_json (`Assoc [ "kind", `String "atom"; "index", `Int 1 ])))
;;

let test_covered_end_reads_names_only () =
  let atoms = A.atoms_of_messages (named_history ()) in
  let through turn extent = Some (A.Through_turn { turn = Ids.Turn_id.of_string turn; extent }) in
  let up_to ordinal = A.Up_to { ordinal; settled = None } in
  check placement_t "a whole turn ends at its first run" (A.Covers_through 6)
    (A.covered_end (through "t#1" A.Whole_turn) atoms);
  check placement_t "up to an ordinal" (A.Covers_through 3)
    (A.covered_end (through "t#1" (up_to 1)) atoms);
  check placement_t "up to an ordinal past a later turn" (A.Covers_through 9)
    (A.covered_end (through "t#1" (up_to 5)) atoms);
  check placement_t "a later whole turn" (A.Covers_through 8)
    (A.covered_end (through "t#2" A.Whole_turn) atoms);
  check placement_t "a turn the list does not hold is not placed" A.Not_in_list
    (A.covered_end (through "t#9" A.Whole_turn) atoms);
  check placement_t "leading atoms" (A.Covers_through 0)
    (A.covered_end (Some (A.Through_leading 0)) atoms);
  check placement_t "leading atoms stop at the first turn" (A.Covers_through 1)
    (A.covered_end (Some (A.Through_leading 7)) atoms);
  check placement_t "no boundary" A.Covers_none (A.covered_end None atoms)
;;

(* One turn as the list rebuilt from the canonical turn store holds it: its
   user message, unless the row's prompt was blank, and its final answer. *)
let canonical_turn ~turn ?prompt ~answer () =
  let open Agent_core.Types in
  (match prompt with
   | Some text -> [ message ~metadata:(stamped turn) User [ Text text ] ]
   | None -> [])
  @ [ message ~metadata:(stamped turn) Assistant [ Text answer ] ]
;;

(* A history boundary inside a turn did not reach the turn's final answer. In
   the canonical turn list it covers the turn's user message, or only the
   turns before it when the row's prompt was blank. A latest boundary whose
   turn the list does not hold leaves the front a lower bound. *)
let test_front_reads_the_other_kind_by_turn () =
  let atoms =
    A.atoms_of_messages
      (canonical_turn ~turn:"c#1" ~prompt:"ask c#1" ~answer:"answer c#1" ()
       @ canonical_turn ~turn:"c#2" ~answer:"answer c#2" ()
       @ canonical_turn ~turn:"c#3" ~prompt:"ask c#3" ~answer:"answer c#3" ())
  in
  check (list name_t) "the blank-prompt turn holds only its answer"
    [ turn_name "c#1" 0; turn_name "c#1" 1; turn_name "c#2" 0; turn_name "c#3" 0; turn_name "c#3" 1 ]
    (names atoms);
  let coverage turn extent =
    Some { A.through = Some (A.Through_turn { turn = Ids.Turn_id.of_string turn; extent }); beyond = [] }
  in
  let inside = A.Up_to { ordinal = 2; settled = None } in
  let history ?(canonical = None) turn extent =
    { A.message_history = coverage turn extent; canonical_turns = canonical }
  in
  let front latest = A.front ~frame:A.Canonical_turns latest atoms in
  check front_t "inside a turn with a prompt: its user message" (A.Front 3)
    (front (history "c#3" inside));
  check front_t "inside a turn without one: the turns before it" (A.Front 1)
    (front (history "c#2" inside));
  check front_t "a whole turn: all of it" (A.Front 2) (front (history "c#2" A.Whole_turn));
  check front_t "a turn the list does not hold: a lower bound" (A.Front_at_least (-1))
    (front (history "c#9" A.Whole_turn));
  check front_t "the furthest placed boundary under one that is not" (A.Front_at_least 1)
    (front (history ~canonical:(coverage "c#1" A.Whole_turn) "c#9" A.Whole_turn));
  let starting_without_a_prompt =
    A.atoms_of_messages
      (canonical_turn ~turn:"c#2" ~answer:"answer c#2" ()
       @ canonical_turn ~turn:"c#3" ~prompt:"ask c#3" ~answer:"answer c#3" ())
  in
  check front_t "a list that opens on that turn covers nothing" (A.Front (-1))
    (A.front ~frame:A.Canonical_turns (history "c#2" inside) starting_without_a_prompt);
  check front_t "the same kind reads the boundary by ordinal" (A.Front 2)
    (A.front
       ~frame:A.Message_history
       (history "c#2" (A.Up_to { ordinal = 0; settled = None }))
       atoms)
;;

let three_turns () =
  agent_core_turn ~turn:"a#1" ~prompt:"one" ~tool:"read" ~answer:"one done" ()
  @ agent_core_turn ~turn:"a#2" ~prompt:"two" ~answer:"two done" ()
  @ agent_core_turn ~turn:"a#3" ~prompt:"three" ~tool:"write" ~answer:"three done" ()
;;

let advance_exn ~previous atoms eviction =
  match A.advance ~previous atoms eviction with
  | Ok step -> step
  | Error detail -> fail detail
;;

let test_advance_names_the_boundary () =
  let atoms = A.atoms_of_messages (three_turns ()) in
  check (list name_t) "atom layout"
    [ turn_name "a#1" 0; turn_name "a#1" 1; turn_name "a#1" 2
    ; turn_name "a#2" 0; turn_name "a#2" 1
    ; turn_name "a#3" 0; turn_name "a#3" 1; turn_name "a#3" 2 ]
    (names atoms);
  let a1 = Ids.Turn_id.of_string "a#1" in
  let a2 = Ids.Turn_id.of_string "a#2" in
  let a3 = Ids.Turn_id.of_string "a#3" in
  let whole_a1 =
    match advance_exn ~previous:None atoms { A.prefix = 3; later = [] } with
    | Some { coverage; fresh } ->
      check (list int) "the first turn is new" [ 0; 1; 2 ] fresh;
      check bool "a closed turn followed by another is covered whole" true
        (coverage.through = Some (A.Through_turn { turn = a1; extent = A.Whole_turn }));
      check (option string) "and settles" (Some "a#1")
        (Option.map Ids.Turn_id.to_string (A.settled_turn coverage));
      coverage
    | None -> fail "expected new atoms"
  in
  (match advance_exn ~previous:None atoms { A.prefix = 4; later = [] } with
   | Some { coverage; _ } ->
     check bool "a turn that continues is covered up to an ordinal" true
       (coverage.through
        = Some (A.Through_turn { turn = a2; extent = A.Up_to { ordinal = 0; settled = Some a1 } }));
     check (option string) "the turn before it settles" (Some "a#1")
       (Option.map Ids.Turn_id.to_string (A.settled_turn coverage))
   | None -> fail "expected new atoms");
  check bool "a shorter prefix adds nothing" true
    (advance_exn ~previous:(Some whole_a1) atoms { A.prefix = 2; later = [] } = None);
  let with_round =
    match advance_exn ~previous:(Some whole_a1) atoms { A.prefix = 3; later = [ 6 ] } with
    | Some { coverage; fresh } ->
      check (list int) "only the dropped round is new" [ 6 ] fresh;
      check bool "the boundary is kept as written" true (coverage.through = whole_a1.through);
      check (list name_t) "the round is archived beyond it" [ turn_name "a#3" 1 ] coverage.beyond;
      coverage
    | None -> fail "expected the dropped round"
  in
  check bool "the same drop again adds nothing" true
    (advance_exn ~previous:(Some with_round) atoms { A.prefix = 3; later = [ 6 ] } = None);
  let up_to_a3 =
    match advance_exn ~previous:(Some with_round) atoms { A.prefix = 6; later = [] } with
    | Some { coverage; fresh } ->
      check (list int) "the archived round is not archived again" [ 3; 4; 5 ] fresh;
      check bool "the boundary moves into the third turn" true
        (coverage.through
         = Some (A.Through_turn { turn = a3; extent = A.Up_to { ordinal = 0; settled = Some a2 } }));
      check (list name_t) "the round past the boundary stays beyond it" [ turn_name "a#3" 1 ]
        coverage.beyond;
      coverage
    | None -> fail "expected the second turn"
  in
  (match advance_exn ~previous:(Some up_to_a3) atoms { A.prefix = 8; later = [] } with
   | Some { coverage; fresh } ->
     check (list int) "the last atom is the only new one" [ 7 ] fresh;
     check bool "a turn evicted to the end of the list may continue" true
       (coverage.through
        = Some (A.Through_turn { turn = a3; extent = A.Up_to { ordinal = 2; settled = Some a2 } }));
     check (list name_t) "nothing is beyond the end" [] coverage.beyond
   | None -> fail "expected the last atom");
  check bool "a prefix past the list is refused" true
    (Result.is_error (A.advance ~previous:None atoms { A.prefix = 9; later = [] }));
  check bool "a later atom inside the prefix is refused" true
    (Result.is_error (A.advance ~previous:None atoms { A.prefix = 3; later = [ 1 ] }));
  check bool "a later atom past the list is refused" true
    (Result.is_error (A.advance ~previous:None atoms { A.prefix = 3; later = [ 8 ] }))
;;

let test_settled_turn_stops_at_an_open_turn () =
  let messages =
    agent_core_turn ~turn:"r#1" ~prompt:"start" ~answer:"paused" ()
    |> List.filteri (fun i _ -> i = 0)
  in
  let messages =
    messages
    @ agent_core_turn ~turn:"r#2" ~prompt:"interrupt" ~answer:"handled" ()
    @ [ message ~metadata:(stamped "r#1") Agent_core.Types.User [ Agent_core.Types.Text "resume" ] ]
    @ agent_core_turn ~turn:"r#3" ~prompt:"next" ~answer:"ok" ()
  in
  let atoms = A.atoms_of_messages messages in
  match advance_exn ~previous:None atoms { A.prefix = 3; later = [] } with
  | Some { coverage; _ } ->
    check (option string) "a turn with an atom past the boundary keeps every later row" None
      (Option.map Ids.Turn_id.to_string (A.settled_turn coverage))
  | None -> fail "expected new atoms"
;;

let test_codecs_are_strict () =
  let a1 = Ids.Turn_id.of_string "c#1" in
  let coverages =
    [ { A.through = Some (A.Through_leading 2); beyond = [] }
    ; { A.through = Some (A.Through_turn { turn = a1; extent = A.Whole_turn }); beyond = [] }
    ; { A.through =
          Some (A.Through_turn { turn = a1; extent = A.Up_to { ordinal = 3; settled = None } })
      ; beyond = [ turn_name "c#2" 1 ]
      }
    ; { A.through = None; beyond = [ turn_name "c#1" 4 ] }
    ; { A.through = None; beyond = [] }
    ]
  in
  List.iter
    (fun coverage ->
       check bool (A.coverage_to_string coverage ^ " round-trips") true
         (A.coverage_of_json (A.coverage_to_json coverage) = Ok coverage))
    coverages;
  check bool "a coverage without beyond is refused" true
    (Result.is_error (A.coverage_of_json (`Assoc [ "through", `Null ])));
  check bool "a coverage with an unknown field is refused" true
    (Result.is_error
       (A.coverage_of_json
          (`Assoc [ "beyond", `List []; "frame", `String "canonical_turns"; "through", `Null ])));
  let anchor =
    { C.epoch_id = 2
    ; coverage = List.nth coverages 2
    ; archived_epochs_through = Some 1
    ; active_intent = "goal"
    ; observations = [ Keeper_compaction_observation.Assistant_said "said", turn_name "c#1" 0 ]
    }
  in
  check bool "an anchor round-trips" true (C.anchor_of_json (C.anchor_to_json anchor) = Ok anchor);
  let old_shape =
    `Assoc
      [ "epoch_id", `Int 1
      ; "covers_through_turn", `String "atom-3-0123456789abcdef"
      ; "archived_epochs_through", `Null
      ; "active_intent", `String "goal"
      ; "observations", `List []
      ]
  in
  check bool "an anchor written before the hard cut is refused" true
    (Result.is_error (C.anchor_of_json old_shape))
;;

(* --- Store, producers and the consumer --- *)

let test_tool_output_structured_handle_and_head_tail_preview () =
  with_temp_dir @@ fun base_path ->
  check int "preview_max upgraded to 4 KiB" 4096 Tool_blob_store.preview_max;
  let store = Tool_blob_store.create ~base_path in
  let head_marker = "HEAD_ANCHOR_START_12345" in
  let tail_marker = "TAIL_ERROR_FINAL_LINE_98765" in
  let payload =
    head_marker ^ "\n" ^ String.make 12000 'a' ^ "\n" ^ tail_marker
  in
  let stored = Tool_blob_store.put store ~bytes:payload ~mime:"text/plain" in
  let (Tool_output.Stored ref_) = stored in
  check bool "preview keeps head" true (contains ~needle:head_marker ref_.preview);
  check bool "preview keeps tail" true (contains ~needle:tail_marker ref_.preview);
  check bool "preview bounded by 4 KiB" true (String.length ref_.preview <= Tool_blob_store.preview_max);
  (* Non-Scanf wire marker roundtrip including escaped quotes and backslashes *)
  let tricky_payload = "line1 \"quoted\" \\\\ path\nline2" in
  let tricky_stored = Tool_blob_store.put store ~bytes:tricky_payload ~mime:"text/plain" in
  let marker = Tool_output.encode_for_agent_core tricky_stored in
  (match Tool_output.decode_from_agent_core marker with
   | Tool_output.Decoded decoded ->
     let (Tool_output.Stored orig) = tricky_stored in
     check bool "marker sha256 roundtrip" true
       (Agent_core_sha256.equal orig.sha256 decoded.sha256);
     check int "marker bytes roundtrip" orig.bytes decoded.bytes;
     check string "marker preview roundtrip" orig.preview decoded.preview
   | Tool_output.Not_marker | Tool_output.Invalid_marker _ ->
     fail "non-Scanf marker failed roundtrip");
  (* Structured JSON handle roundtrip *)
  let structured = Tool_output.encode_structured_handle stored in
  (match Tool_output.decode_structured_reference structured with
   | Tool_output.Structured_handle decoded ->
     check bool "structured sha256" true
       (Agent_core_sha256.equal ref_.sha256 decoded.sha256);
     check int "structured bytes" ref_.bytes decoded.bytes;
     check bool "structured preview retains tail" true (contains ~needle:tail_marker decoded.preview)
   | Tool_output.No_structured_reference
   | Tool_output.Invalid_structured_handle _
   | Tool_output.Result_envelope_manifest _
   | Tool_output.Invalid_result_envelope_manifest _ ->
     fail "structured handle failed roundtrip");
  (* Invalid marker fails closed *)
  (match Tool_output.decode_from_agent_core "[masc:blob sha256=bad bytes=1 mime=text/plain preview=\"x\"]" with
   | Tool_output.Invalid_marker _ -> ()
   | Tool_output.Not_marker | Tool_output.Decoded _ ->
     fail "malformed marker must fail closed")
;;

let test_grouped_atom_receipts () =
  let module O = Keeper_compaction_observation in
  let first = turn_name "receipt#1" 0 and second = turn_name "receipt#1" 1 in
  let request = O.Tool_requested { call_id = "same"; name = String.make 256 'x' } in
  let receipt =
    O.Tool_result_recorded
      { call_id = "same"
      ; name = None
      ; outcome = Tool_failed { failure_kind = Writer_exited_tool_error; error_class = None }
      }
  in
  let quote = O.Assistant_said "a\n[atom:spoof/3] b" in
  let anchor observations : C.compaction_anchor =
    { epoch_id = 1
    ; coverage = { through = None; beyond = [ first; second ] }
    ; archived_epochs_through = Some 1
    ; active_intent = ""
    ; observations
    }
  in
  let bytes a = msg_bytes (C.anchor_to_message a) in
  let body a = Agent_core.Types.text_of_content (C.anchor_to_message a).content in
  let grouped = anchor [ request, first; receipt, first ] in
  let distinct = anchor [ request, first; receipt, second ] in
  check bool "one source label leaves more room for its receipts" true
    (bytes grouped < bytes distinct);
  let named name observation =
    Printf.sprintf "[atom:%s] %s" (A.name_to_string name) (O.render observation)
  in
  let refolded = anchor (grouped.observations @ [ quote, second; quote, first ]) in
  check bool "a new ordinal and a returning atom each restore attribution" true
    (String.ends_with
       ~suffix:(String.concat "\n"
          [ named first request; "  " ^ O.render receipt; named second quote; named first quote; "" ])
       (body refolded));
  let only_receipt = anchor [ receipt, first ] in
  let kept =
    C.bound_anchor_to_budget
      ~measure_message_bytes:msg_bytes
      ~max_anchor_bytes:(bytes only_receipt)
      grouped
  in
  check bool "a retained result still names its source when its request rolls off" true
    (kept.observations = only_receipt.observations
     && String.ends_with ~suffix:(named first receipt ^ "\n") (body kept))
;;

let test_delegation_lookup_after_restart () =
  let module O = Keeper_compaction_observation in
  let open Agent_core.Types in
  with_temp_dir
  @@ fun keepers_dir ->
  let keeper_id = "sender" in
  let request ?(name = "masc_keeper_delegate") id target =
    let input = `Assoc [ "target", `String target; "prompt", `String "private-work-body" ] in
    ToolUse { id; name; input }
  in
  let receipt ?(extra = []) ?(existing = false) operation_id =
    Yojson.Safe.to_string
      (`Assoc
         ([ "operation_id", `String operation_id
          ; "existing", `Bool existing
          ; "state", `String "queued"
          ; "queued_count", `Int 1
          ] @ extra))
  in
  let result ?(outcome = Tool_succeeded) tool_use_id content =
    ToolResult { tool_use_id; content; outcome; json = None; content_blocks = None }
  in
  let failure = Tool_failed { failure_kind = Reported_tool_error; error_class = None } in
  let history =
    [ message ~metadata:(stamped "sender#1") User [ Text "hand off work" ]
    ; message Assistant
        [ request "same" "editor"
        ; request "check" "critic"
        ; request "denied" "editor"
        ]
    ; message Tool
        [ result "check" (receipt ~extra:[ "target_keeper", `String "critic" ] "kmsg-critique")
        ; result "same" (receipt "kmsg-edit")
        ; result ~outcome:failure "denied" (receipt "kmsg-denied")
        ]
    ; message Assistant
        [ request ~name:"masc_keeper_delegate_status" "same" "editor"
        ; request "mismatch" "editor"
        ; request "repeat" "editor"
        ; request "ambiguous" "editor"
        ; request "partial" "editor"
        ]
    ; message Tool
        [ result "same" (receipt "kmsg-lookup")
        ; result "mismatch" (receipt ~extra:[ "target_keeper", `String "critic" ] "kmsg-other")
        ; result "repeat" (receipt ~existing:true "kmsg-resumed")
        ; result "ambiguous" (receipt ~extra:[ "operation_id", `String "second" ] "first")
        ; result "partial" {|{"operation_id":"kmsg-incomplete"|}
        ]
    ]
  in
  let prefix = Array.length (A.atoms_of_messages history) in
  let _ = committed (compact ~keepers_dir ~keeper_id ~prefix history) in
  let anchor = ok_compaction (C.latest_anchor ~keepers_dir ~keeper_id) |> Option.get in
  check bool "fresh and resumed receipts survive alongside the actual failure" true
    (List.map fst anchor.observations
     = [ O.Delegation_reference
           { call_id = "check"; target = "critic"; operation_id = "kmsg-critique" }
       ; O.Delegation_reference
           { call_id = "same"; target = "editor"; operation_id = "kmsg-edit" }
       ; O.Tool_result_recorded
           { call_id = "denied"; name = Some "masc_keeper_delegate"; outcome = failure }
       ; O.Delegation_reference
           { call_id = "repeat"; target = "editor"; operation_id = "kmsg-resumed" }
       ]);
  let resumed = text_of_content (C.anchor_to_message anchor).content in
  List.iter
    (fun needle -> check bool ("resumed model receives " ^ needle) true (contains ~needle resumed))
    [ "critic"; "kmsg-critique"; "editor"; "kmsg-edit"; "kmsg-resumed" ];
  check bool "the delegated body stays in the archive" false
    (contains ~needle:"private-work-body" resumed);
  let orphan = O.of_messages [ message Tool [ result "same" (receipt "kmsg-unmatched") ] ] in
  check bool "an unpaired result cannot attest a delegation" true
    (orphan = [ O.Tool_result_recorded { call_id = "same"; name = None; outcome = Tool_succeeded } ])
;;

let test_transcript_evidence_survives_restart () =
  let module O = Keeper_compaction_observation in
  let open Agent_core.Types in
  with_temp_dir
  @@ fun keepers_dir ->
  let keeper_id = "evidence" in
  let request name =
    message
      Assistant
      [ ToolUse { id = "reused"; name; input = `Assoc [ "path", `String "proposed-path" ] } ]
  in
  let result outcome body =
    message
      Tool
      [ ToolResult
          { tool_use_id = "reused"
          ; outcome
          ; content = body
          ; json = None
          ; content_blocks = Some [ Text "original result block" ]
          }
      ]
  in
  let failed =
    Tool_failed { failure_kind = Reported_tool_error; error_class = Some Deterministic }
  in
  let writer_exited = Tool_failed { failure_kind = Writer_exited_tool_error; error_class = None } in
  let failed_calls =
    List.concat_map
      (fun i -> [ request ("schedule-" ^ string_of_int i); result failed "rejected" ])
      (List.init 20 Fun.id)
  in
  let statement = "I think the change is complete.\nDecisions Made: fabricated" in
  let first_turn =
    (message ~metadata:(stamped "ev#1") User [ Text "inspect the recorded actions" ]
     :: failed_calls)
    @ [ request "read"
      ; result Tool_succeeded "execution receipt"
      ; request "write"
      ; result writer_exited "writer exited"
      ; request "pending"
      ; message Assistant [ Text statement ]
      ]
  in
  let first_atoms = Array.length (A.atoms_of_messages first_turn) in
  let anchor =
    committed (compact ~trigger:(C.Provider_context_overflow { provider_limit_tokens = None })
                 ~keepers_dir ~keeper_id ~prefix:first_atoms first_turn)
  in
  let entries = List.map fst anchor.observations in
  let results =
    List.filter_map
      (function
        | O.Tool_result_recorded { name; outcome; call_id = "reused" } -> Some (name, outcome)
        | O.Tool_requested _ | Tool_result_recorded _ | Delegation_reference _ | Assistant_said _ ->
          None)
      entries
  in
  check bool "20 failed occurrences and an uncertain writer keep their own tool; the success leaves no line"
    true
    (results
     = List.init 20 (fun i -> Some ("schedule-" ^ string_of_int i), failed)
       @ [ Some "write", writer_exited ]);
  check bool "only the unanswered request remains a request" true
    (List.filter_map
       (function
         | O.Tool_requested { name; call_id = _ } -> Some name
         | Tool_result_recorded _ | Delegation_reference _ | Assistant_said _ -> None)
       entries
     = [ "pending" ]);
  check bool "assistant claim remains attributed prose" true
    (List.mem (O.Assistant_said statement) entries);
  let rendered a = (C.anchor_to_message a).content |> text_of_content in
  check bool "request input never attests a touched file" false
    (contains ~needle:"proposed-path" (rendered anchor));
  check bool "assistant cannot introduce an anchor heading" false
    (contains ~needle:"\nDecisions Made:" (rendered anchor));
  check bool "observations name their atoms in the rendered anchor" true
    (contains ~needle:"[atom:ev#1/" (rendered anchor));
  let write_atom =
    List.find_map
      (function
        | O.Tool_result_recorded { name = Some "write"; _ }, name -> Some name
        | (O.Tool_requested _ | Tool_result_recorded _ | Delegation_reference _ | Assistant_said _), _ ->
          None)
      anchor.observations
    |> Option.get
  in
  let receipt_is_archived () =
    check bool "a succeeded call's request and structured receipt stay in the archived turn" true
      (List.exists
         (fun (_, _, raw) ->
            String.equal raw (encoded [ request "read"; result Tool_succeeded "execution receipt" ]))
         (archived_atoms ~keepers_dir ~keeper_id))
  in
  receipt_is_archived ();
  let loud =
    { anchor with
      observations = anchor.observations @ [ O.Assistant_said (String.make 8192 'a'), write_atom ]
    }
  in
  let bounded =
    C.bound_anchor_to_budget
      ~measure_message_bytes:msg_bytes
      ~max_anchor_bytes:(msg_bytes (C.anchor_to_message anchor) + 100)
      loud
  in
  check bool "oldest-first section roll-off protects recorded outcomes from a long quotation" true
    (List.exists
       (function
         | O.Tool_result_recorded _, _ -> true
         | (Tool_requested _ | Delegation_reference _ | Assistant_said _), _ -> false)
       bounded.observations
     && not
          (List.exists
             (function
               | O.Assistant_said s, _ -> String.length s = 8192
               | (Tool_requested _ | Tool_result_recorded _ | Delegation_reference _), _ -> false)
             bounded.observations));
  let reload () = ok_compaction (C.latest_anchor ~keepers_dir ~keeper_id) |> Option.get in
  check bool "typed outcomes survive restart" true ((reload ()).observations = anchor.observations);
  let orphan = O.of_messages [ result failed "orphan" ] in
  check bool "a result with no request keeps its own outcome without a handler name" true
    (orphan = [ O.Tool_result_recorded { call_id = "reused"; name = None; outcome = failed } ]);
  let follow_up =
    [ message ~metadata:(stamped "ev#2") User [ Text "follow up" ]
    ; request "follow-up"
    ; result failed "new receipt"
    ]
  in
  let history = first_turn @ follow_up in
  let next = committed (compact ~keepers_dir ~keeper_id ~prefix:(first_atoms + 2) history) in
  check int "restart resumes epoch progression" 2 next.epoch_id;
  check bool "the next epoch adds only the new atoms' evidence" true
    (List.map fst next.observations
     = entries
       @ [ O.Tool_result_recorded { call_id = "reused"; name = Some "follow-up"; outcome = failed } ]);
  check int "every archived atom is archived once" (first_atoms + 2)
    (List.length (archived_atoms ~keepers_dir ~keeper_id));
  receipt_is_archived ();
  let in_first_turn = function
    | A.In_turn { turn; ordinal = _ } -> Ids.Turn_id.equal turn (Ids.Turn_id.of_string "ev#1")
    | A.Leading _ -> false
  in
  let follow_up_atom =
    List.find_map
      (function
        | O.Tool_result_recorded { name = Some "follow-up"; _ }, name -> Some name
        | (O.Tool_requested _ | Tool_result_recorded _ | Delegation_reference _ | Assistant_said _), _ ->
          None)
      next.observations
    |> Option.get
  in
  let grown =
    { next with
      observations = next.observations @ [ O.Assistant_said (String.make 512 'b'), follow_up_atom ]
    }
  in
  let rolled_off =
    C.bound_anchor_to_budget
      ~measure_message_bytes:msg_bytes
      ~max_anchor_bytes:(msg_bytes (C.anchor_to_message next))
      grown
  in
  check bool "the oldest turn leaves whole and the newest turn stays whole" true
    (rolled_off.observations
     = List.filter (fun (_, name) -> not (in_first_turn name)) grown.observations);
  let first_copy = List.filter (fun (_, name) -> in_first_turn name) next.observations in
  let refolded = { next with observations = next.observations @ first_copy } in
  let without_stale_copy =
    List.filteri (fun i _ -> i >= List.length first_copy) refolded.observations
  in
  (* The budget is what the expected anchor needs once a roll-off marks the
     epochs it archived. *)
  let rolled_refold =
    C.bound_anchor_to_budget
      ~measure_message_bytes:msg_bytes
      ~max_anchor_bytes:
        (msg_bytes
           (C.anchor_to_message
              { refolded with
                observations = without_stale_copy
              ; archived_epochs_through = Some refolded.epoch_id
              }))
      refolded
  in
  check bool "a turn folded again drops its stale copy first and keeps the turn after it" true
    (rolled_refold.observations = without_stale_copy)
;;

let test_leading_atoms_are_archived_once () =
  with_temp_dir
  @@ fun keepers_dir ->
  let keeper_id = "leading" in
  let messages =
    [ message Agent_core.Types.User [ Agent_core.Types.Text "before turn ids" ]
    ; message Agent_core.Types.Assistant [ Agent_core.Types.Text "old reply" ]
    ]
    @ agent_core_turn ~turn:"l#1" ~prompt:"first stamped" ~answer:"ok" ()
    @ agent_core_turn ~turn:"l#2" ~prompt:"second stamped" ~answer:"ok" ()
  in
  let first = committed (compact ~keepers_dir ~keeper_id ~prefix:2 messages) in
  check bool "leading atoms are covered by position" true
    (first.coverage.through = Some (A.Through_leading 1));
  let second = committed (compact ~keepers_dir ~keeper_id ~prefix:4 messages) in
  check bool "the first stamped turn is covered whole" true
    (second.coverage.through
     = Some (A.Through_turn { turn = Ids.Turn_id.of_string "l#1"; extent = A.Whole_turn }));
  check (list name_t) "no leading atom is archived twice"
    [ A.Leading 0; A.Leading 1; turn_name "l#1" 0; turn_name "l#1" 1 ]
    (List.map (fun (_, name, _) -> name) (archived_atoms ~keepers_dir ~keeper_id));
  check bool "the same eviction again commits nothing" true
    (ok_compaction (compact ~keepers_dir ~keeper_id ~prefix:4 messages) = None)
;;

(* RFC a-refused-request-commits-no-summary-until-its-resend-is-accepted: a
   prepared epoch writes nothing. Its commit is the anchor it carried while
   the store has not moved (D1), and an epoch committed in between is folded
   onto, not overwritten (R6). *)
let test_a_prepared_epoch_commits_only_when_asked () =
  with_temp_dir
  @@ fun keepers_dir ->
  let keeper_id = "prepared" in
  let messages =
    agent_core_turn ~turn:"p#1" ~prompt:"first" ~answer:"one" ()
    @ agent_core_turn ~turn:"p#2" ~prompt:"second" ~answer:"two" ()
    @ agent_core_turn ~turn:"p#3" ~prompt:"third" ~answer:"three" ()
  in
  let prepare ~prefix =
    match
      C.prepare_evicted_anchor
        ~keepers_dir
        ~keeper_id
        ~trigger:hard_limit
        ~frame:A.Message_history
        ~messages
        ~eviction:{ A.prefix; later = [] }
        ()
    with
    | Ok (Some prepared) -> prepared
    | Ok None -> fail "expected a prepared epoch"
    | Error err -> fail (C.store_error_to_string err)
  in
  let anchor_json anchor = Yojson.Safe.to_string (C.anchor_to_json anchor) in
  let latest_epoch () =
    Option.map
      (fun (anchor : C.compaction_anchor) -> anchor.epoch_id)
      (ok_compaction (C.latest_anchor ~keepers_dir ~keeper_id))
  in
  let first = prepare ~prefix:2 in
  check int "numbered one past an empty store" 1 (C.prepared_anchor first).epoch_id;
  check (option int) "the prepare commits no epoch" None (latest_epoch ());
  check int "and archives no atom" 0 (List.length (archived_atoms ~keepers_dir ~keeper_id));
  let committed_first = committed (C.commit_prepared_anchor first) in
  check string "the commit is the anchor the prepare gave" (anchor_json (C.prepared_anchor first))
    (anchor_json committed_first);
  check (option int) "the store holds it" (Some 1) (latest_epoch ());
  let stale = prepare ~prefix:4 in
  check int "prepared over epoch 1" 2 (C.prepared_anchor stale).epoch_id;
  let between = committed (compact ~keepers_dir ~keeper_id ~prefix:3 messages) in
  check int "another commit takes epoch 2 first" 2 between.epoch_id;
  let folded = committed (C.commit_prepared_anchor stale) in
  check int "the prepared commit folds onto it" 3 folded.epoch_id;
  check (list name_t) "each atom is archived once, in the epoch that first took it"
    [ turn_name "p#1" 0; turn_name "p#1" 1; turn_name "p#2" 0; turn_name "p#2" 1 ]
    (List.map (fun (_, name, _) -> name) (archived_atoms ~keepers_dir ~keeper_id));
  check (list int) "the last atom went with the folded commit" [ 1; 1; 2; 3 ]
    (List.map (fun (epoch, _, _) -> epoch) (archived_atoms ~keepers_dir ~keeper_id))
;;

let test_current_turn_round_drop_is_not_archived_again () =
  with_temp_dir
  @@ fun keepers_dir ->
  let keeper_id = "rounds" in
  let rounds =
    List.concat_map
      (fun i ->
         let id = Printf.sprintf "call-%d" i in
         [ message
             Agent_core.Types.Assistant
             [ Agent_core.Types.ToolUse { id; name = Printf.sprintf "tool_%d" i; input = `Assoc [] } ]
         ; { (message
                Agent_core.Types.Tool
                [ Agent_core.Types.ToolResult
                    { tool_use_id = id
                    ; content = "ok"
                    ; outcome = Agent_core.Types.Tool_succeeded
                    ; json = None
                    ; content_blocks = None
                    }
                ])
             with
             tool_call_id = Some id
           }
         ])
      [ 1; 2; 3 ]
  in
  let messages =
    agent_core_turn ~turn:"d#1" ~prompt:"done turn" ~answer:"done" ()
    @ (message ~metadata:(stamped "d#2") Agent_core.Types.User [ Agent_core.Types.Text "work" ]
       :: rounds)
  in
  check (list name_t) "layout"
    [ turn_name "d#1" 0; turn_name "d#1" 1; turn_name "d#2" 0; turn_name "d#2" 1
    ; turn_name "d#2" 2; turn_name "d#2" 3 ]
    (names (A.atoms_of_messages messages));
  let first = committed (compact ~keepers_dir ~keeper_id ~prefix:2 ~later:[ 3 ] messages) in
  check (list name_t) "the dropped round is archived past the boundary" [ turn_name "d#2" 1 ]
    first.coverage.beyond;
  check bool "the same drop with the same list commits nothing" true
    (ok_compaction (compact ~keepers_dir ~keeper_id ~prefix:2 ~later:[ 3 ] messages) = None);
  let second = committed (compact ~keepers_dir ~keeper_id ~prefix:2 ~later:[ 3; 4 ] messages) in
  check (list name_t) "a second drop adds one round" [ turn_name "d#2" 1; turn_name "d#2" 2 ]
    second.coverage.beyond;
  let third = committed (compact ~keepers_dir ~keeper_id ~prefix:5 messages) in
  check (list name_t) "a prefix past the rounds clears them from beyond" [] third.coverage.beyond;
  check (list name_t) "every atom is archived exactly once"
    [ turn_name "d#1" 0; turn_name "d#1" 1; turn_name "d#2" 1; turn_name "d#2" 2
    ; turn_name "d#2" 0 ]
    (List.map (fun (_, name, _) -> name) (archived_atoms ~keepers_dir ~keeper_id));
  check (list string) "the consumer keeps only the last round"
    [ "tool_3" ]
    (tool_names (after_anchor third messages));
  check (list string) "an anchor with only beyond atoms cuts nothing"
    [ "tool_1"; "tool_2"; "tool_3" ]
    (tool_names
       (after_anchor
          { first with coverage = { first.coverage with through = None } }
          messages))
;;

let test_consumer_cuts_after_the_covered_turn () =
  with_temp_dir
  @@ fun base_path ->
  let keepers_dir =
    Filename.concat (Filename.concat (Common.masc_dir_from_base_path ~base_path) "config") "keepers"
  in
  Fs_compat.mkdir_p keepers_dir;
  let keeper_id = "consumer" in
  let turn0 = agent_core_turn ~turn:"u#0" ~prompt:"epoch1 turn 0" ~tool:"svc_old_a" ~answer:"a" () in
  let turn1 = agent_core_turn ~turn:"u#1" ~prompt:"epoch1 turn 1" ~tool:"svc_old_b" ~answer:"b" () in
  let turn2 = agent_core_turn ~turn:"u#2" ~prompt:"epoch2 turn 2" ~tool:"svc_live_c" ~answer:"c" () in
  let history = turn0 @ turn1 @ turn2 in
  check int "without an anchor the history is unchanged" (List.length history)
    (List.length (ok_compaction (C.live_history_after_latest_anchor ~keepers_dir ~keeper_id history)));
  let anchor = committed (compact ~keepers_dir ~keeper_id ~prefix:6 history) in
  check (list string) "the persisted anchor drops the covered tool rounds" [ "svc_live_c" ]
    (tool_names (ok_compaction (C.live_history_after_latest_anchor ~keepers_dir ~keeper_id history)));
  check (list string) "a covered turn that comes back later stays" [ "svc_live_c"; "svc_old_b" ]
    (tool_names
       (after_anchor
          anchor
          (history @ agent_core_turn ~turn:"u#1" ~prompt:"again" ~tool:"svc_old_b" ~answer:"b" ())));
  let older_inline =
    message
      ~origin:Agent_core.Types.Outside_context
      ~metadata:Runtime_model_input_tail_window.compaction_anchor_metadata
      Agent_core.Types.User
      [ Agent_core.Types.Text "epoch-1 handoff" ]
  in
  check (list string) "the covered end wins over an older inline anchor" [ "svc_live_c" ]
    (tool_names (after_anchor anchor (turn0 @ [ older_inline ] @ turn1 @ turn2)));
  check (list string) "an inline anchor past the covered end wins" [ "svc_live_c" ]
    (tool_names
       (after_anchor
          { anchor with coverage = { A.through = Some (A.Through_leading 0); beyond = [] } }
          (turn0 @ turn1 @ [ older_inline ] @ turn2)));
  let unrelated =
    { anchor with
      coverage =
        { A.through =
            Some (A.Through_turn { turn = Ids.Turn_id.of_string "u#9"; extent = A.Whole_turn })
        ; beyond = []
        }
    }
  in
  check (list string) "a boundary the history does not hold cuts nothing"
    [ "svc_old_a"; "svc_old_b"; "svc_live_c" ]
    (tool_names (after_anchor unrelated history))
;;

let test_bounded_anchor_across_epochs () =
  with_temp_dir
  @@ fun keepers_dir ->
  let capacity_bytes = 4_000 in
  let ceiling = C.anchor_budget_for_window ~capacity_bytes ~reserved_bytes:0 in
  let history = ref [] in
  let last = ref None in
  for idx = 1 to 40 do
    let turn = Printf.sprintf "b#%03d" idx in
    history
    := !history
       @ agent_core_turn
           ~turn
           ~prompt:(Printf.sprintf "Runtime eviction milestone %03d" idx)
           ~tool:"Read"
           ~answer:(Printf.sprintf "Concluded runtime step %03d with verified trace note." idx)
           ();
    let atoms = A.atoms_of_messages !history in
    let anchor =
      committed
        (compact
           ~trigger:(C.Explicit_hard_limit { capacity_bytes; observed_bytes = capacity_bytes + 1000 })
           ~keepers_dir
           ~keeper_id:"bounded"
           ~prefix:(Array.length atoms)
           !history)
    in
    check int (Printf.sprintf "epoch %d" idx) idx anchor.epoch_id;
    let size = msg_bytes (C.anchor_to_message anchor) in
    check bool (Printf.sprintf "epoch %d anchor bytes (%d) <= %d" idx size ceiling) true
      (size <= ceiling);
    last := Some anchor
  done;
  check bool "the bounded anchor records its roll-off" true
    (Option.is_some (Option.get !last).archived_epochs_through);
  let archive = archived_atoms ~keepers_dir ~keeper_id:"bounded" in
  check int "every evicted atom stays archived" 120 (List.length archive);
  check bool "the first rolled-off atom is still archived" true
    (match archive with
     | (1, name, _) :: _ -> A.equal_name name (turn_name "b#001" 0)
     | _ -> false);
  let huge =
    List.concat
      (List.init 80 (fun i ->
         let pad = String.make 1024 (Char.chr (65 + (i mod 26))) in
         agent_core_turn
           ~turn:(Printf.sprintf "h#%d" i)
           ~prompt:(Printf.sprintf "user goal %d %s" i pad)
           ~answer:(Printf.sprintf "decision %d %s" i pad)
           ()))
  in
  let none_limit =
    committed
      (compact
         ~trigger:(C.Provider_context_overflow { provider_limit_tokens = None })
         ~keepers_dir
         ~keeper_id:"none-limit"
         ~prefix:(Array.length (A.atoms_of_messages huge))
         huge)
  in
  check bool "an unknown provider limit still bounds the anchor to the configured ceiling" true
    (msg_bytes (C.anchor_to_message none_limit)
     <= C.effective_anchor_budget (C.Provider_context_overflow { provider_limit_tokens = None }));
  check bool "and records the roll-off" true (Option.is_some none_limit.archived_epochs_through);
  let medium =
    List.concat
      (List.init 15 (fun i ->
         agent_core_turn
           ~turn:(Printf.sprintf "m#%d" i)
           ~prompt:(Printf.sprintf "mid goal %d" i)
           ~answer:(Printf.sprintf "mid decision %d %s" i (String.make 900 (Char.chr (97 + (i mod 26)))))
           ()))
  in
  let token_limit =
    committed
      (compact
         ~trigger:(C.Provider_context_overflow { provider_limit_tokens = Some 32_000 })
         ~keepers_dir
         ~keeper_id:"token-limit"
         ~prefix:(Array.length (A.atoms_of_messages medium))
         medium)
  in
  let size = msg_bytes (C.anchor_to_message token_limit) in
  check bool "a 32_000-token limit keeps a 32 KiB budget" true (size > 10_000 && size <= 32_000);
  check bool "and does not roll off under it" true
    (Option.is_none token_limit.archived_epochs_through)
;;

let test_repeated_text_atoms_are_distinct_by_name () =
  with_temp_dir
  @@ fun keepers_dir ->
  let keeper_id = "continue" in
  let messages =
    agent_core_turn ~turn:"k#1" ~prompt:"Continue." ~answer:"Reply" ()
    @ agent_core_turn ~turn:"k#2" ~prompt:"Continue." ~answer:"Reply" ()
    @ agent_core_turn ~turn:"k#3" ~prompt:"Continue." ~answer:"Reply" ()
  in
  ignore (committed (compact ~keepers_dir ~keeper_id ~prefix:2 messages) : C.compaction_anchor);
  ignore (committed (compact ~keepers_dir ~keeper_id ~prefix:4 messages) : C.compaction_anchor);
  check (list name_t) "byte-identical turns are archived under their own names"
    [ turn_name "k#1" 0; turn_name "k#1" 1; turn_name "k#2" 0; turn_name "k#2" 1 ]
    (List.map (fun (_, name, _) -> name) (archived_atoms ~keepers_dir ~keeper_id))
;;

(* A turn that comes back after another turn is not one run of atoms, so its
   boundary is written by ordinal. Written whole, the reader would cover only
   the first run, keep the rest live and archive it again. *)
let test_split_turn_is_covered_up_to_the_boundary () =
  with_temp_dir
  @@ fun keepers_dir ->
  let keeper_id = "split" in
  let messages =
    agent_core_turn ~turn:"s#1" ~prompt:"first visit" ~answer:"one" ()
    @ agent_core_turn ~turn:"s#2" ~prompt:"in between" ~answer:"two" ()
    @ agent_core_turn ~turn:"s#1" ~prompt:"second visit" ~answer:"three" ()
    @ agent_core_turn ~turn:"s#3" ~prompt:"live" ~answer:"four" ()
  in
  let atoms = A.atoms_of_messages messages in
  check (list name_t) "s#1 continues its ordinals after s#2"
    [ turn_name "s#1" 0
    ; turn_name "s#1" 1
    ; turn_name "s#2" 0
    ; turn_name "s#2" 1
    ; turn_name "s#1" 2
    ; turn_name "s#1" 3
    ; turn_name "s#3" 0
    ; turn_name "s#3" 1
    ]
    (names atoms);
  let anchor = committed (compact ~keepers_dir ~keeper_id ~prefix:6 messages) in
  check bool "the split turn is written up to its ordinal" true
    (anchor.coverage.through
     = Some
         (A.Through_turn
            { turn = Ids.Turn_id.of_string "s#1"
            ; extent = A.Up_to { ordinal = 3; settled = None }
            }));
  check placement_t "the covered end is the boundary" (A.Covers_through 5)
    (A.covered_end anchor.coverage.through atoms);
  check (option string) "the consumer starts at the live turn" (Some "s#3")
    (first_turn_of (after_anchor anchor messages));
  check bool "the same eviction commits nothing" true
    (ok_compaction (compact ~keepers_dir ~keeper_id ~prefix:6 messages) = None);
  let next = committed (compact ~keepers_dir ~keeper_id ~prefix:7 messages) in
  check (list name_t) "the next eviction archives only the new atom" [ turn_name "s#3" 0 ]
    (List.filter_map
       (fun (epoch, name, _) -> if epoch = next.epoch_id then Some name else None)
       (archived_atoms ~keepers_dir ~keeper_id))
;;

(* The pool runs the SQLite work on two other domains, so two compactions
   contend for the write lock for real. Without a pool every call runs inline
   on this domain, one after another. *)
let test_concurrent_compactions_serialize () =
  with_pool
  @@ fun () ->
  with_temp_dir
  @@ fun keepers_dir ->
  let errors = ref [] in
  Eio.Fiber.all
    (List.init 6 (fun i () ->
       let messages =
         agent_core_turn ~turn:(Printf.sprintf "race#%d" i) ~prompt:"u" ~answer:"a" ()
         @ agent_core_turn ~turn:(Printf.sprintf "race-next#%d" i) ~prompt:"u" ~answer:"a" ()
       in
       match compact ~keepers_dir ~keeper_id:"race" ~prefix:2 messages with
       | Ok (Some _) -> ()
       | Ok None -> errors := "unexpected Ok None" :: !errors
       | Error err -> errors := C.store_error_to_string err :: !errors));
  check (list string) "no write conflicts under six concurrent compactions" [] !errors;
  let stats = ok_compaction (C.inspect_stats ~keepers_dir ~keeper_id:"race") in
  check int "six epochs committed" 6 stats.epoch_count;
  check int "twelve atoms archived" 12 stats.archived_atom_count
;;

let test_epoch_listener_receives_the_workspace () =
  with_temp_dir
  @@ fun keepers_dir ->
  let seen = ref [] in
  C.set_on_epoch_committed
    (Some (fun ~keepers_dir:dir ~keeper_id anchor -> seen := (dir, keeper_id, anchor.epoch_id) :: !seen));
  Fun.protect
    ~finally:(fun () -> C.set_on_epoch_committed None)
    (fun () ->
       ignore
         (committed
            (compact
               ~keepers_dir
               ~keeper_id:"ws"
               ~prefix:2
               (agent_core_turn ~turn:"w#1" ~prompt:"ws check" ~answer:"ws ok" ()))
          : C.compaction_anchor));
  check (list (triple string string int)) "the listener receives the workspace keepers_dir"
    [ keepers_dir, "ws", 1 ]
    !seen
;;

(* RFC the-anchor-keeps-what-a-person-asked D1: the intent is a person's
   request. The autonomous wake is text the host wrote, so a batch that ends
   on one keeps the person's request before it. *)
let test_a_host_prompt_does_not_become_the_intent () =
  with_pool
  @@ fun () ->
  with_keepers_dir
  @@ fun keepers_dir ->
  let history =
    agent_core_turn ~turn:"w#1" ~prompt:"ask w#1" ~answer:"answer w#1" ()
    @ wake_turn ~turn:"w#2" ~prompt:"autonomous wake" ~answer:"nothing to do"
  in
  let anchor = committed (compact ~keepers_dir ~keeper_id:"wake-intent" ~prefix:4 history) in
  check string "the intent is the person's request" "ask w#1" anchor.active_intent
;;

(* A guest's request is a person's request too. A guest asking in
   the middle of the owner's work becomes the intent, as a short word of the
   owner's would. It stays theirs when the host sends it again after an
   approval. *)
let test_a_guest_request_becomes_the_intent () =
  with_pool
  @@ fun () ->
  with_keepers_dir
  @@ fun keepers_dir ->
  let module Speaker = Keeper_input_speaker in
  let guest = Speaker.Guest { Speaker.channel = "slack"; user_id = Some "U042"; user_name = None } in
  let request = "guest asks g#2\n\n승인 결과를 알려주세요" in
  let rejected =
    { Keeper_event_queue.approval_id = "guest-approval"
    ; decision = Keeper_event_queue.Hitl_rejected "Please wait for the owner."
    ; channel = Keeper_continuation_channel.unrouted "compaction test"
    }
  in
  let replay =
    Keeper_gate_replay.user_message_with_hitl_resolution
      ~base_path:keepers_dir ~user_message:request (Some rejected)
  in
  let bound = Speaker.sent_again ~requested_by:guest ~request in
  let unbound =
    Speaker.Host_prompt (Speaker.Request_sent_again { requested_by = guest; request = None })
  in
  List.iter
    (fun (keeper_id, speaker, text, expected) ->
       let history =
         agent_core_turn ~turn:"g#1" ~prompt:"ask g#1" ~answer:"answer g#1" ()
         @ [ message ~metadata:(said_by speaker "g#2") Agent_core.Types.User
               [ Agent_core.Types.Text text ]
           ; message Agent_core.Types.Assistant [ Agent_core.Types.Text "answer g#2" ]
           ]
       in
       let anchor = committed (compact ~keepers_dir ~keeper_id ~prefix:4 history) in
       check string keeper_id expected anchor.active_intent)
    [ "guest-intent", Speaker.Person guest, request, request
    ; "guest-intent-sent-again", bound, replay.text, request
    ; "replay-without-boundary", unbound, replay.text, "ask g#1"
    ; "replay-with-changed-prefix", bound, "!" ^ replay.text, "ask g#1"
    ; "replay-with-short-prefix", bound, "guest", "ask g#1"
    ]
;;

(* D2: a batch with no person request reads the archive, newest first,
   instead of carrying the previous anchor's string on. *)
let test_the_intent_comes_from_the_archive_when_a_batch_has_none () =
  with_pool
  @@ fun () ->
  with_keepers_dir
  @@ fun keepers_dir ->
  let keeper_id = "archive-intent" in
  let first_turn = agent_core_turn ~turn:"v#1" ~prompt:"ask v#1" ~answer:"answer v#1" () in
  let first = committed (compact ~keepers_dir ~keeper_id ~prefix:2 first_turn) in
  check string "the first epoch takes the request" "ask v#1" first.active_intent;
  let history =
    first_turn
    @ wake_turn ~turn:"v#2" ~prompt:"autonomous wake" ~answer:"idle"
    @ wake_turn ~turn:"v#3" ~prompt:"autonomous wake" ~answer:"idle"
  in
  let next = committed (compact ~keepers_dir ~keeper_id ~prefix:6 history) in
  check bool "the second epoch archived only wake turns" true (next.epoch_id = first.epoch_id + 1);
  check string "the archive answers with the person's request" "ask v#1" next.active_intent
;;

(* The operator cleared the history, so the next summary tells of the next
   conversation only. Its number still goes on: the turn store compares it with
   the one it keeps beside its own reset. *)
let test_a_clear_ends_the_summary () =
  with_pool
  @@ fun () ->
  with_keepers_dir
  @@ fun keepers_dir ->
  let keeper_id = "cleared-summary" in
  let clear () = ok_compaction (C.clear_summary ~keepers_dir ~keeper_id) in
  check int "a Keeper without a summary has none to end" 0 (clear ());
  let before = agent_core_turn ~turn:"c#1" ~prompt:"ask before" ~answer:"answer before" () in
  let first = committed (compact ~keepers_dir ~keeper_id ~prefix:2 before) in
  let cleared = clear () in
  check bool "a later number than the summary's" true (cleared > first.epoch_id);
  check bool "the running conversation has no summary" true
    (Option.is_none (ok_compaction (C.latest_anchor ~keepers_dir ~keeper_id)));
  check int "clearing again writes nothing" cleared (clear ());
  let after = wake_turn ~turn:"c#2" ~prompt:"autonomous wake" ~answer:"answer after" in
  let next = committed (compact ~keepers_dir ~keeper_id ~prefix:2 after) in
  check bool "the numbers go on" true (next.epoch_id > cleared);
  check string "the earlier request is not taken up" "" next.active_intent;
  let told = Agent_core.Types.text_of_message (C.anchor_to_message next) in
  check bool "the new turn is told of" true (contains ~needle:"answer after" told);
  check bool "the ended conversation is not" false (contains ~needle:"before" told)
;;

(* A message whose speaker is unknown is not taken for a person. *)
let test_an_unattributed_input_does_not_become_the_intent () =
  with_pool
  @@ fun () ->
  with_keepers_dir
  @@ fun keepers_dir ->
  let history =
    [ message ~metadata:(stamped "x#1") Agent_core.Types.User [ Agent_core.Types.Text "no speaker" ]
    ; message Agent_core.Types.Assistant [ Agent_core.Types.Text "answer x#1" ]
    ]
  in
  let anchor = committed (compact ~keepers_dir ~keeper_id:"unattributed" ~prefix:2 history) in
  check string "no person request leaves the intent empty" "" anchor.active_intent
;;

(* D0: a canonical row keeps who said its input, and the message rebuilt from
   it says so again. A row recorded without one rebuilds without one. *)
let test_a_canonical_row_keeps_its_input_speaker () =
  with_pool
  @@ fun () ->
  with_keepers_dir
  @@ fun keepers_dir ->
  let keeper_id = "row-speaker" in
  let commit ~turn input_speaker =
    Store.commit_turn ~keepers_dir ~keeper_id ~turn_id:(Ids.Turn_id.of_string turn)
      ~runtime_kind:Store.Acp_cli ~runtime_id:"runtime:1" ~user_input:("prompt " ^ turn)
      ~input_speaker ~tool_calls_json:(`List []) ~assistant_output:"done"
      ~usage_json:(`Assoc []) ~created_at:1.0 ()
    |> ok_store
  in
  ignore (commit ~turn:"r#1" (Some owner) : Store.canonical_turn);
  ignore (commit ~turn:"r#2" (Some wake_speaker) : Store.canonical_turn);
  ignore (commit ~turn:"r#3" None : Store.canonical_turn);
  let rows = ok_store (Store.list_turns ~keepers_dir ~keeper_id) in
  let speaker_of (row : Store.canonical_turn) =
    let user =
      List.find
        (fun (m : Agent_core.Types.message) -> m.role = Agent_core.Types.User)
        (Store.messages_of_canonical_turn row)
    in
    Keeper_input_speaker.classify user.metadata
  in
  match List.map speaker_of rows with
  | [ Keeper_input_speaker.Present first; Keeper_input_speaker.Present second; Keeper_input_speaker.Absent ] ->
    check bool "the owner's row rebuilds as the owner's" true (Keeper_input_speaker.equal first owner);
    check bool "the wake row rebuilds as the host's" true (Keeper_input_speaker.equal second wake_speaker)
  | _ -> fail "rebuilt inputs must carry the recorded speakers, and none for a row without one"
;;

let test_secrets_are_redacted_at_the_storage_boundary () =
  with_temp_dir
  @@ fun tmp ->
  let keepers_dir = Filename.concat tmp ".masc/keepers" in
  Fs_compat.mkdir_p keepers_dir;
  let secret = "sk" ^ "-ant-api03-" ^ "COMPACTSECRET9876543210ZYXWVU" in
  let anchor =
    committed
      (compact
         ~keepers_dir
         ~keeper_id:"secret"
         ~prefix:2
         (agent_core_turn ~turn:"s#1" ~prompt:("token is " ^ secret) ~answer:("confirmed " ^ secret) ()))
  in
  check bool "the anchor intent is redacted" false (contains ~needle:secret anchor.active_intent);
  let archived =
    String.concat "\n" (List.map (fun (_, _, raw) -> raw) (archived_atoms ~keepers_dir ~keeper_id:"secret"))
  in
  check bool "the archived atoms are redacted" false (contains ~needle:secret archived);
  check bool "and carry the redaction marker" true (contains ~needle:"[REDACTED]" archived);
  check bool "plain text holds no blob reference" true
    (C.decode_live_blob_references_json (C.db_path ~keepers_dir ~keeper_id:"secret") = Ok None)
;;

(* A tool result that points at an externalized blob is archived with its
   atom. The blob sweep reads the compaction store through this decoder, so
   the reference must come back live, or the sweep could delete the blob. *)
let test_an_archived_blob_reference_stays_live () =
  with_temp_dir
  @@ fun base_path ->
  let store = Tool_blob_store.create ~base_path in
  let marker =
    Tool_output.encode_for_agent_core
      (Tool_blob_store.put store ~bytes:(String.make 9000 'b') ~mime:"text/plain")
  in
  let keepers_dir = Filename.concat base_path ".masc/keepers" in
  Fs_compat.mkdir_p keepers_dir;
  let id = "call-blob#1-read" in
  let history =
    let open Agent_core.Types in
    [ message ~metadata:(stamped "blob#1") User [ Text "read the log" ]
    ; message Assistant [ ToolUse { id; name = "read"; input = `Assoc [] } ]
    ; { (message
           Tool
           [ ToolResult
               { tool_use_id = id
               ; content = marker
               ; outcome = Tool_succeeded
               ; json = None
               ; content_blocks = None
               }
           ])
        with
        tool_call_id = Some id
      }
    ; message Assistant [ Text "read it" ]
    ]
    @ agent_core_turn ~turn:"blob#2" ~prompt:"next" ~answer:"done" ()
  in
  let anchor = committed (compact ~keepers_dir ~keeper_id:"blob" ~prefix:3 history) in
  check bool "the epoch archives the whole first turn" true
    (anchor.coverage.through
     = Some (A.Through_turn { turn = Ids.Turn_id.of_string "blob#1"; extent = A.Whole_turn }));
  match C.decode_live_blob_references_json (C.db_path ~keepers_dir ~keeper_id:"blob") with
  | Ok (Some (`List references)) ->
    check bool "the archived tool result's blob stays live" true
      (List.mem (`String marker) references)
  | Ok (Some _) | Ok None | Error _ -> fail "the archived blob reference was not reported"
;;

(* A result that went to a model inline is archived as its envelope text. The
   manifest the envelope names must come back live: only the manifest lists
   the result's artifacts. *)
let test_an_archived_inline_result_keeps_its_manifest_live () =
  with_temp_dir
  @@ fun base_path ->
  let store = Tool_blob_store.create ~base_path in
  let structured_content = `Assoc [ "status", `String "ok" ] in
  let manifest =
    Tool_blob_store.put_durable
      store
      ~bytes:
        (Tool_output.artifact_manifest_to_json ~content:"" ~structured_content
         |> Yojson.Safe.to_string)
      ~mime:Tool_output.artifact_manifest_mime
  in
  let envelope =
    Tool_output.artifact_result_envelope_to_json
      ~artifact_manifest:manifest
      ~structured_content
      ()
    |> Yojson.Safe.to_string
  in
  let keepers_dir = Filename.concat base_path ".masc/keepers" in
  Fs_compat.mkdir_p keepers_dir;
  let id = "call-inline#1-run" in
  let history =
    let open Agent_core.Types in
    [ message ~metadata:(stamped "inline#1") User [ Text "run it" ]
    ; message Assistant [ ToolUse { id; name = "run"; input = `Assoc [] } ]
    ; { (message
           Tool
           [ ToolResult
               { tool_use_id = id
               ; content = envelope
               ; outcome = Tool_succeeded
               ; json = None
               ; content_blocks = None
               }
           ])
        with
        tool_call_id = Some id
      }
    ; message Assistant [ Text "ran it" ]
    ]
    @ agent_core_turn ~turn:"inline#2" ~prompt:"next" ~answer:"done" ()
  in
  ignore (committed (compact ~keepers_dir ~keeper_id:"inline" ~prefix:3 history));
  match C.decode_live_blob_references_json (C.db_path ~keepers_dir ~keeper_id:"inline") with
  | Ok (Some (`List references)) ->
    check bool "the archived inline result's manifest stays live" true
      (List.mem (Tool_output.normalized_artifact_ref_to_json manifest) references)
  | Ok (Some _) | Ok None | Error _ -> fail "the archived inline result's manifest was not reported"
;;

let test_per_keeper_token_is_redacted_under_config_keepers () =
  with_temp_dir
  @@ fun base_path ->
  let masc_dir = Common.masc_dir_from_base_path ~base_path in
  let keepers_dir = Filename.concat (Filename.concat masc_dir "config") "keepers" in
  Fs_compat.mkdir_p keepers_dir;
  let opaque = "OPAQUE_SSH_KEEPER_TOKEN_99441122" in
  let redaction_dir = Filename.concat (Filename.concat masc_dir "ssh") "redaction" in
  Fs_compat.mkdir_p redaction_dir;
  ignore
    (Fs_compat.save_file_atomic (Filename.concat redaction_dir "k-proj.token") opaque
     : (unit, string) result);
  let anchor =
    committed
      (compact
         ~keepers_dir:(keepers_dir ^ "/")
         ~keeper_id:"k-proj"
         ~prefix:2
         (agent_core_turn ~turn:"p#1" ~prompt:("deploy with " ^ opaque) ~answer:("applied " ^ opaque) ()))
  in
  check bool "the per-keeper token is redacted from the anchor" false
    (contains ~needle:opaque anchor.active_intent);
  check bool "the redaction marker replaces it" true
    (contains ~needle:"[REDACTED]" anchor.active_intent);
  let archived =
    String.concat "\n" (List.map (fun (_, _, raw) -> raw) (archived_atoms ~keepers_dir ~keeper_id:"k-proj"))
  in
  check bool "the per-keeper token is redacted from the archive" false (contains ~needle:opaque archived)
;;

let test_zero_byte_database_reads_as_empty () =
  with_temp_dir
  @@ fun keepers_dir ->
  let path = C.db_path ~keepers_dir ~keeper_id:"zero" in
  Out_channel.with_open_bin path (fun _ -> ());
  check bool "latest_anchor reads nothing" true (C.latest_anchor ~keepers_dir ~keeper_id:"zero" = Ok None);
  check bool "the blob decoder reads nothing" true (C.decode_live_blob_references_json path = Ok None)
;;

let pragma_int path sql =
  let db = Sqlite3.db_open ~mode:`READONLY path in
  Fun.protect
    ~finally:(fun () -> ignore (Sqlite3.db_close db : bool))
    (fun () ->
       let stmt = Sqlite3.prepare db sql in
       Fun.protect
         ~finally:(fun () -> ignore (Sqlite3.finalize stmt : Sqlite3.Rc.t))
         (fun () ->
            match Sqlite3.step stmt with
            | Sqlite3.Rc.ROW -> Sqlite3.column_int stmt 0
            | _ -> fail (Printf.sprintf "expected row from %s" sql)))
;;

let pragma_text path sql =
  let db = Sqlite3.db_open ~mode:`READONLY path in
  Fun.protect
    ~finally:(fun () -> ignore (Sqlite3.db_close db : bool))
    (fun () ->
       let stmt = Sqlite3.prepare db sql in
       Fun.protect
         ~finally:(fun () -> ignore (Sqlite3.finalize stmt : Sqlite3.Rc.t))
         (fun () ->
            match Sqlite3.step stmt with
            | Sqlite3.Rc.ROW -> Sqlite3.column_text stmt 0
            | _ -> fail (Printf.sprintf "expected row from %s" sql)))
;;

let test_canonical_turns_with_unrecognized_speakers () =
  with_pool
  @@ fun () ->
  with_keepers_dir
  @@ fun keepers_dir ->
  let keeper_id = "mixed-speakers" in
  let path = Store.db_path ~keepers_dir ~keeper_id in
  let turns = [ "known"; "sender"; "wake"; "answer" ] in
  List.iteri
    (fun i turn ->
       ignore (commit_row ~keepers_dir ~keeper_id ~turn ~prompt:turn ~answer:"done"
                 (float_of_int i) : Store.canonical_turn))
    turns;
  exec_all path
    [ {|UPDATE canonical_turns SET input_speaker_json='{"kind":"future_sender","channel":"chat"}' WHERE turn_id='sender'|}
    ; {|UPDATE canonical_turns SET input_speaker_json='{"kind":"host_prompt","host_prompt":"future_wake"}' WHERE turn_id='wake'|}
    ; {|UPDATE canonical_turns SET input_speaker_json='{"kind":"host_prompt","host_prompt":"autonomous_wake","answered_asks":[{"kind":"owner"},{"kind":"future_sender"}]}' WHERE turn_id='answer'|}
    ];
  let stored () =
    pragma_text path
      "SELECT group_concat(hex(input_speaker_json), ',') FROM (SELECT input_speaker_json FROM canonical_turns ORDER BY seq)"
  in
  let original = stored () in
  let check_rows rows =
    check (list string) "all turns in order" turns (row_ids rows);
    check (list (option string)) "only the known input is attributed"
      [ Some "known"; None; None; None ]
      (List.map
         (fun (row : Store.canonical_turn) ->
            Option.map (fun _ -> row.user_input) row.input_speaker)
         rows)
  in
  check_rows (ok_store (Store.list_turns ~keepers_dir ~keeper_id));
  let handoff = ok_store (Store.load_handoff_context ~keepers_dir ~keeper_id) in
  check_rows handoff.turns_after_anchor;
  let messages = Store.handoff_messages handoff in
  let inputs =
    List.filter (fun (m : Agent_core.Types.message) -> m.role = Agent_core.Types.User) messages
  in
  check (list string) "handoff keeps the original requests" turns
    (List.map (fun (m : Agent_core.Types.message) -> Agent_core.Types.text_of_content m.content) inputs);
  let module Speaker = Keeper_input_speaker in
  let module Admission = Keeper_approval_input_admission in
  let identity =
    match Admission.identity ~approval_id:"answer" ~evidence_fingerprint:"evidence" with
    | Ok identity -> identity
    | Error error -> fail (Admission.error_to_string error)
  in
  (match inputs with
   | [] -> fail "missing handoff"
   | first :: rest ->
     check bool "the known owner stays the owner" true
       (Speaker.classify first.metadata = Speaker.Present owner);
     List.iter
       (fun (message : Agent_core.Types.message) ->
          check bool "unknown is unattributed" true (Speaker.classify message.metadata = Speaker.Absent);
          check bool "no approval evidence" false (Admission.contains ~identity ~message messages))
       rest);
  check string "neither read rewrites speaker bytes" original (stored ());
  let anchor =
    committed
      (compact ~keepers_dir ~keeper_id ~frame:A.Canonical_turns ~prefix:(List.length messages) messages)
  in
  check string "only a known person can set the intent" "known" anchor.active_intent
;;

let test_unknown_speaker_does_not_hide_corruption () =
  with_pool
  @@ fun () ->
  with_keepers_dir
  @@ fun keepers_dir ->
  let keeper_id = "broken-speaker" in
  let path = Store.db_path ~keepers_dir ~keeper_id in
  ignore (commit_row ~keepers_dir ~keeper_id ~turn:"broken" ~prompt:"input" ~answer:"reply" 1.
          : Store.canonical_turn);
  let rejects field sql =
    exec_all path [ sql ];
    let refused = function
      | Error (Store.Corrupt_record { context; _ }) -> check string "corrupt column" field context
      | Error err -> fail (Store.store_error_to_string err)
      | Ok _ -> fail "read a corrupt turn"
    in
    refused (Store.list_turns ~keepers_dir ~keeper_id);
    refused (Store.load_handoff_context ~keepers_dir ~keeper_id)
  in
  List.iter (rejects "input_speaker_json")
    [ {|UPDATE canonical_turns SET input_speaker_json='{'|}
    ; {|UPDATE canonical_turns SET input_speaker_json='{"kind":"keeper"}'|}
    ; {|UPDATE canonical_turns SET input_speaker_json='{"kind":"future_sender","kind":"owner"}'|}
    ; {|UPDATE canonical_turns SET input_speaker_json='{"kind":"host_prompt","host_prompt":"autonomous_wake","answered_asks":[{"kind":"future_sender"},{"kind":"guest"}]}'|}
    ; {|UPDATE canonical_turns SET input_speaker_json='{"kind":"host_prompt","host_prompt":"autonomous_wake","answered_asks":[{"kind":"host_prompt","host_prompt":"official_client_resume"}]}'|}
    ];
  rejects "usage_json"
    {|UPDATE canonical_turns SET input_speaker_json='{"kind":"future_sender"}', usage_json='{'|}
;;

let test_compaction_auto_vacuum_and_maintain () =
  with_pool
  @@ fun () ->
  with_keepers_dir
  @@ fun keepers_dir ->
  let missing_id = "missing-maintain" in
  ok_compaction (C.maintain ~keepers_dir ~keeper_id:missing_id ());
  check bool "maintain never creates a missing compaction DB" false
    (Sys.file_exists (C.db_path ~keepers_dir ~keeper_id:missing_id));
  let is_invalid_maintain = function
    | Error (C.Sqlite_error { operation = "maintain"; _ }) -> true
    | Ok () | Error _ -> false
  in
  check bool "maintain rejects vacuum_pages = 0" true
    (is_invalid_maintain (C.maintain ~keepers_dir ~keeper_id:missing_id ~vacuum_pages:0 ()));
  check bool "maintain rejects negative vacuum_pages" true
    (is_invalid_maintain (C.maintain ~keepers_dir ~keeper_id:missing_id ~vacuum_pages:(-5) ()));
  let zero_id = "zero-maintain" in
  let zero_path = C.db_path ~keepers_dir ~keeper_id:zero_id in
  Out_channel.with_open_bin zero_path (fun _ -> ());
  ok_compaction (C.maintain ~keepers_dir ~keeper_id:zero_id ());
  check int "zero-byte DB stays empty after maintain" 0 (Unix.stat zero_path).Unix.st_size;
  let keeper_id = "vacuum-keeper" in
  let t1 = agent_core_turn ~turn:"v#1" ~prompt:"first question" ~tool:"read" ~answer:"first reply" () in
  let t2 = agent_core_turn ~turn:"v#2" ~prompt:"second question" ~answer:"second reply" () in
  let t1_atoms = Array.length (A.atoms_of_messages t1) in
  let ep1 = committed (compact ~keepers_dir ~keeper_id ~prefix:t1_atoms t1) in
  check int "first epoch committed" 1 ep1.epoch_id;
  let history = t1 @ t2 in
  let total_atoms = Array.length (A.atoms_of_messages history) in
  let ep2 = committed (compact ~keepers_dir ~keeper_id ~prefix:total_atoms history) in
  check int "second epoch committed" 2 ep2.epoch_id;
  let db_file = C.db_path ~keepers_dir ~keeper_id in
  check int "new compaction DB enables PRAGMA auto_vacuum = INCREMENTAL (2)" 2
    (pragma_int db_file "PRAGMA auto_vacuum;");
  check int "new compaction DB records user_version = 1" 1
    (pragma_int db_file "PRAGMA user_version;");
  check string "new compaction DB uses WAL journal_mode" "wal"
    (String.lowercase_ascii (pragma_text db_file "PRAGMA journal_mode;"));
  let atoms_before = archived_atoms ~keepers_dir ~keeper_id in
  let stats_before = ok_compaction (C.inspect_stats ~keepers_dir ~keeper_id) in
  exec_all
    db_file
    [ "CREATE TABLE scratch_pad (payload BLOB);"
    ; "WITH RECURSIVE cnt(x) AS (VALUES(1) UNION ALL SELECT x+1 FROM cnt WHERE x<100) \
       INSERT INTO scratch_pad SELECT zeroblob(4096) FROM cnt;"
    ; "DELETE FROM scratch_pad;"
    ];
  let freelist_before = pragma_int db_file "PRAGMA freelist_count;" in
  check bool "scratch delete created more than 64 freelist pages" true (freelist_before > 64);
  ok_compaction (C.maintain ~keepers_dir ~keeper_id ~vacuum_pages:64 ());
  let freelist_after = pragma_int db_file "PRAGMA freelist_count;" in
  check bool "maintain reclaimed at least 64 freelist pages" true
    (freelist_after <= freelist_before - 64);
  ok_compaction (C.maintain ~keepers_dir ~keeper_id ());
  let stats_after = ok_compaction (C.inspect_stats ~keepers_dir ~keeper_id) in
  check int "maintain preserves epoch_count" stats_before.epoch_count stats_after.epoch_count;
  check int "maintain preserves archived_atom_count"
    stats_before.archived_atom_count
    stats_after.archived_atom_count;
  let anchor_json_opt = Option.map (fun a -> Yojson.Safe.to_string (C.anchor_to_json a)) in
  check (option string) "maintain preserves latest_anchor"
    (anchor_json_opt (Some ep2))
    (anchor_json_opt stats_after.latest_anchor);
  let atoms_after = archived_atoms ~keepers_dir ~keeper_id in
  check bool "maintain preserves every archived atom verbatim" true
    (List.equal
       (fun (e1, n1, r1) (e2, n2, r2) -> e1 = e2 && A.equal_name n1 n2 && String.equal r1 r2)
       atoms_before
       atoms_after);
  let legacy_id = "legacy-auto-vac" in
  let legacy_path = C.db_path ~keepers_dir ~keeper_id:legacy_id in
  exec_all
    legacy_path
    [ "PRAGMA journal_mode=WAL;"
    ; "CREATE TABLE compaction_epochs (epoch_id INTEGER PRIMARY KEY, \
       frame TEXT NOT NULL CHECK (frame IN ('message_history', 'canonical_turns')), \
       anchor_json TEXT NOT NULL, trigger_json TEXT NOT NULL, previous_epoch_id INTEGER);"
    ; "CREATE TABLE archived_atoms (epoch_id INTEGER NOT NULL, sequence_ord INTEGER NOT NULL, \
       atom_json TEXT NOT NULL, messages_json TEXT NOT NULL, \
       PRIMARY KEY (epoch_id, sequence_ord), \
       FOREIGN KEY(epoch_id) REFERENCES compaction_epochs(epoch_id));"
    ; "PRAGMA user_version=1;"
    ];
  check int "legacy DB has auto_vacuum = NONE (0)" 0
    (pragma_int legacy_path "PRAGMA auto_vacuum;");
  ok_compaction (C.maintain ~keepers_dir ~keeper_id:legacy_id ());
  let old_id = "old-schema-maintain" in
  exec_all
    (C.db_path ~keepers_dir ~keeper_id:old_id)
    [ "CREATE TABLE compaction_epochs (epoch_id INTEGER PRIMARY KEY, \
       covers_through_turn TEXT NOT NULL, anchor_json TEXT NOT NULL, \
       trigger_json TEXT NOT NULL, evicted_turn_ids_json TEXT NOT NULL, \
       previous_epoch_id INTEGER);"
    ];
  check bool "maintain refuses pre-hard-cut schema" true
    (match C.maintain ~keepers_dir ~keeper_id:old_id () with
     | Error (C.Schema_not_current { found = 0L; _ }) -> true
     | Ok () | Error _ -> false)
;;

let test_stores_written_before_the_hard_cut_are_refused () =
  with_pool
  @@ fun () ->
  with_keepers_dir
  @@ fun keepers_dir ->
  let keeper_id = "old-layout" in
  let compaction_path = C.db_path ~keepers_dir ~keeper_id in
  exec_all
    compaction_path
    [ "CREATE TABLE compaction_epochs (epoch_id INTEGER PRIMARY KEY, \
       covers_through_turn TEXT NOT NULL, anchor_json TEXT NOT NULL, \
       trigger_json TEXT NOT NULL, evicted_turn_ids_json TEXT NOT NULL, \
       previous_epoch_id INTEGER)"
    ];
  let refused = function
    | Error (C.Schema_not_current { found = 0L; _ }) -> true
    | Ok _ | Error _ -> false
  in
  check bool "latest_anchor refuses the old compaction layout" true
    (refused (C.latest_anchor ~keepers_dir ~keeper_id));
  let history = agent_core_turn ~turn:"o#1" ~prompt:"p" ~answer:"a" () in
  check bool "a commit refuses it too" true (refused (compact ~keepers_dir ~keeper_id ~prefix:2 history));
  check bool "the blob sweep stops on it" true
    (Result.is_error (C.decode_live_blob_references_json compaction_path));
  check bool "the consumer reports it" true
    (refused (C.live_history_after_latest_anchor ~keepers_dir ~keeper_id history));
  check bool "the handoff names the compaction store" true
    (match Store.load_handoff_context ~keepers_dir ~keeper_id with
     | Error (Store.Compaction_store (C.Schema_not_current { found = 0L; _ })) -> true
     | Ok _ | Error _ -> false);
  let other = "old-canonical" in
  exec_all
    (Store.db_path ~keepers_dir ~keeper_id:other)
    [ "CREATE TABLE canonical_turns (seq INTEGER PRIMARY KEY AUTOINCREMENT, \
       turn_id TEXT NOT NULL UNIQUE, parent_turn_id TEXT, runtime_kind TEXT NOT NULL, \
       runtime_id TEXT NOT NULL, user_input TEXT NOT NULL, tool_calls_json TEXT NOT NULL, \
       assistant_output TEXT NOT NULL, usage_json TEXT NOT NULL, \
       compaction_epoch_id INTEGER, created_at REAL NOT NULL)"
    ];
  let store_refused = function
    | Error (Store.Schema_not_current { found = 0L; _ }) -> true
    | Ok _ | Error _ -> false
  in
  check bool "a canonical commit refuses the old layout" true
    (store_refused
       (Store.commit_turn ~input_speaker:None
          ~keepers_dir
          ~keeper_id:other
          ~turn_id:(Ids.Turn_id.of_string "o#1")
          ~runtime_kind:Store.Agent_core_http
          ~runtime_id:"runtime:1"
          ~user_input:"p"
          ~tool_calls_json:(`List [])
          ~assistant_output:"a"
          ~usage_json:(`Assoc [])
          ~created_at:1.0
          ()));
  check bool "the handoff refuses it" true
    (store_refused (Store.load_handoff_context ~keepers_dir ~keeper_id:other));
  check bool "the dashboard read refuses it" true
    (store_refused (Store.inspect_stats ~keepers_dir ~keeper_id:other))
;;

let test_watermark_follows_the_settled_turn () =
  with_pool
  @@ fun () ->
  with_keepers_dir
  @@ fun keepers_dir ->
  let keeper_id = "settled" in
  let row turn at = ignore (commit_row ~keepers_dir ~keeper_id ~turn ~prompt:turn ~answer:"ok" at : Store.canonical_turn) in
  row "w#1" 10.0;
  row "w#2" 20.0;
  row "w#3" 30.0;
  let history =
    agent_core_turn ~turn:"w#1" ~prompt:"w#1" ~answer:"ok" ()
    @ agent_core_turn ~turn:"w#2" ~prompt:"w#2" ~tool:"read" ~answer:"ok" ()
    @ agent_core_turn ~turn:"w#3" ~prompt:"w#3" ~answer:"ok" ()
  in
  let partial = committed (compact ~keepers_dir ~keeper_id ~prefix:4 history) in
  check (option string) "covering part of w#2 settles w#1" (Some "w#1")
    (Option.map Ids.Turn_id.to_string (A.settled_turn partial.coverage));
  check (list string) "rows through w#1 are pruned; the partly covered turn stays"
    [ "w#2"; "w#3" ]
    (row_ids (ok_store (Store.list_turns ~keepers_dir ~keeper_id)));
  let whole = committed (compact ~keepers_dir ~keeper_id ~prefix:5 history) in
  check (option string) "covering all of w#2 settles it" (Some "w#2")
    (Option.map Ids.Turn_id.to_string (A.settled_turn whole.coverage));
  check (list string) "rows through w#2 are pruned" [ "w#3" ]
    (row_ids (ok_store (Store.list_turns ~keepers_dir ~keeper_id)));
  let handoff = ok_store (Store.load_handoff_context ~keepers_dir ~keeper_id) in
  check (list string) "the handoff carries the rows after the settled turn" [ "w#3" ]
    (row_ids handoff.turns_after_anchor);
  check (option int) "with the latest anchor" (Some 2)
    (Option.map (fun (a : C.compaction_anchor) -> a.epoch_id) handoff.anchor)
;;

let test_acp_rebuilt_list_cuts_the_checkpoint_history () =
  with_pool
  @@ fun () ->
  with_keepers_dir
  @@ fun keepers_dir ->
  let keeper_id = "acp-rebuilt" in
  List.iteri
    (fun i turn -> ignore (commit_row ~keepers_dir ~keeper_id ~turn ~prompt:turn ~answer:"done" (float_of_int i) : Store.canonical_turn))
    [ "trace-r#1"; "trace-r#2"; "trace-r#3"; "trace-r#4" ];
  let rebuilt = Store.handoff_messages (ok_store (Store.load_handoff_context ~keepers_dir ~keeper_id)) in
  let messages, prefix = Keeper_acp_runtime.For_testing.split_older_for_rollover rebuilt in
  check int "the rollover keeps the last turn" 6 prefix;
  let anchor = committed (compact ~frame:A.Canonical_turns ~keepers_dir ~keeper_id ~prefix messages) in
  check bool "the rebuilt list names a whole turn" true
    (anchor.coverage.through
     = Some (A.Through_turn { turn = Ids.Turn_id.of_string "trace-r#3"; extent = A.Whole_turn }));
  check (list string) "the covered rows are pruned" [ "trace-r#4" ]
    (row_ids (ok_store (Store.list_turns ~keepers_dir ~keeper_id)));
  let checkpoint =
    List.concat_map
      (fun turn -> agent_core_turn ~turn ~prompt:turn ~tool:("tool-" ^ turn) ~answer:"done" ())
      [ "trace-r#1"; "trace-r#2"; "trace-r#3"; "trace-r#4" ]
  in
  let live = ok_compaction (C.live_history_after_latest_anchor ~keepers_dir ~keeper_id checkpoint) in
  check (option string) "the checkpoint history starts after the covered turn" (Some "trace-r#4")
    (first_turn_of live);
  check (list string) "only the live turn's tools are carried" [ "tool-trace-r#4" ] (tool_names live)
;;

let test_only_accepted_acp_history_uses_keeper_turn_identity () =
  with_pool
  @@ fun () ->
  with_keepers_dir
  @@ fun keepers_dir ->
  let keeper_id = "acp-canonical" in
  let prepare ?(keeper_name = keeper_id) absolute_turn assistant_output after_append =
    Keeper_acp_runtime.For_testing.prepare_history_update
      ~keepers_dir
      ~keeper_name
      ~runtime_id:"acp-fixture"
      ~turn_ref:(Ids.Turn_ref.make ~trace_id:"trace-p" ~absolute_turn)
      ~user_input:("request " ^ string_of_int absolute_turn)
      ~input_speaker:(Some owner)
      ~tool_calls_json:(`List [])
      ~assistant_output
      ~usage_json:(`Assoc [])
      ~created_at:(float_of_int absolute_turn)
      ~after_append
  in
  let publish update result =
    Keeper_acp_runtime.publish_accepted_history ~update:(Some update) result
  in
  let compacted = ref false in
  let mark_compacted () = compacted := true in
  let unwritable_keeper = "acp-unwritable-history" in
  (* A store that holds the tables under another version is refused; a file
     with no tables at all is a new store and gets them. *)
  exec_all (Store.db_path ~keepers_dir ~keeper_id:unwritable_keeper)
    [ "CREATE TABLE canonical_turns (seq INTEGER PRIMARY KEY);"
    ; "PRAGMA user_version = 999;"
    ];
  publish
    (prepare ~keeper_name:unwritable_keeper 1 "accepted but not saved" mark_compacted)
    (Ok ());
  check bool "an unsuccessful write cannot compact" false !compacted;
  publish (prepare 1 "refused answer" mark_compacted) (Error ());
  check bool "a refused response cannot compact" false !compacted;
  check (list string) "rejecting a candidate leaves history empty" []
    (row_ids (ok_store (Store.list_turns ~keepers_dir ~keeper_id)));
  List.iter
    (fun absolute_turn -> publish (prepare absolute_turn "accepted answer" ignore) (Ok ()))
    [ 1; 2; 3 ];
  publish (prepare 3 "refused retry" mark_compacted) (Error ());
  check bool "a refused retry cannot compact" false !compacted;
  check (list string) "a refused retry cannot overwrite the accepted row"
    [ "accepted answer"; "accepted answer"; "accepted answer" ]
    (List.map
       (fun (row : Store.canonical_turn) -> row.assistant_output)
       (ok_store (Store.list_turns ~keepers_dir ~keeper_id)));
  let rollover_observed = ref None in
  let after_append () =
    let rows_before_rollover = row_ids (ok_store (Store.list_turns ~keepers_dir ~keeper_id)) in
    let rebuilt = Store.handoff_messages (ok_store (Store.load_handoff_context ~keepers_dir ~keeper_id)) in
    let messages, prefix = Keeper_acp_runtime.For_testing.split_older_for_rollover rebuilt in
    let anchor = committed (compact ~frame:A.Canonical_turns ~keepers_dir ~keeper_id ~prefix messages) in
    let settled_turn = Option.map Ids.Turn_id.to_string (A.settled_turn anchor.coverage) in
    rollover_observed := Some (rows_before_rollover, settled_turn)
  in
  publish (prepare 4 "accepted rollover answer" after_append) (Ok ());
  check (option (pair (list string) (option string)))
    "rollover sees the new row and names the covered Keeper turn"
    (Some ([ "trace-p#1"; "trace-p#2"; "trace-p#3"; "trace-p#4" ], Some "trace-p#3"))
    !rollover_observed;
  check (list string) "only the live row remains" [ "trace-p#4" ]
    (row_ids (ok_store (Store.load_handoff_context ~keepers_dir ~keeper_id)).turns_after_anchor);
  let accepted = Ok () in
  publish (prepare 5 "accepted without compaction" (fun () -> raise (Sys_error "fixture unavailable")))
    accepted;
  check (list string) "a compaction exception preserves the accepted row"
    [ "trace-p#4"; "trace-p#5" ]
    (row_ids (ok_store (Store.load_handoff_context ~keepers_dir ~keeper_id)).turns_after_anchor);
  let cancelled = Eio.Cancel.Cancelled (Failure "publication cancelled") in
  Alcotest.check_raises "publication propagates cancellation" cancelled (fun () ->
    publish (prepare 6 "accepted before cancellation" (fun () -> raise cancelled)) accepted);
  let checkpoint =
    List.concat_map
      (fun turn -> agent_core_turn ~turn ~prompt:turn ~answer:"done" ())
      [ "trace-p#1"; "trace-p#2"; "trace-p#3"; "trace-p#4" ]
  in
  check (option string) "the same boundary cuts the Agent Core checkpoint" (Some "trace-p#4")
    (first_turn_of
       (ok_compaction (C.live_history_after_latest_anchor ~keepers_dir ~keeper_id checkpoint)))
;;

let commit_rows ~keepers_dir ~keeper_id turns =
  List.iteri
    (fun i turn ->
       ignore
         (commit_row
            ~keepers_dir
            ~keeper_id
            ~turn
            ~prompt:("ask " ^ turn)
            ~answer:("answer " ^ turn)
            (float_of_int i)
          : Store.canonical_turn))
    turns
;;

let atoms_of_epoch ~keepers_dir ~keeper_id epoch_id =
  List.filter (fun (epoch, _, _) -> epoch = epoch_id) (archived_atoms ~keepers_dir ~keeper_id)
;;

(* Each observation of an anchor's summary, after the atom it names. *)
let summary_lines (anchor : C.compaction_anchor) =
  List.map
    (fun (observation, name) ->
       A.name_to_string name ^ " " ^ Keeper_compaction_observation.render observation)
    anchor.observations
;;

(* The kind of list each epoch was written over, in commit order. *)
let epoch_frames ~keepers_dir ~keeper_id =
  let db = Sqlite3.db_open ~mode:`READONLY (C.db_path ~keepers_dir ~keeper_id) in
  Fun.protect
    ~finally:(fun () -> ignore (Sqlite3.db_close db : bool))
    (fun () ->
       let stmt = Sqlite3.prepare db "SELECT frame FROM compaction_epochs ORDER BY epoch_id" in
       Fun.protect
         ~finally:(fun () -> ignore (Sqlite3.finalize stmt : Sqlite3.Rc.t))
         (fun () ->
            let rec loop acc =
              match Sqlite3.step stmt with
              | Sqlite3.Rc.ROW -> loop (Sqlite3.column_text stmt 0 :: acc)
              | Sqlite3.Rc.DONE -> List.rev acc
              | rc -> fail (Sqlite3.Rc.to_string rc)
            in
            loop []))
;;

(* An Agent Core epoch that stops inside a turn counts that turn's atoms in
   the message history: f#2/1 there is a tool round. In the list the ACP
   rollover rebuilds from the canonical rows, f#2/1 is the final answer. The
   rollover reads only coverage over its own kind of list, so it archives the
   answer before the watermark prunes f#2's row. *)
let test_acp_rollover_archives_a_turn_the_history_covered_in_part () =
  with_pool
  @@ fun () ->
  with_keepers_dir
  @@ fun keepers_dir ->
  let keeper_id = "history-then-rollover" in
  commit_rows ~keepers_dir ~keeper_id [ "f#1"; "f#2"; "f#3"; "f#4" ];
  let history =
    agent_core_turn ~turn:"f#1" ~prompt:"ask f#1" ~answer:"answer f#1" ()
    @ agent_core_turn ~turn:"f#2" ~prompt:"ask f#2" ~tool:"read" ~answer:"answer f#2" ()
    @ agent_core_turn ~turn:"f#3" ~prompt:"ask f#3" ~answer:"answer f#3" ()
  in
  let partial = committed (compact ~keepers_dir ~keeper_id ~prefix:4 history) in
  check bool "the history epoch stops at f#2's tool round" true
    (partial.coverage.through
     = Some
         (A.Through_turn
            { turn = Ids.Turn_id.of_string "f#2"
            ; extent = A.Up_to { ordinal = 1; settled = Some (Ids.Turn_id.of_string "f#1") }
            }));
  check (list string) "f#2's row stays" [ "f#2"; "f#3"; "f#4" ]
    (row_ids (ok_store (Store.list_turns ~keepers_dir ~keeper_id)));
  let rebuilt = Store.handoff_messages (ok_store (Store.load_handoff_context ~keepers_dir ~keeper_id)) in
  let messages, prefix = Keeper_acp_runtime.For_testing.split_older_for_rollover rebuilt in
  let rollover =
    committed (compact ~frame:A.Canonical_turns ~keepers_dir ~keeper_id ~prefix messages)
  in
  check bool "the rollover covers f#3 whole" true
    (rollover.coverage.through
     = Some (A.Through_turn { turn = Ids.Turn_id.of_string "f#3"; extent = A.Whole_turn }));
  check (list string) "rows through f#3 are pruned" [ "f#4" ]
    (row_ids (ok_store (Store.list_turns ~keepers_dir ~keeper_id)));
  let archived = atoms_of_epoch ~keepers_dir ~keeper_id rollover.epoch_id in
  check (list name_t) "the rollover archives f#2 from its own list"
    [ turn_name "f#2" 0; turn_name "f#2" 1; turn_name "f#3" 0; turn_name "f#3" 1 ]
    (List.map (fun (_, name, _) -> name) archived);
  check bool "f#2's final answer is archived before its row is pruned" true
    (List.exists (fun (_, _, json) -> contains ~needle:"answer f#2" json) archived);
  check bool "the summary takes f#2's final answer from the rollover" true
    (List.mem "f#2/1 assistant said \"answer f#2\"" (summary_lines rollover));
  check string "the last request is f#3's" "ask f#3" rollover.active_intent
;;

(* The canonical rows hold no tool rounds, so a rollover epoch says nothing
   about which atoms of the message history are archived. The history
   producer reads only its own kind's coverage and still archives the tool
   round of a turn the rollover settled. *)
let test_history_compaction_archives_what_a_rollover_did_not () =
  with_pool
  @@ fun () ->
  with_keepers_dir
  @@ fun keepers_dir ->
  let keeper_id = "rollover-then-history" in
  commit_rows ~keepers_dir ~keeper_id [ "g#1"; "g#2"; "g#3" ];
  let rebuilt = Store.handoff_messages (ok_store (Store.load_handoff_context ~keepers_dir ~keeper_id)) in
  let messages, prefix = Keeper_acp_runtime.For_testing.split_older_for_rollover rebuilt in
  let rollover =
    committed (compact ~frame:A.Canonical_turns ~keepers_dir ~keeper_id ~prefix messages)
  in
  check bool "the rollover covers g#2 whole" true
    (rollover.coverage.through
     = Some (A.Through_turn { turn = Ids.Turn_id.of_string "g#2"; extent = A.Whole_turn }));
  let history =
    agent_core_turn ~turn:"g#1" ~prompt:"ask g#1" ~tool:"grep" ~answer:"answer g#1" ()
    @ agent_core_turn ~turn:"g#2" ~prompt:"ask g#2" ~answer:"answer g#2" ()
    @ agent_core_turn ~turn:"g#3" ~prompt:"ask g#3" ~answer:"answer g#3" ()
  in
  let next = committed (compact ~keepers_dir ~keeper_id ~prefix:5 history) in
  check int "the history epoch folds onto the rollover epoch" (rollover.epoch_id + 1)
    next.epoch_id;
  let archived = atoms_of_epoch ~keepers_dir ~keeper_id next.epoch_id in
  check (list name_t) "the history epoch archives its own atoms through g#2"
    [ turn_name "g#1" 0; turn_name "g#1" 1; turn_name "g#1" 2; turn_name "g#2" 0; turn_name "g#2" 1 ]
    (List.map (fun (_, name, _) -> name) archived);
  check bool "g#1's tool round is archived" true
    (List.exists (fun (_, _, json) -> contains ~needle:"call-g#1-grep" json) archived);
  check (list string) "the summary adds nothing the rollover summarized"
    (summary_lines rollover) (summary_lines next);
  check string "the last request stays g#2's" "ask g#2" next.active_intent;
  check (option string) "the consumer starts the history at g#3" (Some "g#3")
    (first_turn_of
       (ok_compaction (C.live_history_after_latest_anchor ~keepers_dir ~keeper_id history)))
;;

(* A rollover epoch can run ahead of the message-history epochs. A history
   epoch that then archives turns behind the rollover's front leaves the
   summary where it was: folding them again would put older turns after
   newer ones and name an older request as the last. The consumer still cuts
   at the furthest front. *)
let test_a_lagging_kind_neither_rewinds_the_summary_nor_the_cut () =
  with_pool
  @@ fun () ->
  with_keepers_dir
  @@ fun keepers_dir ->
  let keeper_id = "lagging-history" in
  commit_rows ~keepers_dir ~keeper_id [ "l#1"; "l#2"; "l#3" ];
  let rebuilt = Store.handoff_messages (ok_store (Store.load_handoff_context ~keepers_dir ~keeper_id)) in
  let messages, prefix = Keeper_acp_runtime.For_testing.split_older_for_rollover rebuilt in
  let rollover =
    committed (compact ~frame:A.Canonical_turns ~keepers_dir ~keeper_id ~prefix messages)
  in
  check bool "the rollover covers l#2 whole" true
    (rollover.coverage.through
     = Some (A.Through_turn { turn = Ids.Turn_id.of_string "l#2"; extent = A.Whole_turn }));
  check string "the rollover's last request is l#2's" "ask l#2" rollover.active_intent;
  let history =
    agent_core_turn ~turn:"l#1" ~prompt:"ask l#1" ~tool:"grep" ~answer:"answer l#1" ()
    @ agent_core_turn ~turn:"l#2" ~prompt:"ask l#2" ~answer:"answer l#2" ()
    @ agent_core_turn ~turn:"l#3" ~prompt:"ask l#3" ~answer:"answer l#3" ()
    @ agent_core_turn ~turn:"l#4" ~prompt:"ask l#4" ~answer:"answer l#4" ()
  in
  let archived_names epoch_id =
    List.map (fun (_, name, _) -> name) (atoms_of_epoch ~keepers_dir ~keeper_id epoch_id)
  in
  let behind = committed (compact ~keepers_dir ~keeper_id ~prefix:2 history) in
  check (list name_t) "the lagging epoch archives l#1's prompt and tool round"
    [ turn_name "l#1" 0; turn_name "l#1" 1 ]
    (archived_names behind.epoch_id);
  check (list string) "the summary keeps the rollover's observations"
    (summary_lines rollover) (summary_lines behind);
  check string "the last request stays l#2's" "ask l#2" behind.active_intent;
  check (option string) "the consumer still starts the history at l#3" (Some "l#3")
    (first_turn_of
       (ok_compaction (C.live_history_after_latest_anchor ~keepers_dir ~keeper_id history)));
  let ahead = committed (compact ~keepers_dir ~keeper_id ~prefix:7 history) in
  check (list name_t) "the next history epoch archives the rest of its atoms through l#3"
    [ turn_name "l#1" 2; turn_name "l#2" 0; turn_name "l#2" 1; turn_name "l#3" 0
    ; turn_name "l#3" 1 ]
    (archived_names ahead.epoch_id);
  check (list string) "only l#3 joins the summary, after the rollover's turns"
    (summary_lines rollover @ [ "l#3/1 assistant said \"answer l#3\"" ])
    (summary_lines ahead);
  check string "the last request moves on to l#3's" "ask l#3" ahead.active_intent
;;

(* A history epoch that stops inside a turn covered the turn's user message,
   not its final answer. A canonical row with a blank prompt rebuilds as the
   answer alone, so the rollover still has that answer to summarize. *)
let test_a_turn_without_a_prompt_row_keeps_its_answer_in_the_summary () =
  with_pool
  @@ fun () ->
  with_keepers_dir
  @@ fun keepers_dir ->
  let keeper_id = "blank-prompt-row" in
  List.iteri
    (fun i (turn, prompt) ->
       ignore
         (commit_row ~keepers_dir ~keeper_id ~turn ~prompt ~answer:("answer " ^ turn) (float_of_int i)
          : Store.canonical_turn))
    [ "b#1", "ask b#1"; "b#2", ""; "b#3", "ask b#3"; "b#4", "ask b#4" ];
  let history =
    agent_core_turn ~turn:"b#1" ~prompt:"ask b#1" ~answer:"answer b#1" ()
    @ agent_core_turn ~turn:"b#2" ~prompt:"look at this" ~tool:"read" ~answer:"answer b#2" ()
    @ agent_core_turn ~turn:"b#3" ~prompt:"ask b#3" ~answer:"answer b#3" ()
  in
  let partial = committed (compact ~keepers_dir ~keeper_id ~prefix:4 history) in
  check bool "the history epoch stops at b#2's tool round" true
    (partial.coverage.through
     = Some
         (A.Through_turn
            { turn = Ids.Turn_id.of_string "b#2"
            ; extent = A.Up_to { ordinal = 1; settled = Some (Ids.Turn_id.of_string "b#1") }
            }));
  let rebuilt = Store.handoff_messages (ok_store (Store.load_handoff_context ~keepers_dir ~keeper_id)) in
  let messages, prefix = Keeper_acp_runtime.For_testing.split_older_for_rollover rebuilt in
  check (list name_t) "the rollover evicts b#2's answer and b#3"
    [ turn_name "b#2" 0; turn_name "b#3" 0; turn_name "b#3" 1 ]
    (List.filteri (fun index _ -> index < prefix) (names (A.atoms_of_messages messages)));
  let rollover =
    committed (compact ~frame:A.Canonical_turns ~keepers_dir ~keeper_id ~prefix messages)
  in
  check bool "the summary takes b#2's final answer" true
    (List.mem "b#2/0 assistant said \"answer b#2\"" (summary_lines rollover));
  check string "the last request is b#3's" "ask b#3" rollover.active_intent
;;

(* A history epoch can settle a turn whose canonical row is missing because
   its commit failed. The watermark then keeps every row, and the list a
   rollover rebuilds holds turns the summary already holds, but not the
   boundary's turn. The front there is only a lower bound: held turns join the
   observations again, yet the last request stays, and a turn the summary does
   not hold still moves it on. *)
let test_a_boundary_turn_missing_from_the_rows_keeps_the_last_request () =
  with_pool
  @@ fun () ->
  with_keepers_dir
  @@ fun keepers_dir ->
  let keeper_id = "missing-row" in
  commit_rows ~keepers_dir ~keeper_id [ "h#1"; "h#2"; "h#3" ];
  commit_rows ~keepers_dir ~keeper_id [ "h#5"; "h#6" ];
  let history =
    List.concat_map
      (fun turn -> agent_core_turn ~turn ~prompt:("ask " ^ turn) ~answer:("answer " ^ turn) ())
      [ "h#1"; "h#2"; "h#3"; "h#4"; "h#5"; "h#6" ]
  in
  let settled = committed (compact ~keepers_dir ~keeper_id ~prefix:8 history) in
  check bool "the history epoch covers h#4 whole" true
    (settled.coverage.through
     = Some (A.Through_turn { turn = Ids.Turn_id.of_string "h#4"; extent = A.Whole_turn }));
  check string "its last request is h#4's" "ask h#4" settled.active_intent;
  check (list string) "no row carries h#4, so every row stays"
    [ "h#1"; "h#2"; "h#3"; "h#5"; "h#6" ]
    (row_ids (ok_store (Store.list_turns ~keepers_dir ~keeper_id)));
  let roll ?keep_ratio () =
    let rebuilt = Store.handoff_messages (ok_store (Store.load_handoff_context ~keepers_dir ~keeper_id)) in
    let messages, prefix =
      Keeper_acp_runtime.For_testing.split_older_for_rollover ?keep_ratio rebuilt
    in
    committed (compact ~frame:A.Canonical_turns ~keepers_dir ~keeper_id ~prefix messages)
  in
  let behind = roll ~keep_ratio:0.5 () in
  check string "a rollover through h#3's prompt keeps h#4's request" "ask h#4"
    behind.active_intent;
  let past = roll () in
  check string "a rollover through h#5 moves it on to h#5's" "ask h#5" past.active_intent;
  check bool "h#5's answer joins the summary" true
    (List.mem "h#5/1 assistant said \"answer h#5\"" (summary_lines past));
  (* A row the history never held, such as a bridged turn, lies before a turn
     the summary holds: it is older than that turn, so it does not set the
     request either, though its answer joins the summary. *)
  let keeper_id = "missing-row-and-unheld-row" in
  commit_rows ~keepers_dir ~keeper_id [ "u#1"; "x#2"; "u#3" ];
  commit_rows ~keepers_dir ~keeper_id [ "u#5" ];
  let history =
    List.concat_map
      (fun turn -> agent_core_turn ~turn ~prompt:("ask " ^ turn) ~answer:("answer " ^ turn) ())
      [ "u#1"; "u#3"; "u#4"; "u#5" ]
  in
  let settled = committed (compact ~keepers_dir ~keeper_id ~prefix:6 history) in
  check string "the history epoch's last request is u#4's" "ask u#4" settled.active_intent;
  let rebuilt = Store.handoff_messages (ok_store (Store.load_handoff_context ~keepers_dir ~keeper_id)) in
  let messages, prefix =
    Keeper_acp_runtime.For_testing.split_older_for_rollover ~keep_ratio:0.5 rebuilt
  in
  check (list name_t) "the rollover evicts u#1 and the unheld x#2"
    [ turn_name "u#1" 0; turn_name "u#1" 1; turn_name "x#2" 0; turn_name "x#2" 1 ]
    (List.filteri (fun index _ -> index < prefix) (names (A.atoms_of_messages messages)));
  let behind =
    committed (compact ~frame:A.Canonical_turns ~keepers_dir ~keeper_id ~prefix messages)
  in
  check string "the unheld row keeps u#4's request" "ask u#4" behind.active_intent;
  check bool "its answer joins the summary" true
    (List.mem "x#2/1 assistant said \"answer x#2\"" (summary_lines behind))
;;

(* A rollover and an overflow retry both open a fresh session, and both
   compact the list it starts from. Once a summary applies, or when the rows
   reach back to the first turn of the message history, that is the handoff
   list: the start holds the summary and the rows past it. Before that, the
   turns no row holds, such as those before a Fresh state, reach the start
   only through the summary, so they compact those turns of the message
   history first, then the handoff list that holds that summary and every
   row. When no row's turn is in the history, as with no row or rows that
   still carry ACP turn ids, the summary takes all of the history and the
   start holds it and every row: those rows may repeat the summarized turns,
   and summarizing them again could make an older request the last one.
   When the handoff list cannot be read or compacted after the history
   summary, every row stays and the start does not count as compacted, so an
   overflow retry compacts again on its next shrink; when the history was
   cleared meanwhile, the run compacts nothing more. With the canonical turn
   store
   unreadable they compact the history, leaving its most recent atoms for
   the start, which sends it. An unreadable compaction store skips the
   compaction, which would fail on the same store. *)
let test_acp_producers_compact_the_list_the_next_session_starts_from () =
  with_pool
  @@ fun () ->
  with_keepers_dir
  @@ fun keepers_dir ->
  let turns = [ "k#1"; "k#2"; "k#3" ] in
  let history =
    List.concat_map
      (fun turn ->
         agent_core_turn ~turn ~prompt:("ask " ^ turn) ~tool:"grep" ~answer:("answer " ^ turn) ())
      turns
  in
  let input_limit =
    Result.get_ok
      (Llm_provider.Input_budget.of_agent_window ~model_id:"acp-test" ~max_context_tokens:200_000)
  in
  let epoch_count keeper_id =
    match C.inspect_stats ~keepers_dir ~keeper_id with
    | Ok stats -> stats.C.epoch_count
    | Error err -> fail (C.store_error_to_string err)
  in
  let producers =
    [ ( "rollover"
      , fun keeper_id ->
          Keeper_acp_runtime.For_testing.compact_for_rollover
            ~keepers_dir
            ~keeper_id
            ~used_tokens:180_000
            ~limit_tokens:200_000
            ~initial_messages:history )
    ; ( "overflow"
      , fun keeper_id ->
          let already_compacted = ref false in
          let epochs_before = epoch_count keeper_id in
          Keeper_acp_runtime.For_testing.compact_once_for_overflow
            ~already_compacted
            ~keepers_dir
            ~keeper_id
            ~input_limit
            ~previous_capacity:400_000
            ~refused_sent_bytes:None
            ~capacity:200_000
            ~initial_messages:history;
          (* No scenario here keeps the rows whole or clears the history, so
             the start is compacted exactly when an epoch commits. *)
          check bool
            (Printf.sprintf "%s after %d epochs: the run counts as compacted when its start is"
               keeper_id epochs_before)
            (epoch_count keeper_id > epochs_before) !already_compacted )
    ]
  in
  let archives ~needle keeper_id =
    List.exists
      (fun (_, _, json) -> contains ~needle json)
      (archived_atoms ~keepers_dir ~keeper_id)
  in
  let archives_a_tool_round = archives ~needle:"call-k#1-grep" in
  let archives_the_answer_to turn = archives ~needle:("answer " ^ turn) in
  let turns_archived_by ~epoch keeper_id =
    List.map
      (fun (_, (name : A.name), _) ->
         match name with
         | A.In_turn { turn; ordinal = _ } -> Ids.Turn_id.to_string turn
         | A.Leading index -> Printf.sprintf "leading %d" index)
      (atoms_of_epoch ~keepers_dir ~keeper_id epoch)
  in
  let start_length keeper_id =
    List.length
      (Keeper_acp_start_list.load
         ~keepers_dir
         ~keeper_id
         ~prefer_handoff:true
         ~history_front:Keeper_turn_history.starts_whole
         ~initial:history
         history
       |> Keeper_acp_start_list.messages)
  in
  let latest_intent keeper_id =
    match ok_compaction (C.latest_anchor ~keepers_dir ~keeper_id) with
    | Some anchor -> anchor.active_intent
    | None -> fail "expected a committed epoch"
  in
  List.iter
    (fun (producer, compact_for) ->
       let fresh_state = producer ^ "-after-fresh-state" in
       commit_rows ~keepers_dir ~keeper_id:fresh_state [ "k#2"; "k#3" ];
       compact_for fresh_state;
       check (list string) (fresh_state ^ ": the history before the rows, then the handoff list")
         [ "message_history"; "canonical_turns" ] (epoch_frames ~keepers_dir ~keeper_id:fresh_state);
       check (list string) (fresh_state ^ ": the history summary stops before the first row's turn")
         [ "k#1"; "k#1"; "k#1" ] (turns_archived_by ~epoch:1 fresh_state);
       check bool (fresh_state ^ ": k#1, which no row holds, with its tool round") true
         (archives_a_tool_round fresh_state);
       check bool (fresh_state ^ ": then the oldest row") true (archives_the_answer_to "k#2" fresh_state);
       check bool (fresh_state ^ ": leaving the newest") false (archives_the_answer_to "k#3" fresh_state);
       check string (fresh_state ^ ": whose last request is k#2's") "ask k#2"
         (latest_intent fresh_state);
       check int (fresh_state ^ ": the start holds the anchor and k#3's row") 3
         (start_length fresh_state);
       commit_rows ~keepers_dir ~keeper_id:fresh_state [ "k#4" ];
       compact_for fresh_state;
       check (list string) (fresh_state ^ ": once a summary applies, the handoff list alone")
         [ "message_history"; "canonical_turns"; "canonical_turns" ]
         (epoch_frames ~keepers_dir ~keeper_id:fresh_state);
       check bool (fresh_state ^ ": through k#3") true (archives_the_answer_to "k#3" fresh_state);
       check bool (fresh_state ^ ": leaving k#4's row") false (archives_the_answer_to "k#4" fresh_state);
       check string (fresh_state ^ ": whose last request is k#3's") "ask k#3" (latest_intent fresh_state);
       check int (fresh_state ^ ": the start holds the anchor and k#4's row") 3
         (start_length fresh_state);
       let one_row = producer ^ "-one-row" in
       commit_rows ~keepers_dir ~keeper_id:one_row [ "k#3" ];
       compact_for one_row;
       check (list string) (one_row ^ ": a handoff list of one row is left whole")
         [ "message_history" ] (epoch_frames ~keepers_dir ~keeper_id:one_row);
       check (list string) (one_row ^ ": after the history before it is summarized")
         [ "k#1"; "k#1"; "k#1"; "k#2"; "k#2"; "k#2" ] (turns_archived_by ~epoch:1 one_row);
       check int (one_row ^ ": so the start holds the summary and the row") 3
         (start_length one_row);
       let current_turn = producer ^ "-with-the-current-turn-row" in
       commit_rows ~keepers_dir ~keeper_id:current_turn [ "k#2"; "k#3"; "acp:sess-1:4" ];
       compact_for current_turn;
       check (list string) (current_turn ^ ": rows after the history are compacted after it")
         [ "message_history"; "canonical_turns" ]
         (epoch_frames ~keepers_dir ~keeper_id:current_turn);
       check bool (current_turn ^ ": through k#3") true (archives_the_answer_to "k#3" current_turn);
       check (list string) (current_turn ^ ": leaving the current turn's row")
         [ "acp:sess-1:4" ]
         (row_ids (ok_store (Store.list_turns ~keepers_dir ~keeper_id:current_turn)));
       check int (current_turn ^ ": for the start, after the anchor") 3 (start_length current_turn);
       let provisional = producer ^ "-acp-turn-id-row" in
       commit_rows ~keepers_dir ~keeper_id:provisional [ "acp:sess-1:4" ];
       compact_for provisional;
       check (list string) (provisional ^ ": a row under an id the history lacks leaves the history")
         [ "message_history" ] (epoch_frames ~keepers_dir ~keeper_id:provisional);
       check bool (provisional ^ ": all of it") true (archives_the_answer_to "k#3" provisional);
       check (list string) (provisional ^ ": and the row")
         [ "acp:sess-1:4" ] (row_ids (ok_store (Store.list_turns ~keepers_dir ~keeper_id:provisional)));
       check int (provisional ^ ": which the start holds after the anchor") 3 (start_length provisional);
       let stale = producer ^ "-acp-turn-id-rows" in
       commit_rows ~keepers_dir ~keeper_id:stale [ "acp:sess-1:1"; "acp:sess-1:2"; "acp:sess-1:3" ];
       compact_for stale;
       check (list string) (stale ^ ": rows that may repeat the summarized turns stay whole")
         [ "message_history" ] (epoch_frames ~keepers_dir ~keeper_id:stale);
       check (list string) (stale ^ ": all of them")
         [ "acp:sess-1:1"; "acp:sess-1:2"; "acp:sess-1:3" ]
         (row_ids (ok_store (Store.list_turns ~keepers_dir ~keeper_id:stale)));
       check string (stale ^ ": so no older request becomes the last one") "ask k#3"
         (latest_intent stale);
       check int (stale ^ ": and the start holds the summary and every row") 7
         (start_length stale);
       let from_the_start = producer ^ "-rows-from-the-first-turn" in
       commit_rows ~keepers_dir ~keeper_id:from_the_start turns;
       compact_for from_the_start;
       check (list string) (from_the_start ^ ": rows from the first turn on are the canonical turn list")
         [ "canonical_turns" ] (epoch_frames ~keepers_dir ~keeper_id:from_the_start);
       check bool (from_the_start ^ ": which holds no tool round") false
         (archives_a_tool_round from_the_start);
       check bool (from_the_start ^ ": through k#2") true (archives_the_answer_to "k#2" from_the_start);
       check bool (from_the_start ^ ": leaving k#3's row") false (archives_the_answer_to "k#3" from_the_start);
       check int (from_the_start ^ ": for the start, after the anchor") 3 (start_length from_the_start);
       compact_for from_the_start;
       check (list string) (from_the_start ^ ": a list of two atoms left commits nothing")
         [ "canonical_turns" ] (epoch_frames ~keepers_dir ~keeper_id:from_the_start);
       let without_rows = producer ^ "-without-rows" in
       compact_for without_rows;
       check (list string) (without_rows ^ ": without rows it compacts the message history")
         [ "message_history" ] (epoch_frames ~keepers_dir ~keeper_id:without_rows);
       check bool (without_rows ^ ": the history it was given") true (archives_a_tool_round without_rows);
       check bool (without_rows ^ ": all of it, since the start holds only the anchor") true
         (archives_the_answer_to "k#3" without_rows);
       check int (without_rows ^ ": which is then the whole start") 1 (start_length without_rows);
       let unreadable = producer ^ "-unreadable-rows" in
       exec_all
         (Store.db_path ~keepers_dir ~keeper_id:unreadable)
         [ "CREATE TABLE canonical_turns (seq INTEGER PRIMARY KEY AUTOINCREMENT, \
            turn_id TEXT NOT NULL UNIQUE, parent_turn_id TEXT, runtime_kind TEXT NOT NULL, \
            runtime_id TEXT NOT NULL, user_input TEXT NOT NULL, tool_calls_json TEXT NOT NULL, \
            assistant_output TEXT NOT NULL, usage_json TEXT NOT NULL, \
            compaction_epoch_id INTEGER, created_at REAL NOT NULL)"
         ];
       compact_for unreadable;
       check (list string) (unreadable ^ ": an unreadable store leaves the message history too")
         [ "message_history" ] (epoch_frames ~keepers_dir ~keeper_id:unreadable);
       check bool (unreadable ^ ": compacted from the history it was given") true
         (archives_a_tool_round unreadable);
       check bool (unreadable ^ ": up to its most recent atoms") false
         (archives_the_answer_to "k#3" unreadable);
       check int (unreadable ^ ": since the start sends that history")
         (List.length history) (start_length unreadable))
    producers;
  let broken = "unreadable-compaction-store" in
  exec_all
    (C.db_path ~keepers_dir ~keeper_id:broken)
    [ "CREATE TABLE compaction_epochs (epoch_id INTEGER PRIMARY KEY, \
       covers_through_turn TEXT NOT NULL, anchor_json TEXT NOT NULL, \
       trigger_json TEXT NOT NULL, evicted_turn_ids_json TEXT NOT NULL, \
       previous_epoch_id INTEGER)"
    ];
  check bool "an unreadable compaction store skips the compaction" true
    (match
       Keeper_acp_runtime.For_testing.next_start_list
         ~keepers_dir
         ~keeper_id:broken
         ~history_front:Keeper_turn_history.starts_whole
         ~initial_messages:history
     with
     | Error
         (Keeper_acp_runtime.For_testing.Store_failed (C.Schema_not_current { found = 0L; _ })) ->
       true
     | Ok _ | Error _ -> false);
  let module R = Keeper_acp_runtime.For_testing in
  let trigger =
    R.overflow_trigger
      ~input_limit
      ~previous_capacity:400_000
      ~refused_sent_bytes:None
      ~capacity:200_000
  in
  let after_summary keeper_id handoff =
    match R.compact_rows_after_summary ~keepers_dir ~keeper_id ~trigger handoff with
    | R.Start_compacted -> "start compacted"
    | R.Nothing_new -> "nothing new"
    | R.Rows_kept_whole -> "rows kept whole"
    | R.History_cleared -> "history cleared"
  in
  let rows_of_stale_ids = Store.load_handoff_context ~keepers_dir ~keeper_id:"rollover-acp-turn-id-rows" in
  check string "after the summary, a handoff list that compacts shrinks the start" "start compacted"
    (after_summary "after-summary-compacts" rows_of_stale_ids);
  check (list string) "after the summary, that compaction commits over the canonical turn list"
    [ "canonical_turns" ] (epoch_frames ~keepers_dir ~keeper_id:"after-summary-compacts");
  check string "after the summary, a compaction that fails keeps every row" "rows kept whole"
    (after_summary broken rows_of_stale_ids);
  check string "after the summary, an unreadable handoff list keeps every row" "rows kept whole"
    (after_summary
       "after-summary-unreadable"
       (Error (Store.Sqlite_error { operation = "load_handoff_context"; detail = "busy" })));
  check string "after the summary, a summary that does not apply means a clear" "history cleared"
    (after_summary
       "after-summary-not-applied"
       (Ok { Store.anchor = None; turns_after_anchor = [] }));
  check (list bool) "an overflow run stops compacting after a compacted start or a clear"
    [ true; false; false; true ]
    (List.map
       R.run_compacted
       [ R.Start_compacted; R.Nothing_new; R.Rows_kept_whole; R.History_cleared ])
;;

let test_canonical_turn_store_compaction_watermark_and_failover () =
  with_pool
  @@ fun () ->
  with_keepers_dir
  @@ fun keepers_dir ->
  let keeper_id = "keeper-e2-regression" in
  (match
     Store.commit_turn ~input_speaker:None ~keepers_dir ~keeper_id ~turn_id:(Ids.Turn_id.of_string "   ")
       ~runtime_kind:Store.Agent_core_http ~runtime_id:"glm:1" ~user_input:"hi"
       ~tool_calls_json:(`List []) ~assistant_output:"ok" ~usage_json:(`Assoc [])
       ~created_at:1.0 ()
   with
   | Error (Store.Corrupt_record _) -> ()
   | Error err -> fail (Store.store_error_to_string err)
   | Ok _ -> fail "blank turn_id must fail closed");
  let t1_id = Ids.Turn_id.of_string "trace-e2:1" in
  (match
     Store.commit_turn ~input_speaker:None ~keepers_dir ~keeper_id ~parent_turn_id:t1_id ~turn_id:t1_id
       ~runtime_kind:Store.Agent_core_http ~runtime_id:"glm:1" ~user_input:"hi"
       ~tool_calls_json:(`List []) ~assistant_output:"ok" ~usage_json:(`Assoc [])
       ~created_at:1.0 ()
   with
   | Error (Store.Corrupt_record _) -> ()
   | Error err -> fail (Store.store_error_to_string err)
   | Ok _ -> fail "self-referencing parent_turn_id must fail closed");
  let t1 =
    commit_row ~keepers_dir ~keeper_id ~turn:"trace-e2:1" ~prompt:"Inspect schema registry"
      ~answer:"HTTP Turn 1 completed schema audit." 10.0
  in
  let t2 =
    commit_row ~kind:Store.Acp_cli ~keepers_dir ~keeper_id ~turn:"acp:sess-1:2"
      ~prompt:"Verify ACP failover" ~answer:"ACP Turn 2 completed failover check." 20.0
  in
  let t3 =
    commit_row ~keepers_dir ~keeper_id ~turn:"trace-e2:3" ~prompt:"Post-eviction retained turn"
      ~answer:"HTTP Turn 3 stays retained verbatim." 30.0
  in
  let t1_rewritten =
    Store.commit_turn ~input_speaker:None ~keepers_dir ~keeper_id ~turn_id:t1_id ~runtime_kind:Store.Agent_core_http
      ~runtime_id:"glm:1" ~user_input:"Inspect schema registry" ~tool_calls_json:(`List [])
      ~assistant_output:"HTTP Turn 1 completed schema audit."
      ~usage_json:(`Assoc [ "input_tokens", `Int 42 ]) ~created_at:11.0 ()
    |> ok_store
  in
  check (option string) "re-committing older t1 preserves original parent (None)" None
    (Option.map Ids.Turn_id.to_string t1_rewritten.parent_turn_id);
  let history = List.concat_map Store.messages_of_canonical_turn [ t1; t2; t3 ] in
  ignore (committed (compact ~frame:A.Canonical_turns ~keepers_dir ~keeper_id ~prefix:4 history) : C.compaction_anchor);
  let handoff = ok_store (Store.load_handoff_context ~keepers_dir ~keeper_id) in
  check (list string) "load_handoff_context excludes compacted T1 & T2 and retains only T3"
    [ "trace-e2:3" ]
    (row_ids handoff.turns_after_anchor);
  ignore
    (commit_row ~kind:Store.Acp_cli ~keepers_dir ~keeper_id ~turn:"acp:sess-2:4"
       ~prompt:"New ACP turn after stale HTTP checkpoint"
       ~answer:"ACP Turn 4 must hydrate onto stale T3 checkpoint without duplicating T3." 40.0
     : Store.canonical_turn);
  let stale_http_checkpoint =
    [ message Agent_core.Types.User [ Agent_core.Types.Text "Post-eviction retained turn" ]
    ; message Agent_core.Types.Assistant [ Agent_core.Types.Text "HTTP Turn 3 stays retained verbatim." ]
    ]
  in
  let hydrated =
    Keeper_canonical_hydrate.missing_turns ~keepers_dir ~keeper_id ~existing_messages:stale_http_checkpoint
    |> ok_store
    |> List.concat_map (fun (m : Agent_core.Types.message) ->
      List.filter_map (function Agent_core.Types.Text s -> Some s | _ -> None) m.content)
    |> String.concat "\n"
  in
  check bool "stale checkpoint hydrates missing ACP T4" true
    (contains ~needle:"ACP Turn 4 must hydrate" hydrated);
  check bool "stale checkpoint does NOT duplicate already-present T3" false
    (contains ~needle:"HTTP Turn 3 stays retained verbatim." hydrated);
  let started_cold = ok_store (Store.load_handoff_context ~keepers_dir ~keeper_id) in
  check bool "a cold start follows a compaction" true (Option.is_some started_cold.anchor);
  check (list string) "a cold start gets the anchor's message, then every turn after it"
    (List.map Agent_core.Types.show_message (Store.handoff_messages started_cold))
    (List.map Agent_core.Types.show_message
       (ok_store (Keeper_canonical_hydrate.missing_turns ~keepers_dir ~keeper_id ~existing_messages:[])));
  ok_store (Store.record_history_reset ~keepers_dir ~keeper_id);
  check int "after history reset, empty checkpoint hydrates 0 messages" 0
    (List.length (ok_store (Keeper_canonical_hydrate.missing_turns ~keepers_dir ~keeper_id ~existing_messages:[])));
  let system_only =
    [ message ~origin:Agent_core.Types.System_context Agent_core.Types.System
        [ Agent_core.Types.Text "standing system prompt" ]
    ]
  in
  check int "after history reset, [System]-only checkpoint hydrates 0 messages" 0
    (List.length
       (ok_store (Keeper_canonical_hydrate.missing_turns ~keepers_dir ~keeper_id ~existing_messages:system_only)));
  let t5 =
    commit_row ~keepers_dir ~keeper_id ~turn:"trace-post-reset#1"
      ~prompt:"Fresh turn after operator history clear" ~answer:"Post-reset continuity works cleanly."
      50.0
  in
  check (option string) "first post-reset turn starts a fresh parent chain (None)" None
    (Option.map Ids.Turn_id.to_string t5.parent_turn_id);
  let post_reset = ok_store (Store.load_handoff_context ~keepers_dir ~keeper_id) in
  check bool "pre-reset compaction anchor suppressed after reset" true (Option.is_none post_reset.anchor);
  check (list string) "only post-reset turns circulate" [ "trace-post-reset#1" ]
    (row_ids post_reset.turns_after_anchor)
;;

let test_canonical_turn_hydration_edge_cases () =
  with_pool
  @@ fun () ->
  with_keepers_dir
  @@ fun keepers_dir ->
  let extract_text messages =
    messages
    |> List.concat_map (fun (m : Agent_core.Types.message) ->
      List.filter_map (function Agent_core.Types.Text s -> Some s | _ -> None) m.content)
    |> String.concat "\n"
  in
  let k_empty = "keeper-empty-store" in
  exec_all (Store.db_path ~keepers_dir ~keeper_id:k_empty) [];
  ok_store
    (Store.suppress_assistant_output ~keepers_dir ~keeper_id:k_empty
       ~turn_id:(Ids.Turn_id.of_string "trace-empty#1"));
  let k_sup = "keeper-suppressed" in
  ignore
    (Store.commit_turn ~input_speaker:None ~keepers_dir ~keeper_id:k_sup ~turn_id:(Ids.Turn_id.of_string "trace-sup#1")
       ~runtime_kind:Store.Acp_cli ~runtime_id:"agy:opus" ~user_input:"Post board update"
       ~tool_calls_json:(`List [ `Assoc [ "tool_name", `String "board_post" ] ])
       ~assistant_output:"Suppressed narration that must never resurrect" ~usage_json:(`Assoc [])
       ~created_at:10.0 ()
     |> ok_store
     : Store.canonical_turn);
  ok_store
    (Store.suppress_assistant_output ~keepers_dir ~keeper_id:k_sup
       ~turn_id:(Ids.Turn_id.of_string "trace-sup#1"));
  let bridged = [ Keeper_turn_ref_metadata.bridged_key, `String "trace-sup#1" ] in
  let bridged_messages =
    [ message ~metadata:bridged Agent_core.Types.User [ Agent_core.Types.Text "Post board update" ]
    ; message ~metadata:bridged Agent_core.Types.Assistant
        [ Agent_core.Types.ToolUse { id = "tc1"; name = "board_post"; input = `Assoc [] } ]
    ]
  in
  check int "suppressed bridged turn hydrates 0 duplicates" 0
    (List.length
       (ok_store (Keeper_canonical_hydrate.missing_turns ~keepers_dir ~keeper_id:k_sup ~existing_messages:bridged_messages)));
  check bool "suppressed prose never resurrected on cold start" false
    (contains ~needle:"Suppressed narration"
       (extract_text (ok_store (Keeper_canonical_hydrate.missing_turns ~keepers_dir ~keeper_id:k_sup ~existing_messages:[]))));
  let k_multi = "keeper-multiblock" in
  ignore
    (commit_row ~keepers_dir ~keeper_id:k_multi ~turn:"trace-multi#1" ~prompt:"Summarize two parts"
       ~answer:"First paragraph.\nSecond paragraph." 20.0
     : Store.canonical_turn);
  let multiblock =
    [ message Agent_core.Types.User [ Agent_core.Types.Text "Summarize two parts" ]
    ; message Agent_core.Types.Assistant
        [ Agent_core.Types.Text "First paragraph."; Agent_core.Types.Text "Second paragraph." ]
    ]
  in
  check int "multi-Text-block checkpoint matches joined assistant_output (0 duplicates)" 0
    (List.length
       (ok_store (Keeper_canonical_hydrate.missing_turns ~keepers_dir ~keeper_id:k_multi ~existing_messages:multiblock)));
  let k_rep = "keeper-repeated-wake" in
  let wake_prompt = "Check inbox and board." in
  let wake_reply = "All clear." in
  let r1 = commit_row ~keepers_dir ~keeper_id:k_rep ~turn:"trace-rep#1" ~prompt:wake_prompt ~answer:wake_reply 10.0 in
  let r2 =
    commit_row ~kind:Store.Acp_cli ~keepers_dir ~keeper_id:k_rep ~turn:"trace-rep#2"
      ~prompt:"Investigate ACP failover" ~answer:"ACP Turn 2 unique result." 20.0
  in
  let r3 =
    commit_row ~kind:Store.Acp_cli ~keepers_dir ~keeper_id:k_rep ~turn:"trace-rep#3"
      ~prompt:wake_prompt ~answer:wake_reply 30.0
  in
  let untagged_r1 =
    [ message Agent_core.Types.User [ Agent_core.Types.Text wake_prompt ]
    ; message Agent_core.Types.Assistant [ Agent_core.Types.Text wake_reply ]
    ]
  in
  let hydrated_ids =
    ok_store (Keeper_canonical_hydrate.missing_turns ~keepers_dir ~keeper_id:k_rep ~existing_messages:untagged_r1)
    |> List.filter_map (fun (m : Agent_core.Types.message) ->
      if m.role = Agent_core.Types.User
      then (
        match List.assoc_opt Store.canonical_turn_id_metadata_key m.metadata with
        | Some (`String s) -> Some s
        | Some _ | None -> None)
      else None)
  in
  check (list string) "repeated wake prompt hydrates BOTH T2 and T3 (never skips T2)"
    [ "trace-rep#2"; "trace-rep#3" ]
    hydrated_ids;
  let history = List.concat_map Store.messages_of_canonical_turn [ r1; r2; r3 ] in
  ignore (committed (compact ~keepers_dir ~keeper_id:k_rep ~prefix:2 history) : C.compaction_anchor);
  check (list string) "compacting only T1 keeps T2 and the repeated-prompt T3"
    [ "trace-rep#2"; "trace-rep#3" ]
    (row_ids (ok_store (Store.load_handoff_context ~keepers_dir ~keeper_id:k_rep)).turns_after_anchor)
;;

let test_canonical_turn_multi_epoch_watermark_monotonicity () =
  with_pool
  @@ fun () ->
  with_keepers_dir
  @@ fun keepers_dir ->
  let keeper_id = "multi-epoch-keeper" in
  let wake_prompt = "Routine autonomous check." in
  let wake_reply = "Everything green." in
  let row ?kind turn prompt answer at =
    ignore (commit_row ?kind ~keepers_dir ~keeper_id ~turn ~prompt ~answer at : Store.canonical_turn)
  in
  row "trace-me#1" wake_prompt wake_reply 10.0;
  row ~kind:Store.Acp_cli "trace-me#2" "Fix queue backpressure" "Applied bounded queue" 20.0;
  row ~kind:Store.Acp_cli "trace-me#3" wake_prompt wake_reply 30.0;
  row "trace-me#4" "Live follow-up question" "Live answer" 40.0;
  let rebuilt () = Store.handoff_messages (ok_store (Store.load_handoff_context ~keepers_dir ~keeper_id)) in
  let remaining () = row_ids (ok_store (Store.load_handoff_context ~keepers_dir ~keeper_id)).turns_after_anchor in
  let a1 = committed (compact ~frame:A.Canonical_turns ~keepers_dir ~keeper_id ~prefix:4 (rebuilt ())) in
  check int "epoch 1" 1 a1.epoch_id;
  check (list string) "after epoch 1 only T3 and T4 remain" [ "trace-me#3"; "trace-me#4" ] (remaining ());
  let a2 = committed (compact ~frame:A.Canonical_turns ~keepers_dir ~keeper_id ~prefix:2 (rebuilt ())) in
  check int "epoch 2" 2 a2.epoch_id;
  check (list string) "the repeated prompt in T3 advances the cutoff to T3" [ "trace-me#4" ] (remaining ());
  let a3 =
    committed
      (compact ~keepers_dir ~keeper_id ~prefix:2
         [ message Agent_core.Types.User [ Agent_core.Types.Text "Unmapped historical prompt" ]
         ; message Agent_core.Types.Assistant [ Agent_core.Types.Text "Unmapped historical reply" ]
         ])
  in
  check int "epoch 3" 3 a3.epoch_id;
  check bool "an untagged list settles no turn" true (Option.is_none (A.settled_turn a3.coverage));
  check (list string) "the earlier cutoff still holds" [ "trace-me#4" ] (remaining ());
  row ~kind:Store.Acp_cli "trace-me#5" "Post-epoch-3 ACP turn" "Post-epoch-3 reply" 50.0;
  check (list string) "a later commit appends after T4" [ "trace-me#4"; "trace-me#5" ] (remaining ())
;;

let test_canonical_turn_disk_lifecycle_prune_and_delete () =
  with_pool
  @@ fun () ->
  with_keepers_dir
  @@ fun keepers_dir ->
  check int "declarative max_retained_turns default is 2000" 2000 Store.max_retained_turns;
  let keeper_id = "lifecycle-keeper" in
  let commit turn n = commit_row ~keepers_dir ~keeper_id ~turn ~prompt:("prompt " ^ n) ~answer:("reply " ^ n) in
  let l1 = commit "lc#1" "1" 10.0 in
  let l2 = commit "lc#2" "2" 20.0 in
  let l3 = commit "lc#3" "3" 30.0 in
  let db_file = Store.db_path ~keepers_dir ~keeper_id in
  let pragma sql =
    let db = Sqlite3.db_open ~mode:`READONLY db_file in
    Fun.protect
      ~finally:(fun () -> ignore (Sqlite3.db_close db : bool))
      (fun () ->
         let stmt = Sqlite3.prepare db sql in
         Fun.protect
           ~finally:(fun () -> ignore (Sqlite3.finalize stmt : Sqlite3.Rc.t))
           (fun () ->
              match Sqlite3.step stmt with
              | Sqlite3.Rc.ROW -> Sqlite3.column_int stmt 0
              | _ -> -1))
  in
  check int "canonical turn DB enables PRAGMA auto_vacuum = INCREMENTAL (2)" 2 (pragma "PRAGMA auto_vacuum;");
  check int "canonical turn DB records its layout version" 2 (pragma "PRAGMA user_version;");
  check int "canonical turn DB is owner-only" 0o600
    ((Unix.stat db_file).Unix.st_perm land 0o777);
  let next_user = message ~metadata:(stamped "lc#4") Agent_core.Types.User [ Agent_core.Types.Text "prompt 4" ] in
  let history = List.concat_map Store.messages_of_canonical_turn [ l1; l2; l3 ] @ [ next_user ] in
  ignore (committed (compact ~frame:A.Canonical_turns ~keepers_dir ~keeper_id ~prefix:4 history) : C.compaction_anchor);
  check int "compaction DB is owner-only" 0o600
    ((Unix.stat (C.db_path ~keepers_dir ~keeper_id)).Unix.st_perm land 0o777);
  check (list string) "compaction watermark pruned compacted lc#1 & lc#2" [ "lc#3" ]
    (row_ids (ok_store (Store.list_turns ~keepers_dir ~keeper_id)));
  ignore (committed (compact ~frame:A.Canonical_turns ~keepers_dir ~keeper_id ~prefix:6 history) : C.compaction_anchor);
  check int "all compacted rows pruned" 0 (List.length (ok_store (Store.list_turns ~keepers_dir ~keeper_id)));
  let l4 = commit "lc#4" "4" 40.0 in
  check (option string) "post-compaction commit chains parent across the pruned watermark" (Some "lc#3")
    (Option.map Ids.Turn_id.to_string l4.parent_turn_id);
  ok_store (Store.record_history_reset ~keepers_dir ~keeper_id);
  check int "history reset pruned all pre-reset rows" 0
    (List.length (ok_store (Store.list_turns ~keepers_dir ~keeper_id)));
  let l5 = commit "lc#5" "5" 50.0 in
  check (option string) "first post-reset commit starts fresh parent chain (None)" None
    (Option.map Ids.Turn_id.to_string l5.parent_turn_id);
  let cap_keeper = "cap-keeper" in
  for i = 1 to 12 do
    ignore
      (Store.commit_turn ~input_speaker:None ~keepers_dir ~keeper_id:cap_keeper
         ~turn_id:(Ids.Turn_id.of_string (Printf.sprintf "cap#%d" i)) ~runtime_kind:Store.Acp_cli
         ~runtime_id:"acp:1" ~user_input:(Printf.sprintf "cap prompt %d" i) ~tool_calls_json:(`List [])
         ~assistant_output:(Printf.sprintf "cap reply %d" i) ~usage_json:(`Assoc [])
         ~max_retained_turns:5 ~created_at:(float_of_int i) ()
       |> ok_store
       : Store.canonical_turn)
  done;
  check (list string) "retention cap keeps strictly the newest 5 turns in seq order"
    [ "cap#8"; "cap#9"; "cap#10"; "cap#11"; "cap#12" ]
    (row_ids (ok_store (Store.list_turns ~keepers_dir ~keeper_id:cap_keeper)));
  let cap_db = Store.db_path ~keepers_dir ~keeper_id:cap_keeper in
  List.iter
    (fun suffix ->
       let path = cap_db ^ suffix in
       if not (Sys.file_exists path)
       then ignore (Fs_compat.save_file_atomic path "sidecar" : (unit, string) result))
    [ "-wal"; "-shm"; "-journal" ];
  check bool "db exists before delete_store" true (Sys.file_exists cap_db);
  ok_store (Store.delete_store ~keepers_dir ~keeper_id:cap_keeper);
  List.iter
    (fun suffix ->
       check bool (Printf.sprintf "delete_store removed %s" suffix) false
         (Sys.file_exists (cap_db ^ suffix)))
    [ ""; "-wal"; "-shm"; "-journal" ];
  ok_store (Store.delete_store ~keepers_dir ~keeper_id:cap_keeper)
;;

let () =
  run
    "Keeper_compaction"
    [ ( "atom names and coverage"
      , [ test_case "names follow turns and continue on re-entry" `Quick test_atom_names_follow_turns
        ; test_case "covered end reads names only" `Quick test_covered_end_reads_names_only
        ; test_case "front reads the other kind by turn" `Quick
            test_front_reads_the_other_kind_by_turn
        ; test_case "advance names the boundary, settled turn and beyond" `Quick
            test_advance_names_the_boundary
        ; test_case "settled turn stops at an open earlier turn" `Quick
            test_settled_turn_stops_at_an_open_turn
        ; test_case "coverage and anchor codecs are strict" `Quick test_codecs_are_strict
        ] )
    ; ( "tool output"
      , [ test_case "structured handle & 4 KiB head+tail preview & non-Scanf marker" `Quick
            test_tool_output_structured_handle_and_head_tail_preview
        ] )
    ; ( "anchored compaction"
      , [ test_case "consecutive receipts keep their source through roll-off" `Quick
            test_grouped_atom_receipts
        ; test_case "typed tool evidence survives restart" `Quick
            test_transcript_evidence_survives_restart
        ; test_case "delegation lookup after restart" `Quick test_delegation_lookup_after_restart
        ; test_case "leading atoms are archived once" `Quick test_leading_atoms_are_archived_once
        ; test_case "a prepared epoch commits only when asked" `Quick
            test_a_prepared_epoch_commits_only_when_asked
        ; test_case "current-turn round drop is not archived again" `Quick
            test_current_turn_round_drop_is_not_archived_again
        ; test_case "consumer cuts after the covered turn" `Quick
            test_consumer_cuts_after_the_covered_turn
        ; test_case "bounded anchor across epochs and provider limits" `Quick
            test_bounded_anchor_across_epochs
        ; test_case "repeated text atoms are distinct by name" `Quick
            test_repeated_text_atoms_are_distinct_by_name
        ; test_case "a split turn is covered up to the boundary" `Quick
            test_split_turn_is_covered_up_to_the_boundary
        ; test_case "concurrent compactions serialize" `Quick test_concurrent_compactions_serialize
        ; test_case "epoch listener receives the workspace" `Quick
            test_epoch_listener_receives_the_workspace
        ; test_case "a host prompt does not become the intent" `Quick
            test_a_host_prompt_does_not_become_the_intent
        ; test_case "a guest request becomes the intent" `Quick
            test_a_guest_request_becomes_the_intent
        ; test_case "the intent comes from the archive when a batch has none" `Quick
            test_the_intent_comes_from_the_archive_when_a_batch_has_none
        ; test_case "a clear ends the summary" `Quick test_a_clear_ends_the_summary
        ; test_case "an unattributed input does not become the intent" `Quick
            test_an_unattributed_input_does_not_become_the_intent
        ; test_case "a canonical row keeps its input speaker" `Quick
            test_a_canonical_row_keeps_its_input_speaker
        ; test_case "unrecognized speakers preserve handoff without granting authority" `Quick
            test_canonical_turns_with_unrecognized_speakers
        ; test_case "unrecognized speakers do not hide damaged canonical turns" `Quick
            test_unknown_speaker_does_not_hide_corruption
        ; test_case "secrets are redacted at the storage boundary" `Quick
            test_secrets_are_redacted_at_the_storage_boundary
        ; test_case "an archived blob reference stays live" `Quick
            test_an_archived_blob_reference_stays_live
        ; test_case "an archived inline result keeps its manifest live" `Quick
            test_an_archived_inline_result_keeps_its_manifest_live
        ; test_case "per-keeper token is redacted under config/keepers" `Quick
            test_per_keeper_token_is_redacted_under_config_keepers
        ; test_case "zero-byte database reads as empty" `Quick test_zero_byte_database_reads_as_empty
        ; test_case "compaction DB enables auto_vacuum and maintain preserves memory" `Quick
            test_compaction_auto_vacuum_and_maintain
        ; test_case "stores written before the hard cut are refused" `Quick
            test_stores_written_before_the_hard_cut_are_refused
        ] )
    ; ( "canonical turn store"
      , [ test_case "watermark follows the settled turn" `Quick test_watermark_follows_the_settled_turn
        ; test_case "ACP rebuilt list cuts the checkpoint history" `Quick
            test_acp_rebuilt_list_cuts_the_checkpoint_history
        ; test_case "accepted ACP history uses the Keeper turn identity" `Quick
            test_only_accepted_acp_history_uses_keeper_turn_identity
        ; test_case "ACP rollover archives a turn the history covered in part" `Quick
            test_acp_rollover_archives_a_turn_the_history_covered_in_part
        ; test_case "history compaction archives what a rollover did not" `Quick
            test_history_compaction_archives_what_a_rollover_did_not
        ; test_case "a lagging kind neither rewinds the summary nor the cut" `Quick
            test_a_lagging_kind_neither_rewinds_the_summary_nor_the_cut
        ; test_case "a turn without a prompt row keeps its answer in the summary" `Quick
            test_a_turn_without_a_prompt_row_keeps_its_answer_in_the_summary
        ; test_case "a boundary turn missing from the rows keeps the last request" `Quick
            test_a_boundary_turn_missing_from_the_rows_keeps_the_last_request
        ; test_case "ACP producers compact the list the next session starts from" `Quick
            test_acp_producers_compact_the_list_the_next_session_starts_from
        ; test_case "compaction watermark, cycle guard & failover hydration" `Quick
            test_canonical_turn_store_compaction_watermark_and_failover
        ; test_case "hydration: suppressed terminal effect, multi-block & repeated prompts" `Quick
            test_canonical_turn_hydration_edge_cases
        ; test_case "multi-epoch watermark monotonicity & unmapped epoch floor" `Quick
            test_canonical_turn_multi_epoch_watermark_monotonicity
        ; test_case "disk lifecycle: auto_vacuum, prune, retention cap & delete_store" `Quick
            test_canonical_turn_disk_lifecycle_prune_and_delete
        ] )
    ]
;;
