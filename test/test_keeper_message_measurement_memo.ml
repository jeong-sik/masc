(** Tests for {!Keeper_message_measurement_memo}
    (RFC finished-turn-result-plans-are-computed-once §8).

    Each walk asks with a freshly built message and freshly copied strings,
    as a run that decoded its checkpoint again does, so a hit can only come
    from equality of value. *)

module Memo = Masc.Keeper_message_measurement_memo
module Heap = Masc.Keeper_message_heap_words
module Types = Agent_core.Types

let fresh text = Bytes.to_string (Bytes.of_string text)

(* Above the 2,048-byte floor of the demotion plan, as the finished results
   that every walk measures. *)
let large_body = String.make 4_096 'x'

let tool_message ~id body : Types.message =
  { origin = Llm_provider.Types.Conversation;  role = Types.Tool
  ; content =
      [ Types.ToolResult
          { tool_use_id = fresh id
          ; content = fresh body
          ; outcome = Types.Tool_succeeded
          ; json = None
          ; content_blocks = None
          }
      ]
  ; name = None
  ; tool_call_id = Some (fresh id)
  ; metadata = []
  }
;;

let tool_use input : Types.message =
  { origin = Llm_provider.Types.Conversation
  ; role = Types.Assistant
  ; content = [ Types.ToolUse { id = fresh "call-1"; name = fresh "Read"; input } ]
  ; name = None
  ; tool_call_id = None
  ; metadata = []
  }
;;

let history_bytes message = Masc.Keeper_context_core.message_measurer () message
let unbounded () = Memo.budget ~max_bytes:max_int

(* The production history encoder, counting the messages it really encodes
   across every walk's measurer. *)
let counting_encoder ?(budget = unbounded ()) ~max_retained_bytes () =
  let encoded = ref 0 in
  let make () =
    let measure = Masc.Keeper_context_core.message_measurer () in
    fun message ->
      incr encoded;
      measure message
  in
  Memo.encoder ~budget ~max_retained_bytes make, encoded
;;

(* One walk of the history of the Keeper whose registration holds [owner],
   asking one message. *)
let walk owner encoder message = Memo.measurer (Some owner) encoder message

let a_later_walk_answers_without_encoding () =
  let encoder, encoded =
    counting_encoder ~max_retained_bytes:Memo.per_keeper_retained_bytes ()
  in
  let owner = Memo.owner () in
  let expected = history_bytes (tool_message ~id:"a" large_body) in
  let first = walk owner encoder (tool_message ~id:"a" large_body) in
  let second = walk owner encoder (tool_message ~id:"a" large_body) in
  let third = walk owner encoder (tool_message ~id:"a" large_body) in
  Alcotest.(check int) "first walk" expected first;
  Alcotest.(check int) "second walk" expected second;
  Alcotest.(check int) "third walk" expected third;
  Alcotest.(check int) "encoded once" 1 !encoded
;;

let a_different_message_is_measured () =
  let encoder, encoded =
    counting_encoder ~max_retained_bytes:Memo.per_keeper_retained_bytes ()
  in
  let owner = Memo.owner () in
  let longer_body = large_body ^ "y" in
  let first = walk owner encoder (tool_message ~id:"b" large_body) in
  let longer = walk owner encoder (tool_message ~id:"b" longer_body) in
  Alcotest.(check int) "its own size" (history_bytes (tool_message ~id:"b" longer_body)) longer;
  Alcotest.(check bool) "not the first answer" true (longer <> first);
  Alcotest.(check int) "both encoded" 2 !encoded
;;

let registrations_and_encoders_keep_their_own_tables () =
  let encoder, encoded =
    counting_encoder ~max_retained_bytes:Memo.per_keeper_retained_bytes ()
  in
  let other_encoder, other_encoded =
    counting_encoder ~max_retained_bytes:Memo.per_keeper_retained_bytes ()
  in
  let owner = Memo.owner () in
  let other_owner = Memo.owner () in
  let ask owner encoder =
    ignore (walk owner encoder (tool_message ~id:"c" large_body) : int)
  in
  ask owner encoder;
  ask other_owner encoder;
  ask owner other_encoder;
  ask owner encoder;
  Alcotest.(check int) "a registration does not answer for another" 2 !encoded;
  Alcotest.(check int) "an encoder does not answer for another" 1 !other_encoded
;;

(* A walk of no registered Keeper measures every message it asks, even one
   it asked before. *)
let a_walk_of_no_registration_keeps_nothing () =
  let message () = tool_message ~id:"n" large_body in
  let budget = unbounded () in
  let encoder, encoded =
    counting_encoder ~budget ~max_retained_bytes:Memo.per_keeper_retained_bytes ()
  in
  let measure = Memo.measurer None encoder in
  let first = measure (message ()) in
  ignore (measure (message ()) : int);
  ignore (Memo.measurer None encoder (message ()) : int);
  Alcotest.(check int) "its size" (history_bytes (message ())) first;
  Alcotest.(check int) "measured every time" 3 !encoded;
  Alcotest.(check int) "and reserves nothing" 0 (Memo.reserved_bytes budget)
;;

(* --- Keys ------------------------------------------------------------- *)

(* [0.0] and [-0.0] are equal values that encode one byte apart: a table that
   answered one for the other would move a window or a marker by a byte. *)
let a_zero_float_is_measured_every_walk () =
  let encoder, encoded =
    counting_encoder ~max_retained_bytes:Memo.per_keeper_retained_bytes ()
  in
  let owner = Memo.owner () in
  let negative () = tool_use (`Assoc [ "offset", `Float (-0.0) ]) in
  let positive () = tool_use (`Assoc [ "offset", `Float 0.0 ]) in
  Alcotest.(check int) "they encode one byte apart" 1
    (history_bytes (negative ()) - history_bytes (positive ()));
  let first = walk owner encoder (negative ()) in
  let second = walk owner encoder (positive ()) in
  Alcotest.(check int) "-0.0 answers its own size" (history_bytes (negative ())) first;
  Alcotest.(check int) "0.0 answers its own size" (history_bytes (positive ())) second;
  ignore (walk owner encoder (positive ()) : int);
  Alcotest.(check int) "neither is kept" 3 !encoded;
  let ratio () = tool_use (`Assoc [ "ratio", `Float 2.5 ]) in
  ignore (walk owner encoder (ratio ()) : int);
  ignore (walk owner encoder (ratio ()) : int);
  Alcotest.(check int) "another float is kept" 4 !encoded
;;

(* A zero anywhere a message holds JSON keeps the message out of the table. *)
let a_zero_in_any_payload_is_measured_every_walk () =
  let zero = `Assoc [ "offset", `Float (-0.0) ] in
  let holding content : Types.message =
    { origin = Llm_provider.Types.Conversation
    ; role = Types.Tool
    ; content
    ; name = None
    ; tool_call_id = None
    ; metadata = []
    }
  in
  let result ?json ?content_blocks () =
    Types.ToolResult
      { tool_use_id = fresh "r"
      ; content = fresh "body"
      ; outcome = Types.Tool_succeeded
      ; json
      ; content_blocks
      }
  in
  let nested = Types.ToolUse { id = fresh "u"; name = fresh "Read"; input = zero } in
  let detail : Types.reasoning_detail = { raw = zero; text = None } in
  List.iter
    (fun (label, message) ->
       let encoder, encoded =
         counting_encoder ~max_retained_bytes:Memo.per_keeper_retained_bytes ()
       in
       let owner = Memo.owner () in
       ignore (walk owner encoder (message ()) : int);
       ignore (walk owner encoder (message ()) : int);
       Alcotest.(check int) label 2 !encoded)
    [ "a tool use input", (fun () -> tool_use zero)
    ; "a result's JSON", (fun () -> holding [ result ~json:zero () ])
    ; "a block of a result", (fun () -> holding [ result ~content_blocks:[ nested ] () ])
    ; ( "a reasoning detail"
      , fun () ->
          holding [ Types.ReasoningDetails { reasoning_content = None; details = [ detail ] } ]
      )
    ; ( "metadata"
      , fun () -> { (holding [ Types.Text (fresh "t") ]) with metadata = [ fresh "k", zero ] } )
    ]
;;

(* Two NaNs are equal values too. The history encoder raises on a NaN, since
   Yojson 3 writes standard JSON, so this table measures with a length of its
   own. *)
let a_nan_float_is_measured_every_walk () =
  let encoded = ref 0 in
  let encoder =
    Memo.encoder ~budget:(unbounded ()) ~max_retained_bytes:Memo.per_keeper_retained_bytes
      (fun () (_ : Types.message) ->
         incr encoded;
         1)
  in
  let owner = Memo.owner () in
  let message () = tool_use (`List [ `Float Float.nan ]) in
  ignore (walk owner encoder (message ()) : int);
  ignore (walk owner encoder (message ()) : int);
  Alcotest.(check int) "measured each walk" 2 !encoded
;;

(* --- Charges ---------------------------------------------------------- *)

let reachable_bytes value = Obj.reachable_words (Obj.repr value) * Heap.word_bytes

(* A float boxed at run time, as a decoded message holds it. *)
let fresh_float value = Sys.opaque_identity value +. 0.0

(* Built at run time from fresh strings and fresh floats, so no block of it
   is a constant of this test and none is shared. *)
let every_block_kind () : Types.message =
  let stored = Agent_core.History.stored_of_raw (fresh "raw media bytes") in
  { origin = Llm_provider.Types.Conversation
  ; role = Types.Tool
  ; content =
      [ Types.ToolResult
          { tool_use_id = fresh "id-1"
          ; content = fresh large_body
          ; outcome =
              Types.Tool_failed
                { failure_kind = Types.Reported_tool_error
                ; error_class = Some (Sys.opaque_identity Types.Transient)
                }
          ; json =
              Some
                (`Assoc
                    [ fresh "a", `Float (fresh_float 1.5)
                    ; ( fresh "b"
                      , `List
                          [ `Int (Sys.opaque_identity 1)
                          ; `String (fresh "x")
                          ; `Null
                          ; `Bool (Sys.opaque_identity true)
                          ] )
                    ; fresh "c", `Intlit (fresh "123456789012345678901234567890")
                    ])
          ; content_blocks =
              Some
                [ Types.Text (fresh "y")
                ; Types.Image { media_type = fresh "image/png"; source = Types.Stored stored }
                ]
          }
      ; Types.Thinking { content = fresh "think"; signature = Some (fresh "sig") }
      ; Types.ReasoningDetails
          { reasoning_content = Some (fresh "rc")
          ; details = [ { raw = `Assoc [ fresh "t", `String (fresh "u") ]; text = Some (fresh "d") } ]
          }
      ; Types.ToolUse
          { id = fresh "c2"; name = fresh "Write"; input = `List [ `Float (fresh_float 3.25) ] }
      ; Types.ToolReference { tool_name = fresh "tool" }
      ; Types.Document { media_type = fresh "application/pdf"; source = Types.Url (fresh "u") }
      ; Types.Audio { media_type = fresh "audio/wav"; source = Types.File_id (fresh "f") }
      ; Types.RedactedThinking (fresh "redacted")
      ]
  ; name = Some (fresh "n")
  ; tool_call_id = Some (fresh "id-1")
  ; metadata = [ fresh "k", `String (fresh "v") ]
  }
;;

let result_with_blocks ~content ~text : Types.message =
  { origin = Llm_provider.Types.Conversation
  ; role = Types.Tool
  ; content =
      [ Types.ToolResult
          { tool_use_id = fresh "s"
          ; content
          ; outcome = Types.Tool_succeeded
          ; json = None
          ; content_blocks = Some [ Types.Text text ]
          }
      ]
  ; name = None
  ; tool_call_id = None
  ; metadata = []
  }
;;

(* A message no block of which is shared holds exactly the heap its tree
   count names, so the count misses no block of any kind. *)
let the_heap_count_is_exact_for_an_unshared_message () =
  let message = every_block_kind () in
  Alcotest.(check int) "every block kind"
    (reachable_bytes message) (Heap.message_words message * Heap.word_bytes)
;;

(* The budget bounds the heap only if an entry's charge covers whatever an
   equal key holds. A hit makes the asked message the key, and the run that
   built it may share one string between two fields or not, so the charge
   has to cover both. *)
let a_charge_covers_any_equal_copy () =
  let body = String.make 5_000 'z' in
  let shared = result_with_blocks ~content:body ~text:body in
  let unshared = result_with_blocks ~content:(fresh body) ~text:(fresh body) in
  List.iter
    (fun (label, message) ->
       Alcotest.(check bool) label true (Memo.entry_heap_bytes message >= reachable_bytes message))
    [ "every block kind", every_block_kind ()
    ; "two fields share a string", shared
    ; "two fields copy a string", unshared
    ];
  Alcotest.(check int) "equal copies are charged alike"
    (Memo.entry_heap_bytes shared) (Memo.entry_heap_bytes unshared)
;;

(* A hit makes the asked copy the key in the entry and in the table's cell,
   so the table holds one copy of the message, within its one charge. *)
let a_hit_holds_one_copy () =
  let message () = tool_message ~id:"h" large_body in
  let budget = unbounded () in
  let encoder, encoded =
    counting_encoder ~budget ~max_retained_bytes:Memo.per_keeper_retained_bytes ()
  in
  let with_empty_table = Memo.owner () in
  ignore (Memo.measurer (Some with_empty_table) encoder : Types.message -> int);
  let owner = Memo.owner () in
  ignore (walk owner encoder (message ()) : int);
  ignore (walk owner encoder (message ()) : int);
  Alcotest.(check int) "the second copy hit" 1 !encoded;
  Alcotest.(check bool) "one copy, within its charge" true
    (reachable_bytes owner - reachable_bytes with_empty_table <= Memo.reserved_bytes budget)
;;

(* --- Bounds ----------------------------------------------------------- *)

let a_message_past_the_bound_is_measured_every_walk () =
  let message () = tool_message ~id:"d" large_body in
  let bytes = history_bytes (message ()) in
  let encoder, encoded =
    counting_encoder ~max_retained_bytes:(Memo.entry_heap_bytes (message ()) - 1) ()
  in
  let owner = Memo.owner () in
  let first = walk owner encoder (message ()) in
  let second = walk owner encoder (message ()) in
  Alcotest.(check int) "first answer" bytes first;
  Alcotest.(check int) "second answer" bytes second;
  Alcotest.(check int) "not kept" 2 !encoded
;;

(* The bound holds one of these messages. An entry the walk before asked for
   is kept and the newcomer is not; once two walks have passed it by, it makes
   room. *)
let an_entry_two_walks_skipped_makes_room () =
  let first_message () = tool_message ~id:"e1" large_body in
  let second_message () = tool_message ~id:"e2" large_body in
  let charge = Memo.entry_heap_bytes (first_message ()) in
  Alcotest.(check int) "same charge" charge (Memo.entry_heap_bytes (second_message ()));
  let budget = unbounded () in
  let encoder, encoded = counting_encoder ~budget ~max_retained_bytes:charge () in
  let owner = Memo.owner () in
  let ask message = ignore (walk owner encoder message : int) in
  ask (first_message ());
  ask (second_message ());
  Alcotest.(check int) "the walk before still holds the table" 2 !encoded;
  ask (second_message ());
  Alcotest.(check int) "measured again, and now kept" 3 !encoded;
  Alcotest.(check int) "the dropped entry gave its room back" charge (Memo.reserved_bytes budget);
  ask (second_message ());
  Alcotest.(check int) "answered from the table" 3 !encoded;
  ask (first_message ());
  Alcotest.(check int) "the dropped entry is measured again" 4 !encoded
;;

(* One walk past the bound: the first message fills the table, and every
   later one is measured, answered, and not kept. *)
let one_walk_past_the_bound_answers_every_message () =
  let message index = tool_message ~id:(Printf.sprintf "f%d" index) large_body in
  let indices = [ 0; 1; 2; 3 ] in
  let encoder, encoded =
    counting_encoder ~max_retained_bytes:(Memo.entry_heap_bytes (message 0)) ()
  in
  let owner = Memo.owner () in
  let measure = Memo.measurer (Some owner) encoder in
  let answers = List.map (fun index -> measure (message index)) indices in
  Alcotest.(check (list int))
    "every size"
    (List.map (fun index -> history_bytes (message index)) indices)
    answers;
  Alcotest.(check int) "each encoded" (List.length indices) !encoded;
  ignore (walk owner encoder (message 0) : int);
  Alcotest.(check int) "the first one was kept" (List.length indices) !encoded
;;

(* Two walks of one owner overlap: the earlier one asks after the later one
   opened. The entry stays dated by the later walk, so the next walk's sweep
   keeps it. *)
let an_earlier_walk_does_not_age_an_entry () =
  let message () = tool_message ~id:"h1" large_body in
  let other () = tool_message ~id:"h2" large_body in
  let encoder, encoded =
    counting_encoder ~max_retained_bytes:(Memo.entry_heap_bytes (message ())) ()
  in
  let owner = Memo.owner () in
  let earlier = Memo.measurer (Some owner) encoder in
  let later = Memo.measurer (Some owner) encoder in
  ignore (later (message ()) : int);
  ignore (earlier (message ()) : int);
  Alcotest.(check int) "the earlier walk hits" 1 !encoded;
  ignore (walk owner encoder (other ()) : int);
  ignore (walk owner encoder (message ()) : int);
  Alcotest.(check int) "kept past the next sweep" 2 !encoded
;;

(* The second walk asks while the first one measures, outside the lock. Both
   measure, and the table holds one entry and one reservation. *)
let two_walks_that_miss_together_keep_one_entry () =
  let message () = tool_message ~id:"i" large_body in
  let budget = unbounded () in
  let encoded = ref 0 in
  let interleave = ref (fun () -> ()) in
  let encoder =
    Memo.encoder ~budget ~max_retained_bytes:Memo.per_keeper_retained_bytes (fun () ->
      let measure = Masc.Keeper_context_core.message_measurer () in
      fun message ->
        incr encoded;
        let during = !interleave in
        interleave := (fun () -> ());
        during ();
        measure message)
  in
  let owner = Memo.owner () in
  let first = Memo.measurer (Some owner) encoder in
  let second = Memo.measurer (Some owner) encoder in
  interleave := (fun () -> ignore (second (message ()) : int));
  ignore (first (message ()) : int);
  Alcotest.(check int) "both measured" 2 !encoded;
  Alcotest.(check int) "one reservation" (Memo.entry_heap_bytes (message ()))
    (Memo.reserved_bytes budget)
;;

(* --- Budget ----------------------------------------------------------- *)

(* Two registrations charge one budget that holds one entry. The second
   finds no room, answers and keeps nothing; the first's release gives the
   room back. *)
let a_full_budget_answers_and_release_returns_it () =
  let first () = tool_message ~id:"g1" large_body in
  let second () = tool_message ~id:"g2" large_body in
  let charge = Memo.entry_heap_bytes (first ()) in
  let budget = Memo.budget ~max_bytes:charge in
  let encoder, encoded =
    counting_encoder ~budget ~max_retained_bytes:Memo.per_keeper_retained_bytes ()
  in
  let owner = Memo.owner () in
  let other_owner = Memo.owner () in
  ignore (walk owner encoder (first ()) : int);
  let answer = walk other_owner encoder (second ()) in
  ignore (walk other_owner encoder (second ()) : int);
  Alcotest.(check int) "the other registration is answered" (history_bytes (second ())) answer;
  Alcotest.(check int) "and keeps nothing" 3 !encoded;
  Alcotest.(check int) "the budget holds one entry" charge (Memo.reserved_bytes budget);
  Memo.release owner;
  Alcotest.(check int) "release returns it" 0 (Memo.reserved_bytes budget);
  ignore (walk other_owner encoder (second ()) : int);
  ignore (walk other_owner encoder (second ()) : int);
  Alcotest.(check int) "the room is used again" 4 !encoded;
  Memo.release other_owner;
  Alcotest.(check int) "nothing is left" 0 (Memo.reserved_bytes budget)
;;

(* The budget holds one entry. A table whose own entry the last two walks
   passed by drops it to keep what its walk asks now. *)
let a_full_budget_makes_room_from_the_tables_own_entries () =
  let first () = tool_message ~id:"k1" large_body in
  let second () = tool_message ~id:"k2" large_body in
  let charge = Memo.entry_heap_bytes (first ()) in
  let budget = Memo.budget ~max_bytes:charge in
  let encoder, encoded =
    counting_encoder ~budget ~max_retained_bytes:Memo.per_keeper_retained_bytes ()
  in
  let owner = Memo.owner () in
  ignore (walk owner encoder (first ()) : int);
  ignore (Memo.measurer (Some owner) encoder : Types.message -> int);
  ignore (walk owner encoder (second ()) : int);
  ignore (walk owner encoder (second ()) : int);
  Alcotest.(check int) "kept after the sweep" 2 !encoded;
  Alcotest.(check int) "in the one entry's room" charge (Memo.reserved_bytes budget)
;;

(* A sweep rebuilds the table, so its bucket array is no larger than its
   first size or one slot per entry: past the blocks every table has, an
   owner holds no more heap than its entries were charged. *)
let an_owner_holds_no_more_than_its_charges () =
  let tiny index = tool_message ~id:(Printf.sprintf "t%d" index) "" in
  let filling = 1_000 in
  let budget = unbounded () in
  let encoder, (_ : int ref) =
    counting_encoder ~budget ~max_retained_bytes:(filling * Memo.entry_heap_bytes (tiny 0)) ()
  in
  let with_empty_table = Memo.owner () in
  ignore (Memo.measurer (Some with_empty_table) encoder : Types.message -> int);
  let owner = Memo.owner () in
  let measure = Memo.measurer (Some owner) encoder in
  List.iter (fun index -> ignore (measure (tiny index) : int)) (List.init filling Fun.id);
  let held () = reachable_bytes owner - reachable_bytes with_empty_table in
  Alcotest.(check bool) "full, it holds no more than its charges" true
    (held () <= Memo.reserved_bytes budget);
  ignore (Memo.measurer (Some owner) encoder : Types.message -> int);
  ignore (walk owner encoder (tiny filling) : int);
  Alcotest.(check int) "the sweep kept the newcomer alone"
    (Memo.entry_heap_bytes (tiny filling)) (Memo.reserved_bytes budget);
  Alcotest.(check bool) "swept, it holds no more than its charges" true
    (held () <= Memo.reserved_bytes budget)
;;

(* The table held 1,025 entries, so its bucket array has 1,024 slots. A
   sweep that keeps 600 of them keeps that array, and the charges of the
   entries left still cover it. *)
let a_sweep_that_keeps_most_entries_stays_within_its_charges () =
  let tiny index = tool_message ~id:(Printf.sprintf "t%d" index) "" in
  let filling = 1_025 in
  let asked_again = 600 in
  let budget = unbounded () in
  let encoder, (_ : int ref) =
    counting_encoder ~budget ~max_retained_bytes:(filling * Memo.entry_heap_bytes (tiny 0)) ()
  in
  let with_empty_table = Memo.owner () in
  ignore (Memo.measurer (Some with_empty_table) encoder : Types.message -> int);
  let owner = Memo.owner () in
  let ask_each count =
    let measure = Memo.measurer (Some owner) encoder in
    List.iter (fun index -> ignore (measure (tiny index) : int)) (List.init count Fun.id)
  in
  ask_each filling;
  ask_each asked_again;
  ignore (walk owner encoder (tiny filling) : int);
  Alcotest.(check int) "the sweep kept the asked entries and the newcomer"
    ((asked_again + 1) * Memo.entry_heap_bytes (tiny 0))
    (Memo.reserved_bytes budget);
  Alcotest.(check bool) "the heap it holds is within its charges" true
    (reachable_bytes owner - reachable_bytes with_empty_table <= Memo.reserved_bytes budget)
;;

(* --- Release ---------------------------------------------------------- *)

let a_released_owner_keeps_nothing () =
  let message () = tool_message ~id:"r" large_body in
  let budget = unbounded () in
  let encoder, encoded =
    counting_encoder ~budget ~max_retained_bytes:Memo.per_keeper_retained_bytes ()
  in
  let owner = Memo.owner () in
  ignore (walk owner encoder (message ()) : int);
  ignore (walk owner encoder (message ()) : int);
  Alcotest.(check int) "kept before the release" 1 !encoded;
  Memo.release owner;
  ignore (walk owner encoder (message ()) : int);
  ignore (walk owner encoder (message ()) : int);
  Alcotest.(check int) "measured every walk after it" 3 !encoded;
  Alcotest.(check int) "it returned its reservation" 0 (Memo.reserved_bytes budget);
  Alcotest.(check int) "it holds no table"
    (Obj.reachable_words (Obj.repr (Memo.owner ())))
    (Obj.reachable_words (Obj.repr owner))
;;

(* The registry may release an owner while one of its walks runs. That walk
   answers every message and keeps none: its table is emptied. *)
let a_walk_open_at_release_keeps_nothing () =
  let message () = tool_message ~id:"j" large_body in
  let budget = unbounded () in
  let encoder, encoded =
    counting_encoder ~budget ~max_retained_bytes:Memo.per_keeper_retained_bytes ()
  in
  let owner = Memo.owner () in
  let open_walk = Memo.measurer (Some owner) encoder in
  ignore (open_walk (message ()) : int);
  Memo.release owner;
  Alcotest.(check int) "it still answers" (history_bytes (message ())) (open_walk (message ()));
  ignore (open_walk (message ()) : int);
  Alcotest.(check int) "and keeps nothing" 3 !encoded;
  Alcotest.(check int) "nor reserves" 0 (Memo.reserved_bytes budget)
;;

let () =
  Alcotest.run "keeper_message_measurement_memo"
    [ ( "walks"
      , [ Alcotest.test_case "a later walk answers without encoding" `Quick
            a_later_walk_answers_without_encoding
        ; Alcotest.test_case "a different message is measured" `Quick
            a_different_message_is_measured
        ; Alcotest.test_case "registrations and encoders keep their own tables" `Quick
            registrations_and_encoders_keep_their_own_tables
        ; Alcotest.test_case "a walk of no registration keeps nothing" `Quick
            a_walk_of_no_registration_keeps_nothing
        ] )
    ; ( "keys"
      , [ Alcotest.test_case "a zero float is measured every walk" `Quick
            a_zero_float_is_measured_every_walk
        ; Alcotest.test_case "a zero in any payload is measured every walk" `Quick
            a_zero_in_any_payload_is_measured_every_walk
        ; Alcotest.test_case "a NaN float is measured every walk" `Quick
            a_nan_float_is_measured_every_walk
        ] )
    ; ( "charges"
      , [ Alcotest.test_case "the heap count is exact for an unshared message" `Quick
            the_heap_count_is_exact_for_an_unshared_message
        ; Alcotest.test_case "a charge covers any equal copy" `Quick
            a_charge_covers_any_equal_copy
        ; Alcotest.test_case "a hit holds one copy" `Quick a_hit_holds_one_copy
        ] )
    ; ( "bound"
      , [ Alcotest.test_case "a message past the bound is measured every walk" `Quick
            a_message_past_the_bound_is_measured_every_walk
        ; Alcotest.test_case "an entry two walks skipped makes room" `Quick
            an_entry_two_walks_skipped_makes_room
        ; Alcotest.test_case "one walk past the bound answers every message" `Quick
            one_walk_past_the_bound_answers_every_message
        ; Alcotest.test_case "an earlier walk does not age an entry" `Quick
            an_earlier_walk_does_not_age_an_entry
        ; Alcotest.test_case "two walks that miss together keep one entry" `Quick
            two_walks_that_miss_together_keep_one_entry
        ] )
    ; ( "budget"
      , [ Alcotest.test_case "a full budget answers and release returns it" `Quick
            a_full_budget_answers_and_release_returns_it
        ; Alcotest.test_case "a full budget makes room from the table's own entries" `Quick
            a_full_budget_makes_room_from_the_tables_own_entries
        ; Alcotest.test_case "an owner holds no more than its charges" `Quick
            an_owner_holds_no_more_than_its_charges
        ; Alcotest.test_case "a sweep that keeps most entries stays within its charges" `Quick
            a_sweep_that_keeps_most_entries_stays_within_its_charges
        ] )
    ; ( "release"
      , [ Alcotest.test_case "a released owner keeps nothing" `Quick
            a_released_owner_keeps_nothing
        ; Alcotest.test_case "a walk open at release keeps nothing" `Quick
            a_walk_open_at_release_keeps_nothing
        ] )
    ]
;;
