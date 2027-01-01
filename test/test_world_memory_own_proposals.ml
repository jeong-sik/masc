(* A Keeper's promotions, from its Librarian's question to World Memory: what
   it is shown, what it may replace, and what replacing one leaves stored. The
   Memory journal and the World database are written by the stores themselves. *)

open Alcotest
module Machine = Masc.Librarian_machine
module Store = Masc.Librarian_store
module Direct = Masc.Librarian_direct
module Effects = Masc.Librarian_effects
module Plan = Masc.Librarian_plan
module Question = Masc.Librarian_question
module Lifecycle = Masc.Librarian_lifecycle
module Types = Masc.Keeper_memory_os_types
module Turn_log = Masc.Keeper_turn_log
module Turn_store = Masc.Keeper_turn_log_store
module Own = Masc.World_memory_own_proposals
module World = Masc.World_memory_types
module Curator = Masc.World_memory_curator
module Settlement = Masc.World_memory_settlement
module Ledger = Masc.Workspace_memory_ledger

let keeper_id = "keeper-a"
let transcript = Types.Observed Types.Transcript
let id_of = Types.memory_id_of_claim

let turn_log =
  match Turn_log.Log_id.of_string (String.make 32 'a') with
  | Some id -> id
  | None -> fail "the test log id is not 32 hexadecimal characters"
;;

let mark : Turn_log.mark =
  { trace = "trace-1"
  ; closed_messages = 0
  ; session = ""
  ; history_bytes = 0
  ; internal_bytes = 0
  ; chat_bytes = 0
  ; external_rows = 0
  }
;;

type fixture =
  { root : string (* the workspace that holds World Memory *)
  ; place : Machine.place
  }

let with_fixture f =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  Domain_pool_ref.set (Domain_pool.create ~sw ~domain_count:2 (Eio.Stdenv.domain_mgr env));
  Fun.protect ~finally:Domain_pool_ref.clear_for_tests
  @@ fun () ->
  let root = Filename.temp_dir "own-promotions" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree root)
  @@ fun () ->
  let directory name =
    let path = Filename.concat root name in
    Unix.mkdir path 0o700;
    path
  in
  let place : Machine.place =
    { memory_dir = directory "memory"; turns_dir = directory "turns"; keeper_id }
  in
  (match
     Turn_store.append
       ~path:(Turn_store.path_for_keepers_dir ~keepers_dir:place.turns_dir ~keeper_id)
       ~at_end:0
       (Turn_log.Log_started { id = turn_log; at = 50.0; mark }, [])
   with
   | Ok (_ : Turn_store.appended) -> ()
   | Error (_ : Turn_store.append_error) -> fail "the turn log was not written");
  f { root; place }
;;

let write place state ~at change =
  match Machine.write place state ~at ~by:Effects.Keeper ~trace:"turn" change with
  | state, Written (_ : Masc.Librarian_log.commit) -> state
  | ( (_ : Machine.t)
    , ( Already_held | Already_done | Already_absent | Refused _ | Not_a_snapshot _
      | Recovery_required _ | Unavailable _ ) ) -> fail "the Memory write was not committed"
;;

let remember claim = Direct.Remember { claim; category = Types.Lesson; basis = transcript }

let supersede old claim =
  Direct.Supersede { old = id_of old; claim; category = Types.Lesson; basis = transcript }
;;

let booted place = Machine.booted place ~at:100.0 ~lane:None ~last_ask:0 (Machine.boot place ~at:100.0)

let store (state : Machine.t) =
  match state.state with
  | Idle { store; seen_turns = (_ : Machine.turn_version option) } -> store
  | Asking _ | Resting _ | Refused_at_bottom _ | Stopped _ -> fail "the Memory store is not idle"
;;

let world = function
  | Ok value -> value
  | Error error -> fail (Masc.World_memory_db.error_to_string error)
;;

let promotion ?(replaces = []) ?(scope = "workspace") ~from claim : Lifecycle.world_promotion =
  { source_fact_ids = List.map id_of from
  ; replaces
  ; claim
  ; category = Types.Lesson
  ; facets = []
  ; scope
  ; receipt = None
  }
;;

let promote ?(by = keeper_id) fixture ~now promotion =
  ignore
    (world (Curator.process_promotions_sync ~base_path:fixture.root ~now ~keeper_id:by [ promotion ])
     : Curator.batch_report)
;;

let active fixture =
  (world (Masc.World_memory_snapshot.read ~base_path:fixture.root ())).facts
  |> List.map (fun (fact : World.world_fact) -> fact.claim)
  |> List.sort String.compare
;;

let stored fixture fact_id =
  match
    world
      (Masc.World_memory_snapshot.read_fact_with_edges ~include_inactive:true
         ~reads_fact:(Fun.const true) ~base_path:fixture.root ~fact_id ())
  with
  | Some found -> found
  | None -> failf "World Memory has no fact %s" fact_id
;;

let own ?(reads_keeper = Fun.const true) fixture state =
  match
    Own.read ~reads_keeper ~base_path:fixture.root ~keepers_dir:fixture.place.memory_dir ~keeper_id
      ~current:(Store.memory (store state)).facts
  with
  | Ok own -> own
  | Error detail -> fail detail
;;

let text_id claim = World.fact_id_of_claim ~scope:(World.Shared "workspace") ~claim

let lane : Masc.Librarian_memory_lane.question_side =
  { prompt = "fixture"
  ; answer_schemas = { range = `Null; item_alone = `Null; room = `Null }
  ; max_output_tokens = 1024
  }
;;

let room state promoted =
  let store = store state in
  Question.make_room ~lane ~from:(Store.tail store) ~memory:(Store.memory store) ~promoted
    ~trace:"trace-1" ()
;;

let shared_json (room : Question.room) =
  let label = "shared: " in
  let line = List.find (String.starts_with ~prefix:label) (String.split_on_char '\n' room.text) in
  String.sub line (String.length label) (String.length line - String.length label)
  |> Yojson.Safe.from_string
;;

let op ?(replaces = []) ?(scope = "workspace") claim : Masc.Librarian_answer.op =
  Promote_to_world
    { refs = [ "m1" ]; replaces; scope; claim; category = Types.Lesson; facets = [] }
;;

let plan state (room : Question.room) ops =
  Plan.of_answer ~keeper:keeper_id
    ~shown:(Room { memory = room.question.memory; shared = room.question.shared })
    ~facts:(Store.memory (store state)).facts ~removed_since:[] ~at:400.0 ~trace_id:"trace-1"
    { question = room.question.id; ops; working_state = Keep }
;;

let first = "body is refused by the comment tool"
let corrected = "the comment tool takes content and refuses body"
let shared_first = "Send comments without body"
let shared_corrected = "Send the comment text in content. body is refused"

(* The whole way round: promoted, corrected in the Keeper's own Memory, shown
   again under the corrected memory, and replaced. *)
let a_corrected_memory_replaces_its_promotion () =
  with_fixture
  @@ fun fixture ->
  let state = write fixture.place (booted fixture.place) ~at:201.0 (remember first) in
  promote fixture ~now:202.0 (promotion ~from:[ first ] shared_first);
  let state = write fixture.place state ~at:203.0 (supersede first corrected) in
  let earlier = text_id shared_first in
  let shown = own fixture state in
  check (list (list string)) "the promotion now rests on the corrected memory" [ [ id_of corrected ] ]
    (List.map (fun (own : Own.t) -> own.from) shown);
  let room = room state (Some shown) in
  check bool "the model reads its claim, the memory it rests on and a name to replace it by" true
    (Yojson.Safe.equal
       (`List
           [ `Assoc
               [ "name", `String "w1"
               ; "scope", `String "workspace"
               ; "claim", `String shared_first
               ; "from", `List [ `String "m1" ]
               ]
           ])
       (shared_json room));
  let replacement =
    match (plan state room [ op ~replaces:[ "w1" ] shared_corrected ]).effects.promotions with
    | [ promotion ] -> promotion
    | promotions -> failf "expected one promotion, got %d" (List.length promotions)
  in
  let from_journal =
    match Lifecycle.world_promotion_of_json (Lifecycle.world_promotion_to_json replacement) with
    | Ok promotion -> promotion
    | Error error -> fail (Types.wire_error_to_string error)
  in
  check (list string) "the journal keeps what it replaces" [ earlier ] from_journal.replaces;
  promote fixture ~now:401.0 from_journal;
  check (list string) "one shared memory says it" [ shared_corrected ] (active fixture);
  let ended, edges = stored fixture earlier in
  check string "the earlier one is superseded" "superseded" (World.lifecycle_to_string ended.lifecycle);
  check (list (pair string string)) "and leads to the one that took its place"
    [ text_id shared_corrected, earlier ]
    (List.map (fun (edge : World.world_edge) -> edge.from_fact_id, edge.to_fact_id) edges);
  let revision () = (fst (stored fixture (text_id shared_corrected))).revision in
  let before = revision () in
  promote fixture ~now:402.0 from_journal;
  check (list string) "delivering it again adds nothing" [ shared_corrected ] (active fixture);
  check int "and rewrites nothing" before (revision ())
;;

let another_keepers_support_is_not_ended () =
  with_fixture
  @@ fun fixture ->
  let state = write fixture.place (booted fixture.place) ~at:201.0 (remember first) in
  promote fixture ~now:202.0 (promotion ~from:[ first ] shared_first);
  (* The question was made while the fact was this Keeper's alone. *)
  let asked = room state (Some (own fixture state)) in
  promote fixture ~by:"keeper-b" ~now:203.0 (promotion ~from:[ "seen by b" ] shared_first);
  List.iter (promote fixture ~now:401.0)
    (plan state asked [ op ~replaces:[ "w1" ] shared_corrected ]).effects.promotions;
  check (list string) "the fact two Keepers hold stays, and nothing takes its place" [ shared_first ]
    (active fixture);
  let next = room state (Some (own fixture state)) in
  check (list string) "the next question gives it no name" [] (List.map fst next.question.shared);
  check bool "but still shows it, so it is not promoted again" true
    (Yojson.Safe.equal
       (`List
           [ `Assoc
               [ "name", `Null
               ; "scope", `String "workspace"
               ; "claim", `String shared_first
               ; "from", `List [ `String "m1" ]
               ]
           ])
       (shared_json next))
;;

(* Every Keeper's promotion of a ledger claim joins one fact. Ending it would
   leave the next Keeper's promotion of that claim nowhere to join. *)
let a_ledger_claims_fact_is_the_ledgers () =
  let scope = World.Shared "workspace" in
  let fact fact_id : World.world_fact =
    { fact_id
    ; claim = shared_first
    ; category = Types.Lesson
    ; facets = []
    ; scope
    ; provenance = Proposed_by { keeper_id; source_fact_ids = [ id_of first ]; board_threads = [] }
    ; lifecycle = Working
    ; revision = 1
    ; created_seq = 1
    ; updated_seq = 1
    }
  in
  let replaceable fact_id =
    Own.select ~keeper_id ~held:Option.some ~settled_in:(Fun.const None) [ fact fact_id ]
    |> List.map (fun (own : Own.t) -> own.standing = Own.Replaceable)
  in
  check (list bool) "a fact known by its text" [ true ] (replaceable (text_id shared_first));
  check (list bool) "the fact of a ledger claim" [ false ]
    (replaceable (World.fact_id_of_shared_claim ~scope ~claim_id:"claim-1"))
;;

let a_name_is_replaced_once_and_only_if_shown () =
  with_fixture
  @@ fun fixture ->
  let state = write fixture.place (booted fixture.place) ~at:201.0 (remember first) in
  promote fixture ~now:202.0 (promotion ~from:[ first ] shared_first);
  let room = room state (Some (own fixture state)) in
  let plan =
    plan state room
      [ op ~replaces:[ "w9" ] "names nothing shown"
      ; op ~replaces:[ "w1" ] shared_corrected
      ; op ~replaces:[ "w1" ] "names it a second time"
      ; op "replaces nothing"
      ]
  in
  check (list string) "the others still go" [ shared_corrected; "replaces nothing" ]
    (List.map (fun (p : Lifecycle.world_promotion) -> p.claim) plan.effects.promotions);
  check (list (pair int string)) "each refused alone, with its reason"
    [ 0, Effects.why_not_kind Unknown_ref; 2, Effects.why_not_kind Ref_used_twice ]
    (List.map (fun (number, why, _) -> number, Effects.why_not_kind why) plan.effects.not_applied)
;;

(* Everybody reads what was shared with the workspace. A correction only this
   Keeper reads would end it for the others and give them nothing. *)
let a_replacement_keeps_the_scope () =
  with_fixture
  @@ fun fixture ->
  let state = write fixture.place (booted fixture.place) ~at:201.0 (remember first) in
  promote fixture ~now:202.0 (promotion ~from:[ first ] shared_first);
  let narrower = "keeper:" ^ keeper_id in
  let room = room state (Some (own fixture state)) in
  let plan = plan state room [ op ~replaces:[ "w1" ] ~scope:narrower shared_corrected ] in
  check int "the answer promotes nothing" 0 (List.length plan.effects.promotions);
  check int "and the journal says one op was left out" 1 (List.length plan.effects.not_applied);
  promote fixture ~now:401.0
    (promotion ~replaces:[ text_id shared_first ] ~scope:narrower ~from:[ first ] shared_corrected);
  check (list string) "nor does the write end it" [ shared_first ] (active fixture)
;;

(* A joined fact shows the last proposer's wording. *)
let wording_of_a_keeper_it_may_not_read_is_left_out () =
  with_fixture
  @@ fun fixture ->
  let state = write fixture.place (booted fixture.place) ~at:201.0 (remember first) in
  promote fixture ~now:202.0 (promotion ~from:[ first ] shared_first);
  promote fixture ~now:203.0 (promotion ~from:[ first ] "Mine alone");
  promote fixture ~by:"keeper-b" ~now:204.0 (promotion ~from:[ "seen by b" ] shared_first);
  let claims reads_keeper =
    own ~reads_keeper fixture state
    |> List.map (fun (own : Own.t) -> own.claim)
    |> List.sort String.compare
  in
  check (list string) "a reader of both sees both" [ "Mine alone"; shared_first ]
    (claims (Fun.const true));
  check (list string) "a reader of itself alone sees its own" [ "Mine alone" ]
    (claims (String.equal keeper_id))
;;

let settle ?(reads_keeper = Fun.const true) fixture ~now ids =
  world
    (Settlement.settle ~reads_keeper ~base_path:fixture.root ~now ~actor:"wiki:keeper-c"
       ~page:"comment-tool" ~revision:2 ids)
;;

let outcome =
  testable
    (fun ppf (outcome : Settlement.outcome) ->
       Format.pp_print_string ppf
         (match outcome with
          | Settled -> "settled"
          | Already_ended -> "already ended"
          | Not_found -> "not found"))
    ( = )
;;

let a_page_takes_a_memory_over () =
  with_fixture
  @@ fun fixture ->
  let state = write fixture.place (booted fixture.place) ~at:201.0 (remember first) in
  promote fixture ~now:202.0 (promotion ~from:[ first ] shared_first);
  promote fixture ~now:203.0 (promotion ~from:[ first ] "An unrelated one");
  let id = text_id shared_first in
  check (list (pair string outcome)) "an id nobody has does not hold the other back"
    [ "wf-unknown", Settlement.Not_found; id, Settled ]
    (settle fixture ~now:301.0 [ "wf-unknown"; id ]);
  check (list string) "readers no longer get it" [ "An unrelated one" ] (active fixture);
  check (list (pair string outcome)) "sending it again is no failure" [ id, Settlement.Already_ended ]
    (settle fixture ~now:302.0 [ id ]);
  promote fixture ~by:"keeper-b" ~now:303.0 (promotion ~from:[ "seen by b" ] shared_first);
  check (list string) "the same text does not come back from another Keeper" [ "An unrelated one" ]
    (active fixture);
  let next = room state (Some (own fixture state)) in
  check (list string) "only the one still shared can be replaced" [ "w1" ]
    (List.map fst next.question.shared);
  check bool "the Librarian reads which page holds the other" true
    (Yojson.Safe.equal
       (`List
           [ `Assoc
               [ "name", `Null
               ; "scope", `String "workspace"
               ; "claim", `String shared_first
               ; "from", `List [ `String "m1" ]
               ; "settled_in", `String "comment-tool"
               ]
           ; `Assoc
               [ "name", `String "w1"
               ; "scope", `String "workspace"
               ; "claim", `String "An unrelated one"
               ; "from", `List [ `String "m1" ]
               ]
           ])
       (shared_json next))
;;

(* After a correction another Keeper can propose the first text again, and that
   proposal has an id of its own. A page that takes it over holds the text for
   every Keeper after it. *)
let a_text_proposed_again_and_settled_does_not_come_back () =
  with_fixture
  @@ fun fixture ->
  promote fixture ~now:202.0 (promotion ~from:[ first ] shared_first);
  promote fixture ~now:203.0
    (promotion ~replaces:[ text_id shared_first ] ~from:[ first ] shared_corrected);
  promote fixture ~by:"keeper-b" ~now:204.0 (promotion ~from:[ "seen by b" ] shared_first);
  let again =
    World.fact_id_of_reproposal ~scope:(World.Shared "workspace") ~claim:shared_first
      { keeper_id = "keeper-b"; source_fact_ids = [ id_of "seen by b" ]; board_threads = [] }
  in
  check (list (pair string outcome)) "the second proposal is settled" [ again, Settlement.Settled ]
    (settle fixture ~now:301.0 [ again ]);
  promote fixture ~by:"keeper-c" ~now:302.0 (promotion ~from:[ "seen by c" ] shared_first);
  check (list string) "only the correction is shared" [ shared_corrected ] (active fixture)
;;

let a_memory_the_writer_may_not_read_stays () =
  with_fixture
  @@ fun fixture ->
  promote fixture ~by:"keeper-b" ~now:202.0 (promotion ~from:[ "seen by b" ] shared_first);
  check (list (pair string outcome)) "it answers like an id nobody has"
    [ text_id shared_first, Settlement.Not_found ]
    (settle fixture ~reads_keeper:(String.equal keeper_id) ~now:301.0 [ text_id shared_first ]);
  check (list string) "and is still shared" [ shared_first ] (active fixture)
;;

(* A page takes over what is shared. What a Keeper keeps to itself stays its
   own, also for a writer who may read that Keeper. *)
let a_memory_of_a_private_scope_stays () =
  with_fixture
  @@ fun fixture ->
  promote fixture ~now:202.0
    (promotion ~scope:("keeper:" ^ keeper_id) ~from:[ first ] shared_first);
  let id = World.fact_id_of_claim ~scope:(World.Private keeper_id) ~claim:shared_first in
  let lifecycle () = (fst (stored fixture id)).World.lifecycle in
  let before = lifecycle () in
  check bool "it is active" true (World.is_active_lifecycle before);
  check (list (pair string outcome)) "it answers like an id nobody has"
    [ id, Settlement.Not_found ]
    (settle fixture ~now:301.0 [ id ]);
  check bool "and stays as it was" true (lifecycle () = before)
;;

(* The next Keeper whose memory the ledger puts in the same claim words it in
   its own way, so only the claim says that the page holds it already. *)
let a_settled_ledger_claim_takes_no_new_promotion () =
  with_fixture
  @@ fun fixture ->
  let pending keeper_id claim : Ledger.pending_fact =
    let id = id_of claim in
    let prefix = String.length "sha256:" in
    { fact =
        Ledger.Ordinary { keeper_id; claim_sha256 = String.sub id prefix (String.length id - prefix) }
    ; claim
    }
  in
  let mine = pending keeper_id first and theirs = pending "keeper-b" corrected in
  let ledger =
    match
      Ledger.apply Ledger.empty ~selected:[ mine; theirs ]
        [ { Ledger.fact = mine.fact; decision = Create_claim first }
        ; { Ledger.fact = theirs.fact; decision = Join_new_claim mine.fact }
        ]
    with
    | Ok ledger -> ledger
    | Error error -> fail (Ledger.apply_error_to_string error)
  in
  (match Ledger.save ~base_path:fixture.root ledger with
   | Ok () -> ()
   | Error detail -> fail detail);
  promote fixture ~now:202.0 (promotion ~from:[ first ] shared_first);
  let claim_id =
    match Ledger.claims ledger with
    | [ (claim_id, _) ] -> claim_id
    | claims -> failf "expected one ledger claim, got %d" (List.length claims)
  in
  let id = World.fact_id_of_shared_claim ~scope:(World.Shared "workspace") ~claim_id in
  check (list (pair string outcome)) "the claim's fact is settled like any other"
    [ id, Settlement.Settled ]
    (settle fixture ~now:301.0 [ id ]);
  promote fixture ~by:"keeper-b" ~now:302.0 (promotion ~from:[ corrected ] shared_corrected);
  check (list string) "the page alone says it" [] (active fixture)
;;

let unread_promotions_are_not_shown_as_none () =
  with_fixture
  @@ fun fixture ->
  let state = write fixture.place (booted fixture.place) ~at:201.0 (remember first) in
  check bool "none were made" true (Yojson.Safe.equal (`List []) (shared_json (room state (Some []))));
  let unread = room state None in
  check bool "they could not be read" true (Yojson.Safe.equal `Null (shared_json unread));
  check (list string) "and none can be replaced" [] (List.map fst unread.question.shared)
;;

let () =
  run "world_memory_own_proposals"
    [ ( "replace"
      , [ test_case "a corrected memory replaces its promotion" `Quick
            a_corrected_memory_replaces_its_promotion
        ; test_case "another Keeper's support is not ended" `Quick another_keepers_support_is_not_ended
        ; test_case "a ledger claim's fact is the ledger's" `Quick a_ledger_claims_fact_is_the_ledgers
        ; test_case "a name is replaced once and only if shown" `Quick
            a_name_is_replaced_once_and_only_if_shown
        ; test_case "a replacement keeps the scope" `Quick a_replacement_keeps_the_scope
        ; test_case "wording of a Keeper it may not read is left out" `Quick
            wording_of_a_keeper_it_may_not_read_is_left_out
        ; test_case "unread promotions are not shown as none" `Quick
            unread_promotions_are_not_shown_as_none
        ] )
    ; ( "settle in a wiki page"
      , [ test_case "a page takes a memory over" `Quick a_page_takes_a_memory_over
        ; test_case "a text proposed again and settled does not come back" `Quick
            a_text_proposed_again_and_settled_does_not_come_back
        ; test_case "a memory the writer may not read stays" `Quick
            a_memory_the_writer_may_not_read_stays
        ; test_case "a memory of a private scope stays" `Quick a_memory_of_a_private_scope_stays
        ; test_case "a settled ledger claim takes no new promotion" `Quick
            a_settled_ledger_claim_takes_no_new_promotion
        ] )
    ]
;;
