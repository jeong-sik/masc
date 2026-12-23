(** A compaction producer that cut a turn's list commits over the whole
    history's list (RFC keeper-checkpoint-cost-follows-what-a-turn-touches,
    S3d6): the stored messages before a tail's base, then the list, with the
    eviction renamed by message number. Over a whole history both come back
    unchanged with nothing read. A base another writer moved is refused. *)

open Alcotest
open Masc
module A = Keeper_compaction_atom
module C = Keeper_compaction
module History = Keeper_turn_history
module Store = Keeper_checkpoint_store
module Objects = Agent_core.Checkpoint_objects

let () = Server_startup_state.mark_state_ready () |> Result.get_ok

let keeper = "compaction-whole-keeper"
let session_id = "session"

let message ?(metadata = []) role content : Agent_core.Types.message =
  { origin = Llm_provider.Types.Conversation
  ; role
  ; content
  ; name = None
  ; tool_call_id = None
  ; metadata
  }

(* One turn as the checkpoint holds it: the input names the turn, and a tool
   round, when there is one, is an atom of its own. *)
let turn ?tool index =
  let open Agent_core.Types in
  let id = Printf.sprintf "turn-%d" index in
  let rounds =
    match tool with
    | None -> []
    | Some name ->
      let call = Printf.sprintf "call-%d-%s" index name in
      [ message Assistant [ ToolUse { id = call; name; input = `Assoc [] } ]
      ; { (message
             Tool
             [ ToolResult
                 { tool_use_id = call
                 ; content = "ok " ^ id
                 ; outcome = Tool_succeeded
                 ; json = None
                 ; content_blocks = None
                 }
             ])
          with
          tool_call_id = Some call
        }
      ]
  in
  (message ~metadata:[ Keeper_turn_ref_metadata.canonical_key, `String id ] User
     [ Text (id ^ " asks") ]
   :: rounds)
  @ [ message Assistant [ Text (id ^ " answers") ] ]

(* The Keeper's turns, made once: a proof holds the messages it covers by
   identity, so each save takes its prefix of these values. *)
let keeper_turns =
  [ turn 0
  ; turn ~tool:"read" 1
  ; turn 2
  ; turn ~tool:"grep" 3
  ; turn ~tool:"edit" 4
  ; turn 5
  ]

let history = List.concat keeper_turns

(* The message number each turn starts at. *)
let turn_starts =
  List.rev
    (snd
       (List.fold_left
          (fun (start, acc) messages -> start + List.length messages, start :: acc)
          (0, [])
          keeper_turns))

let drop count messages = List.filteri (fun index _ -> index >= count) messages

(* The messages the atoms [eviction] names hold, in list order. *)
let evicted_messages messages (eviction : A.eviction) =
  let atoms = A.atoms_of_messages messages in
  Array.to_list atoms
  |> List.mapi (fun index (atom : A.atom) -> index, atom)
  |> List.filter (fun (index, _) -> index < eviction.prefix || List.mem index eviction.later)
  |> List.concat_map (fun (_, (atom : A.atom)) -> atom.messages)

(* Atoms hold the replay form of their messages, made again for each list,
   so the messages compare by value. *)
let same_messages label expected actual =
  check int (label ^ ": count") (List.length expected) (List.length actual);
  check bool (label ^ ": the same messages") true
    (List.equal (fun (left : Agent_core.Types.message) right -> left = right) expected actual)

let eviction_t =
  testable
    (fun fmt (eviction : A.eviction) ->
       Format.fprintf fmt "{prefix=%d; later=[%s]}" eviction.prefix
         (String.concat ";" (List.map string_of_int eviction.later)))
    ( = )

let renamed ~first_message ~part eviction =
  match A.eviction_in_whole ~first_message ~part ~whole:history eviction with
  | Ok eviction -> eviction
  | Error reason -> failf "renaming %d: %s" first_message reason

(* For every tail that starts on a turn, every prefix and a spread of later
   atoms: the renamed eviction takes the messages before the base and the
   part's evicted messages, the same values. *)
let test_an_eviction_takes_the_same_messages_over_the_whole () =
  List.iter
    (fun first_message ->
       let part = drop first_message history in
       let before = List.filteri (fun index _ -> index < first_message) history in
       let atom_count = Array.length (A.atoms_of_messages part) in
       for prefix = 0 to atom_count do
         let later =
           List.filter (fun index -> index >= prefix && index mod 3 = 2)
             (List.init atom_count Fun.id)
         in
         let eviction = { A.prefix; later } in
         let label = Printf.sprintf "base %d, prefix %d" first_message prefix in
         same_messages label
           (evicted_messages before { A.prefix = Array.length (A.atoms_of_messages before); later = [] }
            @ evicted_messages part eviction)
           (evicted_messages history (renamed ~first_message ~part eviction))
       done)
    (List.filter (fun start -> start > 0) turn_starts)

let test_a_whole_history_keeps_its_eviction () =
  let eviction = { A.prefix = 3; later = [ 5 ] } in
  check eviction_t "nothing is renamed" eviction (renamed ~first_message:0 ~part:history eviction)

let test_an_eviction_outside_the_part_is_refused () =
  let first_message = List.nth turn_starts 2 in
  let part = drop first_message history in
  let atom_count = Array.length (A.atoms_of_messages part) in
  (match
     A.eviction_in_whole ~first_message ~part ~whole:history
       { A.prefix = atom_count + 1; later = [] }
   with
   | Ok _ -> fail "a prefix past the part's atoms was renamed"
   | Error (_ : string) -> ());
  (* A part that heads with a tool result: its first atom opens where the
     whole history's call opens none. *)
  let first_message = List.nth turn_starts 1 + 2 in
  let part = drop first_message history in
  match A.eviction_in_whole ~first_message ~part ~whole:history { A.prefix = 0; later = [ 0 ] } with
  | Ok _ -> fail "a later atom that opens no atom of the whole history was renamed"
  | Error (_ : string) -> ()

(* --- Over the store --- *)

let history_retained () =
  Runtime_params.get Runtime_settings.keeper_checkpoint_history_retained

let checkpoint ~turn_count messages =
  Agent_core.Checkpoint.
    { provider_binding = None
    ; version = checkpoint_version
    ; session_id
    ; agent_name = "agent_core-test-runtime"
    ; model = "test-model"
    ; system_prompt = None
    ; messages
    ; usage = Agent_core.Types.empty_usage
    ; turn_count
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

let with_session f =
  Eio_main.run (fun env ->
    Fs_compat.set_fs (Eio.Stdenv.fs env);
    let root = Filename.temp_file "keeper-compaction-whole" "" in
    Unix.unlink root;
    Unix.mkdir root 0o700;
    let session_dir = Filename.concat root "session" in
    Unix.mkdir session_dir 0o700;
    let rec remove path =
      match Unix.lstat path with
      | { Unix.st_kind = Unix.S_DIR; _ } ->
        Unix.chmod path 0o700;
        Array.iter (fun name -> remove (Filename.concat path name)) (Sys.readdir path);
        Unix.rmdir path
      | _ -> Unix.unlink path
    in
    Fun.protect ~finally:(fun () -> remove root) (fun () -> f ~root session_dir))

let outcome_to_string = function
  | Ok (Store.Saved { plan_route; _ }) -> "saved " ^ Store.plan_route_label plan_route
  | Ok (Store.Stale_noop _) -> "a stale no-op"
  | Error error -> "refused: " ^ error

(* Every turn saved whole as it closes, so each turn's end is a closed-turn
   boundary a tail can start at. *)
let save_turns ~session_dir =
  List.iteri
    (fun index (_ : Agent_core.Types.message list) ->
       let turn_count = index + 1 in
       let messages = List.concat (List.filteri (fun i _ -> i < turn_count) keeper_turns) in
       match
         Store.save_agent_core_for_keeper ~keeper_name:keeper ~session_dir
           ~history_retained:(history_retained ()) ~boundary:Objects.Turn_closes
           (checkpoint ~turn_count messages)
       with
       | Ok (Store.Saved _) -> ()
       | other -> failf "turn %d's save was %s" turn_count (outcome_to_string other))
    keeper_turns

let load_tail ~session_dir ~from =
  match Store.load_agent_core_tail_for_save ~keeper_name:keeper ~session_dir ~session_id ~from with
  | Ok tail -> History.Tail tail
  | Error error -> failf "the tail from %d: %s" from (Store.checkpoint_load_error_to_string error)

let bodies messages =
  List.map
    (fun (message : Agent_core.Types.message) ->
       String.concat "|"
         (List.map
            (function
              | Agent_core.Types.Text body -> body
              | Agent_core.Types.ToolUse { id; _ } -> "use " ^ id
              | Agent_core.Types.ToolResult { tool_use_id; _ } -> "result " ^ tool_use_id
              | _ -> "<other block>")
            message.content))
    messages

let whole_of front messages =
  match History.whole front messages with
  | Ok whole -> whole
  | Error error -> fail (Store.before_base_error_to_string error)

let test_a_tail_and_what_came_before_is_the_stored_history () =
  with_session (fun ~root:_ session_dir ->
    save_turns ~session_dir;
    let from = List.nth turn_starts 3 in
    let tail = load_tail ~session_dir ~from in
    let front = History.front ~session_dir tail in
    check int "the front is the tail's base" (History.first_message tail)
      (History.front_first_message front);
    check bool "the tail starts past message 0" true (History.front_first_message front > 0);
    let this_turn = turn 6 in
    let part = (History.checkpoint tail).Agent_core.Checkpoint.messages @ this_turn in
    check (list string) "the stored messages, then the tail and this turn"
      (bodies (history @ this_turn))
      (bodies (whole_of front part));
    let full = History.Full (checkpoint ~turn_count:6 history) in
    let front = History.front ~session_dir full in
    check int "a whole history starts at message 0" 0 (History.front_first_message front);
    check bool "and is its own whole, nothing read" true (whole_of front history == history);
    let eviction = { A.prefix = 4; later = [ 6 ] } in
    match History.whole_for_eviction front history eviction with
    | Ok (whole, kept) ->
      check bool "the producer's list, nothing read" true (whole == history);
      check eviction_t "and its eviction" eviction kept
    | Error reason -> fail reason)

(* The stored head is gone after the tail was read: the producer gets the
   read's failure and commits nothing. *)
let test_an_unreadable_head_is_refused () =
  with_session (fun ~root:_ session_dir ->
    save_turns ~session_dir;
    let tail = load_tail ~session_dir ~from:(List.nth turn_starts 3) in
    let front = History.front ~session_dir tail in
    Unix.unlink (Store.agent_core_checkpoint_path ~session_dir ~session_id);
    match History.whole front (History.checkpoint tail).Agent_core.Checkpoint.messages with
    | Error (Store.Before_base_unreadable (_ : Store.checkpoint_load_error)) -> ()
    | Error error -> failf "another refusal: %s" (Store.before_base_error_to_string error)
    | Ok _ -> fail "a tail was joined to messages no head holds")

let save_other ~session_dir messages =
  match
    Store.save_agent_core_classified ~session_dir ~history_retained:(history_retained ())
      ~boundary:Objects.Turn_closes
      (checkpoint ~turn_count:(List.length keeper_turns + 1) messages)
  with
  | Ok (Store.Saved _) -> ()
  | other -> failf "the other writer's save was %s" (outcome_to_string other)

let test_a_moved_base_is_refused () =
  with_session (fun ~root:_ session_dir ->
    save_turns ~session_dir;
    let tail = load_tail ~session_dir ~from:(List.nth turn_starts 3) in
    let front = History.front ~session_dir tail in
    let part = (History.checkpoint tail).Agent_core.Checkpoint.messages in
    (* Another writer adds a turn after the base: the messages before it stay. *)
    save_other ~session_dir (history @ turn 6);
    check (list string) "a later turn leaves the base where it was" (bodies history)
      (bodies (whole_of front part));
    (* Another writer rewrites the first turn. *)
    save_other ~session_dir (turn 9 @ drop (List.nth turn_starts 1) history);
    match History.whole front part with
    | Error Store.Base_moved -> ()
    | Error error -> failf "the read failed instead: %s" (Store.before_base_error_to_string error)
    | Ok _ -> fail "the rewritten messages before the base were joined to the tail")

(* The producer's own cut, named over the tail, prepares the epoch a producer
   holding the whole stored history prepares for the same cut. *)
let test_a_tail_prepares_the_whole_historys_epoch () =
  with_session (fun ~root session_dir ->
    save_turns ~session_dir;
    let keepers_dir = Filename.concat root "keepers" in
    Unix.mkdir keepers_dir 0o700;
    let base = List.nth turn_starts 2 in
    let tail = load_tail ~session_dir ~from:base in
    let front = History.front ~session_dir tail in
    check int "the tail starts at that turn" base (History.front_first_message front);
    let part = (History.checkpoint tail).Agent_core.Checkpoint.messages in
    let atoms_before =
      Array.length (A.atoms_of_messages (List.filteri (fun index _ -> index < base) history))
    in
    let prepare ~messages ~eviction =
      match
        C.prepare_evicted_anchor ~keepers_dir ~keeper_id:keeper
          ~trigger:(C.Explicit_hard_limit { capacity_bytes = 64_000; observed_bytes = 70_000 })
          ~frame:A.Message_history ~messages ~eviction ()
      with
      | Ok (Some prepared) -> Yojson.Safe.to_string (C.anchor_to_json (C.prepared_anchor prepared))
      | Ok None -> fail "nothing to prepare"
      | Error error -> fail (C.store_error_to_string error)
    in
    let whole, eviction =
      match History.whole_for_eviction front part { A.prefix = 3; later = [] } with
      | Ok renamed -> renamed
      | Error reason -> fail reason
    in
    check eviction_t "the tail's prefix counts the atoms before the base"
      { A.prefix = atoms_before + 3; later = [] }
      eviction;
    let stored =
      match Store.load_agent_core ~session_dir ~session_id with
      | Ok checkpoint -> checkpoint.Agent_core.Checkpoint.messages
      | Error error -> fail (Store.checkpoint_load_error_to_string error)
    in
    check string "the same epoch"
      (prepare ~messages:stored ~eviction:{ A.prefix = atoms_before + 3; later = [] })
      (prepare ~messages:whole ~eviction))

let test_refusal_rechecks_tail_base () =
  let module Keeper_refusal_compaction = Keeper_refusal_compaction in
  let module Keeper_turn_driver_try_provider = Keeper_turn_driver_try_provider in
  let settle ~changed =
    with_session (fun ~root session_dir ->
      save_turns ~session_dir;
      let keepers_dir = Filename.concat root "keepers" in
      Unix.mkdir keepers_dir 0o700;
      let tail = load_tail ~session_dir ~from:(List.nth turn_starts 3) in
      let history_front = History.front ~session_dir tail in
      let part = (History.checkpoint tail).Agent_core.Checkpoint.messages in
      let messages, eviction =
        match History.whole_for_eviction history_front part { A.prefix = 1; later = [] } with
        | Ok planned -> planned
        | Error error -> fail error
      in
      let pending =
        match C.prepare_evicted_anchor ~keepers_dir ~keeper_id:keeper
                ~trigger:(C.Explicit_hard_limit { capacity_bytes = 64_000; observed_bytes = 70_000 })
                ~frame:A.Message_history ~messages ~eviction () with
        | Ok (Some prepared) -> ref (Some prepared)
        | Ok None -> fail "no refusal anchor prepared"
        | Error error -> fail (C.store_error_to_string error)
      in
      (* Another writer saves before the provider answers the resend. *)
      let next =
        if changed then turn 9 @ drop (List.nth turn_starts 1) history else history @ turn 6
      in
      save_other ~session_dir next;
      let committed = ref None in
      Keeper_turn_driver_try_provider.For_testing.settle_refusal_anchor ~history_front ~keeper_name:keeper
        ~committed ~pending Keeper_refusal_compaction.Front_stays;
      check bool "pending cleared" true (Option.is_none !pending);
      check bool "commit only with unchanged base" (not changed) (Option.is_some !committed);
      match C.latest_anchor ~keepers_dir ~keeper_id:keeper with
      | Ok stored -> check bool "durable anchor agrees" (not changed) (Option.is_some stored)
      | Error error -> fail (C.store_error_to_string error))
  in
  settle ~changed:false;
  settle ~changed:true

let () =
  run "keeper_compaction_whole"
    [ ( "eviction"
      , [ test_case "an eviction takes the same messages over the whole history" `Quick
            test_an_eviction_takes_the_same_messages_over_the_whole
        ; test_case "a whole history keeps its eviction" `Quick
            test_a_whole_history_keeps_its_eviction
        ; test_case "an eviction outside the part is refused" `Quick
            test_an_eviction_outside_the_part_is_refused
        ] )
    ; ( "whole"
      , [ test_case "a tail and what came before is the stored history" `Quick
            test_a_tail_and_what_came_before_is_the_stored_history
        ; test_case "recheck a tail before settling a refusal" `Quick test_refusal_rechecks_tail_base
        ; test_case "a moved base is refused" `Quick test_a_moved_base_is_refused
        ; test_case "an unreadable head is refused" `Quick test_an_unreadable_head_is_refused
        ; test_case "a tail prepares the whole history's epoch" `Quick
            test_a_tail_prepares_the_whole_historys_epoch
        ] )
    ]
