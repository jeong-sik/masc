open Alcotest
open Masc

module Store = Keeper_canonical_turn_store
module Hydrate = Keeper_canonical_hydrate

let with_keepers_dir f =
  let base_path =
    Filename.concat
      (Filename.get_temp_dir_name ())
      (Printf.sprintf "masc_test_hydrate_tail_%d_%d" (Unix.getpid ()) (Random.int 1_000_000))
  in
  Fs_compat.mkdir_p base_path;
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_path)
    (fun () ->
       let keepers_dir = Server_tool_blob_scope.scope.config_keepers_dir ~base_path in
       Fs_compat.mkdir_p keepers_dir;
       f keepers_dir)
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

let ok_store = function
  | Ok value -> value
  | Error err -> fail (Store.store_error_to_string err)
;;

let commit ~keepers_dir ~keeper_id ~turn ~input ~reply at =
  ignore
    (Store.commit_turn
       ~keepers_dir
       ~keeper_id
       ~turn_id:(Ids.Turn_id.of_string turn)
       ~runtime_kind:Store.Agent_core_http
       ~runtime_id:"runtime:1"
       ~user_input:input
       ~input_speaker:None
       ~tool_calls_json:(`List [])
       ~assistant_output:reply
       ~usage_json:(`Assoc [])
       ~created_at:at
       ()
     |> ok_store
     : Store.canonical_turn)
;;

let message ?turn role text : Agent_core.Types.message =
  { origin = Agent_core.Types.Conversation
  ; role
  ; content = [ Agent_core.Types.Text text ]
  ; name = None
  ; tool_call_id = None
  ; metadata =
      (match turn with
       | Some turn -> [ Keeper_turn_ref_metadata.canonical_key, `String turn ]
       | None -> [])
  }
;;

let system = message Agent_core.Types.System "system"
let user ?turn text = message ?turn Agent_core.Types.User text
let assistant ?turn text = message ?turn Agent_core.Types.Assistant text

let render (m : Agent_core.Types.message) =
  let turn =
    Option.fold ~none:"-" ~some:Ids.Turn_id.to_string (Keeper_turn_ref_metadata.turn_of_message m)
  in
  let texts =
    List.filter_map
      (function
        | Agent_core.Types.Text s -> Some s
        | _ -> None)
      m.content
  in
  Printf.sprintf "%s|%s|%s" (Agent_core.Types.role_to_string m.role) turn (String.concat "/" texts)
;;

type outcome =
  | Same
  | Whole of Hydrate.whole_history_required

let outcome =
  testable
    (fun ppf -> function
       | Same -> Format.pp_print_string ppf "same as the whole history"
       | Whole reason -> Format.pp_print_string ppf (Hydrate.whole_history_required_to_string reason))
    ( = )
;;

(* Every tail of [history], from message 0 to past its end, either hydrates
   what the whole history hydrates or asks for the whole history. *)
let tail_outcomes ~keepers_dir ~keeper_id history =
  let whole =
    List.map
      render
      (ok_store (Hydrate.missing_turns ~keepers_dir ~keeper_id ~existing_messages:history))
  in
  List.init
    (List.length history + 1)
    (fun first_message ->
       let tail_messages = List.filteri (fun i _ -> i >= first_message) history in
       match
         ok_store
           (Hydrate.missing_turns_after
              ~keepers_dir
              ~keeper_id
              ~first_message
              ~tail_messages)
       with
       | Hydrate.Hydrated messages ->
         check
           (list string)
           (Printf.sprintf "the tail from %d hydrates as the whole history" first_message)
           whole
           (List.map render messages);
         Same
       | Hydrate.Whole_history_required reason -> Whole reason)
;;

let turn = Ids.Turn_id.of_string

let test_a_tail_holding_the_newest_turn_hydrates_as_the_whole () =
  with_pool
  @@ fun () ->
  with_keepers_dir
  @@ fun keepers_dir ->
  let keeper_id = "keeper-tail" in
  commit ~keepers_dir ~keeper_id ~turn:"t#1" ~input:"p1" ~reply:"r1" 1.0;
  commit ~keepers_dir ~keeper_id ~turn:"t#2" ~input:"p2" ~reply:"r2" 2.0;
  commit ~keepers_dir ~keeper_id ~turn:"t#3" ~input:"p3" ~reply:"r3" 3.0;
  let history =
    [ system; user ~turn:"t#1" "p1"; assistant "r1"; user ~turn:"t#2" "p2"; assistant "r2" ]
  in
  check
    (list string)
    "the whole history misses the third turn"
    [ "user|t#3|p3"; "assistant|t#3|r3" ]
    (List.map
       render
       (ok_store (Hydrate.missing_turns ~keepers_dir ~keeper_id ~existing_messages:history)));
  check
    (list outcome)
    "a tail that holds the second turn's input answers as the whole history"
    [ Same; Same; Same; Same; Whole Hydrate.No_stored_turn_in_tail; Whole Hydrate.No_conversation_in_tail ]
    (tail_outcomes ~keepers_dir ~keeper_id history)
;;

let test_a_later_turn_matched_by_text_in_the_tail_counts () =
  with_pool
  @@ fun () ->
  with_keepers_dir
  @@ fun keepers_dir ->
  let keeper_id = "keeper-text-after" in
  commit ~keepers_dir ~keeper_id ~turn:"t#1" ~input:"p1" ~reply:"r1" 1.0;
  commit ~keepers_dir ~keeper_id ~turn:"t#2" ~input:"p2" ~reply:"r2" 2.0;
  let history = [ system; user ~turn:"t#1" "p1"; assistant "r1"; user "p2"; assistant "r2" ] in
  check
    (list outcome)
    "an unmarked later turn matches in the tail as in the whole history"
    [ Same
    ; Same
    ; Whole Hydrate.No_stored_turn_in_tail
    ; Whole Hydrate.No_stored_turn_in_tail
    ; Whole Hydrate.No_stored_turn_in_tail
    ; Whole Hydrate.No_conversation_in_tail
    ]
    (tail_outcomes ~keepers_dir ~keeper_id history)
;;

(* The first turn's input is in the tail, but the question of the second turn
   ends any search for its reply. *)
let test_an_earlier_input_before_the_newest_question_does_not_ask_for_the_whole () =
  with_pool
  @@ fun () ->
  with_keepers_dir
  @@ fun keepers_dir ->
  let keeper_id = "keeper-input-before" in
  commit ~keepers_dir ~keeper_id ~turn:"t#1" ~input:"wake" ~reply:"ok" 1.0;
  commit ~keepers_dir ~keeper_id ~turn:"t#2" ~input:"p2" ~reply:"r2" 2.0;
  commit ~keepers_dir ~keeper_id ~turn:"t#3" ~input:"p3" ~reply:"r3" 3.0;
  let history =
    [ system
    ; user "wake"
    ; assistant "cut short"
    ; user ~turn:"t#2" "p2"
    ; assistant ~turn:"t#2" "r2"
    ]
  in
  check
    (list outcome)
    "only a tail without the second turn's question asks for the whole history"
    [ Same
    ; Same
    ; Same
    ; Same
    ; Whole (Hydrate.No_user_message_up_to_newest { newest = turn "t#2" })
    ; Whole Hydrate.No_conversation_in_tail
    ]
    (tail_outcomes ~keepers_dir ~keeper_id history)
;;

let test_an_earlier_turn_that_ends_past_the_newest_asks_for_the_whole () =
  with_pool
  @@ fun () ->
  with_keepers_dir
  @@ fun keepers_dir ->
  let marked = "keeper-marked-after" in
  commit ~keepers_dir ~keeper_id:marked ~turn:"t#1" ~input:"p1" ~reply:"r1" 1.0;
  commit ~keepers_dir ~keeper_id:marked ~turn:"t#2" ~input:"p2" ~reply:"r2" 2.0;
  let history =
    [ system; user ~turn:"t#2" "p2"; assistant "r2"; user ~turn:"t#1" "p1"; assistant "r1" ]
  in
  check
    (list outcome)
    "an earlier turn marked after the newest one"
    [ Same
    ; Whole (Hydrate.Earlier_turn_marked_after_newest { turn_id = turn "t#1"; newest = turn "t#2" })
    ; Same
    ; Same
    ; Whole Hydrate.No_stored_turn_in_tail
    ; Whole Hydrate.No_conversation_in_tail
    ]
    (tail_outcomes ~keepers_dir ~keeper_id:marked history);
  let input = "keeper-input-after" in
  commit ~keepers_dir ~keeper_id:input ~turn:"t#1" ~input:"wake" ~reply:"ok" 1.0;
  commit ~keepers_dir ~keeper_id:input ~turn:"t#2" ~input:"go" ~reply:"done" 2.0;
  let history = [ system; user ~turn:"t#2" "go"; assistant "done"; user "wake"; assistant "ok" ] in
  check
    (list outcome)
    "an earlier turn's input unmarked after the newest one"
    [ Same
    ; Whole (Hydrate.Earlier_turn_text_after_newest { turn_id = turn "t#1"; newest = turn "t#2" })
    ; Whole Hydrate.No_stored_turn_in_tail
    ; Whole Hydrate.No_stored_turn_in_tail
    ; Whole Hydrate.No_stored_turn_in_tail
    ; Whole Hydrate.No_conversation_in_tail
    ]
    (tail_outcomes ~keepers_dir ~keeper_id:input history);
  let reply = "keeper-reply-after" in
  commit ~keepers_dir ~keeper_id:reply ~turn:"t#1" ~input:"" ~reply:"beat" 1.0;
  commit ~keepers_dir ~keeper_id:reply ~turn:"t#2" ~input:"p2" ~reply:"r2" 2.0;
  let history = [ system; user ~turn:"t#2" "p2"; assistant "r2"; assistant "beat" ] in
  check
    (list outcome)
    "an earlier turn with no input has its reply unmarked after the newest one"
    [ Same
    ; Whole (Hydrate.Earlier_turn_text_after_newest { turn_id = turn "t#1"; newest = turn "t#2" })
    ; Whole Hydrate.No_stored_turn_in_tail
    ; Whole Hydrate.No_stored_turn_in_tail
    ; Whole Hydrate.No_conversation_in_tail
    ]
    (tail_outcomes ~keepers_dir ~keeper_id:reply history)
;;

let test_a_newest_turn_with_no_user_message_before_its_mark_asks_for_the_whole () =
  with_pool
  @@ fun () ->
  with_keepers_dir
  @@ fun keepers_dir ->
  let keeper_id = "keeper-no-barrier" in
  commit ~keepers_dir ~keeper_id ~turn:"t#1" ~input:"p1" ~reply:"r1" 1.0;
  commit ~keepers_dir ~keeper_id ~turn:"t#2" ~input:"" ~reply:"r2" 2.0;
  (* The first turn's reply search runs past the second turn's mark, so the
     whole history adds the second turn again. A tail from message 2 sees
     neither the first turn's input nor a user message before the mark. *)
  let history = [ system; user "p1"; assistant ~turn:"t#2" "r2"; assistant "r1" ] in
  check
    (list string)
    "the whole history adds the second turn again"
    [ "assistant|t#2|r2" ]
    (List.map
       render
       (ok_store (Hydrate.missing_turns ~keepers_dir ~keeper_id ~existing_messages:history)));
  check
    (list outcome)
    "a tail whose newest mark has no user message before it"
    [ Same
    ; Whole (Hydrate.Earlier_turn_text_after_newest { turn_id = turn "t#1"; newest = turn "t#2" })
    ; Whole (Hydrate.No_user_message_up_to_newest { newest = turn "t#2" })
    ; Whole Hydrate.No_stored_turn_in_tail
    ; Whole Hydrate.No_conversation_in_tail
    ]
    (tail_outcomes ~keepers_dir ~keeper_id history)
;;

let () =
  run
    "keeper_canonical_hydrate_tail"
    [ ( "tail"
      , [ test_case
            "a tail holding the newest turn hydrates as the whole"
            `Quick
            test_a_tail_holding_the_newest_turn_hydrates_as_the_whole
        ; test_case
            "a later turn matched by text in the tail counts"
            `Quick
            test_a_later_turn_matched_by_text_in_the_tail_counts
        ; test_case
            "an earlier input before the newest question does not ask for the whole"
            `Quick
            test_an_earlier_input_before_the_newest_question_does_not_ask_for_the_whole
        ; test_case
            "an earlier turn that ends past the newest asks for the whole"
            `Quick
            test_an_earlier_turn_that_ends_past_the_newest_asks_for_the_whole
        ; test_case
            "a newest turn with no user message before its mark asks for the whole"
            `Quick
            test_a_newest_turn_with_no_user_message_before_its_mark_asks_for_the_whole
        ] )
    ]
;;
