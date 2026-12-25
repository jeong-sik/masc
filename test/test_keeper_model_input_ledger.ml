(** Tests for {!Keeper_model_input_ledger} (RFC keeper-context-window-in-tokens
    §10.3).

    The ledger writes down what the provider counted for the atoms a request
    carried. These pin the arithmetic of the difference between two requests,
    what a missing usage does to it, and which changes restart the ledger
    rather than being attributed. *)

module Ledger = Masc.Keeper_model_input_ledger

open Alcotest

let prefix = "f-prefix"

(* A synthetic history names atom [i] by the message ["m<i>"] that opens it;
   [history ~atom_count] is the lookup over the first [atom_count] of them, as
   [Runtime_model_input_tail_window.atom_opening_digest] answers for a real
   history. A test that replaces or removes messages builds its own. *)
let opener i = Agent_core_sha256.digest_string (Printf.sprintf "m%d" i)

let history ~atom_count i = if i >= 0 && i < atom_count then Some (opener i) else None

let ends_in (digest_at : int -> Agent_core_sha256.t option) ~first_atom ~atom_count =
  match digest_at first_atom, digest_at (atom_count - 1) with
  | Some front_digest, Some end_digest -> Ledger.Carried_atoms { front_digest; end_digest }
  | None, (Some _ | None) | Some _, None -> Ledger.No_atom_carried
;;

let request
      ?(prefix_digest = prefix)
      ?(tail_bytes = 100)
      ?(turn_context = false)
      ?turn_boundary
      ?(finished_turn = Ledger.Carried_whole)
      ?(demote_before = 0)
      ?digest_at
      ~first_atom
      ~atom_count
      ()
  : Ledger.request
  =
  let digest_at = Option.value digest_at ~default:(history ~atom_count) in
  { prefix_digest
  ; first_atom
  ; atom_count
  ; ends = ends_in digest_at ~first_atom ~atom_count
  ; tail_bytes
  ; turn_context
  ; turn_boundary
  ; finished_turn
  ; demote_before
  ; working_state = None
  }
;;

let usage ?cache_read_input_tokens input_tokens : Ledger.usage =
  { input_tokens; cache_read_input_tokens }
;;

(* The request's own history is the one the ledger checks against, unless a
   test hands another. *)
let step ?digest_at ledger (req : Ledger.request) u =
  let digest_at = Option.value digest_at ~default:(history ~atom_count:req.atom_count) in
  Ledger.observe ~digest_at ledger req u
;;

let block_tokens (t : Ledger.t) =
  List.map (fun (b : Ledger.block) -> b.block_first_atom, b.block_end_atom, b.tokens) t.blocks
;;

let blocks_testable = list (triple int int (option int))

let digest =
  testable
    (fun ppf digest -> Format.pp_print_string ppf (Agent_core_sha256.to_hex digest))
    Agent_core_sha256.equal
;;

let block_digests (t : Ledger.t) =
  List.map (fun (b : Ledger.block) -> b.block_first_digest) t.blocks
;;

let test_first_request_starts_with_one_unmeasured_block () =
  let o = step None (request ~first_atom:0 ~atom_count:10 ()) (Some (usage 1_000)) in
  check string "event" "started" (Ledger.event_to_string o.event);
  check (option int) "total is the usage" (Some 1_000) o.ledger.total_tokens;
  check blocks_testable "one block of unknown size" [ 0, 10, None ] (block_tokens o.ledger);
  check int "every carried atom is unmeasured" 10 (Ledger.unmeasured_atoms o.ledger);
  check int "nothing known" 0 (Ledger.known_tokens o.ledger)
;;

let test_appended_atoms_are_measured_by_the_difference () =
  let o1 = step None (request ~first_atom:0 ~atom_count:10 ()) (Some (usage 1_000)) in
  let o2 =
    step (Some o1.ledger) (request ~first_atom:0 ~atom_count:12 ()) (Some (usage 1_300))
  in
  check string "event" "appended_measured" (Ledger.event_to_string o2.event);
  check (option int) "delta" (Some 300) o2.delta_tokens;
  check blocks_testable "the new block carries the delta"
    [ 0, 10, None; 10, 12, Some 300 ]
    (block_tokens o2.ledger);
  check int "known tokens" 300 (Ledger.known_tokens o2.ledger);
  check (option int) "total moves to the new usage" (Some 1_300) o2.ledger.total_tokens;
  check (option int) "measured up to the new end" (Some 12) o2.ledger.measured_end_atom
;;

(* A turn's first request carries the turn context, whose tokens belong to
   no atom. Its count moves nothing: the atoms it carried wait for the first
   post-tool round, which measures them against the last sample. *)
let test_turn_context_request_is_not_a_sample () =
  let o1 = step None (request ~first_atom:0 ~atom_count:10 ()) (Some (usage 1_000)) in
  let o2 =
    step
      (Some o1.ledger)
      (request ~first_atom:0 ~atom_count:12 ~tail_bytes:250_000 ~turn_context:true ())
      (Some (usage 80_000))
  in
  check string "event" "appended_unmeasured" (Ledger.event_to_string o2.event);
  check (option int) "no delta from a turn-context count" None o2.delta_tokens;
  check (option int) "total stays the last sample" (Some 1_000) o2.ledger.total_tokens;
  check (option int) "measured end unchanged" (Some 10) o2.ledger.measured_end_atom;
  check int "the tail change is still reported" 249_900 o2.tail_delta_bytes;
  let o3 =
    step (Some o2.ledger) (request ~first_atom:0 ~atom_count:14 ()) (Some (usage 1_600))
  in
  check (option int) "the next sample measures across it" (Some 600) o3.delta_tokens;
  check blocks_testable "the atoms of both requests form one block"
    [ 0, 10, None; 10, 14, Some 600 ]
    (block_tokens o3.ledger)
;;

(* A ledger that starts on a turn's first request has no total until a
   sample arrives. *)
let test_turn_context_request_starts_without_a_total () =
  let o1 =
    step
      None
      (request ~first_atom:0 ~atom_count:10 ~turn_context:true ())
      (Some (usage 80_000))
  in
  check string "event" "started" (Ledger.event_to_string o1.event);
  check (option int) "no total" None o1.ledger.total_tokens;
  check (option int) "no measured end" None o1.ledger.measured_end_atom;
  let o2 =
    step (Some o1.ledger) (request ~first_atom:0 ~atom_count:12 ()) (Some (usage 1_300))
  in
  check (option int) "no delta against no total" None o2.delta_tokens;
  check (option int) "the sample becomes the total" (Some 1_300) o2.ledger.total_tokens;
  check (option int) "measured up to the sample" (Some 12) o2.ledger.measured_end_atom
;;

(* A turn boundary moves the demotion boundary: the previous turn's tool
   results go out as markers from then on. The reformed block and the atoms
   appended since become one block weighing its old count plus the difference,
   which is what they weigh now, even when the difference is negative. *)
let test_moved_demotion_boundary_merges_the_reformed_blocks () =
  let o1 =
    step None (request ~first_atom:0 ~atom_count:10 ~demote_before:10 ()) (Some (usage 1_000))
  in
  let o2 =
    step
      (Some o1.ledger)
      (request ~first_atom:0 ~atom_count:14 ~demote_before:10 ())
      (Some (usage 1_400))
  in
  check blocks_testable "measured under one boundary"
    [ 0, 10, None; 10, 14, Some 400 ]
    (block_tokens o2.ledger);
  let o3 =
    step
      (Some o2.ledger)
      (request ~first_atom:0 ~atom_count:16 ~demote_before:14 ())
      (Some (usage 1_450))
  in
  check string "event" "appended_measured" (Ledger.event_to_string o3.event);
  check (option int) "delta" (Some 50) o3.delta_tokens;
  check blocks_testable "the reformed block and the new atoms: 400 + 50"
    [ 0, 10, None; 10, 16, Some 450 ]
    (block_tokens o3.ledger);
  check (list digest) "the merged block is named by its first atom, not the appended one"
    [ opener 0; opener 10 ]
    (block_digests o3.ledger);
  let shrank =
    step
      (Some o2.ledger)
      (request ~first_atom:0 ~atom_count:16 ~demote_before:14 ())
      (Some (usage 1_350))
  in
  check (option int) "the demotion saved more than was appended" (Some (-50)) shrank.delta_tokens;
  check blocks_testable "still written: 400 - 50"
    [ 0, 10, None; 10, 16, Some 350 ]
    (block_tokens shrank.ledger)
;;

let test_moved_demotion_boundary_over_an_unmeasured_block_leaves_it_unknown () =
  let o1 =
    step None (request ~first_atom:0 ~atom_count:10 ~demote_before:0 ()) (Some (usage 1_000))
  in
  let o2 =
    step
      (Some o1.ledger)
      (request ~first_atom:0 ~atom_count:12 ~demote_before:10 ())
      (Some (usage 1_100))
  in
  check string "event" "appended_unmeasured" (Ledger.event_to_string o2.event);
  check blocks_testable "the cold block and the new atoms merge unmeasured"
    [ 0, 12, None ]
    (block_tokens o2.ledger);
  check (option int) "the total is the new sample" (Some 1_100) o2.ledger.total_tokens
;;

let test_usage_gap_measures_the_stretch_as_one_block () =
  let o1 = step None (request ~first_atom:0 ~atom_count:10 ()) (Some (usage 1_000)) in
  let o2 = step (Some o1.ledger) (request ~first_atom:0 ~atom_count:12 ()) None in
  check string "event" "appended_unmeasured" (Ledger.event_to_string o2.event);
  check (option int) "no delta without usage" None o2.delta_tokens;
  check (option int) "total still the last measured" (Some 1_000) o2.ledger.total_tokens;
  check (option int) "measured end unchanged" (Some 10) o2.ledger.measured_end_atom;
  let o3 =
    step (Some o2.ledger) (request ~first_atom:0 ~atom_count:14 ()) (Some (usage 1_500))
  in
  check (option int) "delta spans both requests" (Some 500) o3.delta_tokens;
  check blocks_testable "the two unmeasured blocks merge into one"
    [ 0, 10, None; 10, 14, Some 500 ]
    (block_tokens o3.ledger);
  check (list digest) "the merged block is named by its first atom, not the later one"
    [ opener 0; opener 10 ]
    (block_digests o3.ledger)
;;

let test_repeated_range_adds_no_block () =
  let o1 = step None (request ~first_atom:0 ~atom_count:10 ()) (Some (usage 1_000)) in
  let o2 =
    step (Some o1.ledger) (request ~first_atom:0 ~atom_count:10 ()) (Some (usage 1_010))
  in
  check string "event" "repeated" (Ledger.event_to_string o2.event);
  check (option int) "the difference is reported" (Some 10) o2.delta_tokens;
  check blocks_testable "no block added" [ 0, 10, None ] (block_tokens o2.ledger);
  check (option int) "total follows the usage" (Some 1_010) o2.ledger.total_tokens
;;

(* The cold-start block leaves whole. What stayed keeps its counts; the total
   is unknown until the provider counts the new request. *)
let test_front_move_over_the_unmeasured_block_keeps_the_rest () =
  let o1 = step None (request ~first_atom:0 ~atom_count:10 ()) (Some (usage 1_000)) in
  let o2 =
    step (Some o1.ledger) (request ~first_atom:0 ~atom_count:12 ()) (Some (usage 1_300))
  in
  let o3 =
    step (Some o2.ledger) (request ~first_atom:0 ~atom_count:14 ()) (Some (usage 1_500))
  in
  let o4 = step (Some o3.ledger) (request ~first_atom:10 ~atom_count:16 ()) None in
  check string "event" "front_moved_unmeasured" (Ledger.event_to_string o4.event);
  check blocks_testable "measured blocks survive, the new one is unmeasured"
    [ 10, 12, Some 300; 12, 14, Some 200; 14, 16, None ]
    (block_tokens o4.ledger);
  check (option int) "total unknown after an unmeasured eviction" None o4.ledger.total_tokens;
  let o5 =
    step (Some o4.ledger) (request ~first_atom:10 ~atom_count:18 ()) (Some (usage 900))
  in
  check (option int) "no delta against an unknown total" None o5.delta_tokens;
  check (option int) "the usage becomes the total" (Some 900) o5.ledger.total_tokens;
  check (option int) "measured up to this request" (Some 18) o5.ledger.measured_end_atom;
  let o6 =
    step (Some o5.ledger) (request ~first_atom:10 ~atom_count:20 ()) (Some (usage 1_050))
  in
  check (option int) "measurement resumes" (Some 150) o6.delta_tokens
;;

let test_front_move_over_measured_blocks_subtracts_them () =
  let o1 = step None (request ~first_atom:0 ~atom_count:10 ()) (Some (usage 1_000)) in
  let o2 =
    step (Some o1.ledger) (request ~first_atom:0 ~atom_count:12 ()) (Some (usage 1_300))
  in
  let o3 =
    step (Some o2.ledger) (request ~first_atom:0 ~atom_count:14 ()) (Some (usage 1_500))
  in
  (* Evict the cold-start block first (unknown), then measure two blocks on a
     known total, then evict one of those. *)
  let o4 =
    step (Some o3.ledger) (request ~first_atom:10 ~atom_count:14 ()) (Some (usage 700))
  in
  let o5 =
    step (Some o4.ledger) (request ~first_atom:10 ~atom_count:16 ()) (Some (usage 900))
  in
  let o6 =
    step (Some o5.ledger) (request ~first_atom:10 ~atom_count:18 ()) (Some (usage 1_150))
  in
  check blocks_testable "two blocks measured on the known total"
    [ 10, 12, Some 300; 12, 14, Some 200; 14, 16, Some 200; 16, 18, Some 250 ]
    (block_tokens o6.ledger);
  let o7 =
    step (Some o6.ledger) (request ~first_atom:14 ~atom_count:20 ()) (Some (usage 800))
  in
  (match o7.event with
   | Ledger.Front_moved { evicted_atoms; evicted_tokens } ->
     check int "four atoms left" 4 evicted_atoms;
     check (option int) "their tokens were known" (Some 500) evicted_tokens
   | other -> failf "expected front_moved_measured, got %s" (Ledger.event_to_string other));
  check (option int) "delta corrected for the eviction: 800 - (1150 - 500)"
    (Some 150)
    o7.delta_tokens;
  check blocks_testable "kept blocks intact, new block measured"
    [ 14, 16, Some 200; 16, 18, Some 250; 18, 20, Some 150 ]
    (block_tokens o7.ledger)
;;

let test_front_inside_a_block_restarts () =
  let o1 = step None (request ~first_atom:0 ~atom_count:10 ()) (Some (usage 1_000)) in
  let o2 =
    step (Some o1.ledger) (request ~first_atom:0 ~atom_count:12 ()) (Some (usage 1_300))
  in
  let o3 =
    step (Some o2.ledger) (request ~first_atom:11 ~atom_count:13 ()) (Some (usage 400))
  in
  check string "event" "front_cut_through_block" (Ledger.event_to_string o3.event);
  check blocks_testable "restarted from the request" [ 11, 13, None ] (block_tokens o3.ledger);
  check (option int) "total is the new usage" (Some 400) o3.ledger.total_tokens
;;

let test_prefix_change_restarts () =
  let o1 = step None (request ~first_atom:0 ~atom_count:10 ()) (Some (usage 1_000)) in
  let o2 =
    step
      (Some o1.ledger)
      (request ~prefix_digest:"other" ~first_atom:0 ~atom_count:12 ())
      (Some (usage 1_400))
  in
  check string "event" "prefix_changed" (Ledger.event_to_string o2.event);
  check string "the ledger carries the new prefix" "other" o2.ledger.prefix_digest;
  check blocks_testable "restarted" [ 0, 12, None ] (block_tokens o2.ledger)
;;

let test_shrunk_history_restarts () =
  let o1 = step None (request ~first_atom:0 ~atom_count:10 ()) (Some (usage 1_000)) in
  let o2 =
    step (Some o1.ledger) (request ~first_atom:0 ~atom_count:3 ()) (Some (usage 300))
  in
  check string "event" "history_reset" (Ledger.event_to_string o2.event);
  check blocks_testable "restarted" [ 0, 3, None ] (block_tokens o2.ledger)
;;

let test_json_reports_counts_not_the_block_list () =
  let o1 = step None (request ~first_atom:0 ~atom_count:10 ()) (Some (usage 1_000)) in
  let o2 =
    step (Some o1.ledger) (request ~first_atom:0 ~atom_count:12 ()) (Some (usage 1_300))
  in
  let json = Ledger.observation_to_json o2 in
  let open Yojson.Safe.Util in
  check string "event" "appended_measured" (json |> member "event" |> to_string);
  check int "delta" 300 (json |> member "delta_tokens" |> to_int);
  let ledger = json |> member "ledger" in
  check int "blocks counted" 2 (ledger |> member "blocks" |> to_int);
  check int "measured blocks counted" 1 (ledger |> member "measured_blocks" |> to_int);
  check int "unmeasured atoms" 10 (ledger |> member "unmeasured_atoms" |> to_int);
  check int "known tokens" 300 (ledger |> member "known_tokens" |> to_int)
;;

(* Four blocks measured by actual request observations: [10,12) 300,
   [12,14) 200, [14,16) 200, [16,18) 250, total 1150 measured up to 18. *)
let four_measured_blocks () =
  let o1 = step None (request ~first_atom:0 ~atom_count:10 ()) (Some (usage 1_000)) in
  let o2 =
    step (Some o1.ledger) (request ~first_atom:0 ~atom_count:12 ()) (Some (usage 1_300))
  in
  let o3 =
    step (Some o2.ledger) (request ~first_atom:0 ~atom_count:14 ()) (Some (usage 1_500))
  in
  let o4 =
    step (Some o3.ledger) (request ~first_atom:10 ~atom_count:14 ()) (Some (usage 700))
  in
  let o5 =
    step (Some o4.ledger) (request ~first_atom:10 ~atom_count:16 ()) (Some (usage 900))
  in
  let o6 =
    step (Some o5.ledger) (request ~first_atom:10 ~atom_count:18 ()) (Some (usage 1_150))
  in
  o6.ledger
;;

(* One large tool result can push the front past everything that was
   carried. The new block then starts at the front, and the ledger keeps
   attributing on the next request instead of restarting. *)
let test_front_past_the_carried_range_starts_the_block_at_the_front () =
  let t = four_measured_blocks () in
  let o7 = step (Some t) (request ~first_atom:20 ~atom_count:24 ()) (Some (usage 700)) in
  check (option int) "delta: 700 - (1150 - 950)" (Some 500) o7.delta_tokens;
  check blocks_testable "the block covers the carried atoms only"
    [ 20, 24, Some 500 ]
    (block_tokens o7.ledger);
  check int "nothing unmeasured" 0 (Ledger.unmeasured_atoms o7.ledger);
  let o8 =
    step (Some o7.ledger) (request ~first_atom:20 ~atom_count:26 ()) (Some (usage 800))
  in
  check string "no restart on the next request" "appended_measured"
    (Ledger.event_to_string o8.event);
  check blocks_testable "measurement continues"
    [ 20, 24, Some 500; 24, 26, Some 100 ]
    (block_tokens o8.ledger)
;;

let test_known_eviction_without_usage_then_usage () =
  let t = four_measured_blocks () in
  let o7 = step (Some t) (request ~first_atom:12 ~atom_count:20 ()) None in
  (match o7.event with
   | Ledger.Front_moved { evicted_atoms; evicted_tokens } ->
     check int "two atoms left" 2 evicted_atoms;
     check (option int) "their tokens were known" (Some 300) evicted_tokens
   | other -> failf "expected front_moved_measured, got %s" (Ledger.event_to_string other));
  check (option int) "total corrected without a new usage" (Some 850) o7.ledger.total_tokens;
  check (option int) "measured end unchanged" (Some 18) o7.ledger.measured_end_atom;
  let o8 =
    step (Some o7.ledger) (request ~first_atom:12 ~atom_count:22 ()) (Some (usage 1_000))
  in
  check (option int) "delta against the corrected total" (Some 150) o8.delta_tokens;
  check blocks_testable "the usage-less stretch and the new atoms measure as one block"
    [ 12, 14, Some 200; 14, 16, Some 200; 16, 18, Some 250; 18, 22, Some 150 ]
    (block_tokens o8.ledger)
;;

(* The request after a newest-atom-only one widens the front toward older
   atoms. That is a restart, named for what it is. *)
let test_front_widening_restarts () =
  let o1 = step None (request ~first_atom:9 ~atom_count:10 ()) (Some (usage 100)) in
  let o2 =
    step (Some o1.ledger) (request ~first_atom:0 ~atom_count:12 ()) (Some (usage 1_300))
  in
  check string "event" "front_widened" (Ledger.event_to_string o2.event);
  check blocks_testable "restarted" [ 0, 12, None ] (block_tokens o2.ledger);
  check (option int) "total is the new usage" (Some 1_300) o2.ledger.total_tokens
;;

let test_repeated_range_without_usage_changes_nothing () =
  let o1 = step None (request ~first_atom:0 ~atom_count:10 ()) (Some (usage 1_000)) in
  let o2 = step (Some o1.ledger) (request ~first_atom:0 ~atom_count:10 ()) None in
  check string "event" "repeated" (Ledger.event_to_string o2.event);
  check (option int) "total kept" (Some 1_000) o2.ledger.total_tokens;
  check (option int) "measured end kept" (Some 10) o2.ledger.measured_end_atom;
  check blocks_testable "blocks kept" [ 0, 10, None ] (block_tokens o2.ledger)
;;

(* A difference that comes out negative under an unchanged demotion boundary
   is reported; no block is written. *)
let test_negative_difference_is_reported_not_written () =
  let o1 = step None (request ~first_atom:0 ~atom_count:10 ()) (Some (usage 1_000)) in
  let o2 =
    step (Some o1.ledger) (request ~first_atom:0 ~atom_count:12 ()) (Some (usage 900))
  in
  check string "event" "appended_unmeasured" (Ledger.event_to_string o2.event);
  check (option int) "delta reported" (Some (-100)) o2.delta_tokens;
  check blocks_testable "the new block stays unmeasured"
    [ 0, 10, None; 10, 12, None ]
    (block_tokens o2.ledger);
  check (option int) "total follows the usage" (Some 900) o2.ledger.total_tokens
;;

let test_zero_input_tokens_is_not_a_usage () =
  check (option int) "zero is nothing" None
    (Option.map
       (fun (u : Ledger.usage) -> u.input_tokens)
       (Ledger.usage_of_counts ~input_tokens:0 ~cache_read_input_tokens:None));
  check (option int) "positive is a usage" (Some 5)
    (Option.map
       (fun (u : Ledger.usage) -> u.input_tokens)
       (Ledger.usage_of_counts ~input_tokens:5 ~cache_read_input_tokens:None))
;;

let test_cache_reads_keep_field_presence () =
  let request = request ~first_atom:0 ~atom_count:3 () in
  List.iter
    (fun (read, expected) ->
       let usage = Ledger.usage_of_counts ~input_tokens:150 ~cache_read_input_tokens:read in
       let observed = step None request usage in
       let open Yojson.Safe.Util in
       let json = Ledger.observation_to_json observed |> member "ledger" in
       check int "the full input is still measured" 150 (json |> member "total_tokens" |> to_int);
       check bool "the ledger distinguishes unreported, zero and positive reads" true
         (List.assoc_opt "cache_read_input_tokens" (to_assoc json) = Some expected))
    [ None, `Null; Some 0, `Int 0; Some 120, `Int 120 ]
;;

let test_cache_read_follows_latest_request () =
  let observe previous ~turn_context u expected =
    let observed = step previous (request ~turn_context ~first_atom:0 ~atom_count:3 ()) u in
    let json = Ledger.observation_to_json observed |> Yojson.Safe.Util.member "ledger" in
    check bool "cache read belongs to the displayed input" true
      (Yojson.Safe.Util.(member "last_input_tokens" json, member "cache_read_input_tokens" json)
       = expected);
    observed.ledger
  in
  let counted read n = Some (usage ~cache_read_input_tokens:read n) in
  let first = observe None ~turn_context:true (counted 80 100) (`Int 100, `Int 80) in
  check (option int) "opening count is not a growth sample" None first.total_tokens;
  let sample = observe (Some first) ~turn_context:false (counted 120 150) (`Int 150, `Int 120) in
  let next = observe (Some sample) ~turn_context:true (Some (usage 100)) (`Int 100, `Null) in
  let cold = observe (Some next) ~turn_context:true (counted 0 110) (`Int 110, `Int 0) in
  let gap = observe (Some cold) ~turn_context:false None (`Null, `Null) in
  check (option int) "last comparable sample survives the missing usage" (Some 150) gap.total_tokens
;;

let test_prefix_digest_is_stable_and_separates_prompts () =
  let a = Ledger.prefix_digest ~system_prompt:"one" ~tools:[] in
  let a' = Ledger.prefix_digest ~system_prompt:"one" ~tools:[] in
  let b = Ledger.prefix_digest ~system_prompt:"two" ~tools:[] in
  check string "same input, same digest" a a';
  check bool "different prompt, different digest" true (a <> b);
  check int "sha256 hex" 64 (String.length a)
;;

module Window = Runtime_model_input_tail_window
module Types = Agent_core.Types

let said role text : Types.message =
  { origin = Llm_provider.Types.Conversation
  ; role
  ; content = [ Types.Text text ]
  ; name = None
  ; tool_call_id = None
  ; metadata = []
  }
;;

let tool_result id : Types.message =
  { (said Types.Tool ("result " ^ id)) with tool_call_id = Some id }
;;

(* Exchanges [from] to [from + n - 1]: each message opens its own atom. *)
let exchanges ~from n =
  List.concat_map
    (fun i -> [ said Types.User (Printf.sprintf "ask %d" i); said Types.Assistant (Printf.sprintf "answer %d" i) ])
    (List.init n (fun i -> from + i))
;;

let rec drop n = function
  | _ :: rest when n > 0 -> drop (n - 1) rest
  | list -> list
;;

let on_list openings ~first_atom ?(demote_before = 0) () : Ledger.request =
  request
    ~digest_at:(Window.opening_digest openings)
    ~first_atom
    ~atom_count:(Window.openings_atom_count openings)
    ~demote_before
    ()
;;

let position = testable
    (fun format -> function
       | Window.Before_list -> Format.pp_print_string format "before"
       | Window.Position atom -> Format.fprintf format "position %d" atom
       | Window.Past_list -> Format.pp_print_string format "past")
    ( = )

(* A pinned row opens no atom and a tool result joins the atom before it, so
   message numbers and atom indexes part ways. A tail names the same
   messages by the same numbers. *)
let test_a_position_and_its_message_number_name_each_other () =
  let pinned = { (said Types.System "rules") with origin = Llm_provider.Types.System_context } in
  let whole =
    [ pinned; said Types.User "u0"; said Types.Assistant "a0"; tool_result "c0"
    ; said Types.User "u1"; said Types.Assistant "a1" ]
  in
  let openings = Window.openings whole in
  check int "four atoms" 4 (Window.openings_atom_count openings);
  check (list (option int)) "each atom by its opener, the end by the list end"
    [ Some 1; Some 2; Some 4; Some 5; Some 6; None ]
    (List.map (Window.message_of_position openings) [ 0; 1; 2; 3; 4; 5 ]);
  check (list position) "each number by the atoms opened before it"
    [ Window.Position 0; Window.Position 2; Window.Position 4; Window.Past_list ]
    (List.map (Window.position_of_message openings) [ 1; 3; 6; 7 ]);
  let tail = Window.openings_from ~first_message:4 (drop 4 whole) in
  check (list (option int)) "a tail's atoms keep their openers' numbers"
    [ Some 4; Some 5; Some 6 ]
    (List.map (Window.message_of_position tail) [ 0; 1; 2 ]);
  check (list position) "a number before the tail is not on it"
    [ Window.Before_list; Window.Position 0; Window.Position 2 ]
    (List.map (Window.position_of_message tail) [ 2; 4; 6 ]);
  let joined = Window.openings (whole @ [ tool_result "c1" ]) in
  check position "the old end still counts the same atoms after a joiner" (Window.Position 4)
    (Window.position_of_message joined 6)
;;

(* RFC keeper-checkpoint-cost-follows-what-a-turn-touches §4 S3c2a: the
   table names a ledger's positions by message number, so a ledger observed
   on the whole history is the same ledger on a tail that keeps its front,
   counted from the tail's first atom, and the next request on that tail
   continues it. *)
let test_a_ledger_stored_on_the_whole_history_reads_on_a_tail () =
  Ledger.Table.For_testing.reset ();
  let keeper_name = "tail" and runtime_id = "r" and session_id = "trace-tail" in
  let whole = Window.openings (exchanges ~from:0 4) in
  let observed =
    Ledger.Table.observe ~keeper_name ~runtime_id ~session_id ~openings:whole
      ~request:(on_list whole ~first_atom:4 ~demote_before:1 ()) ~usage:(Some (usage 1_000))
  in
  check bool "the whole history reads back what was observed" true
    (Ledger.Table.lookup ~keeper_name ~runtime_id ~session_id ~openings:whole
     = Some observed.ledger);
  let tail = Window.openings_from ~first_message:2 (drop 2 (exchanges ~from:0 4)) in
  (match Ledger.Table.lookup ~keeper_name ~runtime_id ~session_id ~openings:tail with
   | None -> fail "a tail that keeps the front holds the ledger"
   | Some on_tail ->
     check int "the front counts from the tail's first atom" 2 on_tail.last.first_atom;
     check int "the end is the tail's atom count" 6 on_tail.last.atom_count;
     check int "a demotion boundary before the tail is its first position" 0
       on_tail.last.demote_before;
     check bool "the tail opens the front and the newest atom with the recorded messages" true
       (Ledger.holds ~digest_at:(Window.opening_digest tail) on_tail));
  let longer = Window.openings_from ~first_message:2 (drop 2 (exchanges ~from:0 5)) in
  let next =
    Ledger.Table.observe ~keeper_name ~runtime_id ~session_id ~openings:longer
      ~request:(on_list longer ~first_atom:2 ()) ~usage:(Some (usage 1_200))
  in
  check string "the next request on a longer tail appends" "appended_measured"
    (Ledger.event_to_string next.event);
  check (option int) "and is measured by the difference" (Some 200) next.delta_tokens;
  Ledger.Table.For_testing.reset ()
;;

(* A request's list ends with the turn's pinned carriers, and the next list
   does not hold them: the next round adds the response and its tool results
   where they stood, the next turn adds its own atoms there. The stored end
   counts the atoms up to the newest opener, so every later list reads the
   same atom count from it. A pinned row heads the history, so a message
   number is never the atom index it names. *)
let test_the_end_of_a_request_does_not_count_its_carriers () =
  Ledger.Table.For_testing.reset ();
  let keeper_name = "carriers" and runtime_id = "r" and session_id = "trace-carriers" in
  let pinned origin role text = { (said role text) with origin } in
  let carriers =
    [ pinned Llm_provider.Types.Outside_context Types.User "wake"
    ; pinned Llm_provider.Types.System_context Types.System "turn"
    ]
  in
  let history =
    pinned Llm_provider.Types.System_context Types.System "rules" :: exchanges ~from:0 2
  in
  let observe messages ~demote_before tokens =
    let openings = Window.openings messages in
    Ledger.Table.observe ~keeper_name ~runtime_id ~session_id ~openings
      ~request:(on_list openings ~first_atom:1 ~demote_before ()) ~usage:(Some (usage tokens))
  in
  let (_ : Ledger.observation) = observe (history @ carriers) ~demote_before:0 1_000 in
  let round = history @ [ said Types.Assistant "calls"; tool_result "c" ] in
  let next_round = observe round ~demote_before:0 1_100 in
  check string "the next round appends" "appended_measured"
    (Ledger.event_to_string next_round.event);
  check (option int) "by the difference" (Some 100) next_round.delta_tokens;
  let turn = round @ [ said Types.Assistant "done"; said Types.User "next" ] in
  let (_ : Ledger.observation) = observe (turn @ carriers) ~demote_before:0 1_300 in
  let next_turn = Window.openings (turn @ [ said Types.Assistant "reply"; said Types.User "again" ] @ carriers) in
  check bool "the next turn holds the ledger" true
    (match Ledger.Table.lookup_in_history ~keeper_name ~runtime_id ~session_id ~openings:next_turn with
     | Ledger.Table.Holds _ -> true
     | Ledger.Table.Dropped_stale | Ledger.Table.Absent -> false);
  (* A refused request's atom count can stand past the list a later request
     of the attempt composed from: the boundary is kept as the list's end. *)
  let openings = Window.openings (history @ carriers) in
  let atom_count = Window.openings_atom_count openings in
  ignore
    (Ledger.Table.observe ~keeper_name ~runtime_id ~session_id:"trace-refused" ~openings
       ~request:(on_list openings ~first_atom:1 ~demote_before:(atom_count + 3) ())
       ~usage:(Some (usage 1_000)));
  check (option int) "a demotion boundary past the list is kept as its end" (Some atom_count)
    (Option.map
       (fun (t : Ledger.t) -> t.last.demote_before)
       (Ledger.Table.lookup ~keeper_name ~runtime_id ~session_id:"trace-refused" ~openings));
  Ledger.Table.For_testing.reset ()
;;

(* A tail that starts past the front does not hold the messages the ledger
   was counted on: the table gives no ledger on it, and the read that composes
   a request drops the entry, as for a history that no longer opens its
   front with the recorded message. *)
let test_a_tail_past_the_front_drops_the_ledger () =
  Ledger.Table.For_testing.reset ();
  let keeper_name = "tail" and runtime_id = "r" and session_id = "trace-past" in
  let messages = exchanges ~from:0 4 in
  let whole = Window.openings messages in
  ignore
    (Ledger.Table.observe ~keeper_name ~runtime_id ~session_id ~openings:whole
       ~request:(on_list whole ~first_atom:4 ()) ~usage:(Some (usage 1_000)));
  let past = Window.openings_from ~first_message:6 (drop 6 messages) in
  check bool "no ledger on a tail past its front" true
    (Option.is_none (Ledger.Table.lookup ~keeper_name ~runtime_id ~session_id ~openings:past));
  check bool "a read that only looks removes nothing" true
    (Option.is_some (Ledger.Table.lookup ~keeper_name ~runtime_id ~session_id ~openings:whole));
  check bool "the composing read drops it" true
    (match Ledger.Table.lookup_in_history ~keeper_name ~runtime_id ~session_id ~openings:past with
     | Ledger.Table.Dropped_stale -> true
     | Ledger.Table.Holds _ | Ledger.Table.Absent -> false);
  check bool "and it is gone for every list" true
    (Option.is_none (Ledger.Table.lookup ~keeper_name ~runtime_id ~session_id ~openings:whole));
  Ledger.Table.For_testing.reset ()
;;

(* The same number of atoms is not the same history. An attempt that was never
   saved appended atom 9; the next turn appended its own new input at the same
   index. The count matches, the message at the last index does not, and the
   ledger does not attribute the next usage to atoms it never counted. *)
let test_same_count_with_another_last_message_restarts () =
  let o1 = step None (request ~first_atom:0 ~atom_count:10 ()) (Some (usage 1_000)) in
  let replaced i =
    if i = 9
    then Some (Agent_core_sha256.digest_string "another input")
    else history ~atom_count:10 i
  in
  let o2 =
    step
      ~digest_at:replaced
      (Some o1.ledger)
      (request ~digest_at:replaced ~first_atom:0 ~atom_count:10 ())
      (Some (usage 1_050))
  in
  check string "event" "history_reset" (Ledger.event_to_string o2.event);
  check (option int) "no difference taken" None o2.delta_tokens;
  check blocks_testable "restarted from the request" [ 0, 10, None ] (block_tokens o2.ledger)
;;

(* Only the front's message changed: the history has the same atoms, and the
   newest one still opens with the message the ledger recorded. The front
   check alone has to restart it. *)
let test_another_message_at_the_front_restarts () =
  let o1 = step None (request ~first_atom:4 ~atom_count:10 ()) (Some (usage 1_000)) in
  let replaced i =
    if i = 4
    then Some (Agent_core_sha256.digest_string "another message")
    else history ~atom_count:10 i
  in
  check (option digest) "the newest atom opens as recorded" (Some (opener 9)) (replaced 9);
  let o2 =
    step
      ~digest_at:replaced
      (Some o1.ledger)
      (request ~digest_at:replaced ~first_atom:4 ~atom_count:10 ())
      (Some (usage 1_000))
  in
  check string "event" "history_reset" (Ledger.event_to_string o2.event)
;;

(* A request that carried no atom names no position: it starts no block, the
   next request is not checked against it, and it has no front to move. *)
let test_a_request_without_an_atom_names_no_position () =
  let empty = request ~first_atom:0 ~atom_count:0 () in
  check bool "no position" true (empty.ends = Ledger.No_atom_carried);
  let o1 = step None empty (Some (usage 500)) in
  check blocks_testable "no block" [] (block_tokens o1.ledger);
  let o2 =
    step (Some o1.ledger) (request ~first_atom:0 ~atom_count:3 ()) (Some (usage 800))
  in
  check string "the next request appends; nothing is checked" "appended_measured"
    (Ledger.event_to_string o2.event);
  check blocks_testable "the appended atoms are one measured block" [ 0, 3, Some 300 ]
    (block_tokens o2.ledger)
;;

(* The lookup holds both recorded positions but has no atom where the appended
   block would start: it is not the history the request counted, and the
   block cannot be named. *)
let test_a_lookup_without_the_appended_atom_restarts () =
  let o1 = step None (request ~first_atom:0 ~atom_count:10 ()) (Some (usage 1_000)) in
  let gap i = if i = 10 then None else history ~atom_count:12 i in
  let o2 =
    step
      ~digest_at:gap
      (Some o1.ledger)
      (request ~first_atom:0 ~atom_count:12 ())
      (Some (usage 1_300))
  in
  check string "event" "history_reset" (Ledger.event_to_string o2.event)
;;

(* Both positions hold: the ledger keeps appending, and every block is named
   by the message that opens its first atom in the history it was carried in. *)
let test_both_positions_holding_keeps_appending () =
  let o1 = step None (request ~first_atom:0 ~atom_count:10 ()) (Some (usage 1_000)) in
  let o2 =
    step (Some o1.ledger) (request ~first_atom:0 ~atom_count:12 ()) (Some (usage 1_300))
  in
  let o3 =
    step (Some o2.ledger) (request ~first_atom:0 ~atom_count:14 ()) (Some (usage 1_500))
  in
  check string "event" "appended_measured" (Ledger.event_to_string o3.event);
  check blocks_testable "measurement continues"
    [ 0, 10, None; 10, 12, Some 300; 12, 14, Some 200 ]
    (block_tokens o3.ledger);
  check (list digest) "each block names its opening message"
    [ opener 0; opener 10; opener 12 ]
    (block_digests o3.ledger)
;;

(* A provider-observed request records its own nonzero front and opener
   digest. The next observation checks that position against its current
   message rather than reusing the previous request's older front. *)
let test_a_provider_observed_front_is_checked_at_its_own_position () =
  let t = four_measured_blocks () in
  let observed = step (Some t) (request ~first_atom:14 ~atom_count:18 ()) None in
  (match observed.ledger.last.ends with
   | Ledger.Carried_atoms { front_digest; end_digest } ->
     check digest "the observed front's digest" (opener 14) front_digest;
     check digest "the last atom's digest is the last request's" (opener 17) end_digest
   | Ledger.No_atom_carried -> fail "the ledger carried atoms");
  let replaced i =
    if i = 14
    then Some (Agent_core_sha256.digest_string "another message")
    else history ~atom_count:20 i
  in
  let o =
    step
      ~digest_at:replaced
      (Some observed.ledger)
      (request ~digest_at:replaced ~first_atom:14 ~atom_count:20 ())
      (Some (usage 800))
  in
  check string "another message at the observed front restarts" "history_reset"
    (Ledger.event_to_string o.event)
;;

(* The pair table sits behind an Eio mutex, so the table tests need a
   running scheduler. *)
(* [steps] are (turn context, first atom, atom count, input tokens) per request; a
   [None] count is a request the provider did not count. Every request does
   the same with the turn before it ([finished_turn]). *)
let observe_all ?finished_turn steps =
  List.fold_left
    (fun (_, ledger) (turn_context, first_atom, atom_count, input) ->
       let o =
         step ledger (request ~turn_context ?finished_turn ~first_atom ~atom_count ())
           (Option.map (fun n -> usage n) input)
       in
       Some o, Some o.ledger)
    (None, None) steps
  |> function
  | Some o, Some ledger -> o, ledger
  | None, (Some _ | None) | Some _, None -> Alcotest.fail "no request was observed"
;;

(* The peak when the next turn's first request carries the turn before it
   whole, and when it leaves that turn's results as markers. *)
let peak_carried_whole = Ledger.next_turn_peak ~finished_turn:Ledger.Carried_whole
let peak_left_as_markers = Ledger.next_turn_peak ~finished_turn:Ledger.Left_as_markers

let test_a_turn_grows_from_the_last_request_before_it_to_its_largest () =
  let _, ledger =
    observe_all
      [ true, 0, 10, Some 1_000; false, 0, 12, Some 1_500
      ; true, 0, 14, Some 1_600; false, 0, 16, Some 2_400; false, 0, 18, Some 2_200 ]
  in
  check (option int) "the last count plus the second turn's 2,400 - 1,500"
    (Some (2_200 + 900)) (peak_carried_whole ledger);
  let json = Ledger.to_json ledger in
  check int "the JSON says how much the turn grew" 900
    Yojson.Safe.Util.(json |> member "largest_turn_growth" |> to_int);
  check int "and where the turn in hand opened" 1_600
    Yojson.Safe.Util.(json |> member "turn_opened_at" |> to_int)
;;

(* Every request carries two more atoms than the one before it. *)
let growing counts =
  List.mapi (fun i (turn_context, input) -> turn_context, 0, 10 + (2 * i), Some input) counts
;;

(* A first request that leaves the turn before it as markers builds on that
   turn's first count: what the turn added left with its results. Read from
   the turn's last count instead, the turn after a quiet one would seem to
   grow by a whole turn of results on top of results that are about to
   leave. *)
let test_a_turn_left_as_markers_grows_from_the_first_request_before_it () =
  let _, ledger =
    observe_all ~finished_turn:Ledger.Left_as_markers
      (growing [ true, 1_000; true, 1_100; false, 61_100 ])
  in
  check (option int) "the next turn opens near 1,100 and grows the 60,100 this one did"
    (Some (1_100 + 60_100)) (peak_left_as_markers ledger);
  let _, whole = observe_all (growing [ true, 1_000; true, 1_100; false, 61_100 ]) in
  check (option int) "carried whole, it starts from the 61,100 the turn ended at"
    (Some (61_100 + 60_100)) (peak_carried_whole whole)
;;

(* A quiet turn after large ones does not hide how much a turn grows: the
   large turns' results were already markers when the quiet turn opened. *)
let test_a_quiet_turn_keeps_the_growth_of_the_turns_left_as_markers () =
  let counts =
    [ true, 1_000; false, 61_000; true, 1_100; false, 61_100; true, 1_200 ]
  in
  let _, ledger = observe_all ~finished_turn:Ledger.Left_as_markers (growing counts) in
  check (option int) "the quiet turn's 1,200 plus the 60,100 a large turn grew"
    (Some (1_200 + 60_100)) (peak_left_as_markers ledger)
;;

(* A window that opened later in a turn has no first count for that turn, so
   the turn after it has nothing to build on and adds no growth. *)
let test_a_turn_left_as_markers_needs_the_first_count_before_it () =
  let opened_late = [ false, 1_000; true, 1_100; false, 5_000 ] in
  let _, ledger = observe_all ~finished_turn:Ledger.Left_as_markers (growing opened_late) in
  check (option int) "no growth is known after one turn" None (peak_left_as_markers ledger);
  let _, ledger =
    observe_all ~finished_turn:Ledger.Left_as_markers
      (growing (opened_late @ [ true, 1_200; false, 9_200 ]))
  in
  check (option int) "the next turn builds on the 1,100 the one before it opened at"
    (Some (1_200 + 8_100)) (peak_left_as_markers ledger)
;;

let test_a_turn_that_calls_no_tool_counts_its_first_request () =
  let _, ledger =
    observe_all [ true, 0, 10, Some 1_000; false, 0, 12, Some 1_200; true, 0, 14, Some 2_000 ]
  in
  check (option int) "the turn context's request is the turn's largest"
    (Some (2_000 + 800)) (peak_carried_whole ledger);
  check (option int) "it is still not a sample" (Some 1_200) ledger.total_tokens
;;

let test_no_growth_before_a_turn_opened_under_the_window () =
  let _, ledger = observe_all [ true, 0, 10, Some 1_000; false, 0, 12, Some 2_900 ] in
  check (option int) "the turn the window opened in has no count before it" None
    (peak_carried_whole ledger);
  check (option int) "last_input_tokens still exposes the provider count" (Some 2_900)
    (Ledger.last_input_tokens ledger);
  let _, uncounted = observe_all [ true, 0, 10, Some 1_000; false, 0, 12, None ] in
  check (option int) "uncounted last request leaves last_input_tokens None" None
    (Ledger.last_input_tokens uncounted)
;;

(* A front that moves opens another window: its counts start over, and how
   much one turn grew stays. *)
let test_a_moved_front_keeps_how_much_a_turn_grew () =
  let grown =
    [ true, 0, 10, Some 1_000; false, 0, 12, Some 1_500
    ; true, 0, 14, Some 1_600; false, 0, 16, Some 2_400 ]
  in
  let _, ledger = observe_all grown in
  check (option int) "grown under the first window" (Some 3_300) (peak_carried_whole ledger);
  let moved, ledger = observe_all (grown @ [ true, 10, 18, Some 900 ]) in
  check string "the front moved" "front_moved_unmeasured" (Ledger.event_to_string moved.event);
  check (option int) "the new window's count plus the 900 the ended turn grew"
    (Some (900 + 900)) (peak_carried_whole ledger);
  check (option int) "left as markers, the turn the window opened in starts from the same 900"
    (Some (900 + 900)) (peak_left_as_markers ledger);
  let _, ledger = observe_all (grown @ [ false, 10, 18, Some 900 ]) in
  check (option int) "a move inside a turn ends no turn" None (peak_carried_whole ledger);
  let _, ledger =
    observe_all ~finished_turn:Ledger.Left_as_markers
      (grown @ [ false, 10, 18, Some 900; true, 10, 20, Some 1_000; false, 10, 22, Some 5_000 ])
  in
  check (option int) "nor gives the turn a first count for the next one to build on" None
    (peak_left_as_markers ledger)
;;

let test_an_uncounted_request_leaves_its_turn_out () =
  let _, ledger =
    observe_all
      [ true, 0, 10, Some 1_000; false, 0, 12, Some 1_400
      ; true, 0, 14, Some 1_500; false, 0, 16, Some 2_000
      ; true, 0, 18, Some 2_100; false, 0, 20, None
      ; true, 0, 22, Some 2_600 ]
  in
  check (option int) "the uncounted turn adds nothing; the 600 before it stands"
    (Some (2_600 + 600)) (peak_carried_whole ledger)
;;

(* A turn whose first request went uncounted has no first count, so the turn
   after it has nothing to build on when it leaves that turn as markers. *)
let test_an_uncounted_first_request_gives_its_turn_no_first_count () =
  let _, ledger =
    observe_all ~finished_turn:Ledger.Left_as_markers
      [ true, 0, 10, Some 1_000; false, 0, 12, Some 31_000
      ; true, 0, 14, None; false, 0, 16, Some 41_000
      ; true, 0, 18, Some 1_200; false, 0, 20, Some 9_200 ]
  in
  check (option int) "the turn after the uncounted opening builds on no count" None
    (peak_left_as_markers ledger)
;;

(* [steps] are (turn context, turn boundary, finished turn, input tokens) per
   request. The window stays at atom 0 and every request carries two more
   atoms than the one before it. *)
let observe_turns steps =
  List.fold_left
    (fun (i, ledger) (turn_context, turn_boundary, finished_turn, input) ->
       let o =
         step ledger
           (request ~turn_context ?turn_boundary ~finished_turn ~first_atom:0
              ~atom_count:(10 + (2 * i)) ())
           (Some (usage input))
       in
       i + 1, Some o.Ledger.ledger)
    (0, None) steps
  |> function
  | _, Some ledger -> ledger
  | _, None -> Alcotest.fail "no request was observed"
;;

(* A dispatch that takes up the open turn again sends the turn context a
   second time under the same turn boundary. No turn ended, so none opens:
   the turn grows from the count it built on to the largest count of either
   dispatch, and the next turn builds on the count the turn first opened
   at. *)
let test_a_dispatch_that_resumes_the_open_turn_opens_no_turn () =
  let markers = Ledger.Left_as_markers in
  let ledger =
    observe_turns
      [ true, Some 4, markers, 1_000; false, Some 4, markers, 31_000
      ; true, Some 10, markers, 1_100; false, Some 10, markers, 31_100
      ; true, Some 10, markers, 33_100; false, Some 10, markers, 61_100 ]
  in
  check (option int) "the next turn opens near 1,100 and grows the 60,100 both dispatches did"
    (Some (1_100 + 60_100)) (peak_left_as_markers ledger);
  check int "the turn in hand still opened at 1,100" 1_100
    Yojson.Safe.Util.(Ledger.to_json ledger |> member "turn_opened_at" |> to_int);
  check int "under the boundary its requests ran under" 10
    Yojson.Safe.Util.(Ledger.to_json ledger |> member "turn_boundary" |> to_int);
  let unnamed =
    observe_turns
      [ true, None, markers, 1_000; false, None, markers, 31_000
      ; true, None, markers, 1_100; false, None, markers, 31_100 ]
  in
  check (option int) "a boundary the dispatch cannot name opens a turn at every context request"
    (Some (1_100 + 30_100)) (peak_left_as_markers unnamed)
;;

(* An equal-boundary continuation after a rolled-over turn carries the same
   [turn_boundary] as the previous request, so [opens_turn_after] alone says
   [false]. When the caller passes [~opens_turn:true] from request composition,
   both a moved window ([evicted_atoms > 0]) and an unmoved window fold the
   finished turn's growth into [largest] and record the continuation's own
   [opened_at] so the following turn keeps predictive peak headroom.

   The moved window's front sits on a block boundary ([first_atom:10], the end
   of the base block). A front inside a block is a [`Cut]: the ledger restarts
   and all of its counts start over, which is not this test's subject. *)
let test_rolled_over_equal_boundary_continuation_opens_turn_when_signaled () =
  let markers = Ledger.Left_as_markers in
  let prior =
    observe_turns
      [ true, Some 4, markers, 1_000; false, Some 4, markers, 31_000
      ; true, Some 10, markers, 1_100; false, Some 10, markers, 31_100 ]
  in
  let moved_req =
    request ~turn_context:true ~turn_boundary:10 ~finished_turn:markers
      ~first_atom:10 ~atom_count:18 ()
  in
  let without_signal =
    Ledger.observe ~digest_at:(history ~atom_count:18) (Some prior) moved_req
      (Some (usage 900))
  in
  check string "the moved window's front is on a block boundary, so it moves, not cuts"
    "front_moved_unmeasured" (Ledger.event_to_string without_signal.event);
  check (option int) "without explicit opens_turn, equal-boundary move drops opened_at" None
    (peak_left_as_markers without_signal.ledger);
  let with_signal =
    Ledger.observe ~opens_turn:true ~digest_at:(history ~atom_count:18) (Some prior) moved_req
      (Some (usage 900))
  in
  check int "with opens_turn:true, moved continuation records turn_opened_at" 900
    Yojson.Safe.Util.(Ledger.to_json with_signal.ledger |> member "turn_opened_at" |> to_int);
  check (option int) "with opens_turn:true, moved continuation folds ended turn growth"
    (Some (900 + 30_100)) (peak_left_as_markers with_signal.ledger);
  let same_window_req =
    request ~turn_context:true ~turn_boundary:10 ~finished_turn:markers
      ~first_atom:0 ~atom_count:18 ()
  in
  let same_window =
    Ledger.observe ~opens_turn:true ~digest_at:(history ~atom_count:18) (Some prior)
      same_window_req (Some (usage 1_200))
  in
  check int "with opens_turn:true, unmoved continuation starts new turn_opened_at" 1_200
    Yojson.Safe.Util.(Ledger.to_json same_window.ledger |> member "turn_opened_at" |> to_int);
  check (option int) "with opens_turn:true, unmoved continuation folds ended turn growth"
    (Some (1_200 + 30_100)) (peak_left_as_markers same_window.ledger)
;;

(* What a turn builds on is what the request that opens it did with the turn
   before, not what that turn's own requests did. *)
let test_the_request_that_opens_a_turn_says_what_it_builds_on () =
  let ledger =
    observe_turns
      [ true, Some 4, Ledger.Carried_whole, 1_000; false, Some 4, Ledger.Carried_whole, 31_000
      ; true, Some 10, Ledger.Left_as_markers, 1_100
      ; false, Some 10, Ledger.Left_as_markers, 41_100 ]
  in
  check (option int) "the second turn built on the 1,000 the first opened at, and grew 40,100"
    (Some (1_100 + 40_100)) (peak_left_as_markers ledger)
;;

(* Regression for #54350 live bug: ephemeral [Outside_context] appended at the
   request tail is absent from durable history on the next round, AND carries
   [Active_goals] on every post-tool round. Because [Runtime_model_input_tail_window]
   pins [Outside_context] via [is_outside_context] without setting [is_extra_context]:
   (1) [Outside_context] is excluded from durable atoms so [Ledger.holds] succeeds
   across consecutive rounds without dropping the working ledger, and
   (2) post-tool rounds carrying only [Outside_context] keep [turn_context = false],
   so [Ledger.observe] still measures provider token counts instead of discarding
   every sample forever. *)
let test_ephemeral_outside_context_does_not_drop_working_ledger () =
  let module Types = Agent_core.Types in
  let module Window = Runtime_model_input_tail_window in
  let msg ?(origin = Types.Conversation) role text : Types.message =
    { origin; role; content = [ Types.Text text ]; name = None; tool_call_id = None; metadata = [] }
  in
  let user_0 = msg Types.User "check open PRs" in
  let sys_r0 = msg ~origin:Types.System_context Types.User "[system context] [Temporal]" in
  let outside_r0 = msg ~origin:Types.Outside_context Types.User "## Active goals\n- round 0" in
  let assistant_1 = msg Types.Assistant "calling list_prs" in
  let tool_1 = msg Types.Tool "pr list result" in
  let outside_r1 = msg ~origin:Types.Outside_context Types.User "## Active goals\n- round 1" in
  let assistant_2 = msg Types.Assistant "calling inspect_pr" in
  let tool_2 = msg Types.Tool "pr diff result" in
  let outside_r2 = msg ~origin:Types.Outside_context Types.User "## Active goals\n- round 2" in
  let build_request messages =
    let atom_count, digest_at = Window.atom_opening_index messages in
    let turn_context = List.exists Window.is_extra_context messages in
    ( digest_at
    , { Ledger.prefix_digest = prefix
      ; first_atom = 0
      ; atom_count
      ; ends = ends_in digest_at ~first_atom:0 ~atom_count
      ; tail_bytes = 256
      ; turn_context
      ; turn_boundary = None
      ; finished_turn = Ledger.Carried_whole
      ; demote_before = 0
      ; working_state = None
      } )
  in
  (* Round 0: turn opener carries both System_context (Temporal_summary) and Outside_context. *)
  let round0_msgs = [ user_0; sys_r0; outside_r0 ] in
  let digest_r0, req_r0 = build_request round0_msgs in
  check int "round 0 counts only durable atoms (excludes System_context and Outside_context)"
    1 req_r0.atom_count;
  check bool "round 0 marks turn_context=true from System_context" true req_r0.turn_context;
  let o0 = Ledger.observe ~digest_at:digest_r0 None req_r0 (Some (usage 2_000)) in
  check string "round 0 starts ledger" "started" (Ledger.event_to_string o0.event);
  check (option int) "round 0 turn-context request does not set total_tokens sample"
    None o0.ledger.total_tokens;
  (* Round 1: post-tool round carrying only Outside_context (Active_goals).
     sys_r0 and outside_r0 are gone from durable history; assistant_1 + tool_1 took their place. *)
  let round1_msgs = [ user_0; assistant_1; tool_1; outside_r1 ] in
  let digest_r1, req_r1 = build_request round1_msgs in
  check bool "round 1 durable history holds round 0 ledger" true
    (Ledger.holds ~digest_at:digest_r1 o0.ledger);
  check int "round 1 counts 2 durable atoms (excludes Outside_context)" 2 req_r1.atom_count;
  check bool "round 1 Outside_context-only post-tool round keeps turn_context=false"
    false req_r1.turn_context;
  let o1 = Ledger.observe ~digest_at:digest_r1 (Some o0.ledger) req_r1 (Some (usage 1_200)) in
  check string "round 1 establishes first measured sample without History_reset"
    "appended_unmeasured" (Ledger.event_to_string o1.event);
  check (option int) "round 1 records total_tokens sample" (Some 1_200) o1.ledger.total_tokens;
  (* Round 2: post-tool round STILL carrying outside_r2; outside_r1 is gone from
     agent.state.messages and replaced at that index by assistant_2 + tool_2. *)
  let round2_msgs = [ user_0; assistant_1; tool_1; assistant_2; tool_2; outside_r2 ] in
  let digest_r2, req_r2 = build_request round2_msgs in
  check bool "round 2 durable history holds round 1 ledger (no working-ledger drop)" true
    (Ledger.holds ~digest_at:digest_r2 o1.ledger);
  check int "round 2 counts 3 durable atoms (excludes outside_r2)" 3 req_r2.atom_count;
  check bool "round 2 carrying outside_r2 keeps turn_context=false" false req_r2.turn_context;
  let o2 = Ledger.observe ~digest_at:digest_r2 (Some o1.ledger) req_r2 (Some (usage 1_500)) in
  check string "round 2 measures appended block without History_reset" "appended_measured"
    (Ledger.event_to_string o2.event);
  check (option int) "round 2 records total_tokens sample" (Some 1_500) o2.ledger.total_tokens;
  check (option int) "round 2 measures delta_tokens across rounds" (Some 300) o2.delta_tokens;
  check int "round 2 known_tokens accumulates measured block" 300 (Ledger.known_tokens o2.ledger)
;;

let () =
  Eio_main.run @@ fun _ ->
  run
    "keeper_model_input_ledger"
    [ ( "difference"
      , [ test_case "first request" `Quick test_first_request_starts_with_one_unmeasured_block
        ; test_case "appended atoms" `Quick test_appended_atoms_are_measured_by_the_difference
        ; test_case "turn context" `Quick test_turn_context_request_is_not_a_sample
        ; test_case "turn context first" `Quick
            test_turn_context_request_starts_without_a_total
        ; test_case "demotion boundary moved" `Quick
            test_moved_demotion_boundary_merges_the_reformed_blocks
        ; test_case "demotion over the cold block" `Quick
            test_moved_demotion_boundary_over_an_unmeasured_block_leaves_it_unknown
        ; test_case "usage gap" `Quick test_usage_gap_measures_the_stretch_as_one_block
        ; test_case "repeated range" `Quick test_repeated_range_adds_no_block
        ; test_case "repeated without usage" `Quick
            test_repeated_range_without_usage_changes_nothing
        ; test_case "negative difference" `Quick
            test_negative_difference_is_reported_not_written
        ] )
    ; ( "front"
      , [ test_case "unmeasured block leaves" `Quick
            test_front_move_over_the_unmeasured_block_keeps_the_rest
        ; test_case "measured blocks leave" `Quick
            test_front_move_over_measured_blocks_subtracts_them
        ; test_case "cut inside a block" `Quick test_front_inside_a_block_restarts
        ; test_case "front past the carried range" `Quick
            test_front_past_the_carried_range_starts_the_block_at_the_front
        ; test_case "known eviction without usage" `Quick
            test_known_eviction_without_usage_then_usage
        ; test_case "front widening" `Quick test_front_widening_restarts
        ] )
    ; ( "restart"
      , [ test_case "prefix change" `Quick test_prefix_change_restarts
        ; test_case "shrunk history" `Quick test_shrunk_history_restarts
        ; test_case "same count, another last message" `Quick
            test_same_count_with_another_last_message_restarts
        ; test_case "another message at the front" `Quick
            test_another_message_at_the_front_restarts
        ; test_case "a request without an atom" `Quick
            test_a_request_without_an_atom_names_no_position
        ; test_case "lookup without the appended atom" `Quick
            test_a_lookup_without_the_appended_atom_restarts
        ; test_case "both positions hold" `Quick test_both_positions_holding_keeps_appending
        ; test_case "ephemeral Outside_context does not drop working ledger" `Quick
            test_ephemeral_outside_context_does_not_drop_working_ledger
        ; test_case "provider-observed front checked at its position" `Quick
            test_a_provider_observed_front_is_checked_at_its_own_position
        ] )
    ; ( "turn growth"
      , [ test_case "from the last request before it to its largest" `Quick
            test_a_turn_grows_from_the_last_request_before_it_to_its_largest
        ; test_case "a turn with no tool counts its first request" `Quick
            test_a_turn_that_calls_no_tool_counts_its_first_request
        ; test_case "none before a turn opened under the window" `Quick
            test_no_growth_before_a_turn_opened_under_the_window
        ; test_case "a moved front keeps the growth" `Quick
            test_a_moved_front_keeps_how_much_a_turn_grew
        ; test_case "an uncounted request leaves its turn out" `Quick
            test_an_uncounted_request_leaves_its_turn_out
        ; test_case "an uncounted first request gives its turn no first count" `Quick
            test_an_uncounted_first_request_gives_its_turn_no_first_count
        ; test_case "a dispatch that resumes the open turn opens no turn" `Quick
            test_a_dispatch_that_resumes_the_open_turn_opens_no_turn
        ; test_case "an equal-boundary rollover continuation opens a turn when signaled" `Quick
            test_rolled_over_equal_boundary_continuation_opens_turn_when_signaled
        ; test_case "the request that opens a turn says what it builds on" `Quick
            test_the_request_that_opens_a_turn_says_what_it_builds_on
        ; test_case "a turn left as markers grows from the first request before it" `Quick
            test_a_turn_left_as_markers_grows_from_the_first_request_before_it
        ; test_case "a quiet turn keeps the growth of turns left as markers" `Quick
            test_a_quiet_turn_keeps_the_growth_of_the_turns_left_as_markers
        ; test_case "a turn left as markers needs the first count before it" `Quick
            test_a_turn_left_as_markers_needs_the_first_count_before_it
        ] )
    ; "json", [ test_case "counts only" `Quick test_json_reports_counts_not_the_block_list ]
    ; ( "inputs"
      , [ test_case "zero usage" `Quick test_zero_input_tokens_is_not_a_usage
        ; test_case "reported cache read presence" `Quick test_cache_reads_keep_field_presence
        ; test_case "latest input and reads stay paired" `Quick test_cache_read_follows_latest_request
        ; test_case "prefix digest" `Quick test_prefix_digest_is_stable_and_separates_prompts
        ] )
    ; ( "message numbers"
      , [ test_case "a position and its message number name each other" `Quick
            test_a_position_and_its_message_number_name_each_other
        ; test_case "a ledger stored on the whole history reads on a tail" `Quick
            test_a_ledger_stored_on_the_whole_history_reads_on_a_tail
        ; test_case "a tail past the front drops the ledger" `Quick
            test_a_tail_past_the_front_drops_the_ledger
        ; test_case "the end of a request does not count its carriers" `Quick
            test_the_end_of_a_request_does_not_count_its_carriers
        ] )
    ]
;;
