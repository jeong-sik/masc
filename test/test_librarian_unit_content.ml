(* The content of one unit of a Keeper's turn log, read as items
   (RFC librarian-call-only-proposes §5.1, §5.3, §5.5): every store's rows in
   the unit's order with the conversation from the one record that holds it,
   what a store does not hold named the way the line names it with the rest
   still read, and a bundle that is there and does not read. *)

open Alcotest
module Unread = Masc.Librarian_unread
module Content = Masc.Librarian_unit_content
module Read_unit = Masc.Librarian_read_unit
module Unit = Masc.Librarian_unit
module Fragments = Masc.Keeper_turn_fragments
module History = Masc.Keeper_context_core_history
module Objects = Agent_core.Checkpoint_objects
module Types = Agent_core.Types

let keeper_name = "keeper-a"
let session_id = "session-1"
let turn_ref = Ids.Turn_ref.make ~trace_id:session_id ~absolute_turn:1

let message ~role text : Types.message =
  { origin = Llm_provider.Types.Conversation
  ; role
  ; content = [ Types.Text text ]
  ; name = None
  ; tool_call_id = None
  ; metadata = []
  }
;;

let checkpoint messages =
  Agent_core.Checkpoint.
    { provider_binding = None
    ; version = checkpoint_version
    ; session_id
    ; agent_name = "test-agent"
    ; model = "test-model"
    ; system_prompt = None
    ; messages
    ; usage = Agent_core.Types.empty_usage
    ; turn_count = 1
    ; created_at = 1000.0
    ; tools = []
    ; tool_choice = None
    ; disable_parallel_tool_use = false
    ; temperature = None
    ; top_p = None
    ; top_k = None
    ; min_p = None
    ; reasoning_effort = None
    ; enable_thinking = None
    ; preserve_thinking = None
    ; response_format = Agent_core.Types.Off
    ; cache_system_prompt = false
    ; context = Agent_core.Context.create_sync ()
    ; pending_input = None
    ; working_context = None
    }
;;

(* The messages closed as one bundle under the session's objects. *)
let stored_bundle ~session_dir messages =
  match Objects.plan_save (Objects.create_memo ()) Turn_closes (checkpoint messages) with
  | Error error -> fail (Agent_core.Error.to_string error)
  | Ok plan ->
    Fs_compat.mkdir_p session_dir;
    (match Masc.Keeper_checkpoint_object_store.write ~session_dir plan.objects with
     | Error error -> fail (Masc.Keeper_checkpoint_object_store.write_error_to_string error)
     | Ok (_ : int) -> ());
    (match plan.head.history.turns with
     | [ turn ] -> turn.bundle
     | turns -> failf "expected one closed turn, the plan has %d" (List.length turns))
;;

let size path = if Sys.file_exists path then (Unix.stat path).st_size else 0

let append_raw path text =
  Fs_compat.mkdir_p (Filename.dirname path);
  Out_channel.with_open_gen [ Open_wronly; Open_append; Open_creat ] 0o600 path (fun channel ->
    Out_channel.output_string channel text)
;;

let req_id value =
  match Keeper_chat_delivery_identity.Request_id.of_string value with
  | Ok id -> id
  | Error detail -> failf "invalid request id %S: %s" value detail
;;

let external_item ?(conversation_id = "agent:unit") ?external_message preview :
    Masc.Keeper_external_attention.item
  =
  { event_id = Masc.Keeper_external_attention.event_id_of_dedupe_key preview
  ; dedupe_key = preview
  ; keeper_name
  ; conversation = { conversation_id; surface = Agent }
  ; external_message
  ; source_label = "agent"
  ; actor =
      { actor_id = Some "external"; display_name = Some "External"; authority = External; account = None }
  ; urgency = Ambient
  ; content_preview = preview
  ; content_ref = None
  ; received_at = 1.5
  ; metadata = []
  ; attachments = None
  }
;;

(* What each store holds after one turn: two chat rows, two external rows,
   a bundle of three messages, two history rows and one internal row. *)
type stored =
  { stores : Content.stores
  ; session : Masc.Keeper_context_core.session_context
  ; bundle : Objects.digest
  ; session_dir : string
  ; history : int list (** The history file's end after each row. *)
  ; internal : int
  ; chat : int list
  ; external_path : string
  ; internal_path : string
  }

let with_stores f =
  Eio_main.run
  @@ fun env ->
  if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_dir = Filename.temp_dir "unit-content" "" in
  let session = Masc.Keeper_context_core.create_session ~session_id ~base_dir in
  let session_dir = session.Keeper_types.session_dir in
  let stores : Content.stores =
    { session_dir =
        (fun ~session ->
          if String.equal session session_id then session_dir else failf "no session %s" session)
    ; base_path = base_dir
    ; keeper_name
    }
  in
  let bundle =
    stored_bundle ~session_dir
      [ message ~role:User "first"; message ~role:Assistant "second"; message ~role:User "third" ]
  in
  let history_path = Fragments.path ~session_dir Main in
  let persist source role text =
    History.persist_message ~keeper_name ~turn_ref ~source session (message ~role text);
    size history_path
  in
  let after_q1 = persist Masc.Keeper_types_support.Direct_user User "q1" in
  let after_a1 = persist Masc.Keeper_types_support.Direct_assistant Assistant "a1" in
  History.persist_message ~keeper_name ~turn_ref ~source:Masc.Keeper_types_support.Internal_assistant
    session (message ~role:Assistant "noted");
  let internal_path = Fragments.path ~session_dir Internal in
  let chat_path = Masc.Keeper_chat_store.chat_path ~base_dir ~keeper_name in
  let speaker : Masc.Keeper_chat_store.speaker =
    { speaker_id = Some "owner"; speaker_name = Some "Owner"; speaker_authority = Owner }
  in
  let chat content =
    Masc.Keeper_chat_store.append_user_message ~base_dir ~keeper_name ~content ~speaker ();
    size chat_path
  in
  let after_c1 = chat "c1" in
  let after_c2 = chat "c2" in
  let external_path = Masc.Keeper_external_attention.attention_path ~base_path:base_dir ~keeper_name in
  List.iter
    (fun preview ->
       append_raw external_path
         (Yojson.Safe.to_string
            (Masc.Keeper_external_attention.event_to_json (Recorded (external_item preview)))
          ^ "\n"))
    [ "e1"; "e2" ];
  f
    { stores
    ; session
    ; bundle
    ; session_dir
    ; history = [ after_q1; after_a1 ]
    ; internal = size internal_path
    ; chat = [ after_c1; after_c2 ]
    ; external_path
    ; internal_path
    }
;;

let range from until : Unit.range = { from; until }
let slice bundle skip take : Masc.Keeper_turn_log.slice = { bundle; skip; take }

let through : Masc.Keeper_turn_log.mark =
  { trace = session_id
  ; closed_messages = 3
  ; session = session_id
  ; history_bytes = 0
  ; internal_bytes = 0
  ; chat_bytes = 0
  ; external_rows = 0
  }
;;

let span source : Unread.span =
  { line = 100
  ; past_line = 200
  ; at = 5.0
  ; from = { through with closed_messages = 0 }
  ; through
  ; next = through
  ; source
  ; resume = None
  }
;;

let fragment_text : Fragments.fragment -> string = function
  | Message { message; _ } -> Types.text_of_content message.content
  | Tool_observation { observation; _ } -> "tool " ^ observation.tool_name
;;

let body_text : Read_unit.body -> string = function
  | Chat_row { message = Some { role = Tool; tool_call_name = Some name; tool_call_id = Some id; _ }; _ } ->
    Printf.sprintf "chat tool %s(%s)" name id
  | Chat_row { message = Some { role = Tool; tool_call_name = Some name; tool_call_id = None; _ }; _ } ->
    "chat tool " ^ name
  | Chat_row { message = Some { role = Request_failure; content; _ }; _ } -> "chat failure " ^ content
  | Chat_row { message = Some chat; _ } -> "chat " ^ chat.content
  | Chat_row { message = None; _ } -> "chat row the reader dropped"
  | External_row item -> "external " ^ item.content_preview
  | Message message -> "message " ^ Types.text_of_content message.content
  | Fragment { file = Main; line = Fragment fragment } -> "history " ^ fragment_text fragment
  | Fragment { file = Internal; line = Fragment fragment } -> "internal " ^ fragment_text fragment
  | Fragment { line = Untagged; _ } -> "untagged"
;;

let range_text ({ from; until } : Unit.range) = Printf.sprintf "%d-%d" from until

let missing_text : Unit.missing_part -> string = function
  | Bundle { skip; take; _ } -> Printf.sprintf "bundle %d+%d" skip take
  | History_bytes range -> "history bytes " ^ range_text range
  | Internal_bytes range -> "internal bytes " ^ range_text range
  | Chat_bytes range -> "chat bytes " ^ range_text range
  | External_rows range -> "external rows " ^ range_text range
  | Undecodable_history_line { offset } -> Printf.sprintf "history line at %d" offset
  | Undecodable_internal_line { offset } -> Printf.sprintf "internal line at %d" offset
  | Undecodable_external_row { row } -> Printf.sprintf "external row %d" row
;;

let read_text stores span =
  match Content.read stores span ~take:Rest_of_unit with
  | Error (Unreadable { line }) -> [ Printf.sprintf "content of %d unreadable" line ]
  | Error (Unread { detail }) -> [ "unread: " ^ detail ]
  | Ok { unit = unit_; ends = (_ : Masc.Librarian_log.within) } ->
    let item segment ({ index; body; name = (_ : Unit.item_name) } : Read_unit.item) =
      Printf.sprintf "%s %d %s" segment index (body_text body)
    in
    (match unit_.kind with
     | Turn { unattributed; own; _ } ->
       List.map (item "unattributed") unattributed @ List.map (item "own") own
     | Reset { items; _ } -> List.map (item "reset") items)
    @ List.map (fun part -> "missing " ^ missing_text part) unit_.missing
;;

let files ?(history = range 0 0) ?(internal = range 0 0) () = Unread.Official_files { history; internal }
let checkpoint ?(internal = range 0 0) slices = Unread.Checkpoint { slices; internal }

let every ?(history = range 0 0) ?(internal = range 0 0) slices =
  Unread.Every_record { slices; history; internal }
;;

let segment ?(record = files ()) ?(chat = range 0 0) ?(external_rows = range 0 0) () : Unread.segment =
  { record; chat; external_rows }
;;

(* Each store's rows, a segment at a time: chat, external, then the
   conversation's record. The own segment's items are numbered after the
   unattributed ones. *)
let test_each_store_in_order () =
  with_stores
  @@ fun stored ->
  let after_a1, after_c1, after_c2 =
    match stored.history, stored.chat with
    | [ (_ : int); after_a1 ], [ after_c1; after_c2 ] -> after_a1, after_c1, after_c2
    | _ -> fail "the fixture wrote two history rows and two chat rows"
  in
  let unattributed =
    segment
      ~record:(files ~history:(range 0 after_a1) ~internal:(range 0 stored.internal) ())
      ~chat:(range 0 after_c1) ~external_rows:(range 0 1) ()
  in
  let own =
    segment ~record:(checkpoint [ slice stored.bundle 1 2 ]) ~chat:(range after_c1 after_c2)
      ~external_rows:(range 1 2) ()
  in
  let opened : Read_unit.opened_line =
    Opened_read { runtime = "glm-main"; task = No_task; stimuli = [] }
  in
  check (list string) "every item, in the unit's order"
    [ "unattributed 0 chat c1"
    ; "unattributed 1 external e1"
    ; "unattributed 2 history q1"
    ; "unattributed 3 history a1"
    ; "unattributed 4 internal noted"
    ; "own 5 chat c2"
    ; "own 6 external e2"
    ; "own 7 message second"
    ; "own 8 message third"
    ]
    (read_text stored.stores
       (span (Turn { turn = 10; outcome = Completed; opened; unattributed; own })))
;;

(* A bundle that is not stored, bytes past a file's end, rows that do not
   decode and rows the external store does not have are named. Everything
   else the unit names is read. *)
let test_what_a_store_does_not_hold () =
  with_stores
  @@ fun stored ->
  let after_a1, after_c2 =
    match List.rev stored.history, List.rev stored.chat with
    | after_a1 :: _, after_c2 :: _ -> after_a1, after_c2
    | _ -> fail "the fixture wrote history and chat rows"
  in
  append_raw stored.internal_path "not json\n";
  append_raw stored.external_path "x\n";
  let absent = Objects.digest_of_bytes "a bundle that was never stored" in
  let read record =
    read_text stored.stores
      (span
         (Announced_reset
            { cause = Recovered
            ; segment =
                segment ~record ~chat:(range after_c2 (after_c2 + 10)) ~external_rows:(range 1 4) ()
            }))
  in
  let chat_and_external =
    [ Printf.sprintf "missing chat bytes %d-%d" after_c2 (after_c2 + 10)
    ; "missing external row 2"
    ; "missing external rows 3-4"
    ]
  in
  check (list string) "the checkpoint's messages that are there, then what is not"
    ([ "reset 0 external e2"; "reset 1 message first" ] @ chat_and_external @ [ "missing bundle 0+1" ])
    (read (checkpoint [ slice absent 0 1; slice stored.bundle 0 1 ]));
  check (list string) "the files' rows that are there, then what is not"
    (("reset 0 external e2" :: chat_and_external)
     @ [ Printf.sprintf "missing history bytes %d-%d" after_a1 (after_a1 + 40)
       ; Printf.sprintf "missing internal line at %d" stored.internal
       ])
    (read
       (files ~history:(range after_a1 (after_a1 + 40))
          ~internal:(range stored.internal (size stored.internal_path)) ()))
;;

(* A bundle that is there and does not match its digest, and one that holds
   fewer messages than a slice takes, stop the read. *)
let test_a_bundle_that_does_not_read () =
  with_stores
  @@ fun stored ->
  let changed = Objects.digest_of_bytes "the bytes this digest names" in
  append_raw (Masc.Keeper_checkpoint_object_store.path ~session_dir:stored.session_dir changed) "other bytes";
  let reading slices =
    read_text stored.stores
      (span (Announced_reset { cause = Recovered; segment = segment ~record:(checkpoint slices) () }))
  in
  check (list string) "a bundle whose bytes changed" [ "content of 100 unreadable" ]
    (reading [ slice changed 0 1 ]);
  check (list string) "a slice past the bundle's messages" [ "content of 100 unreadable" ]
    (reading [ slice stored.bundle 2 2 ])
;;

(* A later span can fail after the reader already made a whole
   question. It must not hide that prefix or be counted in its reach. *)
let test_content_fault_after_work () =
  with_stores @@ fun stored ->
  let module Q = Masc.Librarian_question_units in
  let make line segment =
    let part = span (Announced_reset { cause = Recovered; segment }) in
    { part with line; past_line = line + 10 }
  in
  let bundle line digest skip take =
    make line (segment ~record:(checkpoint [ slice digest skip take ]) ())
  in
  let first = bundle 10 stored.bundle 0 1 in
  let empty = make 20 (segment ()) in
  let empty = { empty with next = { through with closed_messages = 0 } } in
  let last = bundle 50 stored.bundle 1 1 in
  let read head after = Q.contents stored.stores ~width:All { before = []; head; after } in
  let prefix head failure head_items missing =
    match read head [ empty; failure; last ] with
    | Error _ -> fail "a later content error suppressed a completed unit"
    | Ok { reach; offered; units; trace } ->
      check (list int) "only the prefix" [ 10; 20 ]
        (List.map (fun (u : Read_unit.t) -> u.line) units);
      check int "stops at the last empty span" empty.past_line reach.turn_log_offset;
      check bool "keeps that boundary" true (reach.covered = empty.next);
      check string "prefix trace" empty.through.trace trace;
      check (pair int int) "only successfully read, nonempty units"
        (1, head_items) (offered.units, offered.head_items);
      check int "only real missing parts" missing (List.length (Read_unit.missing_at units))
  in
  let broken = bundle 30 stored.bundle 2 2 in
  prefix first broken 1 0;
  prefix (bundle 10 (Objects.digest_of_bytes "absent") 0 1) broken 0 1;
  (match read broken [ last ] with
   | Error (Content_unreadable { span }) -> check int "the next head is the fault" 30 span.line
   | _ -> fail "a bad head is still a fault");
  Sys.remove stored.external_path;
  Unix.mkdir stored.external_path 0o700;
  let offline = make 30 (segment ~external_rows:(range 0 1) ()) in
  prefix first offline 1 0;
  match read offline [ last ] with
  | Error (Content_unread _) -> ()
  | _ -> fail "an inaccessible head is still a read error"
;;

(* §5.3: each record reads what its turn left nowhere else. One turn on
   Agent Core reads its checkpoint and the internal file, which holds only
   the reply the checkpoint does not replay, and not the main file, which
   says what the checkpoint says. One turn on an official client reads both
   files, its tool observation among them. A stretch that can hold several
   turns reads all three. *)
let test_each_record_reads_what_only_it_holds () =
  with_stores
  @@ fun stored ->
  let history = range 0 (size (Fragments.path ~session_dir:stored.session_dir Main)) in
  let slices = [ slice stored.bundle 0 3 ] in
  let read record =
    read_text stored.stores
      (span (Announced_reset { cause = Recovered; segment = segment ~record () }))
  in
  let messages = [ "reset 0 message first"; "reset 1 message second"; "reset 2 message third" ] in
  check (list string) "one turn on Agent Core: its checkpoint, then the reply it does not replay"
    (messages @ [ "reset 3 internal noted" ])
    (read (checkpoint ~internal:(range 0 stored.internal) slices));
  History.persist_tool_observation ~keeper_name ~turn_ref stored.session ~tool_name:"masc_tasks"
    ~outcome:Tool_result.Ok;
  let internal = range 0 (size stored.internal_path) in
  check (list string) "one turn on an official client: both files"
    [ "reset 0 history q1"; "reset 1 history a1"; "reset 2 internal noted"; "reset 3 internal tool masc_tasks" ]
    (read (files ~history ~internal ()));
  check (list string) "a stretch: every record"
    (messages
     @ [ "reset 3 history q1"; "reset 4 history a1"; "reset 5 internal noted"; "reset 6 internal tool masc_tasks" ])
    (read (every ~history ~internal slices))
;;

let with_empty_stores f =
  Eio_main.run
  @@ fun env ->
  if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_dir = Filename.temp_dir "unit-content-layer2" "" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_dir)
    (fun () ->
       let session = Masc.Keeper_context_core.create_session ~session_id ~base_dir in
       let session_dir = session.Keeper_types.session_dir in
       let stores : Content.stores =
         { session_dir =
             (fun ~session ->
               if String.equal session session_id then session_dir else failf "no session %s" session)
         ; base_path = base_dir
         ; keeper_name
         }
       in
       f base_dir session session_dir stores)
;;

let test_post_receipts_survive_equal_text () =
  with_empty_stores
  @@ fun base_dir session session_dir stores ->
  let content = "same update" in
  let record thread_ts posted_message_id =
    let surface =
      Masc.Surface_ref.Slack
        { team_id = Some "T1"; channel_id = "C1"; channel_name = None; thread_ts = Some thread_ts }
    in
    match
      Masc.Keeper_chat_store.append_assistant_message_result
        ~base_dir ~keeper_name ~content ~surface ?posted_message_id ~turn_ref ()
    with
    | Ok _ -> ()
    | Error detail -> fail detail
  in
  record "1.0" None;
  record "1.0" (Some "1.1");
  record "2.0" (Some "2.1");
  History.persist_message ~keeper_name ~turn_ref ~source:Masc.Keeper_types_support.Internal_assistant
    session (message ~role:Assistant content);
  let internal = range 0 (size (Fragments.path ~session_dir Internal)) in
  let chat = range 0 (size (Masc.Keeper_chat_store.chat_path ~base_dir ~keeper_name)) in
  let part = segment ~record:(files ~internal ()) ~chat () in
  let source = Unread.Announced_reset { cause = Recovered; segment = part } in
  match Content.read stores (span source) ~take:Rest_of_unit with
  | Ok { unit = { kind = Reset { items; _ }; _ }; _ } ->
    let receipts =
      List.filter_map
        (fun (item : Read_unit.item) ->
          match item.body with
          | Chat_row { message = Some row; _ } -> Some row.external_message_id
          | Chat_row { message = None; _ } -> fail "unreadable chat row"
          | External_row _ | Message _ | Fragment _ -> None)
        items
    in
    check (list (option string)) "both posted replies survive, the plain mirror does not"
      [ Some "1.1"; Some "2.1" ] receipts
  | Ok { unit = { kind = Turn _; _ }; _ } | Error _ -> fail "could not read the reset"
;;

let test_layer2_witness_dedup_chat_mirrors () =
  with_empty_stores
  @@ fun base_dir session session_dir stores ->
  let chat_path = Masc.Keeper_chat_store.chat_path ~base_dir ~keeper_name in
  let speaker : Masc.Keeper_chat_store.speaker =
    { speaker_id = Some "owner"; speaker_name = Some "Owner"; speaker_authority = Owner }
  in
  let require = function Ok _ -> () | Error detail -> fail detail in
  let tool_calls : Masc.Keeper_chat_store.tool_call list =
    [ { call_id = "tc-1"; execution_id = None; call_name = "read_file"; args = "{}" }
    ; { call_id = "tc-other"; execution_id = None; call_name = "read_file"; args = "{}" }
    ]
  in
  let other_turn_ref = Ids.Turn_ref.make ~trace_id:session_id ~absolute_turn:2 in
  Masc.Keeper_chat_store.append_turn ~base_dir ~keeper_name ~user_content:"u-mirror" ~user_attachments:[]
    ~tool_calls ~speaker ~turn_ref ~assistant_content:"a-mirror" ();
  Masc.Keeper_chat_store.append_turn ~base_dir ~keeper_name ~user_content:"other-turn user"
    ~user_attachments:[] ~speaker ~turn_ref:other_turn_ref ~assistant_content:"other-turn reply" ();
  Masc.Keeper_chat_store.append_assistant_message_result ~base_dir ~keeper_name ~content:"extra assistant" ~turn_ref () |> require;
  Masc.Keeper_chat_store.append_assistant_message_once ~base_dir ~keeper_name
    ~delivery_key:(Keeper_chat_delivery_identity.Workspace_message (req_id "broadcast-1"))
    ~content:"a-mirror" () |> require;
  let chat_end = size chat_path in
  (* No transcript witness: fail-safe retention keeps every chat row. *)
  check (list string) "without transcript witness, all chat rows stay"
    [ "reset 0 chat u-mirror"
    ; "reset 1 chat tool read_file(tc-1)"
    ; "reset 2 chat tool read_file(tc-other)"
    ; "reset 3 chat a-mirror"
    ; "reset 4 chat other-turn user"
    ; "reset 5 chat other-turn reply"
    ; "reset 6 chat extra assistant"
    ; "reset 7 chat a-mirror"
    ]
    (read_text stores (span (Announced_reset { cause = Cleared; segment = segment ~chat:(range 0 chat_end) () })));
  (* Internal assistant witness with text "a-mirror" only: drops the matching
     "a-mirror" assistant mirror while keeping non-matching assistant rows
     ("other-turn reply", "extra assistant"), a workspace broadcast even with
     the same text, and all user/tool rows. *)
  History.persist_message ~keeper_name ~turn_ref ~source:Masc.Keeper_types_support.Internal_assistant session
    (message ~role:Assistant "a-mirror");
  let internal_end = size (Fragments.path ~session_dir Internal) in
  check (list string) "internal assistant witness drops only exact text match and preserves broadcast/unmatched"
    [ "reset 0 chat u-mirror"
    ; "reset 1 chat tool read_file(tc-1)"
    ; "reset 2 chat tool read_file(tc-other)"
    ; "reset 3 chat other-turn user"
    ; "reset 4 chat other-turn reply"
    ; "reset 5 chat extra assistant"
    ; "reset 6 chat a-mirror"
    ; "reset 7 internal a-mirror"
    ]
    (read_text stores
       (span
          (Announced_reset
             { cause = Cleared
             ; segment = segment ~record:(files ~internal:(range 0 internal_end) ()) ~chat:(range 0 chat_end) ()
             })));
  (* Official-client Tool_observation witness (no call_ids in unit): drops
     matching tool_name rows while keeping non-matching tool_name rows. *)
  History.persist_tool_observation ~keeper_name ~turn_ref session ~tool_name:"read_file"
    ~outcome:Tool_result.Ok;
  let internal_with_obs_end = size (Fragments.path ~session_dir Internal) in
  Masc.Keeper_chat_store.append_tool_calls_result ~base_dir ~keeper_name
    ~tool_calls:[ { call_id = "tc-write"; execution_id = None; call_name = "write_file"; args = "{}" } ]
    () |> require;
  let chat_with_write_end = size chat_path in
  check (list string) "official-client Tool_observation drops matching tool_name only"
    [ "reset 0 chat u-mirror"
    ; "reset 1 chat other-turn user"
    ; "reset 2 chat other-turn reply"
    ; "reset 3 chat extra assistant"
    ; "reset 4 chat a-mirror"
    ; "reset 5 chat tool write_file(tc-write)"
    ; "reset 6 internal a-mirror"
    ; "reset 7 internal tool read_file"
    ]
    (read_text stores
       (span
          (Announced_reset
             { cause = Cleared
             ; segment =
                 segment ~record:(files ~internal:(range 0 internal_with_obs_end) ())
                   ~chat:(range 0 chat_with_write_end) ()
             })));
  (* Checkpoint witness with User "u-mirror", ToolUse id="tc-1", Assistant
     "a-mirror": drops only exact matches ("u-mirror", "tc-1", the reply
     "a-mirror"), while preserving different call_id ("tc-other"), other-turn
     user ("other-turn user"), unmatched assistant rows, and the broadcast. *)
  let tool_msg : Types.message =
    { origin = Llm_provider.Types.Conversation
    ; role = Types.Assistant
    ; content =
        [ Types.Text "a-mirror"
        ; Types.ToolUse { id = "tc-1"; name = "read_file"; input = `Null }
        ]
    ; name = None
    ; tool_call_id = None
    ; metadata = []
    }
  in
  let bundle = stored_bundle ~session_dir [ message ~role:User "u-mirror"; tool_msg ] in
  let opened : Read_unit.opened_line =
    Opened_read { runtime = "glm-main"; task = No_task; stimuli = [] }
  in
  check (list string) "checkpoint witnesses deduplicate exact user/call_id/assistant matches only"
    [ "unattributed 0 chat tool read_file(tc-other)"
    ; "unattributed 1 chat other-turn user"
    ; "unattributed 2 chat other-turn reply"
    ; "unattributed 3 chat extra assistant"
    ; "unattributed 4 chat a-mirror"
    ; "own 5 message u-mirror"
    ; "own 6 message a-mirror"
    ]
    (read_text stores
       (span
          (Turn
             { turn = 20
             ; outcome = Completed
             ; opened
             ; unattributed = segment ~chat:(range 0 chat_end) ()
             ; own = segment ~record:(checkpoint [ slice bundle 0 2 ]) ()
             })))
;;

let test_layer2_preserves_concurrent_op_and_request_failure_drops_external_dupe () =
  with_empty_stores
  @@ fun base_dir _session session_dir stores ->
  let chat_path = Masc.Keeper_chat_store.chat_path ~base_dir ~keeper_name in
  let peer : Masc.Keeper_chat_store.speaker =
    { speaker_id = Some "peer"; speaker_name = Some "Peer"; speaker_authority = External }
  in
  let owner : Masc.Keeper_chat_store.speaker =
    { speaker_id = Some "owner"; speaker_name = Some "Owner"; speaker_authority = Owner }
  in
  let ext_matched = external_item ~conversation_id:"slack:C1" "slack hello" in
  let external_path = Masc.Keeper_external_attention.attention_path ~base_path:base_dir ~keeper_name in
  append_raw external_path
    (Yojson.Safe.to_string (Masc.Keeper_external_attention.event_to_json (Recorded ext_matched)) ^ "\n");
  let require = function Ok _ -> () | Error detail -> fail detail in
  Masc.Keeper_chat_store.append_user_message_once ~base_dir ~keeper_name
    ~delivery_key:(Keeper_chat_delivery_identity.Operation (req_id "op-concurrent"))
    ~content:"concurrent request B" ~speaker:owner () |> require;
  Masc.Keeper_chat_store.append_user_message_once ~base_dir ~keeper_name
    ~delivery_key:(Keeper_chat_delivery_identity.Connector_message (req_id ext_matched.event_id))
    ~content:"slack hello mirror" ~speaker:peer () |> require;
  Masc.Keeper_chat_store.append_user_message_once ~base_dir ~keeper_name
    ~delivery_key:(Keeper_chat_delivery_identity.Connector_message (req_id "ext-other-unit"))
    ~content:"unmatched connector" ~speaker:peer () |> require;
  Masc.Keeper_chat_store.append_request_failure_once ~base_dir ~keeper_name
    ~delivery_key:(Keeper_chat_delivery_identity.Operation (req_id "op-fail"))
    ~content:"model timeout" () |> require;
  append_raw chat_path "not json\n";
  let chat_end = size chat_path in
  let bundle =
    stored_bundle ~session_dir [ message ~role:User "turn prompt"; message ~role:Assistant "turn reply" ]
  in
  let opened : Read_unit.opened_line =
    Opened_read { runtime = "glm-main"; task = No_task; stimuli = [] }
  in
  check (list string) "keeps unlinked Operation, unmatched connector, failure, corrupt; drops matched connector mirror"
    [ "unattributed 0 chat concurrent request B"
    ; "unattributed 1 chat unmatched connector"
    ; "unattributed 2 chat failure model timeout"
    ; "unattributed 3 chat row the reader dropped"
    ; "unattributed 4 external slack hello"
    ; "own 5 message turn prompt"
    ; "own 6 message turn reply"
    ]
    (read_text stores
       (span
          (Turn
             { turn = 30
             ; outcome = Completed
             ; opened
             ; unattributed = segment ~chat:(range 0 chat_end) ~external_rows:(range 0 1) ()
             ; own = segment ~record:(checkpoint [ slice bundle 0 2 ]) ()
             })))
;;

let test_layer2_dedup_invariant_under_first_items_and_resume () =
  with_empty_stores
  @@ fun base_dir _session session_dir stores ->
  let chat_path = Masc.Keeper_chat_store.chat_path ~base_dir ~keeper_name in
  let peer : Masc.Keeper_chat_store.speaker =
    { speaker_id = Some "peer"; speaker_name = Some "Peer"; speaker_authority = External }
  in
  let owner : Masc.Keeper_chat_store.speaker =
    { speaker_id = Some "owner"; speaker_name = Some "Owner"; speaker_authority = Owner }
  in
  let ext_matched = external_item ~conversation_id:"slack:C2" "slack hello step" in
  let external_path = Masc.Keeper_external_attention.attention_path ~base_path:base_dir ~keeper_name in
  append_raw external_path
    (Yojson.Safe.to_string (Masc.Keeper_external_attention.event_to_json (Recorded ext_matched)) ^ "\n");
  let require = function Ok _ -> () | Error detail -> fail detail in
  let tool_calls : Masc.Keeper_chat_store.tool_call list =
    [ { call_id = "tc-step"; execution_id = None; call_name = "read_file"; args = "{}" } ]
  in
  Masc.Keeper_chat_store.append_turn ~base_dir ~keeper_name ~user_content:"ckpt user" ~user_attachments:[]
    ~tool_calls ~speaker:owner ~turn_ref ~assistant_content:"ckpt reply" ();
  Masc.Keeper_chat_store.append_user_message_once ~base_dir ~keeper_name
    ~delivery_key:(Keeper_chat_delivery_identity.Operation (req_id "op-step-keep"))
    ~content:"unlinked concurrent op" ~speaker:owner () |> require;
  Masc.Keeper_chat_store.append_user_message_once ~base_dir ~keeper_name
    ~delivery_key:(Keeper_chat_delivery_identity.Connector_message (req_id ext_matched.event_id))
    ~content:"connector mirror" ~speaker:peer () |> require;
  Masc.Keeper_chat_store.append_request_failure_once ~base_dir ~keeper_name
    ~delivery_key:(Keeper_chat_delivery_identity.Operation (req_id "op-step-fail"))
    ~content:"provider timeout" () |> require;
  append_raw chat_path "not json\n";
  let chat_end = size chat_path in
  let tool_msg : Types.message =
    { origin = Llm_provider.Types.Conversation
    ; role = Types.Assistant
    ; content =
        [ Types.Text "ckpt reply"
        ; Types.ToolUse { id = "tc-step"; name = "read_file"; input = `Null }
        ]
    ; name = None
    ; tool_call_id = None
    ; metadata = []
    }
  in
  let bundle = stored_bundle ~session_dir [ message ~role:User "ckpt user"; tool_msg ] in
  let opened : Read_unit.opened_line =
    Opened_read { runtime = "glm-main"; task = No_task; stimuli = [] }
  in
  let base_span =
    span
      (Turn
         { turn = 40
         ; outcome = Completed
         ; opened
         ; unattributed = segment ~chat:(range 0 chat_end) ~external_rows:(range 0 1) ()
         ; own =
             segment ~record:(checkpoint [ slice bundle 0 2 ]) ~chat:(range chat_end chat_end)
               ~external_rows:(range 1 1) ()
         })
  in
  let flatten_items (unit_ : Read_unit.t) =
    let project segment ({ name = { store; at }; body; _ } : Read_unit.item) =
      let store_name =
        match store with
        | Unit.Chat -> "chat"
        | Unit.External -> "external"
        | Unit.Agent_core -> "agent_core"
        | Unit.History -> "history"
        | Unit.Internal -> "internal"
      in
      Printf.sprintf "%s %s:%d %s" segment store_name at (body_text body)
    in
    match unit_.kind with
    | Read_unit.Turn { unattributed; own; _ } ->
      List.map (project "unattributed") unattributed @ List.map (project "own") own
    | Read_unit.Reset { items; _ } -> List.map (project "reset") items
  in
  let full_read =
    match Content.read stores base_span ~take:Rest_of_unit with
    | Ok { unit = u; ends = Whole } -> flatten_items u
    | Ok { ends = Item _ | Bound_item _; _ } -> fail "Rest_of_unit must terminate with Whole"
    | Error _ -> fail "Rest_of_unit read failed"
  in
  check int "full deduplicated read keeps 6 items (op, failure, corrupt, external, 2 ckpt)" 6
    (List.length full_read);
  let one_item_count : Masc.Librarian_width.count =
    let module W = Masc.Librarian_width in
    match W.breadth { units = 1; head_items = 2 } with
    | W.One_item -> fail "expected wider"
    | W.Wider wider -> (
      match W.next (W.refused W.empty ~asked:W.All wider) with
      | W.Items count -> count
      | W.All | W.Units _ -> fail "expected Items count")
  in
  let rec walk_steps current_span acc left =
    if left <= 0 then fail "First_items walk exceeded expected item count";
    match Content.read stores current_span ~take:(First_items one_item_count) with
    | Error _ -> fail "stepped First_items read failed"
    | Ok { unit = u; ends } ->
      let step_items = flatten_items u in
      check bool "every First_items step yields at least one item" true (step_items <> []);
      let acc = acc @ step_items in
      (match ends with
       | Masc.Librarian_log.Whole -> acc
       | Masc.Librarian_log.Item name | Bound_item (name, _) ->
         walk_steps { current_span with resume = Some name } acc (left - 1))
  in
  let stepped = walk_steps base_span [] (List.length full_read + 1) in
  check (list string) "First_items + resume yields identical item names and bodies as Rest_of_unit" full_read
    stepped
;;

(* A checkpoint message follows an earlier history entry while the
   opening can split the turn. If the opening later stops decoding,
   flattening the two segments would move that message before the
   committed history item. Test with and without another pending item. *)
let test_partition_change include_internal () =
  with_stores @@ fun stored ->
  let module Log = Masc.Librarian_log in
  let module Codec = Masc.Librarian_log_codec in
  let module Turn = Masc.Keeper_turn_log in
  let module Store = Masc.Keeper_turn_log_store in
  let module Q = Masc.Librarian_question_units in
  let module W = Masc.Librarian_width in
  let turns_path = Filename.concat stored.session_dir "turns.jsonl" in
  let turn_log = Turn.Log_id.fresh () in
  let start = { through with closed_messages = 0 } in
  let baseline = { start with history_bytes = List.hd stored.history } in
  let after =
    { baseline with closed_messages = 1; internal_bytes = if include_internal then stored.internal else 0 }
  in
  let add at_end line =
    match Store.append ~path:turns_path ~at_end (line, []) with
    | Ok appended -> appended.new_end
    | Error _ -> fail "could not append a fixture row"
  in
  let turn = add 0 (Log_started { id = turn_log; at = 1.; mark = start }) in
  let line =
    add turn (Opened { at = 2.; turn_ref; runtime = "glm-main"; task = No_task; stimuli = []; baseline })
  in
  let own = [ slice stored.bundle 0 1 ] in
  ignore (add line
    (Closed { turn; at = 3.; outcome = Completed; after; unattributed = []; own }) : int);
  let snapshot = Objects.digest_of_bytes "test" in
  let started = Log.Started { at = 4.; turn_log; snapshot; revision = 0; turn_log_offset = 0; covered = start } in
  let tail (r : Masc.Librarian_read_result.reach) =
    let committed =
      Log.Committed
        { seq = 2; at = 5.; basis = snapshot; after = snapshot; revision = 0
        ; cause = Adopt { by = "operator"; observed = snapshot }
        ; effects = Masc.Librarian_effects.empty; turn_log; turn_log_offset = r.turn_log_offset
        ; covers_through = Through { line = r.line; within = r.within }
        ; covered = r.covered; working_state = None }
    in
    match Codec.of_json (Codec.to_json committed) with
    | Ok log -> log
    | Error _ -> fail "the commit did not survive a round trip"
  in
  let head tail =
    match Q.units ~turns_path ~width:W.head_item tail with
    | Ok range ->
      (match Q.contents stored.stores ~width:W.head_item range with
       | Ok { units = [ unit ]; reach; _ } ->
         (match Read_unit.first_item unit with
          | Some name -> name.store, reach
          | None -> fail "a pending item disappeared")
       | _ -> fail "the unit must be readable")
    | Error _ -> fail "the turn must be readable"
  in
  let first, reach = head started in
  check bool "history first" true (first = History);
  let partial = tail reach in
  check bool "the next item is in the checkpoint" true (fst (head partial) = Agent_core);
  let original = In_channel.with_open_bin turns_path In_channel.input_all in
  let bad = String.make (line - turn - 1) '?' in
  Out_channel.with_open_gen [ Open_wronly; Open_binary ] 0o600 turns_path
    (fun oc -> Out_channel.seek oc (Int64.of_int turn); Out_channel.output_string oc bad);
  (match Q.units ~turns_path ~width:W.head_item partial with
   | Error (Turn_log_fault (Position_lost { offset; _ })) -> check int "unit" line offset
   | _ -> fail "a changed layout cannot consume the pending checkpoint message");
  (* The hole can precede the first item read. That stable, unsplit
     layout remains resumable in its own order. *)
  let taken =
    tail
      { line = turn
      ; within = Whole
      ; covered = start
      ; turn_log_offset = line
      ; conversation = Goes_on
      }
  in
  let first, reach = head taken in
  check bool "after an intentional pass the checkpoint comes first" true (first = Agent_core);
  let second, next = head (tail reach) in
  check bool "then history" true (second = History);
  if include_internal then
    check bool "then the internal reply" true (fst (head (tail next)) = Internal);
  let legacy =
    match reach.within with
    | Bound_item (name, _) -> tail { reach with within = Item name }
    | Item _ | Whole -> fail "a new partial position must be bound"
  in
  Out_channel.with_open_bin turns_path (fun oc -> Out_channel.output_string oc original);
  List.iter
    (fun saved ->
       match Q.units ~turns_path ~width:W.head_item saved with
       | Error (Turn_log_fault (Position_lost { offset; _ })) -> check int "restored opening" line offset
       | _ -> fail "reading the repaired opening cannot move history ahead of the cursor")
    [ tail reach; legacy ];
  (* A repaired opening can also hide the whole official history
     behind the turn's checkpoint. Count it before selecting records. *)
  Unix.truncate turns_path turn;
  let line =
    add turn (Opened { at = 2.; turn_ref; runtime = "glm-main"; task = No_task; stimuli = []; baseline = start })
  in
  ignore (add line
    (Closed { turn; at = 3.; outcome = Completed; after; unattributed = []; own }) : int);
  let old =
    tail
      { line
      ; within = Item { store = Agent_core; at = 0 }
      ; covered = start
      ; turn_log_offset = line
      ; conversation = Goes_on
      }
  in
  match Q.units ~turns_path ~width:W.head_item old with
  | Error (Turn_log_fault (Position_lost { offset; _ })) -> check int "hidden history" line offset
  | _ -> fail "a hidden history range still counts when the partition is unknown"
;;

let test_width_after_store_loss () =
  with_empty_stores
  @@ fun base_dir _session _session_dir stores ->
  let module W = Masc.Librarian_width in
  let module Q = Masc.Librarian_question_units in
  let path = Masc.Keeper_chat_store.chat_path ~base_dir ~keeper_name in
  let speaker : Masc.Keeper_chat_store.speaker =
    { speaker_id = Some "owner"; speaker_name = Some "Owner"; speaker_authority = Owner }
  in
  let append content =
    Masc.Keeper_chat_store.append_user_message ~base_dir ~keeper_name ~content ~speaker ();
    size path
  in
  ignore (append "first");
  let mid = append "second" in
  ignore (append "third");
  let last = append "fourth" in
  let unit_at from until =
    span (Announced_reset { cause = Recovered; segment = segment ~chat:(range from until) () })
  in
  let read width head after =
    match Q.contents stores ~width { before = []; head; after } with
    | Ok contents -> contents
    | Error _ -> fail "expected a typed read"
  in
  let whole = unit_at 0 last in
  let first = read W.All whole [] in
  check int "read all rows" 4 first.offered.head_items;
  let half =
    match W.breadth first.offered with
    | One_item -> fail "expected four items"
    | Wider wider -> W.next (W.refused W.empty ~asked:All wider)
  in
  let before = read half whole [] in
  check int "half a stable head" 2 before.offered.head_items;
  (match before.reach.within with
   | Bound_item _ -> ()
   | Whole | Item _ -> fail "a stable prefix must leave the next two items");
  Unix.truncate path mid;
  let changed = read half whole [] in
  check int "only two readable rows remain" 2 changed.offered.head_items;
  (match changed.reach.within with
   | Whole -> ()
   | Item _ | Bound_item _ -> fail "the missing end is accounted for");
  check bool "missing bytes stay explicit" true (Read_unit.missing_at changed.units <> []);
  let sparse = read W.All (unit_at mid last) [ unit_at 0 mid ] in
  check int "nonempty spans still count" 2 sparse.offered.units;
  check int "missing head contributes no readable item" 0 sparse.offered.head_items;
  match W.breadth sparse.offered with
  | Wider wider ->
    (match W.next (W.refused W.empty ~asked:All wider) with
     | Units k -> check int "narrow by spans" 1 (k :> int)
     | All | Items _ -> fail "expected exactly the first span")
  | One_item -> fail "the second span still holds work"
;;

let with_checkpoint f () =
  with_empty_stores
  @@ fun _base _session session_dir stores ->
  let bundle = stored_bundle ~session_dir [ message ~role:User "included" ] in
  let reset first slices =
    let part =
      span (Announced_reset { cause = Recovered; segment = segment ~record:(checkpoint slices) () })
    in
    { part with from = { part.from with closed_messages = first } }
  in
  let rejects part =
    match Content.read stores part ~take:Rest_of_unit with
    | Error (Unreadable { line }) -> check int "fault line" part.line line
    | Error (Unread { detail }) -> fail detail
    | Ok _ -> fail "an unrepresentable coordinate became a successful read"
  in
  f stores reset bundle rejects
;;

let test_slice_chain () =
  with_stores @@ fun stored ->
  let values = [ min_int; -1; 0; 1; 2; max_int - 1; max_int ] in
  let bound = Int64.of_int max_int in
  let add at count = Int64.add (Int64.of_int at) (Int64.of_int count) in
  let step cursor ({ skip; take; _ } : Masc.Keeper_turn_log.slice) =
    match cursor with
    | None -> None
    | Some at ->
      if skip < 0 || take <= 0 || add at take > bound || add skip take > bound
      then None
      else Some (Int64.to_int (add at take))
  in
  let pieces =
    List.concat_map (fun skip -> List.map (slice stored.bundle skip) values) values
  in
  List.iter
    (fun first ->
       let start = if first < 0 then None else Some first in
       let compare slices =
         check (option int) "both coordinates fit throughout"
           (List.fold_left step start slices) (Unread.checked_past ~first slices)
       in
       compare [];
       List.iter (fun x -> List.iter (fun y -> compare [ x; y ]) pieces) pieces)
    values
;;

let test_legacy_repair () =
  with_stores @@ fun stored ->
  let module Log = Masc.Librarian_log in
  let module Turn = Masc.Keeper_turn_log in
  let module Store = Masc.Keeper_turn_log_store in
  let turns_path = Filename.concat stored.session_dir "turns.jsonl" in
  let turn_log = Turn.Log_id.fresh () in
  let start = { through with closed_messages = 0 } in
  let add at_end line =
    match Store.append ~path:turns_path ~at_end (line, []) with
    | Ok appended -> appended.new_end
    | Error _ -> fail "could not append a fixture row"
  in
  let turn = add 0 (Log_started { id = turn_log; at = 1.; mark = start }) in
  let line =
    add turn
      (Opened { at = 2.; turn_ref; runtime = "glm-main"; task = No_task; stimuli = []
              ; baseline = start })
  in
  let close skip =
    add line
      (Closed { turn; at = 3.; outcome = Completed; after = { start with closed_messages = 2 }
              ; unattributed = [ slice stored.bundle 0 1 ]; own = [ slice stored.bundle skip 1 ] })
  in
  let snapshot = Objects.digest_of_bytes "partial" in
  let tail =
    Log.Committed
      { seq = 2; at = 5.; basis = snapshot; after = snapshot; revision = 0
      ; cause = Adopt { by = "operator"; observed = snapshot }
      ; effects = Masc.Librarian_effects.empty; turn_log; turn_log_offset = line
      ; covers_through = Through { line; within = Item { store = Agent_core; at = 0 } }
      ; covered = start; working_state = None }
  in
  let read () = Unread.read ~turns_path ~until:(First_with_items 1) tail in
  let size = close max_int in
  (match read () with
   | Error (Fault (Position_lost { offset; length })) ->
     check (pair int int) "later slice invalidates the legacy cursor" (line, size) (offset, length)
   | _ -> fail "the first item alone cannot establish the partition");
  let lost =
    match Unread.interruption ~turns_path tail with
    | Ok evidence -> evidence
    | Error _ -> fail "expected a lost position"
  in
  (match Unread.restart lost ~observed:turn_log with
   | Ok (Position_lost { offset; length }, _) ->
     check (pair int int) "unchanged evidence" (line, size) (offset, length)
   | _ -> fail "an unchanged position fault must be recordable");
  Unix.truncate turns_path line;
  check int "repair without changing the extent" size (close (max_int - 1));
  (match read () with
   | Ok ({ spans = [ { resume = Some { at = 0; store = Agent_core }; _ } ]; _ } as reading) ->
     check bool "a readable declaration still needs delivery" true (Unread.has_unread (Ok reading))
   | _ -> fail "the repaired declarations must now admit the cursor");
  match Unread.restart lost ~observed:turn_log with
  | Error No_restart -> ()
  | Error Unavailable | Ok _ -> fail "the old fault cannot authorise a restart after repair"
;;

let test_coordinate_limit =
  with_checkpoint (fun stores reset bundle rejects ->
    let piece = slice bundle 0 1 in
    let valid = reset (max_int - 1) [ piece ] in
    (match Content.read stores valid ~take:Rest_of_unit with
     | Ok { unit = { kind = Reset { items = [ item ]; _ }; _ }; ends = Whole } ->
       check int "last representable message" (max_int - 1) item.name.at
     | _ -> fail "a representable exclusive end must be accepted");
    rejects (reset (max_int - 1) [ piece; piece; piece ]))
;;

let test_bundle_interval =
  with_checkpoint (fun _ reset bundle rejects ->
    rejects (reset 0 [ slice bundle max_int 1 ]))
;;

let test_across_segments =
  with_checkpoint (fun _ _ bundle rejects ->
    let record = checkpoint [ slice bundle 0 1 ] in
    let opened : Read_unit.opened_line =
      Opened_read { runtime = "glm-main"; task = No_task; stimuli = [] }
    in
    let part =
      span (Turn
         { turn = 1; outcome = Completed; opened
         ; unattributed = segment ~record ()
         ; own = segment ~record () })
    in
    rejects { part with from = { part.from with closed_messages = max_int - 1 } })
;;

let test_resume_limit store =
  with_checkpoint (fun _ reset bundle rejects ->
    let part = reset 0 [ slice bundle 0 1 ] in
    rejects { part with resume = Some { store; at = max_int } })
;;

let () =
  run "librarian_unit_content"
    [ ( "content"
      , [ test_case "each store in order" `Quick test_each_store_in_order
        ; test_case "what a store does not hold" `Quick test_what_a_store_does_not_hold
        ; test_case "a later store failure leaves a complete prefix" `Quick test_content_fault_after_work
        ; test_case "a bundle that does not read" `Quick test_a_bundle_that_does_not_read
        ; test_case "each record reads what only it holds" `Quick test_each_record_reads_what_only_it_holds
        ; test_case "layer-2 witness dedup hides redundant chat mirrors cleanly" `Quick
            test_layer2_witness_dedup_chat_mirrors
        ; test_case "two posts with one transcript witness" `Quick
            test_post_receipts_survive_equal_text
        ; test_case "layer-2 keeps concurrent operation/failure/corrupt rows and drops external dupe" `Quick
            test_layer2_preserves_concurrent_op_and_request_failure_drops_external_dupe
        ; test_case "layer-2 dedup invariant under First_items and resume" `Quick
            test_layer2_dedup_invariant_under_first_items_and_resume
        ; test_case "a changed split cannot silently consume the last message" `Quick
            (test_partition_change false)
        ; test_case "a changed split cannot jump over one of two remaining items" `Quick
            (test_partition_change true)
        ; test_case "width after store loss" `Quick test_width_after_store_loss
        ; test_case "both coordinates across slices" `Quick test_slice_chain
        ; test_case "same-length repair withdraws a legacy position fault" `Quick test_legacy_repair
        ; test_case "exclusive checkpoint end" `Quick test_coordinate_limit
        ; test_case "bundle interval" `Quick test_bundle_interval
        ; test_case "coordinate across two segments" `Quick test_across_segments
        ; test_case "checkpoint resume" `Quick (test_resume_limit Agent_core)
        ; test_case "external resume" `Quick (test_resume_limit External)
        ] )
    ]
;;
